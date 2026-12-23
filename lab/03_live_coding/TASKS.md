# Live coding: SQL и DBA-запросы

Тренировка live coding (1,5 ч, в основном PostgreSQL). Данные: клиенты, депозиты, сделки брокера.

## Подготовка

```bash
cd postgres-lab
make up
make psql
```

```
\i lab/03_live_coding/00_setup.sql
SET search_path = lc, public;
\d clients
\d deposits
\d trades
```

## Правила тренировки (как на интервью)

1. **Говорить вслух по-английски**, пока пишешь. Молчание на live coding хуже, чем медленное решение.
2. Сначала уточнить задачу. Потом сказать план одной фразой. Потом писать.
3. Таймер: **10 минут на задачу**. Не вышло — смотри `solutions.sql`, через час напиши снова сама.
4. Проверить результат по строке «Проверка». Если не совпало, найди почему, прежде чем смотреть решение.

Фразы, которые пригодятся:

- *"Let me clarify: should open positions count, or only closed ones?"*
- *"My plan: first aggregate per client, then rank inside each country with a window function."*
- *"I'll check the row count before I delete anything, so I'll do it inside a transaction."*
- *"This works, but on a big table I'd add an index on client_id. Let me check the plan."*
- *"I'm not sure about the exact syntax, I'd check the docs. The idea is …"*

## Задачи на SQL

| # | Задача | Что проверяют | Проверка |
|---|---|---|---|
| 1 | Топ-3 клиента по суммарной прибыли (`profit`) в каждой стране | окна, top-N per group | 18 строк; в BR первый — клиент 438, 8960.02 |
| 2 | Нарастающий итог депозитов клиента 42 по месяцам | агрегат + окно поверх агрегата | 5 месяцев, итог 35822.69 |
| 3 | Найти и удалить дубли депозитов: тот же клиент и сумма, меньше минуты от предыдущего. Оставить первый | LAG / ROW_NUMBER, безопасный DELETE | ровно 300 дублей; `DELETE 300` |
| 4 | Верифицированные клиенты без сделок за последние 30 дней | anti-join, ловушка NOT IN + NULL | 175 строк |
| 5 | Сумма депозитов по месяцам и рост в % к прошлому месяцу | LAG, деление на NULL / 0 | 11 строк; февраль −15.4% |
| 6 | Самая длинная серия дней подряд со сделками — топ-5 клиентов | gaps and islands | первый — клиент 413, 12 дней |

Вопросы, которые зададут после решения (ответить вслух):

- 1: Почему `ROW_NUMBER`, а не `RANK`? Что изменится, если нужны все при равенстве?
- 3: Как удалять дубли на таблице в 500 млн строк, не положив прод? *(пачками по id, в отдельных транзакциях, следить за репликацией и autovacuum)*
- 4: Почему `NOT IN` опасен? *(если в подзапросе есть NULL, результат пустой)*
- 5: Что будет, если в прошлом месяце сумма 0? *(деление на ноль → `nullif`)*

## Задачи DBA

| # | Задача | Проверка |
|---|---|---|
| 7 | Последние 20 сделок клиента 42 медленные. Покажи план, ускорь, покажи план снова | было Seq Scan, ~3 700 buffers; стало Index Scan, ~23 buffers |
| 8 | 5 самых больших таблиц: данные, индексы, всего | первая — `pgbench_accounts` |
| 9 | Таблицы с наибольшим числом мёртвых строк и время последнего autovacuum | `pg_stat_user_tables` |
| 10 | Кто кого блокирует — см. сценарий ниже | видно blocked_pid и blocking_pid |
| 11 | Долгие транзакции и `idle in transaction` | сессия A из сценария видна в списке |

К задаче 7 спросят: почему индекс `(client_id, opened_at DESC)`, а не только `(client_id)`? Зачем `CONCURRENTLY` и чем он опасен? *(не блокирует запись; нельзя в транзакции; при ошибке остаётся INVALID-индекс, его надо удалить)*

### Сценарий для задач 10–11 (три терминала)

```sql
-- A: начать и «забыть» транзакцию
BEGIN;
UPDATE lc.trades SET volume = volume WHERE id = 1;

-- B: этот запрос повиснет
UPDATE lc.trades SET volume = 1 WHERE id = 1;

-- C: найти, кто держит, и решить, что делать (задачи 10 и 11)
```

Ответить вслух: что безопаснее — `pg_cancel_backend` или `pg_terminate_backend`? Почему для A подходит только terminate? *(A в состоянии idle in transaction, отменять нечего)* Как не допускать такого в проде? *(`idle_in_transaction_session_timeout`, `lock_timeout` для миграций, мониторинг долгих транзакций)*

В конце: `ROLLBACK;` в A.

## Если live coding будет на Bash / Python

Минимум scripting, который стоит уметь написать без подсказки:

```bash
#!/usr/bin/env bash
# Таблицы больше N МБ в базе: аргумент — порог
set -euo pipefail
threshold_mb=${1:-100}
psql -h localhost -p 5433 -U postgres -d lab -At -F ' ' -c "
  SELECT oid::regclass, pg_total_relation_size(oid) / 1024 / 1024
  FROM pg_class WHERE relkind = 'r'" |
while read -r table size_mb; do
  if (( size_mb > threshold_mb )); then
    echo "$table: ${size_mb} MB"
  fi
done
```

Запуск: `PGPASSWORD=lab bash big_tables.sh 50`.
