-- lab/03_live_coding/00_setup.sql — данные для тренировки live coding (финтех: клиенты, депозиты, сделки)
-- Запуск (из каталога postgres-lab, внутри make psql):
--   \i lab/03_live_coding/00_setup.sql
-- Можно запускать повторно: схема lc пересоздаётся. Данные одинаковые при каждом запуске (setseed).

DROP SCHEMA IF EXISTS lc CASCADE;
CREATE SCHEMA lc;
SET search_path = lc, public;

SELECT setseed(0.42);

-- Клиенты: 2 000 человек из 6 стран, часть без верификации
CREATE TABLE clients (
    id          int  PRIMARY KEY,
    country     text NOT NULL,
    created_at  date NOT NULL,
    verified    bool NOT NULL
);
INSERT INTO clients
SELECT g,
       (ARRAY['CY','RS','DE','TH','BR','IN'])[1 + floor(random() * 6)::int],
       date '2025-01-01' + floor(random() * 600)::int,
       random() < 0.85
FROM generate_series(1, 2000) g;

-- Депозиты. Специально есть дубли: тот же клиент, та же сумма, разница в секунды (двойной клик в платёжке)
CREATE TABLE deposits (
    id          bigserial PRIMARY KEY,
    client_id   int NOT NULL REFERENCES clients(id),
    amount      numeric(12,2) NOT NULL,
    created_at  timestamptz NOT NULL
);
INSERT INTO deposits (client_id, amount, created_at)
SELECT 1 + floor(random() * 2000)::int,
       round((50 + random() * 5000)::numeric, 2),
       timestamptz '2026-01-01' + random() * interval '320 days'
FROM generate_series(1, 20000);
-- 300 дублей: копия депозита через 1–20 секунд
INSERT INTO deposits (client_id, amount, created_at)
SELECT client_id, amount, created_at + (1 + floor(random() * 20)::int) * interval '1 second'
FROM deposits ORDER BY random() LIMIT 300;

-- Сделки: 200 000 строк. Индекса по client_id нет — специально, для задачи на EXPLAIN
CREATE TABLE trades (
    id          bigserial PRIMARY KEY,
    client_id   int NOT NULL REFERENCES clients(id),
    symbol      text NOT NULL,
    opened_at   timestamptz NOT NULL,
    closed_at   timestamptz,               -- NULL = позиция ещё открыта
    volume      numeric(10,2) NOT NULL,
    profit      numeric(12,2)              -- NULL, пока позиция открыта
);
INSERT INTO trades (client_id, symbol, opened_at, volume)
SELECT 1 + floor(random() * 1800)::int,    -- клиенты 1801–2000 не торгуют вообще
       (ARRAY['EURUSD','GBPUSD','XAUUSD','BTCUSD','USDJPY'])[1 + floor(random() * 5)::int],
       timestamptz '2026-01-01' + random() * interval '326 days',
       round((0.01 + random() * 5)::numeric, 2)
FROM generate_series(1, 200000);
-- Закрываем ~95% позиций, прибыль от -500 до +500
UPDATE trades
SET closed_at = opened_at + random() * interval '3 days',
    profit    = round((random() * 1000 - 500)::numeric, 2)
WHERE random() < 0.95;

ANALYZE clients, deposits, trades;

SELECT 'clients' AS t, count(*) FROM clients
UNION ALL SELECT 'deposits', count(*) FROM deposits
UNION ALL SELECT 'trades', count(*) FROM trades;
