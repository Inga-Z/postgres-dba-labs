-- lab/01_locks/who.sql — первый запрос дежурного при инциденте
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