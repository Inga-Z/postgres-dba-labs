ARG PG_VERSION=17.11
FROM postgres:${PG_VERSION}
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        python3 \
        python3-venv \
        curl \
    && rm -rf /var/lib/apt/lists/*
RUN python3 -m venv /opt/patroni \
    && /opt/patroni/bin/pip install --no-cache-dir "patroni[etcd3,psycopg3]==4.1.6"
ENV PATH=/opt/patroni/bin:$PATH
USER postgres
ENTRYPOINT ["patroni", "/etc/patroni/patroni.yml"]