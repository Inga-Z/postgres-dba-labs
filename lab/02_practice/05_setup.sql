-- lab/02_practice/05_setup.sql — таблица для опыта про горизонт и VACUUM
-- Запуск: \i lab/02_practice/05_setup.sql

CREATE EXTENSION IF NOT EXISTS pgstattuple;

DROP TABLE IF EXISTS bloat_demo;

-- 100 000 строк по ~100 байт
CREATE TABLE bloat_demo AS
SELECT g AS id, repeat('x', 100) AS pad
FROM generate_series(1, 100000) g;

-- ТОЛЬКО для демонстрации: выключаем autovacuum на этой таблице,
-- чтобы он не вмешался в опыт. В проде так делать нельзя.
ALTER TABLE bloat_demo SET (autovacuum_enabled = false);

VACUUM bloat_demo;

SELECT pg_size_pretty(pg_relation_size('bloat_demo')) AS размер,
       dead_tuple_count,
       dead_tuple_percent
FROM pgstattuple('bloat_demo');
