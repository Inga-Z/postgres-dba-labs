-- lab/02_practice/00_setup.sql — общая подготовка для практики
-- Запуск (из каталога postgres-lab, внутри make psql):
--   \i lab/02_practice/00_setup.sql
-- Можно запускать повторно: скрипт пересоздаёт таблицу accounts.

-- Заглянуть внутрь страницы таблицы (xmin, xmax, указатели версий)
CREATE EXTENSION IF NOT EXISTS pageinspect;
-- Посчитать мёртвые версии и свободное место точно, а не по статистике
CREATE EXTENSION IF NOT EXISTS pgstattuple;

DROP TABLE IF EXISTS accounts CASCADE;

-- Две «миски»: у каждого кота по 100 г корма.
-- CHECK нужен для опыта про атомарность: в минус уйти нельзя.
CREATE TABLE accounts (
    id      int  PRIMARY KEY,
    owner   text NOT NULL,
    balance int  NOT NULL CHECK (balance >= 0)
);

INSERT INTO accounts VALUES (1, 'Мурка', 100), (2, 'Барсик', 100);

SELECT * FROM accounts ORDER BY id;

-- Вернуть исходное состояние между опытами:
--   UPDATE accounts SET balance = 100;
