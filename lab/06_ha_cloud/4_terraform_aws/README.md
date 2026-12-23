# Лаба 4. Terraform в AWS: сеть, 3 сервера, remote state, модуль, drift, import (≈3 ч)

Закрывает: Terraform / IaC (*«infrastructure-as-code (Terraform, OpenTofu…)»*), основы AWS (VPC, подсети по зонам, security group, EC2, S3, KMS). Создаёт 3 сервера Ubuntu для лабы 5 (Ansible) и сам пишет для неё инвентарь.

Статус: **пройдена 11.12** (шаги 1–7), удаление — после лабы 5. Ход и выводы — `journal.md` в этой папке.

> [!warning] Деньги
> 3 × t3.small + диски — центы в час (оценка). S3 для state — копейки. Аккаунт на Free plan: тратятся кредиты (100 $), карта не списывается. Следить: страница Projects → *Credits remaining*. Лаба 5 откладывается больше чем на день → удалить (шаг 8) и потом пересоздать за 3 минуты.

## Словарь

| Термин | Что это |
|---|---|
| **VPC** | своя изолированная сеть в AWS (здесь `10.20.0.0/16`) |
| **AZ** (availability zone) | отдельный дата-центр внутри региона; в eu-north-1 их 3: a, b, c |
| **Subnet** | часть VPC в одной AZ (`10.20.0.0/24` — в 1a, `10.20.1.0/24` — в 1b, …) |
| **Internet gateway + route table** | выход подсетей в интернет |
| **Security group** | firewall сервера: какие порты и с каких адресов пускать |
| **EC2 instance** | виртуальный сервер; **AMI** — образ ОС, из которого он создаётся |
| **EBS volume** | диск сервера |
| **KMS** | сервис ключей шифрования; `aws/ebs` — ключ AWS по умолчанию для дисков |
| **State** | файл, где Terraform помнит связь «ресурс в коде ↔ реальный объект в AWS» |
| **Lock** | блокировка state, чтобы двое не меняли инфраструктуру одновременно |
| **Module** | переиспользуемый кусок кода (здесь `modules/pg_node` — один сервер) |
| **for_each** | создать по ресурсу на каждый ключ словаря (`nodes = {pg1, pg2, pg3}`) |
| **Drift** | реальность разошлась с кодом (кто-то поменял руками) |
| **Import** | взять под управление Terraform ресурс, созданный руками |
| **lifecycle** | правила поведения ресурса: `prevent_destroy`, `ignore_changes`, `create_before_destroy` |

## Файлы

| Файл | Что в нём |
|---|---|
| `state_bucket/main.tf` | бакет S3 для state (создаётся первым, своим локальным state) |
| `versions.tf` | версии Terraform и провайдера, `backend "s3"` (`key`, `region`, `use_lockfile`) |
| `variables.tf` | параметры: регион, твой IP, путь к SSH-ключу, тип сервера, `nodes` |
| `network.tf` | VPC, 3 подсети, internet gateway, маршруты, security group |
| `main.tf` | образ Ubuntu, SSH-ключ, 3 сервера через модуль, `local_file` с инвентарём |
| `modules/pg_node/main.tf` | один сервер: диск gp3 20 ГБ, шифрование, `lifecycle` |
| `inventory.tftpl` | шаблон инвентаря Ansible (цикл по всем узлам) |
| `outputs.tf` | `nodes`: IP и зоны |
| `import.tf` | появляется на шаге 7 |

## 0. Подготовка

Аккаунт AWS нового типа (Sign up for AWS new): проекты, Free plan, 100 $ кредитов до 10.06.2027, **без root-пользователя и без IAM-ключей**, вход через AWS Builder ID.
Проект `New Project` привязан к региону **eu-north-1** (Стокгольм): регион назначает AWS, сменить нельзя, другие регионы недоступны. Budgets на Free plan нет.
⚠️ Не нажимать «Activate advanced features» и не переходить на платный план — необратимо.

### Три вида ключей — не путать

| Ключ | Для чего | Где | Как часто обновлять |
|---|---|---|---|
| **SSH-ключ** `~/.ssh/aws_lab` (+ `.pub`) | входить на серверы | `~/.ssh/` | никогда, создан один раз |
| **Временные ключи AWS** | Terraform и `aws` работают с аккаунтом | получает профиль `lab` сам | сами; `aws login` — когда истечёт сессия |
| **Host key сервера** | доказывает, что сервер тот самый | `~/.ssh/known_hosts` | при пересоздании сервера — `ssh-keygen -R <IP>` |

SSH-ключ: закрытый `aws_lab` — только на Mac, никому; открытый `aws_lab.pub` — Terraform загружает в AWS (`aws_key_pair`), AWS кладёт его в `/home/ubuntu/.ssh/authorized_keys`.

### 0.1. Один раз

```bash
brew install awscli ansible
aws --version                          # нужна 2.32+ (была 2.43.6)
aws login --region eu-north-1          # браузер → нажать карточку New Project (не ✕, не Sign out)
                                       # вопрос «Configure AWS skills and the AWS MCP server…?» → n
aws configure set region eu-north-1
ssh-keygen -t ed25519 -f ~/.ssh/aws_lab -C aws-lab   # отдельный ключ для лаб AWS, не ключ Яндекс Облака

# профиль lab: ключей в нём нет, только команда, которая берёт свежие временные ключи у aws login
aws configure set credential_process "aws configure export-credentials --profile default --format process" --profile lab
aws configure set region eu-north-1 --profile lab
```
- `aws login` без `--region` → «Region not supported for your project».
- Проверка: `aws ec2 describe-availability-zones --query 'AvailabilityZones[].ZoneName' --output text` → `eu-north-1a eu-north-1b eu-north-1c`.

### 0.2. В каждом новом окне терминала

```bash
cd lab/06_ha_cloud/4_terraform_aws
export AWS_PROFILE=lab
aws sts get-caller-identity            # Arn: …assumed-role/AccountFullAccessRole/… — вошли
export TF_VAR_my_ip_cidr="$(curl -s https://checkip.amazonaws.com)/32"
echo $TF_VAR_my_ip_cidr                # x.x.x.x/32 — не пусто
```
- `assumed-role/…` — работаем через **роль с временными ключами**, без постоянных access key. Так и рекомендуется.
- **Не использовать** `eval "$(aws configure export-credentials --format env)"`: копия ключей живёт < 1 ч, не обновляется и **перекрывает** профиль → `ExpiredToken`. Если было: `unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_CREDENTIAL_EXPIRATION`. Диагностика: `env | grep AWS_`.
- Ошибка доступа / сессия истекла → `aws login --region eu-north-1`.
- Сменилась сеть (Wi‑Fi, VPN) → SSH не пускает → заново `export TF_VAR_my_ip_cidr=…` и `terraform apply` (меняется только правило firewall).
- `TF_VAR_my_ip_cidr` пустой → `plan` спросит `var.my_ip_cidr`: Ctrl+C, `export`, заново.

## 1. Бакет для remote state («курица и яйцо»)

State основной инфраструктуры хранится в S3, но сам бакет кто-то должен создать — поэтому отдельная маленькая конфигурация со своим локальным state.

```bash
cd state_bucket
terraform init
terraform apply                         # прочитать план → yes
terraform output -raw bucket            # имя бакета; знак % в конце — не часть имени (zsh)
cd ..
```
11.12: `pg-lab-tfstate-dec000a5`.
❓ Почему state не локально и не в Git: в команде двое сделают apply с разными копиями; в state пароли открытым текстом. Версионирование — откатить испорченный state; шифрование — секреты.

## 2. Основная инфраструктура

```bash
terraform init -backend-config="bucket=$(cd state_bucket && terraform output -raw bucket)"
terraform plan -out=tfplan              # прочитать: сколько и какие ресурсы
terraform apply tfplan                  # применяется ровно проверенный план, yes не спрашивает
rm tfplan                               # в файле плана могут быть секреты
terraform output nodes                  # IP и зоны: pg1, pg2, pg3 — в разных AZ
cat ../5_ansible_postgres/inventory/hosts.ini
ssh -i ~/.ssh/aws_lab ubuntu@<IP pg1> 'hostname; df -h /'    # первый раз → yes
aws s3 ls s3://<бакет>/ --recursive     # pg-lab/base.tfstate
```
- `plan` без `-out` → предупреждение: `apply` построит план заново, и он может отличаться. В команде и CI — `plan -out` → проверка → `apply tfplan`.
- `tfplan` — просто имя файла из `-out` (можно любое). `apply tfplan` применяет ровно сохранённый план без `yes`; если state с тех пор изменился — `Saved plan is stale`, нужен новый plan. Просто `apply` строит план заново и спрашивает `yes`.
- Аналогия `plan` ≈ `EXPLAIN` — только частичная: plan показывает **что** изменить (diff кода и реальности), а не как; у Terraform **нет транзакций и ROLLBACK** — упавший apply оставляет часть ресурсов.
- Сервер может не отвечать 1–2 мин после создания → подождать.
- `hostname` = `ip-10-20-0-…` — имя из внутреннего IP. Диск показывает 19G из 20 (файловая система).

## 3. Блокировка state (два окна)

Без изменений `apply` не спрашивает `yes` и сразу снимает блокировку — поэтому даём ему что менять и **не отвечаем**.

| # | Окно | Действие |
|---|---|---|
| 1 | 1 | `terraform apply -var="instance_type=t3.medium"` → дождаться `Enter a value:` и **ничего не вводить** |
| 2 | 2 | (окно 2 — сначала команды из 0.2) `aws s3 ls s3://<бакет>/ --recursive` → появился `base.tfstate.tflock` |
| 3 | 2 | `terraform plan` → `Error acquiring the state lock` |
| 4 | 1 | только теперь ввести `no` |
| 5 | 2 | `terraform plan` → проходит |

- Блокировка — файл `.tflock` рядом со state (`use_lockfile = true`, Terraform 1.10+). Раньше — таблица DynamoDB.
- Зависшая блокировка после упавшего процесса → `terraform force-unlock <ID>`, только если точно никто не работает. `-lock=false` — не использовать.

## 4. Изменения: читать план целиком

**4.1. Смена типа сервера — только plan, не применять:**
```bash
terraform plan -var="instance_type=t3.medium"
terraform plan -no-color -var="instance_type=t3.medium" | grep -E "^ +# "    # краткий список; без -no-color grep не находит из-за цветов
```
Результат 11.12: `1 to add, 3 to change, 1 to destroy`:
- 3 × `aws_instance … will be updated in-place` — но это **stop → смена типа → start = простой**;
- `public_ip → (known after apply)` — после stop/start **новый публичный IP**; `private_ip` сохраняется. Постоянный публичный — Elastic IP;
- `local_file.inventory must be replaced` — инвентарь зависит от IP.

**4.2. Добавить и убрать узел:**
```bash
terraform apply -var='nodes={pg1=0,pg2=1,pg3=2,pg4=0}'    # число — номер зоны
cat ../5_ansible_postgres/inventory/hosts.ini              # pg4 в [replicas] — сам
terraform apply                                            # без флага → pg4 удаляется
```
- План добавления: только `module.node["pg4"]` + инвентарь, pg1–pg3 не тронуты — `for_each` привязывает сервер к ключу.
- План удаления: `(because module.node["pg4"] is not in configuration)`. Убрал ключ из `nodes` = удалил сервер → для баз `prevent_destroy`.
- В плане удаления видно `delete_on_termination = true` (диск умирает вместе с сервером → данные БД держать на отдельном `aws_ebs_volume`) и было `encrypted = false` → шаг 5.
- 11.12 первая попытка: инвентарь не изменился — шаблон перечислял pg1–pg3 вручную (исправлено на цикл). Читать план — замечать и то, **чего в нём нет**.

## 5. lifecycle и шифрование дисков

После 11.12 в `modules/pg_node/main.tf` уже стоят `encrypted = true` и `lifecycle`. Чтобы повторить упражнение с нуля — перед шагом 2 убрать строку `encrypted = true` и блок `lifecycle`.

**5.1. Защита** — в `resource "aws_instance" "this"` перед `tags`:
```hcl
  lifecycle {
    prevent_destroy = true      # Terraform откажется удалять или пересоздавать сервер
    ignore_changes  = [ami]     # не пересоздавать сервер, когда Ubuntu выпустит новый образ
  }
```
`terraform plan` → `No changes`. Без `ignore_changes = [ami]` при выходе нового образа (data source `most_recent = true`) план предложит пересоздать **все** серверы.

**5.2. Шифрование** — в `root_block_device` добавить `encrypted = true` → `terraform plan` → `Error: Instance cannot be destroyed`. `prevent_destroy` блокирует не только destroy, но и любой план с пересозданием.

**5.3. Применить:**
- `prevent_destroy = false` → `terraform plan` → `4 to add, 4 to destroy`; найти `encrypted = false -> true # forces replacement` — эта пометка показывает, **какой параметр** вызывает пересоздание;
- `terraform apply` → новые серверы; **меняется и `private_ip`** (репликацию настраивать по DNS-именам, не по IP); `-/+` = сначала удалить, потом создать (простой) → `create_before_destroy`;
- `ssh-keygen -R <старый IP>` для каждого старого адреса (не удалять весь `known_hosts`);
- вернуть `prevent_destroy = true` → `terraform plan` → `No changes`.

Проверка:
```bash
aws ec2 describe-volumes --filters Name=tag:Project,Values=pg-lab \
  --query 'Volumes[].[VolumeId,Encrypted,KmsKeyId]' --output table      # True × 3
aws kms describe-key --key-id <id из KmsKeyId> --query 'KeyMetadata.[KeyManager,Description]' --output text   # AWS — ключ aws/ebs
```
Для комплаенса — свой KMS-ключ (customer managed): ротация, отзыв, аудит в CloudTrail.

## 6. Drift

Консоль: Projects → **AWS Console** у New Project → поиск **EC2** → **Instances** → **⟳ обновить** → отметить `pg-lab-pg1` (сверить **Instance ID** и IP с `terraform output nodes`: Name у старого и нового одинаковый) → вкладка **Tags** → **Manage tags** → `Owner` = `me` → Save.
```bash
terraform plan            # ~ update in-place: "Owner" = "me" -> null — вернёт как в коде
terraform apply           # тег удалён
```
| Вариант | Когда |
|---|---|
| вернуть `apply` | изменение случайное |
| перенести в код | изменение нужное (сделали руками при аварии) |
| ~~оставить~~ | нельзя — следующий `apply` у кого угодно молча откатит |

`apply -refresh-only` только обновляет state, код не меняет — drift не решает. Drift ловят регулярным `plan` в CI с алертом; в проде ручные изменения в консоли запрещены правами.
11.12 первая попытка: тег поставлен на уже удалённый старый pg1 — страница консоли не обновлялась после apply.

## 7. Import

Консоль: поиск **S3** → **Create bucket** → General purpose → имя `pg-lab-manual-<цифры>` → **Bucket namespace: Global** (по умолчанию) → Create.
Account regional namespace — имя только с суффиксом `-<account id>-eu-north-1-an`, защищает от захвата имён (bucket squatting); тогда в `import.tf` — полное имя.

`import.tf` (имя — в двух местах):
```hcl
# Бакет создан руками в консоли — берём под управление Terraform
import {
  to = aws_s3_bucket.manual
  id = "pg-lab-manual-1112"
}

resource "aws_s3_bucket" "manual" {
  bucket        = "pg-lab-manual-1112"
  force_destroy = true
}
```
```bash
terraform plan            # Plan: 1 to import, 0 to add, 1 to change, 0 to destroy
terraform apply
terraform state list      # aws_s3_bucket.manual в списке
```
- `1 to change` — `force_destroy` и тег `Project`, которых нет у бакета из консоли. Главное — нет `to destroy` и `to add` у бакета.
- Import ничего не создаёт и не меняет в AWS — только записывает в state. Код должен совпадать с реальностью, иначе следующий `apply` её «исправит».
- `terraform plan -generate-config-out=generated.tf` — Terraform сам напишет код по существующему ресурсу.

## 8. Удаление — после лабы 5

```bash
terraform output nodes                # записать публичные IP — для known_hosts
# в modules/pg_node/main.tf: prevent_destroy = false (иначе Instance cannot be destroyed)
terraform destroy                     # серверы, сеть, ручной бакет (force_destroy)
rm import.tf                          # иначе следующий apply с нуля упадёт: бакета для import уже нет
ssh-keygen -R <IP pg1>; ssh-keygen -R <IP pg2>; ssh-keygen -R <IP pg3>
cd state_bucket && terraform destroy  # бакет со state — последним
```
Проверка, что ничего не осталось:
```bash
aws ec2 describe-instances --query 'Reservations[].Instances[].[InstanceId,State.Name]' --output text   # только terminated
aws ec2 describe-volumes --query 'Volumes[].VolumeId' --output text                                      # пусто
aws s3 ls                                                                                                 # пусто
```

## Ошибки, которые были, и что они значат

| Ошибка | Причина | Решение |
|---|---|---|
| `Region not supported for your project` | `aws login` не в регион проекта | `aws login --region eu-north-1` |
| `ExpiredToken` | истекли ключи из `eval … export-credentials` в переменных окружения | `unset AWS_*`, профиль `lab` |
| `refreshed credentials are still expired` | старые ключи в env перекрывают всё остальное | `unset AWS_*`; `env \| grep AWS_` |
| `ingress.0.description doesn't comply with restrictions` | кириллица в описании правила security group | только латиница; `validate` это не ловит — только `plan` |
| `Error acquiring the state lock` | ожидаемо на шаге 3 | — |
| `Instance cannot be destroyed` | `prevent_destroy` при плане с пересозданием | ожидаемо на шаге 5 / перед destroy выключить |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | на том же IP новый сервер | `ssh-keygen -R <IP>` |
| `grep` по выводу plan пустой | цветовые коды | `terraform plan -no-color` |

## Шпаргалка

```bash
terraform init / plan / apply / destroy
terraform plan -out=tfplan && terraform apply tfplan
terraform plan -var="instance_type=t3.medium"
terraform output nodes
terraform state list
terraform validate                    # синтаксис; ограничения API — только на plan
terraform force-unlock <ID>
terraform apply -refresh-only
terraform plan -generate-config-out=generated.tf
```
