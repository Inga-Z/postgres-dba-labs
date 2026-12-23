# Лаба 2. Amazon RDS через Terraform: Multi-AZ, failover, read replica, PITR, drift (≈2–3 ч)

Закрывает: облачные базы (AWS), *«backup, restore, and failover in multi-AZ and multi-region setups»*, *«disaster recovery strategies»*, Terraform (bonus).

Проверено Claude 13.12 на вашем аккаунте: `terraform plan` → 3 ресурса; PostgreSQL 17.12 и `db.t4g.micro` с Multi-AZ в eu-north-1 доступны; **второй регион закрыт** политикой организации (SCP) → DR-часть (шаг 6) только теория. `apply` не запускался.

> [!warning] Деньги
> Multi-AZ = два инстанса (primary + standby), реплика и PITR — ещё по одному. db.t4g.micro — центы в час, за 3 часа обычно меньше 5 $ из кредитов (оценка, не точная цифра). Главное — **удалить в тот же день** (шаг 8), включая PITR-инстанс, созданный руками. Budgets на этом типе аккаунта недоступны — следить по шагу 8.

## Чем RDS отличается от своего сервера

| Свой сервер (лабы 4–5) | RDS |
|---|---|
| SSH на сервер, `postgresql.conf`, `pg_hba.conf` | SSH нет; параметры — **parameter group**; доступ — security group + пароль |
| роль `postgres` — superuser | superuser нет; ваш пользователь в роли `rds_superuser` |
| бэкапы и WAL-архив настраиваете сами (pgBackRest) | автоматические снапшоты + WAL каждые ~5 мин → PITR из коробки |
| Patroni для failover | **Multi-AZ**: синхронный standby в другой зоне, failover делает AWS |
| реплики через `pg_basebackup` | read replica — одна команда / один ресурс Terraform |

## 0. Подготовка (новое окно терминала)

```bash
cd lab/06_ha_cloud/2_aws_rds_terraform
export AWS_PROFILE=lab
aws sts get-caller-identity            # ошибка про токен → aws login --region eu-north-1
export TF_VAR_my_ip_cidr="$(curl -s https://checkip.amazonaws.com)/32"
export TF_VAR_db_password='<придумай, 8+ символов, без @ / " и пробелов>'   # в файлы и журнал не писать
export PGPASSWORD="$TF_VAR_db_password"   # чтобы psql не спрашивал пароль (только в этом окне)
terraform init
```
- Пароль RDS не может содержать `/`, `@`, `"` и пробел — иначе apply упадёт.
- `PGPASSWORD` — переменная окружения: живёт только в этом окне, в файлы не попадает.

## 1. Primary с Multi-AZ (~15 мин)

```bash
terraform plan -out tfplan              # 3 to add: security group, parameter group, инстанс; storage_encrypted = true
terraform apply tfplan                  # ~10–15 мин, можно пока читать шаг 2
terraform output
psql "host=$(terraform output -raw primary_endpoint) dbname=app user=labadmin sslmode=require"
```
- `tfplan` — имя файла из `-out`. `apply tfplan` применяет ровно этот план, `yes` не спрашивает (устарел → `Saved plan is stale`). В файле есть пароль → после apply `rm tfplan`. Подробно: Obsidian «03. Knowledge/10. Terraform/01. Основы Terraform».

Если apply упал на Multi-AZ (ограничение Free plan) — записать ошибку в журнал и `terraform apply -var multi_az=false` (тогда шаг 2 пропустить).

В psql:
```sql
SELECT version();
SHOW log_min_duration_statement;       -- 500 из parameter group
SELECT rolname FROM pg_roles WHERE rolname LIKE 'rds%';   -- rds_superuser и служебные роли
\du labadmin                           -- член rds_superuser, но не Superuser
CREATE TABLE payments (id bigserial PRIMARY KEY, amount numeric, created_at timestamptz DEFAULT now());
INSERT INTO payments (amount) SELECT random()*1000 FROM generate_series(1, 100000);
SELECT count(*) FROM payments;         -- 100000
\q
```
❓ Журнал: что из таблицы «Чем RDS отличается» увидели сами.

## 2. Failover Multi-AZ

**Окно 2** (те же `export` из шага 0 — нужен `PGPASSWORD`) — каждую секунду пишет, жива ли база:
```bash
cd lab/06_ha_cloud/2_aws_rds_terraform
H=$(terraform output -raw primary_endpoint)
while true; do psql "host=$H dbname=app user=labadmin sslmode=require connect_timeout=2" -Atc "select now()::time(0), inet_server_addr()" 2>&1 | tail -1; sleep 1; done
```
**Окно 1:**
```bash
terraform output primary_az                                   # зона до
aws rds reboot-db-instance --db-instance-identifier pg-lab-primary --force-failover --query 'DBInstance.DBInstanceStatus'
aws rds wait db-instance-available --db-instance-identifier pg-lab-primary
aws rds describe-db-instances --db-instance-identifier pg-lab-primary --query 'DBInstances[0].AvailabilityZone'   # зона после
aws rds describe-events --source-identifier pg-lab-primary --source-type db-instance --duration 30 --query 'Events[].[Date,Message]' --output text
```
Остановить цикл в окне 2: `Ctrl+C`.

❓ Журнал: сколько секунд были ошибки в окне 2; сменилась ли зона; сменился ли `inet_server_addr()` (IP за DNS-именем — да, адрес подключения — нет); что в events.
❓ Multi-AZ standby **читать нельзя** — это не read replica, он только ждёт failover.

## 3. Read replica (~15 мин)

```bash
terraform apply -var create_replica=true     # план: 1 to add
psql "host=$(terraform output -raw replica_endpoint) dbname=app user=labadmin sslmode=require"
```
```sql
SELECT pg_is_in_recovery();                 -- t
SELECT count(*) FROM payments;              -- 100000
INSERT INTO payments (amount) VALUES (1);   -- ERROR: cannot execute INSERT in a read-only transaction
```
Лаг: на primary `INSERT ... generate_series(1, 200000)`, сразу на реплике `count(*)` несколько раз.
```bash
aws cloudwatch get-metric-statistics --namespace AWS/RDS --metric-name ReplicaLag \
  --dimensions Name=DBInstanceIdentifier,Value=pg-lab-replica \
  --start-time $(date -u -v-30M +%FT%TZ) --end-time $(date -u +%FT%TZ) --period 60 --statistics Maximum \
  --query 'Datapoints[].[Timestamp,Maximum]' --output text
```
❓ Журнал: Multi-AZ = отказоустойчивость (синхронно, не читается) vs read replica = масштабирование чтения (асинхронно, есть лаг, может стать отдельной базой через promote).

## 4. PITR — восстановление на момент времени (~20 мин)

На **primary**:
```sql
SELECT count(*) FROM payments;
SELECT to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');   -- ЗАПИСАТЬ: время до «аварии», UTC
-- подождать 1 минуту
DELETE FROM payments WHERE id < 50000;       -- «авария»
```
RDS может восстановить только до `LatestRestorableTime` (обновляется раз в ~5 мин). Дождаться, пока оно станет **позже** записанного времени:
```bash
aws rds describe-db-instances --db-instance-identifier pg-lab-primary --query 'DBInstances[0].LatestRestorableTime'
```
Восстановление в **новый** инстанс:
```bash
aws rds restore-db-instance-to-point-in-time \
  --source-db-instance-identifier pg-lab-primary \
  --target-db-instance-identifier pg-lab-pitr \
  --restore-time <записанное время, например 2026-12-13T10:15:00Z> \
  --db-instance-class db.t4g.micro --no-multi-az --publicly-accessible \
  --vpc-security-group-ids "$(terraform output -raw sg_id)" \
  --query 'DBInstance.DBInstanceStatus'
aws rds wait db-instance-available --db-instance-identifier pg-lab-pitr      # 10–20 мин
P=$(aws rds describe-db-instances --db-instance-identifier pg-lab-pitr --query 'DBInstances[0].Endpoint.Address' --output text)
psql "host=$P dbname=app user=labadmin sslmode=require" -c "select count(*) from payments"
```
❓ Журнал: count на PITR-инстансе (ожидаю число до DELETE); сколько минут шло восстановление (это ваш **RTO** для такого сценария). Вывод: PITR **создаёт новый инстанс** с новым адресом, текущий не откатывает. Дальше в жизни — либо вернуть удалённые строки из PITR-копии в primary, либо переключить приложение на новый инстанс.

PITR-инстанс создан **мимо Terraform** → `terraform destroy` его не удалит:
```bash
aws rds delete-db-instance --db-instance-identifier pg-lab-pitr --skip-final-snapshot --query 'DBInstance.DBInstanceStatus'
```

## 5. Drift — изменение мимо Terraform

Поменять настройку руками (как сделал бы коллега в консоли). `backup_retention_period > 1` на Free plan запрещён (`FreeTierRestrictionError`) → меняем параметр PostgreSQL в parameter group — он задан в коде (`log_min_duration_statement = 500`):
```bash
aws rds modify-db-parameter-group --db-parameter-group-name pg-lab-pg17 \
  --parameters "ParameterName=log_min_duration_statement,ParameterValue=1000,ApplyMethod=immediate"
psql "host=$(terraform output -raw primary_endpoint) dbname=app user=labadmin sslmode=require" -c "show log_min_duration_statement"   # через ~1 мин: 1s
terraform plan
```
❓ Журнал: plan покажет у `aws_db_parameter_group.pg` параметр `1000 → 500` — Terraform вернёт как в коде. Варианты: принять код (`apply`) или поменять код под реальность. После `apply` → `show` снова `500ms`.

State хранит секреты:
```bash
grep -c '"password"' terraform.tfstate     # пароль в state открытым текстом (не выводить на экран!)
```
❓ Журнал: поэтому state — в защищённом remote backend (S3 с шифрованием и ограниченным доступом, как в лабе 4), не в Git. `sensitive = true` прячет пароль только в выводе plan, не в state.

## 6. DR в другом регионе — теория (на этом аккаунте недоступно)

Проверено 13.12: запросы в eu-west-1 → `explicit deny in a service control policy`. Код оставлен (`-var create_dr_replica=true`), но запускать не нужно.

Как было бы:
1. Cross-region read replica: `replicate_source_db = <ARN primary>` в другом регионе (асинхронная).
2. «Потеря региона» → `aws rds promote-read-replica --region eu-west-1 --db-instance-identifier pg-lab-dr` (несколько минут) — реплика становится самостоятельной базой с записью.
3. Переключить приложения (DNS / конфиг), не дать старому primary вернуться как primary (split brain).
4. **RPO** = отставание асинхронной реплики (секунды); **RTO** = promote + переключение приложений (минуты).
5. После promote Terraform видит drift: в коде — реплика, в реальности — самостоятельная база.

Альтернативы: **cross-region automated backups** (копия снапшотов и WAL в другой регион → PITR там, RTO больше), **Aurora Global Database** (RPO обычно меньше секунды, managed failover).

## 7. Сравнение с лабой 5 (прочитать)

| | Лаба 5 (Ansible + EC2) | Лаба 2 (RDS) |
|---|---|---|
| реплика | pg_basebackup, pg_hba, роль replicator — в роли Ansible | один ресурс Terraform |
| failover | нет (нужен Patroni) | Multi-AZ, AWS пишет «обычно 1–2 мин» — сравнить со своим замером |
| PITR | нужен pgBackRest (лаба 7) | из коробки |
| контроль | полный (любые параметры, расширения, ОС) | ограничен parameter group и списком расширений |

## 8. Удаление — обязательно, в тот же день

```bash
aws rds delete-db-instance --db-instance-identifier pg-lab-pitr --skip-final-snapshot 2>/dev/null   # если ещё не удалён
terraform destroy -var create_replica=true          # реплика, primary, parameter group, SG; ~10 мин
```
Проверка, что ничего не осталось:
```bash
aws rds describe-db-instances --query 'DBInstances[].[DBInstanceIdentifier,DBInstanceStatus]' --output text   # пусто (или deleting)
aws rds describe-db-snapshots --query 'DBSnapshots[].DBSnapshotIdentifier' --output text                      # пусто
aws rds describe-db-instance-automated-backups --query 'DBInstanceAutomatedBackups[].DBInstanceIdentifier' --output text   # пусто
```
`terraform.tfstate` содержит пароль → после destroy удалить: `rm terraform.tfstate*`.
