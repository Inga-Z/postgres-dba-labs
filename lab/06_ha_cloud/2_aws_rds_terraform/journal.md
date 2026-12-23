# Лаба 2 — журнал прохождения (13.12)

## Перед началом (проверено Claude)
- В README был лишний `brew install`, двойной `sts`, совет про Budgets (на этом типе аккаунта нет) — убрано.
- Запросы в eu-west-1 → `UnauthorizedOperation ... explicit deny in a service control policy`: второй регион закрыт. А `main.tf` создавал SG в eu-west-1 всегда → любой plan упал бы. Исправлено: DR-ресурсы (data VPC, SG, реплика) — только при `create_dr_replica=true`. Шаг 6 (DR) — теория.
- `terraform plan` (с фиктивным паролем) → 3 to add. В eu-north-1 есть default VPC; PostgreSQL 17.7–17.12; db.t4g.micro — Multi-AZ и read replica поддерживаются.
- Добавлен output `sg_id` — для PITR-инстанса, чтобы сразу пускал с вашего IP.

## 1. Primary
- Первый plan: 3 to add, но `storage_encrypted` не задан → по умолчанию false. Включить шифрование у существующего RDS нельзя (только снапшот → восстановление в новый), поэтому добавили `storage_encrypted = true` до apply.
- `tfplan` содержит значения переменных, включая пароль → удалить после apply.
- apply tfplan → Apply complete! 3 added.
- Инстанс: available, MultiAZ True, зона primary eu-north-1c, SecondaryAvailabilityZone = None (❓), StorageEncrypted True, версия **17.9** — указали "17", RDS выбрал свою версию по умолчанию, не последнюю (17.12). Для прода версию задавать точно.
- psql: PostgreSQL 17.9 на aarch64 (t4g = процессоры Graviton, ARM). log_min_duration_statement = 500ms — из parameter group.
- Роли rds_*: rds_superuser, rds_replication, rds_iam, rds_password, rds_ad, rds_extension, rds_reserved, rdsadmin. Настоящий superuser — rdsadmin, он у AWS.
- labadmin: Create role, Create DB — не Superuser. Членство в rds_superuser psql 18 в \du не показывает (колонку «Member of» убрали в psql 16) → `\drg`.
- payments: 100000 строк.

## 2. Failover Multi-AZ
- `\drg labadmin` → member of rds_superuser (INHERIT, SET), grantor rdsadmin.
- reboot --force-failover. Окно 2: последний ответ 10:23:05 (172.31.3.79), ошибки `timeout expired` на публичный IP <public-ip>, первый ответ 10:23:22 (172.31.38.15). **Недоступность ≈ 17 с.**
- Внутренний IP сменился (другая подсеть → другая зона), адрес подключения (DNS-имя endpoint) — тот же. Приложение переживает failover, если переподключается и не кэширует DNS надолго (JVM: networkaddress.cache.ttl).
- Зона: была eu-north-1c → стала **eu-north-1b**; теперь SecondaryAvailabilityZone = eu-north-1c (standby — бывший primary). До failover поле было None — ❓ видимо, заполняется не сразу после создания.
- DNS: endpoint — CNAME с TTL **5 с** на публичное имя EC2-хоста; публичный IP <public-ip> → <public-ip>. Именно смена записи DNS переводит клиентов на новый primary.

## 3. Read replica
- plan перед созданием: «Objects have changed outside of Terraform: availability_zone 1c → 1b» — но 0 to change: атрибута нет в коде (его выбирает AWS), Terraform только обновил state. Drift — это когда меняется атрибут, заданный в коде (шаг 5). Зону у Multi-AZ в коде не задают.
- apply: 1 added. engine_version, storage_type, шифрование — наследуются от primary.
- Реплика: зона eu-north-1a, MultiAZ False, зашифрована, 17.9. Итог: 1b primary, 1c standby, 1a read replica.
- Во время создания реплики цикл в окне 2 — без ошибок: у Multi-AZ снимок берётся со standby, primary не замечает.
- На реплике: pg_is_in_recovery = t; count = 100000; INSERT → «cannot execute INSERT in a read-only transaction».
- Вставили 200000 на primary → на реплике сразу count = 300000, lag = 8.6 с. Это НЕ отставание: now() − время последней применённой транзакции; primary больше ничего не пишет → «lag» растёт сам. Ловушка мониторинга: на простаивающей базе этот способ показывает ложный лаг.
- pg_stat_replication на primary: **одна** строка — read replica, client_addr 10.11.1.232 (не 172.31.x: служебная сеть AWS), streaming, write_lag/replay_lag пусто (нет новых данных), bytes_behind = 0.
- Multi-AZ standby в pg_stat_replication НЕТ: у Multi-AZ DB instance репликация на уровне хранилища (синхронная запись блоков диска в другую зону), а не потоковая репликация PostgreSQL. Поэтому standby нельзя читать.
- На реплике: receive_lsn = replay_lsn = 0/29E2E500, caught_up = t.

## 4. PITR
- До «аварии»: count 300000, время 2026-12-13T11:01:04Z. DELETE id < 50000 → удалено 49999, осталось 250001.
- LatestRestorableTime 10:58:22 → 11:03:22 (обновляется раз в ~5 мин → RPO PITR до ~5 мин).
- restore-to-point-in-time → `InstanceQuotaExceeded: maximum number of instances available with free plan accounts`. Обычная квота RDS — 40 (использовано 2), но у Free plan свой лимит; судя по ошибке — 2 инстанса (primary + replica). Апгрейд плана — НЕ делаем. Решение: удалить read replica (шаг 3 пройден) → restore.
- Удалили read replica через `terraform apply` без `create_replica` (1 to destroy) → restore запустился в 11:10:47 (`creating`).
- События RDS: 11:16:57 «Restored … to 11:01:04» → 11:17:19 рестарт → 11:18:58–11:21:30 первый бэкап (`backing-up`) → `modifying` → `available` ~11:23.
- **RTO: данные восстановлены за ~6 мин, база готова к работе через ~12,5 мин** (маленькая база, мало WAL; на больших — дольше).
- Новый инстанс pg-lab-pitr: eu-north-1b, 17.9, новый endpoint. Пароль тот же, что у primary (восстановлен из его бэкапа).
- **Проверка: count = 300000** (на primary после DELETE — 250001). Точка восстановления совпала. ✅
- PITR-инстанс удалён (`deleting`). Путь A (вернуть строки через `\copy`) не пробовали — схема отката в Obsidian 02.7, раздел 4.1.

## 5. Drift
- `modify-db-instance --backup-retention-period 3` → `FreeTierRestrictionError: backup retention period exceeds the maximum available to free tier customers`. Апгрейд плана — НЕ делаем. Drift делаем через parameter group: `log_min_duration_statement` 500 → 1000 мимо Terraform.
- plan: `~ aws_db_parameter_group.pg` update in-place, `- parameter {… 1000}` / `+ parameter {… 500}`, 1 to change. Блоки `parameter` — множество (set): Terraform показывает правку как «убрать старый + добавить новый», но это одно изменение на месте, без пересоздания группы и без рестарта.
- apply tfplan: 0 added, 1 changed → `show log_min_duration_statement` = 500ms. Drift устранён (выбран вариант «принять код»; альтернатива — поменять код под реальность через commit/review).
- `grep -c '"password"' terraform.tfstate` → **2**: пароль лежит в state открытым текстом (`sensitive = true` прячет его только в выводе plan). Поэтому state — в защищённом remote backend (S3 + шифрование + ограниченный доступ, лаба 4), не в Git; после destroy — удалить.

## 6. DR — только теория (SCP закрывает eu-west-1)

## 8. Destroy
- `wait db-instance-available` (primary был в `modifying` после смены параметра) → `terraform destroy`: 3 to destroy → «Destroy complete! Resources: 3 destroyed».
- Проверка 11:40: инстансов 0, automated backups 0. Остались 2 **automated** снапшота (`rds:pg-lab-primary-2026-12-13-10-08`, `…-10-31`) — удаляются асинхронно после инстанса; вручную automated-снапшот не удалить. Перепроверить → потом `rm terraform.tfstate*`.

## Итог лабы 2
- Multi-AZ failover ≈ 17 с, endpoint тот же, меняется DNS (TTL 5 с) → приложению нужен reconnect.
- Multi-AZ standby не виден в pg_stat_replication и не читается; read replica — видна, читается, асинхронная.
- PITR: RPO ~5 мин; данные за ~6 мин, готовность ~12,5 мин; всегда новый инстанс; count 300000 ✅.
- Free plan: лимит ~2 инстанса (`InstanceQuotaExceeded`), retention > 1 запрещён (`FreeTierRestrictionError`) — апгрейд не делали.
- Drift через parameter group пойман plan'ом и откачен; пароль в tfstate открытым текстом (2 совпадения).
