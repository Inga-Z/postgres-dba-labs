# 7. Бэкапы PostgreSQL: pg_dump → pgBackRest, PITR, проверка восстановления

Закрывает: «бэкапили pg_dump» → «знаю физические бэкапы, PITR, проверку восстановления, хранение в S3».

Стенд: один контейнер PostgreSQL 17 + pgBackRest 2.60, локально, бесплатно. Часть 7 — копия бэкапов в S3 (AWS, центы).
Проверено Claude 10.12: части 1–6 прогнаны, всё работает. Часть 7 (S3) не запускалась.

## Карта инструментов — что бывает и когда что

| Инструмент | Тип | PITR | Когда |
|---|---|---|---|
| `pg_dump` / `pg_restore` | логический (SQL-объекты) | нет | одна база или таблица, перенос между major-версиями, выгрузка для разработчиков. Не как основной бэкап большой базы |
| `pg_basebackup` | физический (файлы кластера) | да, с архивом WAL | простой встроенный, создание реплик. С PG 17 — инкрементальный (`--incremental` + `pg_combinebackup`) |
| **pgBackRest** | физический + архив WAL | да | стандарт для больших баз: full / diff / incr, параллельность, сжатие, шифрование, S3, retention, `verify`, бэкап с реплики |
| WAL-G | физический + архив WAL | да | то же, ориентирован на облако (S3, GCS). Часто в Kubernetes-операторах (Zalando Spilo) |
| Barman | физический + архив WAL | да | отдельный бэкап-сервер, тянет WAL через streaming |
| снапшоты диска / RDS snapshot | уровень блоков | RDS — да | облако: RDS сам делает snapshot + WAL → PITR (лаба 2) |

Главные понятия:
- **RPO** — сколько данных можно потерять; **RTO** — за сколько подняться.
- pg_dump раз в сутки: RPO до 24 ч. Восстановление — заливка данных плюс **построение всех индексов заново**: на сотнях ГБ это часы.
- Физический бэкап + архив WAL: RPO — секунды или минуты (`archive_timeout`). Восстановление — копирование файлов плюс проигрывание WAL, индексы не строятся.
- Бэкап, который ни разу не восстанавливали, — не бэкап.

## Запуск

```bash
cd 7_backup_pitr
docker compose up -d --build
X(){ docker exec bk_pg "$@"; }        # короткая команда для этой сессии терминала
X psql -c "show archive_command"      # pgbackrest archive-push %p
```

Postgres в контейнере управляется через `pg_ctl` (PID 1 — не postgres), поэтому его можно остановить для restore.

## Часть 1. pg_dump — что умеет и чего нет

```bash
X pgbench -i -s 30 -q postgres                     # ~450 МБ данных
X bash -c 'cd /tmp; TIMEFORMAT="%Rs"
  time pg_dump -Fc -f db.dump postgres             # custom: сжатый, один файл
  time pg_dump -Fd -j 4 -f db.dir postgres         # directory: можно параллельно
  createdb r1; time pg_restore -d r1 db.dump
  createdb r2; time pg_restore -j 4 -d r2 db.dir
  ls -lh db.dump; dropdb r1; dropdb r2'
```
❓ В журнал:
- Во сколько раз дамп меньше базы и почему: индексы не входят в дамп, только их определения.
- Что дольше — dump или restore, и почему.
- Помог ли `-j 4`? У Claude 10.12 не помог: параллельность идёт по таблицам, а здесь одна большая таблица `pgbench_accounts`.
- `pg_dump -t pgbench_branches` — достать одну таблицу. Это то, чего физический бэкап не умеет.

Минусы pg_dump на большой базе:
- нет PITR;
- долгая транзакция дампа держит xmin, VACUUM не чистит, растёт bloat;
- на реплике дамп может быть прерван конфликтом recovery.

## Часть 2. pgBackRest: stanza, full / diff / incr

```bash
X cat /etc/pgbackrest.conf                         # repo1-path, retention, compress, process-max
X pgbackrest --stanza=main stanza-create
X pgbackrest --stanza=main check                   # проверяет, что WAL реально архивируется
X pgbackrest --stanza=main --type=full backup
X pgbench -c 4 -T 10 postgres                      # нагрузка, меняем данные
X pgbackrest --stanza=main --type=diff backup      # изменения от последнего full
X pgbackrest --stanza=main --type=incr backup      # изменения от последнего любого
X pgbackrest --stanza=main info
```
❓ В журнал:
- **Database size** vs **repo backup size**: во сколько раз сжато (zstd).
- Почему diff после pgbench почти равен full: по умолчанию копируется изменённый файл целиком, а файл таблицы до 1 ГБ.
- Чем diff отличается от incr при восстановлении: сколько бэкапов нужно для restore.

Блочный инкремент — решение предыдущей проблемы:
```bash
X pgbackrest --stanza=main --repo1-bundle --repo1-block --type=full backup
X psql -c "update pgbench_accounts set abalance=2 where aid % 1000 = 0"
X pgbackrest --stanza=main --repo1-bundle --repo1-block --type=incr backup
X pgbackrest --stanza=main info                    # repo backup size у incr
```
У Claude 10.12: incr занял 8,3 МБ в репозитории против ~26 МБ у diff без блоков.

## Часть 3. PITR — вернуть базу на момент до ошибки

```bash
X psql -c "create table important(id int); insert into important select generate_series(1,1000)"
T=$(X psql -Atc "select now()"); echo $T          # ← момент «до ошибки», записать
X psql -c "drop table important"                   # «ошибка»
X psql -c "select pg_switch_wal()"                 # дописать текущий WAL в архив

X pg_ctl -D /var/lib/postgresql/data stop -m fast
X pgbackrest --stanza=main --delta --type=time "--target=$T" --target-action=promote restore
X pg_ctl -D /var/lib/postgresql/data -l /tmp/pg.log start
X psql -c "select count(*) from important"         # 1000 — таблица вернулась
X psql -c "select timeline_id from pg_control_checkpoint()"
X grep -E "recovery stopping|new timeline" /tmp/pg.log
```
❓ В журнал:
- Что такое **timeline** и зачем он: после PITR начинается новая «ветка истории», старые WAL не перезапишут новые.
- Что делает `--delta`: восстанавливает только отличающиеся файлы, а не всё с нуля.
- В реальности — восстанавливать **рядом** (часть 4), а не поверх прода: из копии выгрузить таблицу `pg_dump -t` и залить в прод. Почему так лучше.
- Сразу после PITR — новый full-бэкап. Почему.

Другие цели восстановления: `--type=xid`, `--type=lsn`, `--type=name` (точка `pg_create_restore_point('before_release')` — ставить перед релизом).

## Часть 4. Проверка бэкапа — тестовое восстановление

```bash
X pgbackrest --stanza=main verify                  # контрольные суммы файлов и WAL в репозитории
X pgbackrest --stanza=main --pg1-path=/restore/pg --type=immediate \
  --target-action=promote --archive-mode=off restore
X bash -c 'chmod 700 /restore/pg; pg_ctl -D /restore/pg -o "-p 5433" -l /tmp/r.log start; sleep 3
  psql -p 5433 -c "select count(*) from pgbench_accounts"
  pg_ctl -D /restore/pg stop; rm -rf /restore/pg'
```
❓ В журнал:
- Зачем `--archive-mode=off`: копия не должна писать WAL в тот же архив, что и прод.
- Что `verify` проверяет и чего **не** проверяет: файлы целы, но запустится ли база — нет. Поэтому нужен restore.
- Как бы автоматизировали: cron или Ansible раз в неделю, restore на отдельную ВМ, `select count(*)` по ключевым таблицам, `amcheck`, алерт при ошибке.

## Часть 5. Retention

```bash
X pgbackrest --stanza=main --type=full backup      # сделать 3-й full
X pgbackrest --stanza=main info                    # retention-full=2 → самый старый full и его diff/incr удалены
```
❓ В журнал: что удаляется вместе со старым full (WAL до него). Как retention связан с тем, на какую глубину возможен PITR.

## Часть 6. Встроенный инкрементальный бэкап PostgreSQL 17

```bash
X psql -c "show summarize_wal"                     # on — нужно для --incremental
X bash -c 'rm -rf /tmp/b*
  pg_basebackup -D /tmp/b_full -c fast
  psql -c "update pgbench_accounts set abalance=1 where aid<1000"
  pg_basebackup -D /tmp/b_incr -c fast --incremental=/tmp/b_full/backup_manifest
  du -sh /tmp/b_full /tmp/b_incr                  # у Claude: 498M и 29M
  pg_combinebackup -o /tmp/b_comb /tmp/b_full /tmp/b_incr
  pg_verifybackup -n /tmp/b_comb'
```
❓ В журнал: почему incr можно восстановить только после `pg_combinebackup`. Чем это хуже pgBackRest: нет retention, S3, параллельности и управления архивом WAL.

## Часть 7 (AWS). Вторая копия в S3 — правило 3-2-1

⚠️ Не проверено Claude. Если упадёт — прислать ошибку.

Правило 3-2-1: 3 копии, 2 разных носителя, 1 вне площадки. Бэкап на том же сервере или в том же регионе — это не DR.

```bash
# бакет (имя уникальное в мире)
export BK=pgbr-lab-$RANDOM
aws s3api create-bucket --bucket $BK --region eu-north-1 \
  --create-bucket-configuration LocationConstraint=eu-north-1
aws s3api put-public-access-block --bucket $BK --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

Конфиг repo2 — **без ключей** (добавить в `pgbackrest.conf` и сделать `docker compose up -d --build`; volume с данными сохранится):
```ini
repo2-type=s3
repo2-path=/pgbackrest
repo2-s3-bucket=<имя из $BK>
repo2-s3-region=eu-north-1
repo2-s3-endpoint=s3.eu-north-1.amazonaws.com
repo2-retention-full=2
repo2-cipher-type=aes-256-cbc
```

Ключи и пароль шифрования — только переменными окружения. Их должен видеть и процесс postgres, потому что `archive_command` запускается от него. Поэтому перезапускаем postgres с env:
```bash
export PGBACKREST_REPO2_CIPHER_PASS=$(openssl rand -base64 32)   # потерять = потерять бэкапы; сохранить в менеджер паролей
E="-e PGBACKREST_REPO2_S3_KEY=$AWS_ACCESS_KEY_ID -e PGBACKREST_REPO2_S3_KEY_SECRET=$AWS_SECRET_ACCESS_KEY -e PGBACKREST_REPO2_CIPHER_PASS"
docker exec $E bk_pg pg_ctl -D /var/lib/postgresql/data -l /tmp/pg.log restart
docker exec $E bk_pg pgbackrest --stanza=main stanza-create
docker exec $E bk_pg pgbackrest --stanza=main --repo=2 --type=full backup
docker exec $E bk_pg pgbackrest --stanza=main info
aws s3 ls s3://$BK/pgbackrest/ --recursive | head
```
❓ В журнал:
- Видно ли данные в S3 в открытом виде (нет — шифрование на стороне pgBackRest).
- Что будет с `archive_command`, если S3 недоступен: WAL копится в `pg_wal`, диск может заполниться. Это алерт номер один для бэкапов.
- В проде вместо ключей — IAM role на EC2, S3 Object Lock / versioning от удаления (ransomware), бакет в другом регионе для DR.

Удалить:
```bash
aws s3 rm s3://$BK --recursive && aws s3api delete-bucket --bucket $BK
```

## Конец

```bash
docker compose down -v      # -v удаляет volumes с базой и репозиторием
```
