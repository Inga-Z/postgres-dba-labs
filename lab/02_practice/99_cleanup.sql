-- lab/02_practice/99_cleanup.sql — убрать за собой после практики
-- Запуск: \i lab/02_practice/99_cleanup.sql

DROP TABLE IF EXISTS accounts, bloat_demo, sort_demo, freeze_demo CASCADE;

-- Вернуть настройки сессии, если меняла work_mem и параллелизм
RESET work_mem;
RESET max_parallel_workers_per_gather;
RESET log_temp_files;
