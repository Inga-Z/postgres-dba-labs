#!/bin/bash
# Первый запуск: initdb + настройки архива WAL. Дальше postgres управляется через pg_ctl вручную.
set -e
export PGDATA=/var/lib/postgresql/data
if [ ! -s "$PGDATA/PG_VERSION" ]; then
  initdb -D "$PGDATA" --auth=trust >/dev/null
  cat >> "$PGDATA/postgresql.conf" <<CONF
listen_addresses = '*'
wal_level = replica
archive_mode = on
archive_command = 'pgbackrest --stanza=main archive-push %p'
archive_timeout = 60
summarize_wal = on
max_wal_senders = 5
CONF
  echo "host all all 0.0.0.0/0 trust" >> "$PGDATA/pg_hba.conf"
fi
pg_ctl -D "$PGDATA" -l /tmp/pg.log start
exec sleep infinity
