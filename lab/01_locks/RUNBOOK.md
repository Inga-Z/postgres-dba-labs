# Первые 5 минут инцидента в PostgreSQL

## Шаг 1. Что вообще происходит
запрос: к pg_stat_activity
на что смотрю: смотрю на wait_lock и wait_event_type
```sql
SELECT datname,
       usename,
       application_name,
       client_addr,
       count(*)                                                   AS total,
       count(*) FILTER (WHERE state = 'active')                    AS active,
       count(*) FILTER (WHERE state = 'idle')                      AS idle,
       count(*) FILTER (WHERE state LIKE 'idle in transaction%')   AS idle_in_tx,
       count(*) FILTER (WHERE wait_event_type = 'Lock')            AS wait_lock,
       date_trunc('second', max(now() - query_start)
                  FILTER (WHERE state = 'active'))                 AS max_query_age,
       date_trunc('second', max(now() - xact_start))               AS max_xact_age,
       date_trunc('second', max(now() - state_change)
                  FILTER (WHERE state LIKE 'idle in transaction%')) AS max_idle_tx_age
FROM pg_stat_activity
WHERE backend_type = 'client backend' AND pid <> pg_backend_pid()
GROUP BY 1, 2, 3, 4
ORDER BY total DESC;
```

## Шаг 2. Развилка
Если wait_event_type = Lock  → блокировка, шаг 3
Если нет                     → смотрю wait_event, это не блокировка

active	- выполняется прямо сейчас выполняет запрос	-> нормально
idle	- соединение живо, транзакции нет, ждёт команды	-> безвредно
idle in transaction - транзакция открыта, но ничего не делает	-> вредно — держит блокировки и горизонт xmin

если wait_event_type справочник:
wait_event_type	Что означает	-> Куда копать
Lock	- тяжёлая блокировка: объект, транзакция	-> шаг 3
LWLock	- внутренняя защёлка сервера	-> конкуренция внутри PostgreSQL: буферный кеш, WAL, ProcArray
IO	- чтение/запись данных или WAL	-> диск, нехватка кеша
IPC	- ждёт другой процесс	-> параллельные воркеры, синхронная реплика
Client	- сервер ждёт клиента	-> это не проблема базы: приложение или сеть
Timeout	- намеренная пауза	-> штатное поведение, например задержка вакуума
NULL	- не ждёт вообще	-> выполняется, упирается в CPU

`idle_in_transaction_session_timeout` не считает длительность запроса. Он считает время, которое сессия провела бездействуя внутри открытой транзакции — то есть idle in transaction. Отчёт, который выполняется сорок минут одним запросом, всё это время находится в состоянии `active`, и этот параметр его не тронет никогда.

Значит, разработчик, скорее всего, прав: его рвёт не по той причине, о которой ты подумала. Настоящая причина — его инструмент открывает транзакцию и простаивает внутри неё: курсорная выборка с медленной обработкой на клиенте, ORM, который делает BEGIN и уходит считать что-то в приложении, интерактивная сессия в IDE.

Как проверить: посмотреть, накапливает ли его сессия idle in transaction между запросами — это видно по state и state_change.

И вывод для настройки: чтобы ограничить общую длительность, нужны другие параметры — statement_timeout для одного запроса, transaction_timeout (с PG17) для транзакции целиком. Три параметра ограничивают три разные вещи, и подменять один другим — типичная ошибка настройки.

## Шаг 3. Кто голова цепочки
запрос: смотрю на state и blockers
```sql
WITH act AS (
    SELECT pid, datname, usename, application_name, state, query,
           xact_start, query_start, state_change,
           wait_event_type, wait_event,
           pg_blocking_pids(pid) AS blockers
    FROM pg_stat_activity
    WHERE backend_type = 'client backend'
      AND pid <> pg_backend_pid()
)
SELECT pid,
       datname,
       state,
       date_trunc('second', now() - xact_start)    AS xact_age,
       date_trunc('second', now() - state_change)  AS state_age,
       wait_event_type,
       wait_event,
       blockers,
       CASE WHEN cardinality(blockers) = 0
                  AND pid IN (SELECT unnest(blockers) FROM act)
            THEN '<<< ГОЛОВА' END                  AS role,
       left(query, 100)                             AS query
FROM act
ORDER BY cardinality(blockers), xact_age DESC NULLS LAST;
```
почему нельзя брать первый попавшийся pid из blocked_by: 
Правильная причина — цепочки. Если A блокирует B, а B блокирует C, то у C в blocked_by окажется B. Но B ни в чём не виновата: она сама стоит в очереди и ничего не может сделать. Убьёшь B — освободится только C, а через секунду всё встанет заново, потому что A как держала, так и держит.
Виновник — голова цепочки: та сессия, у которой blocked_by пустой, но чей pid встречается в чужих массивах. Ровно то, что помечает <<< ГОЛОВА в твоём запросе.

## Шаг 4. Решение
pg_cancel_backend — отменяет текущий запрос. Работает против долгого активного запроса. Бессильна против idle in transaction: запроса нет, транзакция остаётся открытой.
pg_terminate_backend — рвёт соединение. Незавершённая транзакция откатывается. Единственный способ снять idle in transaction.
Возврат t означает только одно: сигнал доставлен процессу. Не «цель достигнута».

## Шаг 5. Чтобы не повторилось

Предотвращение:
- idle_in_transaction_session_timeout — обрывает сессии, висящие в открытой транзакции дольше заданного. Главный параметр против этого сценария.
- transaction_timeout (PG17+) — ограничивает всю транзакцию целиком, независимо от того, активна она или молчит.
- statement_timeout — предел на один запрос.
- lock_timeout — сколько ждать блокировку, прежде чем упасть с ошибкой. Не даёт очереди накапливаться: жертвы отваливаются сами, а не копятся.

Обнаружение:
- log_lock_waits = on — сервер пишет в лог ожидания дольше deadlock_timeout.
- алерт на max(now() - xact_start) и на количество сессий в idle in transaction.

Настоящее лечение — исправить приложение, которое не закрывает транзакции.
Таймауты защищают базу, но не устраняют причину.

