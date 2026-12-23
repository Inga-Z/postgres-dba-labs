-- lab/03_live_coding/solutions.sql — решения к TASKS.md. Открывать ПОСЛЕ своей попытки.
-- Проверено на postgres:17 с данными из 00_setup.sql.
SET search_path = lc, public;

-- 1. Топ-3 клиента по суммарной прибыли в каждой стране
--    Почему ROW_NUMBER, а не RANK: ровно 3 строки на страну даже при равных суммах.
--    Ловушка: открытые позиции (profit IS NULL) — SUM их пропускает, это правильно.
WITH per_client AS (
    SELECT c.country, t.client_id, sum(t.profit) AS total_profit
    FROM trades t
    JOIN clients c ON c.id = t.client_id
    GROUP BY c.country, t.client_id
)
SELECT country, client_id, total_profit
FROM (
    SELECT *, row_number() OVER (PARTITION BY country ORDER BY total_profit DESC) AS rn
    FROM per_client
) x
WHERE rn <= 3
ORDER BY country, rn;

-- 2. Нарастающий итог депозитов клиента 42 по месяцам
--    Сначала агрегат по месяцу, потом окно поверх агрегата.
SELECT month, month_sum,
       sum(month_sum) OVER (ORDER BY month) AS running_total
FROM (
    SELECT date_trunc('month', created_at)::date AS month, sum(amount) AS month_sum
    FROM deposits
    WHERE client_id = 42
    GROUP BY 1
) m
ORDER BY month;

-- 3а. Найти дубли депозитов: тот же клиент и сумма, разница меньше минуты с предыдущим
SELECT id, client_id, amount, created_at, created_at - prev_at AS gap
FROM (
    SELECT d.*,
           lag(created_at) OVER (PARTITION BY client_id, amount ORDER BY created_at) AS prev_at
    FROM deposits d
) x
WHERE created_at - prev_at < interval '1 minute'
ORDER BY client_id
LIMIT 10;   -- всего таких строк 300: проверить SELECT count(*) с тем же условием

-- 3б. Удалить дубли, оставив первый депозит. Сначала в транзакции — проверить число строк.
BEGIN;
DELETE FROM deposits
WHERE id IN (
    SELECT id
    FROM (
        SELECT id, created_at,
               lag(created_at) OVER (PARTITION BY client_id, amount ORDER BY created_at) AS prev_at
        FROM deposits
    ) x
    WHERE created_at - prev_at < interval '1 minute'
);
-- ожидаем 300 строк (DELETE 300); если совпало — COMMIT, иначе ROLLBACK
ROLLBACK;

-- 4. Верифицированные клиенты без сделок за последние 30 дней (от максимальной даты в данных)
--    NOT EXISTS, а не NOT IN: если в подзапросе окажется NULL, NOT IN вернёт пусто.
SELECT c.id, c.country
FROM clients c
WHERE c.verified
  AND NOT EXISTS (
      SELECT 1 FROM trades t
      WHERE t.client_id = c.id
        AND t.opened_at >= (SELECT max(opened_at) FROM trades) - interval '30 days'
  )
ORDER BY c.id;

-- 5. Месяц к месяцу: сумма депозитов и рост в % к прошлому месяцу
SELECT month, total,
       round(100.0 * (total - lag(total) OVER (ORDER BY month))
             / lag(total) OVER (ORDER BY month), 1) AS growth_pct
FROM (
    SELECT date_trunc('month', created_at)::date AS month, sum(amount) AS total
    FROM deposits
    GROUP BY 1
) m
ORDER BY month;

-- 6. Gaps and islands: самая длинная серия дней подряд с хотя бы одной сделкой, по каждому клиенту (топ-5)
--    Приём: дата минус номер строки = константа внутри серии подряд идущих дней.
WITH days AS (
    SELECT DISTINCT client_id, opened_at::date AS d
    FROM trades
), grp AS (
    SELECT client_id, d,
           d - (row_number() OVER (PARTITION BY client_id ORDER BY d))::int AS island
    FROM days
)
SELECT client_id, min(d) AS from_day, max(d) AS to_day, count(*) AS days_in_row
FROM grp
GROUP BY client_id, island
ORDER BY days_in_row DESC, client_id
LIMIT 5;

-- 7. Медленный запрос: все сделки клиента. Сначала план, потом индекс, потом снова план.
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM trades WHERE client_id = 42 ORDER BY opened_at DESC LIMIT 20;
-- В проде — CONCURRENTLY: не блокирует запись в таблицу (но нельзя внутри транзакции)
CREATE INDEX CONCURRENTLY IF NOT EXISTS trades_client_opened_idx ON trades (client_id, opened_at DESC);
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM trades WHERE client_id = 42 ORDER BY opened_at DESC LIMIT 20;
-- Было: Seq Scan по 200 000 строк + сортировка. Стало: Index Scan, сортировка не нужна — порядок из индекса.
DROP INDEX CONCURRENTLY IF EXISTS trades_client_opened_idx;   -- вернуть как было для следующего раза

-- 8. DBA: 5 самых больших таблиц: данные, индексы, всего
SELECT c.oid::regclass                              AS table_name,
       pg_size_pretty(pg_table_size(c.oid))         AS table_size,
       pg_size_pretty(pg_indexes_size(c.oid))       AS indexes_size,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS total
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind IN ('r', 'p') AND n.nspname NOT IN ('pg_catalog', 'information_schema')
ORDER BY pg_total_relation_size(c.oid) DESC
LIMIT 5;

-- 9. DBA: таблицы с наибольшей долей мёртвых строк и когда их последний раз чистил autovacuum
SELECT relname, n_live_tup, n_dead_tup,
       round(100.0 * n_dead_tup / nullif(n_live_tup + n_dead_tup, 0), 1) AS dead_pct,
       last_autovacuum
FROM pg_stat_user_tables
ORDER BY n_dead_tup DESC
LIMIT 5;

-- 10. DBA: кто кого блокирует (запускать в терминале C, пока A и B держат блокировку — см. TASKS.md)
SELECT blocked.pid                    AS blocked_pid,
       left(blocked.query, 60)        AS blocked_query,
       now() - blocked.query_start    AS waiting,
       blocking.pid                   AS blocking_pid,
       blocking.state                 AS blocking_state,
       left(blocking.query, 60)       AS blocking_query
FROM pg_stat_activity blocked
JOIN LATERAL unnest(pg_blocking_pids(blocked.pid)) AS b(pid) ON true
JOIN pg_stat_activity blocking ON blocking.pid = b.pid;
-- Дальше: SELECT pg_cancel_backend(<blocking_pid>);    -- отменить текущий запрос
--     или SELECT pg_terminate_backend(<blocking_pid>); -- закрыть сессию (нужно для idle in transaction)

-- 11. DBA: долгие и «idle in transaction» сессии
SELECT pid, usename, state,
       now() - xact_start AS xact_age,
       left(query, 60)    AS query
FROM pg_stat_activity
WHERE state <> 'idle' AND xact_start IS NOT NULL AND pid <> pg_backend_pid()
ORDER BY xact_start;
