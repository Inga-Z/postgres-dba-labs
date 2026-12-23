-- lab/02_practice/06_setup.sql — таблица для опыта про work_mem
-- Запуск: \i lab/02_practice/06_setup.sql

DROP TABLE IF EXISTS sort_demo;

-- 1 млн строк со случайными по порядку строками s: сортировка будет настоящей
CREATE TABLE sort_demo AS
SELECT g AS id, md5(g::text) AS s
FROM generate_series(1, 1000000) g;

ANALYZE sort_demo;

SELECT pg_size_pretty(pg_relation_size('sort_demo')) AS размер;
