-- lab/02_practice/07_setup.sql — таблица для бонуса про заморозку
-- Запуск: \i lab/02_practice/07_setup.sql

CREATE EXTENSION IF NOT EXISTS pageinspect;

DROP TABLE IF EXISTS freeze_demo;

-- Только вставки: у таких таблиц версии не замораживаются обычным VACUUM
CREATE TABLE freeze_demo AS
SELECT g AS id, repeat('x', 100) AS pad
FROM generate_series(1, 100000) g;

-- ТОЛЬКО для демонстрации (см. 05_setup.sql)
ALTER TABLE freeze_demo SET (autovacuum_enabled = false);

VACUUM freeze_demo;

SELECT age(relfrozenxid) AS возраст_таблицы
FROM pg_class
WHERE relname = 'freeze_demo';
