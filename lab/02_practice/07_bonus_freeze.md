# Эксперимент 7 (бонус). Заморозка: возраст и штамп «видна всем»

Терминалы: A, плюс контейнер для генерации транзакций.

## Предскажи (запиши до запуска)

1. Что случится с `age(relfrozenxid)` таблицы после 20 000 транзакций в базе? А после `VACUUM (FREEZE)`?
2. Что изменится в версиях строк внутри страницы после заморозки? Поменяется ли `xmin`?

Подготовка:

```
\i lab/02_practice/07_setup.sql
```

## Шаги

1. Посмотреть возраст таблицы и биты заморозки на странице 100:

```sql
SELECT relname, age(relfrozenxid) AS age FROM pg_class WHERE relname = 'freeze_demo';

SELECT lp, t_xmin, (t_infomask & 768) = 768 AS frozen
FROM heap_page_items(get_raw_page('freeze_demo', 100)) LIMIT 3;
```

2. «Прокрутить» счётчик транзакций: 20 000 коротких транзакций (в обычном терминале, не в psql):

```bash
docker exec pg-lab bash -c 'echo "SELECT txid_current();" > /tmp/xid.sql; pgbench -n -c 4 -t 5000 -f /tmp/xid.sql -U postgres lab'
```

3. Снова возраст:

```sql
SELECT relname, age(relfrozenxid) AS age FROM pg_class WHERE relname = 'freeze_demo';
```

4. Заморозить и сравнить:

```sql
VACUUM (FREEZE) freeze_demo;

SELECT relname, age(relfrozenxid) AS age FROM pg_class WHERE relname = 'freeze_demo';

SELECT lp, t_xmin, (t_infomask & 768) = 768 AS frozen
FROM heap_page_items(get_raw_page('freeze_demo', 100)) LIMIT 3;
```

5. Посмотреть, какие таблицы держат возраст **базы**:

```sql
SELECT c.oid::regclass AS tbl, age(c.relfrozenxid) AS age
FROM pg_class c
WHERE c.relkind IN ('r', 'm', 't')
ORDER BY 2 DESC LIMIT 3;
```

### Ожидаемый результат

| Момент | age таблицы | `frozen` у версий |
|---|---|---|
| после обычного VACUUM | около 2 | `f` |
| после 20 000 транзакций | около 20 000 | `f` |
| после `VACUUM (FREEZE)` | **0** | **`t`** |

- `t_xmin` **не изменился** (остался прежним числом), а флаг `frozen` стал `t`: номер остался, но больше не участвует в сравнениях.
- Шаг 5: возраст базы держат другие таблицы (системные каталоги), поэтому заморозка одной таблицы не уменьшает `age(datfrozenxid)`. Возраст базы определяет **самая старая** таблица.

### Что это доказывает

- Заморозка это **штамп на версиях строк**, а не удаление и не изменение данных.
- Возраст растёт с каждой транзакцией в базе, независимо от того, трогают ли конкретную таблицу. Поэтому за ним нужен мониторинг (`age(datfrozenxid)`, пороги 200 млн и ~2,1 млрд).
- `autovacuum_freeze_max_age` (200 млн по умолчанию) запустил бы эту работу принудительно.

## Вопросы на закрепление

1. Что именно меняет заморозка в версии строки?
2. От какой проблемы она защищает и при каком возрасте стартует принудительный autovacuum?
3. Почему после заморозки одной таблицы возраст базы мог не измениться?
