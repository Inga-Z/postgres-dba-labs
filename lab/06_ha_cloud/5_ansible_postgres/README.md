# Лаба 5. Ansible: PostgreSQL 17 + 2 реплики на EC2, vault, приоритет переменных, rolling-изменение (≈2–3 ч)

Закрывает: Ansible, идемпотентность, handlers, роли, vault, `serial`, приоритет переменных.

Нужна лаба 4 (пройдена 11.12): она создаёт 3 сервера и пишет `inventory/hosts.ini`.

Пройдена 12.12 на реальных серверах (журнал — в конце заметки). Заметки по теме: Obsidian «03. Knowledge/08. Ansible».

## Структура

```text
ansible.cfg                      инвентарь, роли
inventory/hosts.ini              пишет Terraform (лаба 4)
inventory/group_vars/all/        main.yml — общие переменные; vault.yml — пароли (создать на шаге 2)
inventory/group_vars/replicas.yml
inventory/host_vars/pg2.yml
roles/postgresql/                defaults → tasks → templates → handlers
playbooks/site.yml               установка + объекты на primary
playbooks/replica.yml            реплики через pg_basebackup
playbooks/precedence.yml         упражнение «приоритет переменных»
playbooks/rolling_change.yml     изменение параметра: реплики по одной, primary последним
```

## 0. Подготовка

**Серверы живы и совпадают с кодом** (окно терминала — как в лабе 4, раздел 0.2):
```bash
cd lab/06_ha_cloud/4_terraform_aws
export AWS_PROFILE=lab
export TF_VAR_my_ip_cidr="$(curl -s https://checkip.amazonaws.com)/32"
terraform plan                          # No changes; если сменился IP — apply (меняется только firewall)
terraform output nodes
```
Серверы удаляли → пересоздать: лаба 4, шаг 2 (`terraform apply`), инвентарь запишется сам.

**Ansible** (Ansible работает по SSH, ключи AWS ему не нужны):
```bash
cd ../5_ansible_postgres
ansible --version                       # brew install ansible, если нет
ansible-galaxy collection install -r requirements.yml
cat inventory/hosts.ini                 # IP из лабы 4 — сверить с terraform output nodes
ansible postgres -m ping                # pong от pg1, pg2, pg3
```
- `ansible.cfg`: `host_key_checking = False` — Ansible не спрашивает `yes` про host key новых серверов. Только для стенда: на проде так нельзя (защита от подмены сервера); там ключи серверов добавляют заранее (`ssh-keyscan`).
- `UNREACHABLE` → проверить IP в `hosts.ini`, свой IP в firewall (`TF_VAR_my_ip_cidr` + `apply`), `ssh -i ~/.ssh/aws_lab ubuntu@<IP>` руками.
- Репликация идёт по **внутренним** IP (`private_ip` в инвентаре, pg_hba — `10.20.0.0/16`): публичные меняются при stop/start, внутренние — только при пересоздании сервера (лаба 4, шаг 5).

## 1. Ad-hoc команды

```bash
ansible postgres -m command -a 'uptime'
ansible postgres -m setup -a 'filter=ansible_distribution*'
```

## 2. Пароли в Ansible Vault

```bash
ansible-vault create inventory/group_vars/all/vault.yml
```
Внутри:
```yaml
vault_pg_app_password: <придумай>
vault_pg_repl_password: <придумай>
```
```bash
cat inventory/group_vars/all/vault.yml     # зашифровано
```
❓ Журнал: почему пароли в vault, а в `main.yml` — только ссылка `{{ vault_... }}` (видно, какие переменные есть, не видно значений).

## 3. Установка PostgreSQL на все узлы

```bash
ansible-playbook playbooks/site.yml --ask-vault-pass --check --diff    # что изменится, без изменений
ansible-playbook playbooks/site.yml --ask-vault-pass
ansible-playbook playbooks/site.yml --ask-vault-pass                   # второй раз
```
❓ Во втором прогоне `changed=0`? Это **идемпотентность**. Сработал ли handler `Restart postgresql` во втором прогоне (нет — файл не изменился).
❓ Версия: в `roles/postgresql/defaults` стоит 16, в `group_vars/all` — 17. Какая поставилась и почему.

## 4. Проверка на primary

```bash
ssh -i ~/.ssh/aws_lab ubuntu@<ip pg1>
sudo -u postgres psql -c "\du" -c "\l" -c "SHOW listen_addresses" -c "SHOW work_mem"
```

## 5. Реплики

```bash
ansible-playbook playbooks/replica.yml --ask-vault-pass
ansible-playbook playbooks/replica.yml --ask-vault-pass     # второй раз — ничего не пересоздаёт
```
❓ Вывод `pg_stat_replication` в конце: 2 строки `streaming`. Почему второй прогон пропускает реплики (проверка `standby.signal`).

## 6. Приоритет переменных

```bash
ansible-playbook playbooks/precedence.yml
ansible-playbook playbooks/precedence.yml -e '{"precedence_demo": "из extra vars"}'
```
Ожидаемо (проверено локально):
```text
pg1: из group_vars/all          pg2: из host_vars/pg2          pg3: из group_vars/replicas
с -e: у всех «из extra vars»
```
❓ Записать порядок: **extra vars > host_vars > group_vars (группа) > group_vars/all > defaults роли**.

## 7. Rolling-изменение параметра

В `inventory/group_vars/all/main.yml`: `pg_work_mem: 8MB`.
```bash
ansible-playbook playbooks/rolling_change.yml --ask-vault-pass --check --diff
ansible-playbook playbooks/rolling_change.yml --ask-vault-pass
```
❓ В каком порядке шли узлы. Сработал **Restart** (в роли handler на шаблон — рестарт). Для `work_mem` хватило бы reload — как это улучшить (отдельный handler или шаблон для «reload-параметров»). На проде primary рестартовать через switchover.

## 8. Сломать и починить

```bash
ssh -i ~/.ssh/aws_lab ubuntu@<ip pg3> 'sudo sed -i "s/max_connections = 100/max_connections = 50/" /etc/postgresql/17/main/conf.d/90-ansible.conf'
ansible-playbook playbooks/site.yml --ask-vault-pass --check --diff --limit pg3     # Ansible видит drift конфигурации
ansible-playbook playbooks/site.yml --ask-vault-pass --limit pg3                    # вернул как в коде
```

## 9. Удаление

Серверы удаляет лаба 4 — по её шагу 8 (сначала `prevent_destroy = false`, потом `terraform destroy`, `rm import.tf`, бакет со state — последним).
`inventory/group_vars/all/vault.yml` — зашифрован, можно оставить; пароль от vault не записывать в файлы.
