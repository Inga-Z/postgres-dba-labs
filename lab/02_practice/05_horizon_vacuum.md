# Эксперимент 5. Горизонт: VACUUM не может очистить

Терминалы: A и B. Это самый важный эксперимент.

## Предскажи (запиши до запуска)

1. B открывает транзакцию на Repeatable Read, читает таблицу и **молчит**. A обновляет все строки и запускает `VACUUM`. Сможет ли VACUUM убрать старые версии? Что напишет в отчёте?
2. B завершает транзакцию. A запускает `VACUUM` снова. Что изменится?
3. Станет ли файл таблицы меньше после очистки?

Подготовка (любой терминал):

```
\i lab/02_practice/05_setup.sql
```

## Шаги

| Шаг | Терминал | Команда |
|---|---|---|
| 1 | B | `BEGIN ISOLATION LEVEL REPEATABLE READ;` |
| 2 | B | `SELECT count(*) FROM bloat_demo;` (**COMMIT не делать**) |
| 3 | A | `UPDATE bloat_demo SET pad = repeat('y', 100);` |
| 4 | A | `SELECT pg_size_pretty(pg_relation_size('bloat_demo')) AS размер, dead_tuple_count, dead_tuple_percent FROM pgstattuple('bloat_demo');` |
| 5 | A | кто держит горизонт (ниже) |
| 6 | A | `VACUUM (VERBOSE) bloat_demo;` и найди строку `tuples:` |
| 7 | B | `COMMIT;` |
| 8 | A | `VACUUM (VERBOSE) bloat_demo;` и снова строку `tuples:` |
| 9 | A | то же, что в шаге 4 (размер и `free_percent`) |

Шаг 5, кто держит горизонт:

```sql
SELECT pid, state, age(backend_xmin) AS xmin_age, left(query, 40) AS query
FROM pg_stat_activity
WHERE backend_xmin IS NOT NULL AND pid <> pg_backend_pid();
```

В шаге 9 добавь в запрос `free_percent`:

```sql
SELECT pg_size_pretty(pg_relation_size('bloat_demo')) AS размер,
       dead_tuple_count, dead_tuple_percent, free_percent
FROM pgstattuple('bloat_demo');
```

### Ожидаемый результат

- Шаг 4: размер вырос примерно с 14 МБ до 27 МБ, `dead_tuple_count = 100000`, `dead_tuple_percent` около 45%.
- Шаг 5: в списке есть сессия B (`idle in transaction`) с `backend_xmin`: это и есть **держатель горизонта**.
- Шаг 6: в отчёте `tuples: 0 removed, 200000 remain, 100000 are dead but not yet removable`. VACUUM отработал, но **не смог убрать ничего**: старые версии ещё может видеть снимок B.
- Шаг 8: `tuples: 100000 removed, 100000 remain, 0 are dead but not yet removable`. Мусор убран.
- Шаг 9: размер **остался 27 МБ**, `free_percent` около 50%. Место освободилось внутри файла для новых строк, но **ОС не возвращено** (для этого нужен `VACUUM FULL`).

### Что это доказывает

- «Заснувшая Аня»: одна транзакция в `idle in transaction` не даёт VACUUM убрать мусор во **всей** базе. Сам VACUUM при этом отработал без ошибок, поэтому это незаметно.
- В отчёте VACUUM фраза `dead but not yet removable` это прямой признак застрявшего горизонта.
- Обычный `VACUUM` не уменьшает файл, он делает место пригодным для повторного использования.

## Что проверять в реальном инциденте

Если autovacuum работает, а `n_dead_tup` не убывает, ищи держателя горизонта: «здесь, там, подписчик, отложенная» (долгая транзакция, реплика с `hot_standby_feedback`, слот репликации, prepared-транзакция). Запросы есть в Obsidian: `00. SQL PG_HOT`, раздел vacuum.

## Вопросы на закрепление

1. Что такое горизонт и кто его может держать? (Четыре вида.)
2. Почему застрявший горизонт мешает **и очистке, и заморозке**?
3. Почему после `VACUUM` размер файла не уменьшился? Что для этого нужно?
