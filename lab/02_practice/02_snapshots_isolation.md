# Эксперимент 2. Снимки: Read Committed и Repeatable Read

Терминалы: A и B.

## Предскажи (запиши до запуска)

1. Сессия A дважды читает баланс Мурки, между чтениями сессия B меняет его на 50 и фиксирует. Что увидит A второй раз на **Read Committed**? А на **Repeatable Read**?
2. Что будет, если A на Repeatable Read попробует **изменить** строку, которую B уже изменил и зафиксировал?

Перед началом: `UPDATE accounts SET balance = 100;`

## Часть 1. Read Committed (уровень по умолчанию)

| Шаг | Терминал | Команда |
|---|---|---|
| 1 | A | `BEGIN ISOLATION LEVEL READ COMMITTED;` |
| 2 | A | `SELECT balance FROM accounts WHERE id = 1;` |
| 3 | B | `UPDATE accounts SET balance = 50 WHERE id = 1;` |
| 4 | A | `SELECT balance FROM accounts WHERE id = 1;` |
| 5 | A | `COMMIT;` |

Верни состояние: `UPDATE accounts SET balance = 100;`

## Часть 2. Repeatable Read

Те же шаги, но в шаге 1: `BEGIN ISOLATION LEVEL REPEATABLE READ;`. После `COMMIT` в A сделай ещё один `SELECT`.

Верни состояние: `UPDATE accounts SET balance = 100;`

## Часть 3. Конфликт на Repeatable Read

| Шаг | Терминал | Команда |
|---|---|---|
| 1 | A | `BEGIN ISOLATION LEVEL REPEATABLE READ;` |
| 2 | A | `SELECT balance FROM accounts WHERE id = 1;` |
| 3 | B | `UPDATE accounts SET balance = 50 WHERE id = 1;` |
| 4 | A | `UPDATE accounts SET balance = balance + 1 WHERE id = 1;` |
| 5 | A | `ROLLBACK;` |

Верни состояние: `UPDATE accounts SET balance = 100;`

### Ожидаемый результат

| Уровень | Первое чтение A | Второе чтение A | После COMMIT |
|---|---|---|---|
| Read Committed | 100 | **50** | 50 |
| Repeatable Read | 100 | **100** | 50 |

Часть 3: `ERROR: could not serialize access due to concurrent update` (код `40001`).

### Что это доказывает

- **Read Committed**: новый снимок на **каждый запрос**. Два одинаковых запроса дали разный результат (неповторяющееся чтение).
- **Repeatable Read**: **один снимок на всю транзакцию**. Повторный запрос даёт то же самое.
- На высоком уровне изоляции возможна ошибка сериализации, поэтому **приложение обязано повторить транзакцию целиком**.

## Вопросы на закрепление

1. Чем Repeatable Read отличается от Read Committed? (Фраза: «один снимок на всю транзакцию».)
2. Что должно сделать приложение, получив `40001`?
3. Почему в PostgreSQL невозможно грязное чтение ни на одном уровне?
