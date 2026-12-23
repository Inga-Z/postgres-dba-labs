# PostgreSQL 17 + pgBackRest в одном контейнере.
# PID 1 — не postgres, а sleep: postgres можно останавливать для restore, контейнер не умирает.
FROM postgres:17
RUN apt-get update && apt-get install -y --no-install-recommends pgbackrest && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /var/lib/pgbackrest /var/log/pgbackrest /restore && chown -R postgres:postgres /var/lib/pgbackrest /var/log/pgbackrest /restore
COPY pgbackrest.conf /etc/pgbackrest.conf
COPY start.sh /start.sh
USER postgres
CMD ["/bin/bash", "/start.sh"]
