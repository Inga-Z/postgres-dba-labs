# Лаба 5 — журнал прохождения (12.12)

## 0. Подготовка
- Лаба 4: `terraform plan` → No changes; серверы те же (pg1 <public-ip> / 10.20.0.94, pg2 <public-ip> / 10.20.1.166, pg3 <public-ip> / 10.20.2.20).
- Ansible core 2.22.1 (Homebrew, пакет `ansible` 15.1.0). `community.postgresql` уже входит в пакет → «Nothing to do».
- `CryptographyDeprecationWarning: DSA is deprecated` — предупреждение библиотеки, на работу не влияет (ключ не DSA).
- `ansible postgres -m ping` → SUCCESS / pong от всех трёх: SSH, ключ, firewall и Python на серверах работают.
- WARNING «discovered Python interpreter /usr/bin/python3.12» — Ansible сам искал Python. Убрали: `ansible_python_interpreter: /usr/bin/python3` в `group_vars/all/main.yml` (в hosts.ini нельзя — его перезаписывает Terraform).

## 1. Ad-hoc команды
- `ping` после правки — без WARNING.
- `command -a 'uptime'` → up 20:46 у всех (серверы пересозданы вчера при включении шифрования), load 0.00.
- Статус `CHANGED`, хотя ничего не менялось: модуль `command` не знает, что делает команда, и всегда считает `changed`. В плейбуках для проверочных команд пишут `changed_when: false`, иначе идемпотентность «сломана» в отчёте.
- Порядок ответов pg2, pg3, pg1 — серверы обрабатываются параллельно (forks, по умолчанию 5), кто первый ответил.
- «1 user» в uptime, но `who` пусто: посторонних сессий нет. Скорее всего, uptime (procps 4 в Ubuntu 24.04) считает сессии systemd-logind, куда попадает и SSH-сессия самого Ansible без терминала; `who` показывает только сессии с терминалом.
- `setup filter=ansible_distribution*` → Ubuntu 24.04 noble на всех трёх. Это **факты**: Ansible собирает их сам (`Gathering Facts`), роль берёт из них кодовое имя ОС для репозитория PGDG.

## 2. Vault
- `ansible-vault create inventory/group_vars/all/vault.yml` (EDITOR=nano) → файл начинается с `$ANSIBLE_VAULT;1.1;AES256`, пароли не видны.

## 3. Установка
### 3.1 `--check --diff`
- `python3-debian` — ok (уже есть в образе Ubuntu). Репозиторий PGDG — changed (в check только «добавил бы»).
- Пакеты — FAILED `No package matching 'postgresql-17' is available`: репозиторий в check-режиме на самом деле не добавлен → apt не видит пакет. Вывод: **check не моделирует задачи, зависящие от предыдущих** (в отличие от terraform plan, который считает по state).
- DEPRECATION `INJECT_FACTS_AS_VARS`: факты как переменные `ansible_distribution_release` уберут в ansible-core 2.24 → исправили на `ansible_facts['distribution_release']`.
- WARNING `remote_tmp /root/.ansible/tmp did not exist` — первый запуск через sudo, Ansible создал временную папку root; безвредно.

### 3.2 Первый настоящий прогон
- RECAP: pg1 ok=13 changed=10; pg2, pg3 ok=9 changed=7; failed=0. У pg1 больше — второй play (роли и база) только на primary.
- Сработали оба handler: Restart (изменился conf.d) и Reload (изменился pg_hba). Reload после Restart лишний — Ansible не знает, что рестарт уже перечитал pg_hba. Улучшение: убрать дубль (например, pg_hba-задача уведомляет Restart, если в этом же прогоне меняется конфиг, или принять как есть — reload безвреден).
- `flush_handlers` напечатан 3 раза — особенность вывода (по разу на сервер), задача-мета ничего не меняет сама.
- «Служба запущена и включена» — changed, хотя служба уже работала после рестарта: скорее всего, изменилось `enabled` (юнит postgresql@17-main по умолчанию не включён отдельно, его запускает postgresql.service).
- WARNING remote_tmp `/var/lib/postgresql/.ansible/tmp` — первый запуск от имени postgres (become_user), безвредно.
- На pg2 и pg3 сейчас самостоятельные PostgreSQL (не реплики): replica.yml на шаге 5 остановит их, очистит data и зальёт копию primary через pg_basebackup.

### 3.3 Второй прогон — идемпотентность
- RECAP: pg1 ok=11 changed=0; pg2, pg3 ok=7 changed=0. ok меньше на 2 — не запускались handlers Restart и Reload (файлы не изменились).
- Задачи `postgresql_user` с паролем тоже changed=0 (модуль умеет определить, что пароль уже такой).
- Версия: в defaults роли 16, в group_vars/all 17 → поставилась 17 (group_vars сильнее defaults роли).
- `terraform apply` в папке лабы 5 → «No configuration files»: terraform ищет *.tf в текущей папке; запускать из 4_terraform_aws. Здесь и не нужен — Ansible достучался.

## 4. Проверка на primary (pg1)
- Опечатки: `sudo -i postgres` → «postgres: command not found» (нужно `-u`); `listen_address` → unrecognized parameter (нужно `listen_addresses`). psql с несколькими `-c` выполняет их по очереди и после ошибки продолжает.
- `\du`: replicator — Replication (LOGIN не показывается, он по умолчанию у ролей с правом входа); app_owner — без атрибутов.
- `\l`: база app, владелец app_owner, UTF8, libc, C.UTF-8 (так в образе Ubuntu на AWS).
- work_mem 4MB — из group_vars/all. Версия: PostgreSQL 17.12 из PGDG (`17.12-1.pgdg24.04+1`).
- listen_addresses = * — слушает все интерфейсы; доступ ограничен security group и pg_hba (defense in depth).
- `conf.d/90-ansible.conf`: «# Ansible managed», параметры из group_vars + wal_level=replica, max_wal_senders=10, hot_standby=on (это и так дефолты с PG 10 — явно, чтобы требование было видно в коде). conf.d читается после postgresql.conf → наши значения побеждают; основной файл не трогаем.
- pg_hba: в конце две строки `10.20.0.0/16 scram-sha-256` (replicator → replication, app_owner → app). Строки `local replication` стоят выше `local all postgres` — в стандартном файле Ubuntu порядок другой; похоже, модуль postgresql_pg_hba пересортировал правила. ❓ Проверить в документации модуля. Важно: pg_hba — «первое совпадение выигрывает», пересортировка может изменить смысл.

## 5. Реплики
- Первый прогон: pg2, pg3 changed=4 (stop, очистка data, pg_basebackup, start); pg1 changed=0.
- pg_stat_replication на pg1: 10.20.1.166 и 10.20.2.20 — streaming, async. Репликация идёт по внутренним IP.
- WARNING «Database name has not been $REDACTED$ed» — модуль подключился к базе по умолчанию. Исправили: `login_db: postgres`.
- `$REDACTED$` вместо «pass» — Ansible маскирует в выводе значения секретов (no_log): если секрет совпадает с частью обычного слова, маскируется и слово. Значит, один из паролей — короткое словарное слово; для стенда допустимо, на проде — нет (и маскировка в логах ломает читаемость).
- Второй прогон: pg2, pg3 ok=2 skipped=4 changed=0 — блок пересоздания пропущен (standby.signal есть). Идемпотентность.
- Слабое место: проверка только по файлу. Реплика с standby.signal, но отставшая или смотрящая не на тот primary, тоже будет пропущена. На проде проверять ещё pg_stat_wal_receiver (status = streaming, sender_host = primary).

## 6. Приоритет переменных
- Прогноз: «у всех из group_vars/all» — неверно для pg2 и pg3 (верно только для pg1).
- Без -e: pg1 — из group_vars/all; pg2 — из host_vars/pg2; pg3 — из group_vars/replicas.
- С -e: у всех «из extra vars».
- Правило: берётся самое конкретное значение. **extra vars > host_vars > group_vars группы > group_vars/all > defaults роли.** Заметка: Obsidian «03. Knowledge/08. Ansible/02. Переменные и приоритет».

## 7. Rolling-изменение work_mem 4MB → 8MB
- `--check --diff`: diff `-work_mem = '4MB'` / `+work_mem = '8MB'` на каждом сервере; порядок pg2 → pg3 → pg1. «PLAY [Реплики по одной]» напечатан дважды — serial: 1 делит группу на партии, каждая партия — отдельный прогон play.
- В check-режиме handler Restart показан как changed, но на самом деле не выполнялся (check ничего не меняет).
- Настоящий прогон: у всех ok=8 changed=2 (шаблон + handler Restart), failed=0. Порядок pg2 → pg3 → pg1.
- `SHOW work_mem` → 8MB на всех трёх.
- Restart для work_mem был лишним: контекст `user` → хватило бы reload (заметка «03.1 Базовая настройка», раздел 0). Слабое место роли: все параметры уведомляют Restart.
- После рестарта primary обе реплики снова streaming (10.20.1.166, 10.20.2.20) — переподключились сами.
- Улучшение роли (reload вместо restart) решили не делать; смысл понятен.

## 8. Drift конфигурации
- Вопрос: почему на реплике нельзя max_connections меньше, чем на primary. Ответ: реплика воспроизводит транзакции и блокировки primary и держит их в общей памяти, размер которой считается от max_connections (+ max_prepared_transactions, max_locks_per_transaction, max_wal_senders, max_worker_processes). Меньше, чем на primary → при рестарте реплика не стартует в hot standby («insufficient parameter settings»); если primary увеличит значение на ходу — реплика ставит восстановление на паузу (PG 14+), лаг растёт. Patroni поэтому держит эти параметры одинаковыми для всех узлов (в DCS).
- Руками на pg3: max_connections 100 → 50 в 90-ansible.conf (без рестарта).
- `site.yml --check --diff --limit pg3` → diff `-max_connections = 50` / `+max_connections = 100`: Ansible нашёл drift. Второй play — «skipping: no hosts matched» (pg1 не входит в --limit).
- Применили `--limit pg3`: шаблон changed + Restart → вернулось max_connections = 100.
- Вывод: Ansible ловит drift только при запуске → на проде `--check` по расписанию (CI / AWX) с алертом на changed.
- Проверка после починки: max_connections = 100 на pg3; обе реплики streaming.
