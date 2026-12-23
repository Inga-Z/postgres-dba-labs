# Эксперимент 6. work_mem: диск против памяти

Терминал: один (A).

## Предскажи (запиши до запуска)

1. Сортировка 1 млн строк при `work_mem = 4MB`. Какой `Sort Method` будет в плане?
2. При `work_mem = 256MB`? А при `64MB`, если на диске сортировка заняла около 46 МБ?
3. Как изменится метод сортировки с `LIMIT 10`?

Подготовка:

```
\i lab/02_practice/06_setup.sql
```

## Шаги

Для чистоты опыта отключаем параллельность и включаем лог временных файлов в этой сессии:

```sql
SET max_parallel_workers_per_gather = 0;
SET log_temp_files = 0;
```

```sql
-- 4 МБ
SET work_mem = '4MB';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF) SELECT * FROM sort_demo ORDER BY s;

-- 256 МБ
SET work_mem = '256MB';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF) SELECT * FROM sort_demo ORDER BY s;

-- 64 МБ: хватит ли?
SET work_mem = '64MB';
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF) SELECT * FROM sort_demo ORDER BY s;

-- LIMIT 10 при маленьком work_mem
SET work_mem = '4MB';
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF) SELECT * FROM sort_demo ORDER BY s LIMIT 10;
```

Статистика временных файлов и лог (в другом терминале):

```sql
SELECT temp_files, pg_size_pretty(temp_bytes) AS temp_size
FROM pg_stat_database WHERE datname = 'lab';
```

```bash
docker compose logs pg | grep "temporary file" | tail -3
```

### Ожидаемый результат

| work_mem | Sort Method | Примечание |
|---|---|---|
| 4MB | `external merge  Disk: ~46000kB` | в `Buffers` есть `temp read=... written=...` |
| 256MB | `quicksort  Memory: ~79000kB` | временных файлов нет |
| 64MB | `external merge  Disk: ~46000kB` | **всё ещё диск!** |
| 4MB, `LIMIT 10` | `top-N heapsort  Memory: 26kB` | сортировать всё не нужно |

В логе строки `temporary file: path "base/pgsql_tmp...", size 47128576`.

### Что это доказывает

- Не хватило `work_mem` → сортировка уходит **на диск** (temp-файлы), результат тот же.
- **В памяти данные занимают больше, чем на диске:** на диске сортировка заняла 46 МБ, а в памяти ей понадобилось 79 МБ, поэтому 64 МБ не хватило. Подбирать значение надо экспериментом, а не по числу `Disk:`.
- `LIMIT` позволяет вообще не хранить всё в памяти: `top-N heapsort`. Иногда лучшее решение это не поднять `work_mem`, а изменить запрос.

### Честное замечание о времени

На этом стенде время выполнения в обоих случаях почти одинаковое (около 0,9 с): временные файлы лежат в page cache ОС и быстрого SSD. На реальном нагруженном диске и при многих одновременных запросах разница сильнее. Поэтому смотри на `Sort Method` и `temp read/written`, а не только на время.

## Вопросы на закрепление

1. Что произойдёт, если `work_mem` слишком мал? А если слишком велик при многих соединениях?
2. Почему при `Disk: 46MB` значение 64 МБ не помогло?
3. Назови способ ускорить такую сортировку **без** увеличения `work_mem`.
