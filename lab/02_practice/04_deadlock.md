# Эксперимент 4. Deadlock: круг ожиданий

Терминалы: A и B.
На стенде `deadlock_timeout = 500ms` и `log_lock_waits = on`, поэтому результат появляется быстро и виден в логе.

## Предскажи (запиши до запуска)

1. Что произойдёт, если A и B возьмут по строке, а потом каждый потянется за строкой другого? Сколько ждать и кто «проиграет»?
2. Что останется в таблице: оба перевода, один или ни одного?
3. Какой способ полностью исключит круг?

Перед началом: `UPDATE accounts SET balance = 100;`

## Часть 1. Воспроизвести deadlock

Делай шаги быстро, один за другим.

| Шаг | Терминал | Команда |
|---|---|---|
| 1 | A | `BEGIN; UPDATE accounts SET balance = balance - 10 WHERE id = 1;` |
| 2 | B | `BEGIN; UPDATE accounts SET balance = balance - 10 WHERE id = 2;` |
| 3 | A | `UPDATE accounts SET balance = balance + 10 WHERE id = 2;` (повиснет) |
| 4 | B | `UPDATE accounts SET balance = balance + 10 WHERE id = 1;` |
| 5 | оба | то, что осталось: `COMMIT;` (у пострадавшего будет `ROLLBACK`) |

Посмотри, что записал сервер (в отдельном терминале):

```bash
docker compose logs pg | grep -A8 "deadlock detected" | tail -15
```

Результат:

```sql
SELECT * FROM accounts ORDER BY id;
UPDATE accounts SET balance = 100;
```

## Часть 2. Единый порядок блокировок

Теперь оба перевода блокируют строки **в одном порядке** (по `id`). Выполни одинаково в A и в B, почти одновременно:

```sql
BEGIN;
SELECT id FROM accounts WHERE id IN (1, 2) ORDER BY id FOR UPDATE;
-- подожди несколько секунд
UPDATE accounts SET balance = balance - 10 WHERE id = 1;
UPDATE accounts SET balance = balance + 10 WHERE id = 2;
COMMIT;
```

```sql
SELECT * FROM accounts ORDER BY id;
UPDATE accounts SET balance = 100;
```

### Ожидаемый результат

- Часть 1: примерно через 0,5 с у одной из сессий `ERROR: deadlock detected`, в `DETAIL` видно круг: «Process X waits for ShareLock on transaction ...; blocked by process Y» и наоборот. Вторая сессия **продолжает и успешно фиксирует**. В таблице применён **один** перевод (90 и 110).
- Лог содержит тот же текст и строку `process ... still waiting for ShareLock ... after 5xx ms` (из-за `log_lock_waits`).
- Часть 2: ошибок нет. Вторая сессия просто **ждёт** у `id = 1`, пока первая закончит. Применены **оба** перевода (80 и 120).

### Что это доказывает

- Deadlock это **круг**, и сам он не разрешится. Сторож (PostgreSQL) находит его после `deadlock_timeout` и **выгоняет одну** транзакцию (ошибка `40P01`).
- Единый порядок блокировок **убирает причину**: круг больше не может возникнуть, остаётся обычная очередь.
- Короткие транзакции лишь снижают вероятность, повтор после ошибки лечит последствие.

## Вопросы на закрепление

1. Чем deadlock отличается от обычной блокировки?
2. Что должно сделать приложение, получив `40P01`? (Повторить **всю** транзакцию с `BEGIN`.)
3. Чем в этом эксперименте поможет `deadlock_timeout`, предотвращает ли он deadlock?
