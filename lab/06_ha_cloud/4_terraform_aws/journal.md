# Журнал лабы 4 — Terraform в AWS

Формат: что сделала → что увидела → вывод. Пароли и ключи сюда не писать.

## 11.12 — подготовка и шаг 1

**Аккаунт AWS**
- Аккаунт нового типа: проекты, Free plan, 100 $ кредитов до 10.06.2027. Root-пользователя нет, IAM-пользователь и access key не нужны, Budgets недоступны.
- `aws login` без региона → «Region not supported for your project. Project New Project is set up in eu-north-1». Вывод: регион назначает AWS, у проекта — eu-north-1; лабы переведены на него.
- `aws sts get-caller-identity` → `assumed-role/AccountFullAccessRole/…`. Вывод: работаю через **роль с временными ключами**, а не через пользователя с постоянными ключами — так и рекомендуется.
- `aws ec2 describe-availability-zones` → `eu-north-1a eu-north-1b eu-north-1c`: 3 зоны, серверы pg1–pg3 будут в разных.

**SSH-ключ**: создан отдельный `~/.ssh/aws_lab` (ed25519), ключ Яндекс Облака не используется.

**Шаг 1 — бакет для state**: `state_bucket/` → `terraform init && terraform apply` → бакет `pg-lab-tfstate-dec000a5`.
- Почему state не локально и не в Git: в команде у каждого своя копия → двое сделают apply и разведут инфраструктуру; в state пароли и ключи открытым текстом. Версии бакета — откатить испорченный state; шифрование — секреты.
- `state_bucket` — 5 ресурсов: `random_id` (суффикс имени — имена бакетов уникальны во всём AWS), `aws_s3_bucket`, versioning, шифрование (SSE), public access block (бакет не может стать публичным).

**Ключи AWS для Terraform**
- `eval "$(aws configure export-credentials --format env)"` → через < 1 ч `terraform init` упал: `ExpiredToken`.
- Повторный `eval` → «refreshed credentials are still expired»: старые ключи в переменных окружения перекрывают всё остальное, CLI их и берёт.
- Решение: `unset AWS_*` + профиль `lab` с `credential_process` → ключи обновляются сами. Вывод: env-переменные — высший приоритет в цепочке поиска ключей AWS; при странных ошибках доступа — `env | grep AWS_`.

## Шаг 2 — основная инфраструктура

- `terraform init -backend-config="bucket=pg-lab-tfstate-dec000a5"` → OK (с профилем lab)
- `terraform plan` (1-я попытка) → ошибка: `ingress.0.description doesn't comply with restrictions` — кириллица в описании правила security group. AWS разрешает там только латиницу и часть символов; `terraform validate` это не ловит, только `plan`. Исправлено на английский. Вывод: validate проверяет синтаксис, plan — ещё и ограничения API провайдера.
- `terraform plan` → 15 ресурсов: VPC, 3 подсети, internet gateway, route table + 3 привязки, security group, key pair, 3 сервера (`module.node["pg1"]…` — модуль в цикле `for_each`), `local_file` (инвентарь пишется на Mac, не в AWS).
- `terraform output nodes` → pg1 <public-ip> (eu-north-1a), pg2 <public-ip> (1b), pg3 <public-ip> (1c) — до пересоздания на шаге шифрования.
- `terraform apply` → 3 сервера в eu-north-1a/b/c (pg1 <public-ip>, pg2 <public-ip>, pg3 <public-ip>); инвентарь `../5_ansible_postgres/inventory/hosts.ini` записан Terraform'ом.
- `plan` без `-out` → предупреждение: apply строит план заново. Для команды/CI: `plan -out=tfplan` → `apply tfplan`. Аналогия с EXPLAIN — только частичная: plan = что изменить (diff), не как; транзакций и ROLLBACK нет.
- SSH на pg1 → `ip-10-20-0-124`, диск 19G. Вопрос `authenticity of host` — host key сервера (третий ключ); при пересоздании сервера → `ssh-keygen -R <IP>`.
- S3: `pg-lab/base.tfstate` (43 КБ).

## Шаг 3 — блокировка state

- Окно 1: `terraform apply -var="instance_type=t3.medium"` → ждёт `Enter a value:` (держит блокировку).
- Окно 2: в S3 появился `pg-lab/base.tfstate.tflock` (249 байт) → `terraform plan` → `Error acquiring the state lock`.
- Первая попытка не удалась: без изменений `apply` не спрашивает подтверждения и сразу снимает блокировку; во второй раз `no` ввели раньше, чем `plan`.
- Вывод: блокировка — файл `.tflock` рядом со state (`use_lockfile = true`, без DynamoDB). `-lock=false` и `terraform force-unlock <ID>` — только если блокировка «зависла» после упавшего процесса и точно никто не работает.

## Шаг 4 — изменения

- `terraform plan -var="instance_type=t3.medium"` → `1 to add, 3 to change, 1 to destroy`:
  - 3 × `aws_instance ... will be updated in-place` — но это stop → смена типа → start = **простой**;
  - `public_ip → (known after apply)` — после stop/start **новый публичный IP**; private_ip не меняется → репликацию настраивать по внутренним IP; постоянный публичный — Elastic IP;
  - `local_file.inventory must be replaced` — инвентарь зависит от публичных IP, local_file при любом изменении пересоздаётся.
- Вывод: «change» ≠ «без простоя»; читать план целиком, включая Outputs. Не применяли.
- `grep` по выводу plan был пустым из-за цветов → `-no-color`.
- `apply -var='nodes={…,pg4=0}'` (1-я попытка) → в плане только `module.node["pg4"]` (pg1–pg3 не тронуты — `for_each` по ключам), но **нет** `local_file.inventory`. Причина: шаблон `inventory.tftpl` перечислял pg1–pg3 вручную. Ответила `no`; шаблон переписан на цикл `%{ for name, n in nodes }` — теперь все узлы кроме pg1 попадают в `[replicas]` сами. Вывод: читать план — и замечать не только то, что в нём есть, но и чего в нём нет.
- `apply` с pg4 → `2 added, 1 destroyed` (pg4 + новый инвентарь; destroy — старая версия local_file). Инвентарь обновился сам: pg4 в `[replicas]`.
- `apply` без флага → `1 to add, 2 to destroy`: pg4 удалён «because module.node["pg4"] is not in configuration». Вывод: удалённый ключ в `nodes` = удалённый сервер → для баз `lifecycle { prevent_destroy = true }`.
- В плане удаления видно: `delete_on_termination = true` (диск умирает вместе с сервером → данные БД — на отдельном томе `aws_ebs_volume`) и `encrypted = false` (диски не зашифрованы — для финтеха нарушение комплаенса).

## Упражнение: lifecycle и шифрование дисков

- В модуль добавлен `lifecycle { prevent_destroy = true; ignore_changes = [ami] }`. `ignore_changes = [ami]` — иначе при выходе нового образа Ubuntu (data source `most_recent`) план предложит пересоздать все серверы.
- `encrypted = true` в `root_block_device` → `plan` → `Error: Instance cannot be destroyed`. Вывод: `prevent_destroy` блокирует не только destroy, но и любой план с пересозданием.
- `prevent_destroy = false` → `plan`: `4 to add, 4 to destroy`, `encrypted = false -> true # forces replacement` — строка `forces replacement` показывает, какой параметр виноват.
- Отличия от смены типа: при пересоздании меняется и `private_ip` (репликацию — по DNS-именам, не по IP); `-/+` = сначала удалить, потом создать (простой) → `create_before_destroy`; `kms_key_id` — ключ AWS по умолчанию `aws/ebs`, для комплаенса — свой KMS-ключ.
- После apply: pg1 <public-ip> / 10.20.0.94, pg2 <public-ip> / 10.20.1.166, pg3 <public-ip> / 10.20.2.20. Старые IP убраны из known_hosts (`ssh-keygen -R`).

## Шаг 5 — drift

- Первая попытка: тег поставлен на уже удалённый старый pg1 — страница консоли не была обновлена после apply. Вывод: обновлять консоль и сверять Instance ID, а не Name (Name — просто тег, у старого и нового одинаковый).
- Тег `Owner=me` на новом pg1 → `plan`: `~ update in-place`, `"Owner" = "me" -> null` — Terraform возвращает как в коде. `apply` → тег удалён.
- Варианты: вернуть apply'ем / перенести в код / не оставлять. `apply -refresh-only` обновляет только state, не решает drift. Находить drift — регулярный `plan` в CI с алертом.

## Шаг 6 — import

- Бакет `pg-lab-manual-…` создан руками в консоли (Global namespace) → `import.tf` с блоком `import { to, id }` + `resource` → `Plan: 1 to import, 0 to add, 1 to change` (change — `force_destroy`/теги) → `Apply: 1 imported` → `aws_s3_bucket.manual` в `terraform state list`.
- Вывод: import не создаёт ресурс, только записывает в state; код должен совпадать с реальностью. `plan -generate-config-out=generated.tf` генерирует код сам.

## Итог 11.12

Шаги 1–6 сделаны. Удаление (шаг 7) — после лабы 5: сначала `prevent_destroy = false`.

## Удаление (12.12, после лабы 5)
- `prevent_destroy = false` → `terraform destroy`: Plan 16 to destroy (15 инфраструктура + импортированный бакет), Destroy complete 16. Вместе с инфраструктурой удалён `5_ansible_postgres/inventory/hosts.ini` (local_file) — при следующем apply создастся заново.
- `state_bucket`: 5 to destroy (random_id, бакет, versioning, SSE, public access block). force_destroy удаляет все версии state.
- Проверка: describe-instances → 3 × terminated (вчерашние удалённые уже пропали из списка, terminated видны ~1 ч).
- describe-volumes — пусто; aws s3 ls — пусто. В AWS ничего не осталось. `prevent_destroy` оставлен false — перед следующим прогоном вернуть true (шаг 5).
