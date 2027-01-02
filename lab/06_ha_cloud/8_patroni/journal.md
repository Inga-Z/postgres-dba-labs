# Лаба 8 — журнал

Формат: команда → что увидела → вывод. Пароли сюда не писать.

## 0. Подготовка
- версии: postgres 17.11, etcd v3.6.18, Patroni 4.1.6, HAProxy lts
- .env игнорируется правилом .env* из корневого .gitignore

## 1. etcd
- На каждом хосте Patroni управляет PostgreSQL: запускает, создаёт реплику, повышает и понижает. Состояние кластера (кто лидер, состояние узлов, общий конфиг) Patroni хранит в etcd и ходит туда по 2379. Узлы etcd синхронизируются между собой по 2380 через Raft, запись подтверждает большинство. Узлы Patroni, кроме того, опрашивают друг друга по REST API на 8008.
- в etcd запись проходит если только ее сохранило большинство узлов, один узел это не большинство.
- реализация через кворум - чтобы две половины кластера не записали разное
- RAFT TERM: номер эпохи, растёт при каждых выборах; при потере и возврате кворума было 2 → 3;
- таймаут ≠ «не записалось» - «put test 2 упал по таймауту, но проверка get показала test = 1»
- listen — где процесс слушает, то есть на каком интерфейсе принимает подключения. Ответ на вопрос «где я стою с открытой дверью».
- advertise — какой адрес узел сообщает другим: «чтобы найти меня, приходите сюда». Это адрес на визитке.

## 2. Образ
- В Dockerfile - взяли готовый образ postgres:17.11: в нём уже есть бинарники PostgreSQL. Добавили Python (на нём написан Patroni), venv для пакетов Patroni и curl для проверки REST API. В ENTRYPOINT указан путь к patroni.yml, сам файл монтирует compose, поэтому конфиг меняется без пересборки образа.
- Patroni установлен в отдельное виртуальное окружение /opt/patroni, чтобы его Python-пакеты не конфликтовали с пакетами Python ОС (apt) и не перезатирали друг друга. Debian 13 без venv вообще не даёт ставить через pip (EXTERNALLY-MANAGED).
- Patroni общается с двумя системами: с etcd и с PostgreSQL. Для каждой нужна своя библиотека, их ставят extras в скобках: etcd3 — клиент для API etcd v3, psycopg3 — драйвер PostgreSQL. ==4.1.6 фиксирует версию Patroni, чтобы образ собирался одинаково.
- USER postgres: всё в контейнере, Patroni и PostgreSQL, сразу работает от postgres. PostgreSQL отказывается запускаться от root, а официальный entrypoint, который сам переключался на postgres через gosu, мы заменили на Patroni.
- ENTRYPOINT — Patroni, а не официальный entrypoint: решать, делать initdb или копировать данные с лидера и кем стать, должен Patroni (по ключу initialize в etcd). Иначе на каждом узле был бы свой initdb и три разных кластера.
- patroni.yml не входит в образ: compose подключает файл с Mac внутрь контейнера (bind mount, :ro). Поэтому после правки конфига образ пересобирать не нужно, достаточно patronictl reload. Но bootstrap.dcs после создания кластера уже не читается, общие настройки меняются через edit-config.

## 3. patroni.yml и первый узел
- namespace — это здание, scope — квартира. В одном здании много квартир, а у каждой квартиры свой хозяин, то есть свой ключ leader. namespace (/lab8/) — общая папка в etcd, как общий проект; scope (patroni_test) — имя кластера внутри неё, как подпроект. Путь ключа: /lab8/patroni_test/leader. Узлы с одинаковым scope считаются одним кластером, поэтому в одном etcd может жить несколько кластеров PostgreSQL, если у них разные scope.
- Порт 8008 — REST API Patroni (не etcd). listen: 0.0.0.0:8008 — где Patroni принимает подключения (на всех интерфейсах контейнера). connect_address: pgnode1:8008 — адрес, который Patroni записывает о себе в etcd, чтобы другие знали, куда обращаться. Отдельно нужен, потому что по 0.0.0.0 прийти нельзя. На 8008 ходят HAProxy (проверки /primary, /replica), patronictl и другие узлы Patroni.
- Писать пароли открыто в patroni.yml небезопасно: файл попадает в git, и пароль окажется в открытом доступе. .env в git не попадает (.gitignore). Docker Compose читает .env сам, потому что файл лежит в папке проекта, и подставляет значение в ${...} в docker-compose.yml: PATRONI_SUPERUSER_PASSWORD: ${PG_SUPERUSER_PASSWORD}. Внутри контейнера появляется переменная окружения PATRONI_SUPERUSER_PASSWORD. Patroni читает все переменные с префиксом PATRONI_ и превращает их в параметры конфига (authentication.superuser.password). Переменная окружения важнее значения в файле. Без префикса PATRONI_ Patroni переменную не заметит.
- bootstrap.dcs — настройки инициализации кластера Patroni, применяются один раз. При первом старте Patroni записал их в etcd, в ключ /lab8/patroni_test/config, и дальше все узлы читают общие настройки оттуда. Поэтому правка bootstrap.dcs в файле ничего не меняет, менять нужно через patronictl edit-config. Так настройки (ttl, loop_wait, параметры PG) гарантированно одинаковы на всех узлах.
- initialize хранит system identifier кластера: это и флаг «кластер создан» (ключ есть — initdb нельзя, только копировать с лидера), и проверка «это наш кластер» (номер сравнивается с данными узла). Создаётся атомарно, поэтому initdb делает только один узел.
- `leader` = имя лидера, ключ на аренде (lease) TTL 30 с. Лидер продлевает её каждые 10 с (loop_wait). Если лидер умер, продлевать некому: ключ истекает не позже чем через 30 с после последнего продления (в 6.2 через 25,7 с после kill), и начинаются выборы. TTL нужен, потому что мёртвый узел не может сообщить, что умер.

## 4. Три узла
- Реплика собирается через pg_basebackup. Patroni на новом узле видит в etcd ключ initialize, значит кластер уже есть и initdb делать не нужно. Он читает ключ leader, подключается к лидеру пользователем репликации (repl_user_pg, разрешён в pg_hba строкой host replication) и копирует его данные. Потом создаёт standby.signal, прописывает primary_conninfo и запускает PG. Дальше узел получает WAL по потоковой репликации.
- TL 2 сразу после бутстрапа: initdb создаёт TL 1, но Patroni запускает PG как реплику и повышает (promote) его только после того, как узел взял ключ leader в etcd. Любой promote открывает новый таймлайн, отсюда 1 → 2. Реплики в этот момент снимали pg_basebackup на TL 1, получили «standby was promoted during online backup», и Patroni повторил копирование. Switchover 25.12 дал TL 3.
- Слоты и wal_keep_size защищают WAL от удаления, пока реплика его не получила. wal_keep_size держит фиксированный объём (256MB) и не знает о репликах: если реплика отстала больше, она ломается («WAL segment has already been removed») и её нужно пересобирать. Слот держит WAL с позиции конкретной реплики (restart_lsn) без лимита, поэтому реплика догонит с любого отставания.
- Опасность слота: если реплика умерла, WAL копится на primary и может заполнить диск. Защита: max_slot_wal_keep_size (на стенде -1, без лимита) и мониторинг pg_replication_slots. Patroni сам создаёт слоты на реплики (у меня pgnode1 и pgnode3 на лидере pgnode2) и удаляет слот пропавшего узла не сразу, а через member_slots_ttl (по умолчанию 30 мин). pgnode1 в 6.2–6.3 был выключен 27 мин, и его слот сохранился.
- INSERT на реплику → cannot execute INSERT in a read-only transaction: это нормально. Реплика в recovery (pg_is_in_recovery() = true), её данные меняет только WAL с primary. Своя запись сломала бы побайтовое совпадение с primary, поэтому реплика доступна только для чтения (hot_standby). В 6.1 ошибка появилась потому, что HAProxy ещё считал pgnode1 primary. Это задержка проверки HAProxy, не ошибка кластера.
- HAProxy определяет роль через REST API Patroni (порт 8008), а не через PG: /primary отвечает 200 только на лидере, /replica отвечает 200 только на здоровой реплике, иначе 503. Бэкенд write проверяет /primary (expect status 200), бэкенд read проверяет /replica. При проверке 27.12 лидер pgnode2: /primary 200, на pgnode1 и pgnode3 /replica 200. Проверки идут раз в inter 3s, статус меняется после rise 2 / fall 3 проверок подряд. Отсюда окно в несколько секунд после switchover (6.1).

## 5. HAProxy
- Переключение лидера делает только Patroni, через etcd. HAProxy лишь решает, куда отправлять запросы. Даже если HAProxy ошибётся, failover не случится. Узел просто ненадолго выпадет из списка write, и клиенты получат ошибку подключения. Неприятно, но данные не пострадают.
- Где хранятся настройки: haproxy.cfg, строка default-server inter 3s fall 3 rise 2 в секциях listen write и listen read. HAProxy раз в inter спрашивает Patroni «ты primary?»: добавляет узел после rise ответов «да» подряд, убирает после fall ответов «нет» подряд.
    - Окно «два primary» в 6.1 (~4,4 с): добавить нового лидера быстрее (rise 2), чем убрать старого (fall 3). Пока оба в write, roundrobin шлёт часть запросов на старый лидер (уже реплику) → read-only transaction. По логу: pgnode2 UP 12:36:50.8, pgnode1 DOWN 12:36:55.2.
    - С fall 2 (fall ≤ rise) старый уходит одновременно с приходом нового, окна почти нет. Цена: узел быстрее выпадает при ложной заминке.
    - fastinter (сейчас его нет) — это интервал проверок, когда ответ узла изменился и HAProxy набирает rise/fall подряд. В обычное время проверки идут по inter. Если не задан, равен inter. Добавляется в default-server бэкенда. Нужен в первую очередь в write, чтобы старый лидер быстрее уходил из списка (с fastinter 1s за 2–5 с вместо 6–9 с). Цена: короткая заминка Patroni быстрее выбивает узел.
    - в listen write нет строки balance, значит действует значение по умолчанию roundrobin. Поэтому в окне 6.1 запросы чередовались между двумя узлами.
- mode tcp: HAProxy не понимает протокол PG и только пересылает байты. Поэтому он не делит запросы на чтение и запись, это делает приложение выбором порта (write 5432 → с Mac 15432, read 5433 → 15433). Роль узла HAProxy узнаёт HTTP-проверкой к Patroni (option httpchk на 8008).
- on-marked-down shutdown-sessions: когда узел помечен DOWN, HAProxy обрывает открытые к нему соединения. Перенести их нельзя: TCP и состояние сессии PG привязаны к узлу. Клиент переподключается сам, и новое соединение идёт на нового primary. Без параметра старые соединения висели бы на старом узле. Важно для «зависшего» узла, при switchover Patroni и так рвёт соединения перезапуском.
- resolvers docker (DNS Docker 127.0.0.11, hold valid 10s): HAProxy регулярно переспрашивает IP узлов по имени. Без этого IP берётся один раз при старте, и после пересоздания контейнера узел остался бы DOWN до перезапуска HAProxy.
- init-addr last,libc,none: как получить IP при старте (последний известный → DNS → «нет IP, но запуститься»). none позволяет HAProxy стартовать, даже если какого-то узла ещё нет, и подхватить его позже.
- Без HAProxy обойтись можно, если все клиенты поддерживают несколько хостов (libpq, JDBC, pgx). Минусы: каждое приложение знает все узлы, «висящий» узел даёт задержку до connect_timeout (обязательно задавать), нет балансировки чтения до PG 16, нет единой картины UP/DOWN, старые клиенты не умеют. Поэтому обычно прокси плюс target_session_attrs как доп. проверка.
- target_session_attrs — настройка клиента (строка подключения приложения, PGTARGETSESSIONATTRS или ~/.pg_service.conf), не сервера. Клиент получает список всех узлов, подключается по очереди и остаётся на том, кто подходит: read-write значит primary. Это та же задача, что у HAProxy (найти primary), только без посредника. Роль проверяется только при подключении.

## 6. Эксперименты

### 6.1 switchover
Работа в трёх окнах терминала, все из папки 8_patroni.

Подготовка (окно 2). Пароль берётся из .env в переменную и на экран не выводится. Потом создаётся таблица для меток времени:
```shell
export PGPASSWORD=$(grep '^PG_SUPERUSER_PASSWORD=' .env | cut -d= -f2)
psql -h 127.0.0.1 -p 15432 -U postgres -c "create table ticks (ts timestamptz default clock_timestamp())"
```

Окно 1, наблюдение за кластером. Таблица ролей обновляется каждую секунду. Запрос идёт через pgnode3, который в переключении не участвует:
```shell
while true; do clear; date +%T; docker exec pgnode3 patronictl list; sleep 1; done
```

Окно 2, нагрузка через HAProxy (write, 15432). Каждые 0,2 с новое подключение и INSERT. Выводится время и IP узла, принявшего запись:
```shell
while true; do
  psql -h 127.0.0.1 -p 15432 -U postgres -qAtc "insert into ticks default values returning ts, inet_server_addr()" 2>&1
  sleep 0.2
done
```

Окно 3, switchover (команда на pgnode1). Интерактивный вариант не сработал: на Primary [pgnode1]: был введён y. Рабочая команда:
```shell
docker exec pgnode1 patronictl switchover --leader pgnode1 --candidate pgnode2 --force
```

После переключения: замер простоя. Окно 2, цикл остановлен (Ctrl+C). Ищем самые большие промежутки между соседними записями:
```shell
psql -h 127.0.0.1 -p 15432 -U postgres -c "
select ts, ts - lag(ts) over (order by ts) as gap
from ticks
where ts > now() - interval '30 minutes'
order by gap desc nulls last
limit 5;"
```

Лог HAProxy (UP/DOWN и «2 active servers»):
```shell
docker logs -t haproxy 2>&1 | grep '2026-12-25T12:3[5-9]'
```

Проверка, что данные на месте (на новом лидере pgnode2):
```shell
docker exec pgnode2 psql -U postgres -qAtc "select min(ts), max(ts), count(*) from ticks"
```
Простой записи ≈ 4,9 с: последний INSERT 12:36:46.108, первый после 12:36:51.028. Patroni ≈ 2 с (остановка старого, передача WAL, promote, ключ leader) + HAProxy ≈ 3 с (rise 2 × inter 3s). Промежуток 1 мин 44 с в 12:34:56–12:36:40 — перезапуск цикла, не простой.
Потерь нет: при плановой остановке PG передаёт репликам весь WAL, Patroni проверяет отставание кандидата. Последняя строка с pgnode1 есть на pgnode2.
Таймлайн: 2 → 3 (promote pgnode2).
Побочный эффект: ~4,4 с в write было 2 UP (fall 3 > rise 2), один INSERT ушёл на старый лидер → read-only transaction. См. раздел 5.
Итог: лидер pgnode2, pgnode1 стал репликой и догнал сам, без pg_rewind: при плановом switchover расхождения нет.

### 6.2 stop vs kill
- `stop` - корректная остановка и Patroni сам удалил ключ, реплики увидят это почти сразу (они подписаны на изменения в etcd) и проведут выборы за пару секунд. При stop старый лидер успевает отдать репликам весь WAL, потерь нет.
    - date +%T; docker stop pgnode2; date +%T — остановка 2 с (SIGTERM → Patroni сделал fast shutdown PG и освободил ключ leader).
    - Простой записи 13,6 с (10:07:26.089 → 10:07:39.653 UTC). Patroni ≈ 1,4 с (shutdown 26.2, promote pgnode1 27.5, TL 3 → 4), остальное — HAProxy.
    - HAProxy: pgnode1 UP в write в 32.7, pgnode2 DOWN только в 39.4 (Layer4 timeout: мёртвый узел не отвечает, каждая проверка ждёт таймаут). Снова окно «2 UP», но один мёртвый. Гипотеза: подключение цикла попало на мёртвый узел и висело, весь цикл ждал его. В логе HAProxy «1 sessions active» на pgnode2 в момент DOWN.
    - Потерь нет: fast shutdown передал весь WAL (End of WAL reached on timeline 3 на pgnode1), последняя строка на новом лидере.
    - Вывод: при штатной остановке failover быстрый, узкое место — обнаружение мёртвого узла в HAProxy.
- `kill` - некорректная остановка и Patroni умирает мгновенно, а ключ остаётся в etcd. При kill последние транзакции могли не успеть уйти на реплики. Репликация асинхронная, и Patroni разрешает повысить реплику с отставанием до maximum_lag_on_failover. 
    - Окно 4: аренда ключа leader (etcdctl lease timetolive). До kill remaining прыгает к 30 каждые ~10 с (loop_wait), после kill продлений нет → remaining(0s) → already expired в 10:38:28.
      ```shell
      L=$(docker exec etcd1 etcdctl get /lab8/patroni_test/leader -w json | python3 -c 'import sys,json; print("%x" % json.load(sys.stdin)["kvs"][0]["lease"])')
      while true; do echo "$(date +%T) leader=$(docker exec etcd1 etcdctl get /lab8/patroni_test/leader --print-value-only) | $(docker exec etcd1 etcdctl lease timetolive $L)"; sleep 1; done
      ```
    - kill 10:38:03.197 (exit 137 = SIGKILL). Простой записи 31,4 с (10:38:03.171 → 10:38:34.598). Из них ~25,7 с ожидание истечения аренды (убитый Patroni не удалил ключ, реплики ждут, пока он жив), promote pgnode2 0,1 с (TL 4 → 5), HAProxy rise 2 5,4 с.
    - HAProxy убрал pgnode1 в 18.8, раньше выборов → «no server available» до 34.5 (окно «0 UP», клиенты получают отказ подключения).
    - Потерь не видно (последняя строка есть на pgnode2), но при kill это не гарантировано: асинхронная репликация, maximum_lag_on_failover 1 МБ.
    - Вывод stop vs kill: при stop Patroni освобождает ключ, и failover занимает секунды. При kill время failover ≈ остаток TTL (до 30 с), потому что реплики узнают о смерти лидера только по истечению аренды. Уменьшить ttl — быстрее failover, но выше риск ложного переключения при короткой заминке лидера или etcd.

### 6.3 pg_rewind
- pg_rewind не догоняет данные, а только убирает расхождение. При некорректной остановке в старом праймери остаются записи, которых нет на новом праймери. После kill pgnode1 нельзя просто подключить репликой: у него может быть WAL после точки развилки, где pgnode2 перешёл на новый таймлайн (по 00000005.history: TL 4 → 5 в 0/4075308). Истории двух узлов расходятся. pg_rewind pgnode1 откатывает до данных, которые есть на новом праймери pgnode2 и дальше узел догоняет репликацией. Это намного быстрее, чем pg_basebackup всей базы. При stop развилки нет: старый лидер отдаёт весь WAL перед выходом. 
- Нужные настройки должны быть в patroni.yml: use_pg_rewind: true, а в .env есть пароль пользователя для rewind. Ещё pg_rewind требует wal_log_hints = on или контрольные суммы страниц. Patroni включает wal_log_hints = on всегда, по умолчанию.
    - Прогноз: понадобится pg_rewind. Подтвердился.
    - docker start pgnode1 → Patroni: doing crash recovery in a single user mode (PG был убит, а pg_rewind требует корректно остановленный кластер) → Local timeline=4 lsn=0/5000028 против истории лидера 4 0/4075308 → running pg_rewind from pgnode2 (rewind_user_pg) → servers diverged at WAL location 0/4075308, rewinding from last common checkpoint 0/406CC60, Done! за 0,5 с → starting as a secondary. Весь возврат ~1 с.
    - Итог: pgnode1 Replica | streaming TL 5, ticks 1249 строк на всех трёх узлах.
    - Почему rewind нужен после kill всегда: crash recovery пишет в WAL свою контрольную точку (0/5000028), уже после развилки. Истории расходятся даже без клиентских транзакций.
    - Проверки: patronictl history (TL 1–4, кто и когда стал лидером), show wal_log_hints = on (без него или без контрольных сумм страниц pg_rewind не работает).

### 6.4 edit-config
- postgresql.conf пишет Patroni, в начале файла: «Do not edit this file manually! It will be overwritten by Patroni!». Общие параметры кластера лежат в etcd, в ключе config: смотреть — patronictl show-config, менять — patronictl edit-config. Реальное значение — только SHOW / pg_settings на каждом узле.
- До опыта: в etcd не было ни work_mem, ни shared_buffers, на всех узлах значения по умолчанию: work_mem 4MB (context user), shared_buffers 16384 × 8kB = 128MB (context postmaster).
- work_mem — без рестарта: `patronictl edit-config --pg work_mem=16MB --force`. Patroni сам сделал reload на всех трёх узлах, одновременно (разница 12 мс), заходить на узлы не нужно. В логе: Changed work_mem from '4MB' to '16MB' → Reloading PostgreSQL configuration → received SIGHUP → parameter "work_mem" changed to "16MB".
- shared_buffers — ожидает перезапуска: после `edit-config --pg shared_buffers=256MB` на всех узлах pending_restart = t, setting ещё 16384 (128MB). В patronictl list появились колонки Pending restart = * и Pending restart reason = shared_buffers: 128MB->256MB.
- `patronictl restart patroni_test --pending --force`: узлы перезапустились последовательно, без switchover и failover, лидер остался pgnode2, TL 5. Порядок — по списку: pgnode1 (реплика) → pgnode2 (лидер) → pgnode3 (реплика), каждый ~1.2 с. Порядок «сначала реплики, потом лидер» команда не соблюла, поэтому безопаснее перезапускать по одному узлу: `patronictl restart patroni_test pgnode1 --pending --force`, лидера последним.
    - Запись через HAProxy (цикл insert в ticks): ошибок нет, только пауза ~2.25 с (10:39:44.24 → 10:39:46.50), IP один — 172.22.0.5. PostgreSQL на лидере был недоступен 1.2 с. Гипотеза: HAProxy не успел пометить лидера упавшим (inter 3s fall 3 = 9 с) и сам повторял подключение. Логов HAProxy нет, не проверено.
    - Итог: shared_buffers 32768 × 8kB = 256MB на всех узлах, pending_restart = f.
- 6.4б — локальный patroni.yml против etcd. Добавила в секцию postgresql: (не bootstrap.dcs) блок parameters: work_mem 32MB и max_connections 60, `patronictl reload patroni_test --force`.
    - work_mem: в etcd 16MB, локально 32MB → на узлах 32MB, а show-config всё равно показывает 16MB.
    - max_connections: в etcd 50, локально 60 → на узлах 50, без pending_restart и без предупреждения в логе. Patroni берёт такие параметры только из etcd, они должны совпадать на всех узлах.
    - Кто главнее: чем ближе к узлу, тем главнее. По умолчанию PostgreSQL < etcd < локальный patroni.yml < ALTER SYSTEM (последнее — по правилам PostgreSQL, не проверяла). Исключение — параметры, которые должны совпадать на всех узлах (max_connections и др.): для них только etcd.
    - Откат: удалила parameters, reload → вернулось 16MB из etcd, а не 4MB по умолчанию. reload узлы применили в разное время: pgnode1 и pgnode3 в 13:01:02, pgnode2 в 13:01:10. Это не порядок «праймери последним», а цикл loop_wait: каждый узел делает reload на своём цикле. Проверять все узлы и выждать loop_wait.
- Вывод: общие параметры — только в etcd, лучше файлом в git и `edit-config --apply`; в локальном patroni.yml — только то, что относится к узлу.

### 6.5 synchronous_mode
- Шаги: 1 — включение, 2 — stop Sync Standby, 3 — kill последней реплики без strict, 4 — strict без реплик.
- При docker stop синхронная реплика ждёт, пока лидер её освободит (в логе: «Waiting for primary to release us from synchronous standby»). Пока ждёт, она продолжает принимать WAL и подтверждать COMMIT. Лидер в ближайшем цикле назначает синхронной другую реплику, и только потом первая отключается, поэтому паузы нет. При docker kill реплика исчезает сразу, и COMMIT ждёт подтверждения от того, кого уже нет, пока лидер не поменяет список в следующем цикле.
- Длина паузы зависит от того, когда наступит следующий цикл лидера: максимум ~loop_wait (10 с) плюс время цикла. В опыте повезло: kill в 59.12, цикл в 01.43, COMMIT висел ~2,2 с.
- При 3 узлах, synchronous_node_count = 1 и strict запись встаёт, если падают любые 2 узла: две реплики (COMMIT ждёт, в списке '*'), лидер + Sync Standby (асинхронную реплику Patroni не повышает), лидер + асинхронная (новый лидер без реплик). Ответ зависит от настроек: synchronous_mode_strict (ждать или писать одному), synchronous_node_count (сколько реплик ждём), synchronous_commit (что именно ждём), тегов nosync / sync_priority (кого можно делать синхронным) и loop_wait (как быстро лидер меняет синхронную реплику).
- Плата за RPO = 0:
    - скорость: каждый COMMIT ждёт сеть до синхронной реплики и её fsync, поэтому синхронную реплику держат рядом;
    - доступность или гарантия: со strict без синхронной реплики запись стоит; без strict запись идёт, но гарантия молча пропадает. При внезапной потере Sync Standby в обоих режимах пауза до loop_wait;
    - железо: для strict нужно минимум 3 узла PostgreSQL. Не для большинства, а чтобы отказ одной реплики не останавливал запись: её место займёт вторая.
- 6.5б — HAProxy отправил INSERT на реплику. В шаге 4 после `docker start pgnode3` одна вставка получила «cannot execute INSERT in a read-only transaction». В логе HAProxy: «write/pgnode3 is UP/READY (resolves again)» — до первой проверки /primary, потом 503 → DOWN.
    - Причина: пока контейнер убит, его имени нет в DNS Docker (в логе `DNS NX status`), и HAProxy выводит сервер из работы. После start имя появляется снова, и HAProxy по умолчанию (`init-state up`) сразу считает сервер UP, ещё до проверки /primary. До первой проверки (до inter 3s) в write два UP-сервера, и часть INSERT уходит на реплику. Это не split brain: реплика запись отвергает, данные не расходятся, клиент получает ошибку.
    - Исправление: `init-state fully-down` в default-server секций write и read. Первая попытка разорвала пару `on-marked-down shutdown-sessions` — поймала проверкой `haproxy -c` во временном контейнере до рестарта.
    - Проверка: kill/start pgnode1 → «write/pgnode1 is DOWN/READY (resolves again)», read/pgnode1 UP только после «Layer7 check passed». В ticks 141 вставка, максимальный разрыв 0,57 с, ошибок нет.
    - Цена: рестарт HAProxy — 4,3 с без записи: все серверы стартуют DOWN, UP после rise 2 × inter 3s.

### 6.6 nofailover
### 6.7 pause
### 6.8 сетевой разрыв
### 6.9 кворум etcd и failsafe_mode
### 6.10 reinit

## 7. Rolling upgrade
-


## Где застряла и как решила
-