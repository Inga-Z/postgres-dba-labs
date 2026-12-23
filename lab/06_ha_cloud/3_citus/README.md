# Лаба 3. Шардирование на Citus (≈1,5 ч)

Тема: шардирование PostgreSQL на Citus.

Что понять в итоге: координатор хранит метаданные и маршрутизирует запросы, данные лежат на воркерах в шардах; запрос с ключом шардирования идёт в **один** шард, без ключа — во **все**.

## 0. Запуск

```bash
cd lab/06_ha_cloud/3_citus
docker compose up -d
psql -h localhost -p 5440 -U postgres
```
```sql
SELECT citus_version();
SELECT citus_set_coordinator_host('coordinator', 5432);
SELECT citus_add_node('worker1', 5432);
SELECT citus_add_node('worker2', 5432);
SELECT * FROM citus_get_active_worker_nodes();
```

## 1. Распределённая таблица

```sql
CREATE TABLE payments (
    client_id  bigint NOT NULL,
    payment_id bigint NOT NULL,
    amount     numeric,
    created_at timestamptz DEFAULT now(),
    PRIMARY KEY (client_id, payment_id)          -- ключ шардирования обязан входить в PK / UNIQUE
);
SELECT create_distributed_table('payments', 'client_id');

INSERT INTO payments (client_id, payment_id, amount)
SELECT (random()*10000)::int, g, random()*1000 FROM generate_series(1, 200000) g;

SELECT nodename, count(*) AS shards FROM citus_shards WHERE table_name = 'payments'::regclass GROUP BY 1;
```
❓ Сколько шардов (по умолчанию 32) и как они разложены по воркерам.

## 2. Маршрутизация запросов

```sql
EXPLAIN SELECT sum(amount) FROM payments WHERE client_id = 42;   -- Task Count: 1 — один шард (router)
EXPLAIN SELECT sum(amount) FROM payments;                        -- Task Count: 32 — все шарды
```
❓ В журнал: почему ключ шардирования выбирают так, чтобы частые запросы шли в один шард (клиент, tenant).

## 3. Ошибки, которые показывают цену шардирования

```sql
-- уникальность без ключа шардирования
CREATE TABLE bad (id bigserial PRIMARY KEY, client_id bigint);
SELECT create_distributed_table('bad', 'client_id');     -- ошибка: PK должен включать client_id
```
❓ Записать текст ошибки.

## 4. Справочная таблица (reference table)

```sql
CREATE TABLE currencies (code text PRIMARY KEY, name text);
SELECT create_reference_table('currencies');             -- полная копия на каждом воркере
INSERT INTO currencies VALUES ('EUR','Euro'), ('MXN','Mexican peso');
```
❓ Зачем: JOIN маленького справочника с распределённой таблицей без пересылки данных между узлами.

## 5. Добавить узел и перебалансировать

```bash
docker compose --profile scale up -d worker3
```
```sql
SELECT citus_add_node('worker3', 5432);
SELECT nodename, count(*) FROM citus_shards GROUP BY 1;   -- на worker3 пока 0
SELECT citus_rebalance_start();
SELECT state FROM citus_rebalance_status();                -- running → ждать finished (на Mac может занять пару минут: образ x86, эмуляция)
SELECT nodename, count(*) FROM citus_shards GROUP BY 1;   -- шарды разъехались
```

## 6. Удаление

```bash
docker compose --profile scale down -v
```
