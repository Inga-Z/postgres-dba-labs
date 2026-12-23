# Эксперимент 1. Версии строк и автокоммит

Терминал: достаточно одного (A).

## Предскажи (запиши до запуска)

1. После `UPDATE` одной строки: сколько версий этой строки лежит в странице? Что случится со старой версией?
2. Что будет, если перевести 150 г при 50 г на счёте **без** `BEGIN`? А **с** `BEGIN`?

## Часть 1. Что делает UPDATE

```sql
-- до: смотрим версию, её адрес (ctid) и метки транзакций
SELECT ctid, xmin, xmax, * FROM accounts ORDER BY id;

UPDATE accounts SET balance = 50 WHERE id = 1;

-- после: SELECT показывает только актуальную версию
SELECT ctid, xmin, xmax, * FROM accounts ORDER BY id;

-- а что лежит в странице на самом деле?
SELECT lp, t_xmin, t_xmax, t_ctid,
       (t_infomask2 & 16384) <> 0 AS hot_updated
FROM heap_page_items(get_raw_page('accounts', 0));
```

Убери мусор и посмотри ещё раз:

```sql
VACUUM accounts;
SELECT lp, lp_flags, t_xmin, t_xmax, t_ctid
FROM heap_page_items(get_raw_page('accounts', 0));
```

### Ожидаемый результат

- Второй `SELECT` показывает `ctid` Мурки как `(0,3)`: **новая версия лежит на новом месте**, а `xmin` стал новым номером транзакции.
- В странице три версии: у `lp=1` (старая Мурка) `t_xmax` равен номеру транзакции `UPDATE`, а `t_ctid` указывает на `(0,3)`. Старая версия **не стёрта, а помечена**.
- `hot_updated = t` у старой версии: это **HOT-обновление**. Колонка `balance` не входит ни в один индекс, и на странице есть место, поэтому индекс по `id` трогать не пришлось.
- После `VACUUM` у `lp=1` значение `lp_flags = 2` (перенаправление на версию 3). Физически уборка свободного места идёт через FSM, а не «стирание».

### Что это доказывает

`UPDATE` не меняет строку на месте. Он создаёт новую версию и помечает старую `xmax`. Убирает старую не `UPDATE`, а VACUUM (или pruning при чтении страницы).

## Часть 2. Автокоммит против BEGIN

Состояние: у Мурки 50, у Барсика 100. Перевод 150 г от Мурки к Барсику.

```sql
-- БЕЗ BEGIN: каждая команда в своей транзакции
UPDATE accounts SET balance = balance - 150 WHERE id = 1;   -- ошибка CHECK
UPDATE accounts SET balance = balance + 150 WHERE id = 2;   -- выполнится!
SELECT * FROM accounts ORDER BY id;

-- вернуть как было
UPDATE accounts SET balance = 100;

-- С BEGIN: всё или ничего
BEGIN;
UPDATE accounts SET balance = balance - 150 WHERE id = 1;   -- ошибка CHECK
UPDATE accounts SET balance = balance + 150 WHERE id = 2;   -- будет проигнорирована
ROLLBACK;
SELECT * FROM accounts ORDER BY id;
```

### Ожидаемый результат

- Без `BEGIN`: первая команда падает, **вторая выполняется**, и Барсик получает +150 «из воздуха» (250 г). Это нарушение атомарности на уровне приложения.
- С `BEGIN`: после ошибки транзакция в состоянии `aborted`, вторая команда отвечает `current transaction is aborted, commands ignored until end of transaction block`. После `ROLLBACK` балансы без изменений.

### Что это доказывает

Автокоммит это не «транзакции нет», а «каждая команда в своей». Для нескольких зависимых действий нужен `BEGIN ... COMMIT`.

## Вопросы на закрепление

1. Почему старую версию строки после `UPDATE` ещё видно в странице?
2. Что значит `hot_updated = t` и почему он сработал?
3. Одним предложением: что такое транзакция? (Без подглядывания: «всё или ничего».)
