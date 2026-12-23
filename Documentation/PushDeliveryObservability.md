# Наблюдаемость доставки партнёрских push

Цель — различать потерю до APNs, отказ APNs, отсутствие клиентского подтверждения и изменение состояния Live Activity. Это диагностика, не гарантия доставки или источник состояния дневника. Действующий контракт: [PartnerPushRelay.md](PartnerPushRelay.md).

## Relay и хранилище

- `PUSH_DELIVERY_OBSERVABILITY=1` включает серверное хранение этапов и `/v1/acks`; по умолчанию они выключены. Отключение не стирает уже записанное. Отдельная таблица `partner_push_delivery` в той же YDB, PK `(event_hash, installation_hash, row_id)`. `expires Timestamp`: TTL 48 часов от серверного наблюдения, при чтении обязательно исключать `expires <= now`, поскольку удаление асинхронно.
- Событие, установка и дневник: SHA-256 через существующий Go `digest(environment, lowercase UUID)`; карточка и мутация — тоже дайджесты в пространстве среды. Для отсутствующих ключей — зарезервированные пустые значения; при отказе авторизации заявленный ID не доказывает личность.
- `/v1/devices`, `/v1/events`, `/v1/activities`: `received`, `authorized`, `registered`, `claimed`, `apns`, `activity_token`; `/v1/acks`: `client_ack`. Фиксируем исходы и причины отказа авторизации/регистрации структурно валидных запросов, получателей, причины skip и невозможности end без токена. Skip не равен попытке APNs, регистрация токена не равна receipt.
- Некорректное тело запроса и отсутствующий или синтаксически неверный Bearer не записываются. Целевые межпроцессные лимиты в YDB: два отдельных секундных счётчика на весь relay — 40 строк серверных этапов и 16 строк ack в секунду. Для структурно валидных, но не верифицированных запросов дополнительно действует общий лимит 30 батчей в минуту; повторные строки с тем же ключом в пределах минуты сливаются. Лимиты в памяти процесса не являются глобальными: bash-обработчик запускает новый процесс на вызов. Счётчики ограничивают число строк, а не RU; их проверки сами расходуют RU, и при общей перегрузке диагностика может теряться.
- Способность получателя отправлять ack определяется по непустой версии из регистрации на момент попытки. Версия — часть бизнес-записи регистрации, она может сохраняться до 30 дней; диагностический TTL в 48 часов к этой записи не применяется.
- Серверные этапы пишутся одним `BulkUpsert` в конце запроса вне бизнес-транзакции: максимум 40 строк, таймаут 250 мс. Без фонового хвоста и повторов батча; таймаут, отмена или отказ не меняют бизнес-ответ, отправку APNs и повторы доставки. Пропуск строки не доказывает пропуск действия.
- Серверное и клиентское время — отдельно, UTC Unix ms. Считаем серверные задержки между этапами и отдельно задержки до наблюдения и до приёма ack. Часы устройства и офлайн могут исказить разность, это не точная сетевая задержка.

## Попытка и подтверждение

Новый UUID `apns-id` на каждую фактическую попытку; тот же UUID передаётся как `partnerDeliveryID` в alert и `relayDeliveryID` в content-state. `relayTransition` в content-state передаёт переход `created`, `updated` или `ended`. Принятие — только HTTP `200` от APNs с исходом `accepted`; `200` с исходом `unknown` (например, ответ HTTP/1) не считается принятием. Принятие не равно receipt. Receipt требует совпадения UUID, среды, установки, события и дневника с записанной попыткой. Неизвестный, истёкший или ещё не записанный UUID сам по себе ничего не подтверждает.

`POST /v1/acks {environment,installationID,appVersion,acks:[{eventID,diaryID,stage,transition,observedAt,deliveryID?,activityID?,reason?}]}`: до 16 элементов **одного дневника**, действующий `X-Malysh-Authorization`, собственная активная регистрация в этом дневнике, без `webAuthToken`. Целевая квота в YDB — 60 строк в минуту на установку, включая повторы. На `429` клиент сохраняет батч для следующего запуска. `reason?` допустим только для `activity_ended`/`activity_dismissed`; значение сверяется с allowlist сервера, иначе запрос отклоняется `400`. Поле необязательное: старые клиенты работают как раньше. Старый relay с маршрутом `/v1/acks`, но без поля `reason`, отклоняет такой батч `400`; клиент повторяет тот же батч без `reason`, поэтому receipt и lifecycle-наблюдения не теряются — теряется только причина. Новый relay валидирует allowlist и сохраняет причину.

| Stage | Наблюдение |
| --- | --- |
| `nse`, `app_background`, `app_foreground` | Вызов обработчика, receipt только при совпадении |
| `activity_content` | Content-state с обязательным `deliveryID`, не свидетельство показа |
| `activity_ended`, `activity_dismissed`, `activity_stale` | Локальное состояние ActivityKit, не receipt; у ended/dismissed необязательный `reason` — причина закрытия карточки |
| `fallback_delivered` | Найдено в центре уведомлений или открыто тапом, не доказательство баннера |

Причина закрытия в lifecycle ack — allowlist-код без пользовательских данных. ActivityKit сообщает только итоговое состояние, поэтому приложение различает закрытия так: `finished` — на карточке было end-содержимое (штатный конец события); `removed` — карточка помечена removal/deleted; `external` — ActivityKit ended/dismissed без end-содержимого и без действия приложения (закрытие пользователем или системой; точнее ActivityKit не сообщает). Остальные коды — причины приложения: `summary_expired` (истёк 30-секундный summary), `diary_hidden`, `remote_dismissed`, `dismissed_before`, `tombstone`, `remote_ended`, `event_missing`, `ended_without_event`, `mismatch`, `duplicate`, `system_ended`, `cloud_disabled`, `activities_disabled`, `kind_disabled`, `account_mismatch`, `account_changed`, `unspecified`. `account_changed` означает подтверждённую смену аккаунта: вход с другим Apple ID, выход или `restricted`. Само уведомление `CKAccountChanged` и временные ошибки CloudKit, включая неполный roster при офлайн-проверке, основанием не служат: пока другой аккаунт, выход или ограниченный режим не подтверждены, карточка продолжает жить по обычным правилам.

Очередь App Group привязана к установке и не переносится при смене ключа. Ack живёт в ней 24 часа; просроченные элементы удаляются при обработке очереди, а не отдельным таймером. NSE только пишет, приложение отправляет. Если очередь недоступна или нет подходящего аккаунта/установки, новое наблюдение может не попасть в очередь; отправка требует подтверждённого аккаунта. Ack — best effort: потерянное наблюдение не восстанавливается и не влияет на доставку. Наблюдения, сделанные под прежним аккаунтом, отбрасываются при подтверждённой смене аккаунта и не доотправляются от имени нового: перенос ack между аккаунтами запрещён, relay хранит причины только вместе с установкой и дневником своего аккаунта. Relay записывает ack через YQL `LEFT ONLY JOIN` по полному PK в сериализуемой транзакции (не `BulkUpsert`, таймаут записи 500 мс). У повтора стабильный `row_id`, поэтому сохраняются оба первых времени: наблюдение устройства `observed_at` и первый серверный приём `server_at`. При перегрузке или ошибке записи relay возвращает временную ошибку, чтобы приложение могло повторить отправку. Старые JSON не меняются; новые поля push необязательны при чтении. `404` старого relay не влияет на доставку и не должен вызывать бесконечных повторов.

## Точечное расследование

Вычислите псевдоним локально из среды (`sandbox` или `production`) и UUID события, установки или дневника. Это hex SHA-256 от компактного Go JSON-массива `["sandbox","нижний-регистр-uuid"]`, без завершающего перевода строки. Не передавайте сырые UUID в YDB, чаты или метрики.

```bash
digest_uuid() (
  dir="$(mktemp -d)" || exit
  trap 'rm -rf "$dir"' EXIT
  cat >"$dir/digest.go" <<'GO'
package main

import (
    "crypto/sha256"
    "encoding/json"
    "fmt"
    "os"
    "strings"
)

func main() {
    b, _ := json.Marshal([]string{os.Args[1], strings.ToLower(os.Args[2])})
    fmt.Printf("%x\n", sha256.Sum256(b))
}
GO
  go run "$dir/digest.go" "$1" "$2"
)

event_hash="$(digest_uuid sandbox "$event_uuid")"
```

Сохраните следующий запрос как `investigation.sql` и выполните через настроенный профиль YDB CLI или с явными endpoint, database и параметрами авторизации (см. [runbook](PartnerPushRelayDeployment.md#отчёт-и-ручная-отправка-агрегатов-в-monium)):

```bash
ydb sql -f investigation.sql -p '$environment="sandbox"' \
  -p "\$event_hash=\"$event_hash\"" --format json-unicode
```

Запрос читает один префикс PK без фильтра по этапу. Для истории регистрации установки вычислите `installation_hash` тем же способом, передайте `-p '$event_hash=""' -p "\$installation_hash=\"$installation_hash\""`, добавьте `DECLARE $installation_hash AS Utf8;` и условие `AND installation_hash = $installation_hash AND route = "/v1/devices"` — запрос тогда читает префикс из двух полей PK. Пустой `event_hash` без ограничения по установке для регистрации не используйте.

```sql
DECLARE $environment AS Utf8;
DECLARE $event_hash AS Utf8;

SELECT server_at, observed_at, route, stage, outcome, reason, action, status,
    event_hash, installation_hash, diary_hash, mutation_hash, activity_hash,
    delivery_id, kind, transition, push_type, sender_version, recipient_version, latency_ms
FROM partner_push_delivery
WHERE event_hash = $event_hash AND environment = $environment
    AND expires > CurrentUtcTimestamp()
ORDER BY server_at, installation_hash, row_id;
```

Читайте шкалу слева направо, но сравнивайте серверное время, а не порядок строк при одинаковом timestamp:

| Этап | Что проверять |
| --- | --- |
| `received` → `authorized` | Запрос дошёл до relay; `denied` и `reason` объясняют отказ. Дайджест заявленного UUID в отказе — только поисковый ключ, не подтверждённая личность. |
| `registered` / `activity_token` | Исход регистрации устройства или токена карточки; это не отправка. Для отсутствующего токена на `end` ищите `skip` с `end_without_activity_token`. |
| `claimed` → `apns` | Попытку связывает `delivery_id`; сверьте получателя, тип push, `status`, `outcome` и `reason`. `latency_ms` здесь — время запроса к APNs; `200` с `accepted` не доказывает доставку. |
| `client_ack` | Для receipt найдите `client_ack` с тем же `delivery_id`, получателем (`installation_hash`), `diary_hash` и `transition` в той же истории. Для `alert` допустимы `nse`, `app_background`, `app_foreground`; для `liveactivity` — только `activity_content`, у `update/end` сверяйте известный `activity_hash`. Если строк несколько, берите минимальный `server_at`. Нет совпадения — receipt не наблюдался, причина неизвестна. |
| Lifecycle / fallback | `activity_ended`, `activity_dismissed` и `activity_stale` описывают карточку; `fallback_delivered` — уведомление. Ни одно не подтверждает конкретную попытку. У lifecycle ended/dismissed `reason` разделяет штатный конец (`finished`/`removed`), закрытие приложением (конкретный код) и внешнее закрытие пользователем или системой (`external`); отсутствие `reason` — старый клиент. |

`server_at` позволяет сравнить отметки relay (включая задержку отправки ack приложением). `observed_at` — время наблюдения на устройстве; рассинхронизация часов и офлайн влияют на разницу. Не считайте её сетевой задержкой.

## Агрегированный отчёт

Запустите [observability.sql](../Server/PartnerPushRelay/observability.sql) из корня репозитория:

```bash
ydb sql -f Server/PartnerPushRelay/observability.sql \
  -p '$environment="sandbox"' --format json-unicode
```

Отчёт всегда возвращает одну строку с девятью числовыми полями; истёкшие записи не читаются в агрегаты. Для выкладки, формирования JSON Monium и стартовых порогов см. [runbook](PartnerPushRelayDeployment.md#отчёт-и-ручная-отправка-агрегатов-в-monium).

| Метрика | Окно и смысл |
| --- | --- |
| `apns_410`, `apns_429`, `apns_5xx` | Число ответов APNs за последние 60 мин: неактивный токен, ограничение частоты, серверная ошибка соответственно. |
| `eligible`, `missing_pct`, `ack_p95_ms` | Зрелая когорта: APNs `200` с `outcome=accepted`, непустая `recipient_version`, не `cleanup`, возраст от 15 до 75 мин. Одна попытка — максимум один receipt по правилам выше. `missing_pct` — процент без receipt (**unknown**, не потеря); `ack_p95_ms` — оценка p95 только по совпавшим receipt, от ответа APNs до первого `server_at` ack (отрицательные разности считаются нулём). При `eligible=0` доля и p95 равны нулю-заглушке; при `missing_pct=100` p95 тоже не интерпретируется. |
| `end_without_token` | Число уникальных пар событие/установка с `end_without_activity_token` за 60 мин; skip, не отказ APNs. |
| `suspect_cards` | Уникальные карточки на установках/дневниках: за последние 60 мин есть `end` с APNs `200`, `outcome=accepted`, непустой `recipient_version` и известным `activity_hash`, не `cleanup`. Прошло не менее 15 мин, но нет неистёкшего `activity_ended` или `activity_dismissed` той же карточки. Старые клиенты не сообщают о завершении, а при `cleanup` регистрация уже может быть отозвана. Даже `activity_content` на `end` не доказывает завершение. |
| `fallback_delivered` | Число наблюдений `fallback_delivered`, полученных за 60 мин, не число показанных баннеров и не receipt. |

## Приватность и ограничения Apple

Только allowlist полей и значений: коды этапов и причин, тип события `kind` (`sleep`, `breast`, `bottle`, `diaper` или пусто), безопасный формат версии, время, псевдонимы и случайный ID попытки. Никаких тел, содержимого записей дневника, имён, CloudKit identities, IP, токенов, секретов или сырых ошибок в таблице, метриках или логах. Псевдонимы не анонимны: ограничиваем доступ, очередь исключаем из системных бэкапов, сырые строки не архивируем. TTL не распространяется на копии БД; до включения проверяем системное резервирование отдельно.

Focus, настройки, сводка и состояние ОС влияют на показ; NSE вызывается не всегда и ограничено по времени, фоновые push могут задерживаться, объединяться или отбрасываться, особенно при force-quit. ActivityKit может обновиться без наблюдения приложения. Отсутствие ack не различает эти случаи и потерю. См. Apple: [ответы APNs](https://developer.apple.com/documentation/usernotifications/handling-notification-responses-from-apns), [APNs Metrics](https://developer.apple.com/documentation/usernotifications/viewing-the-status-of-push-notifications-using-metrics-and-apns), [NSE](https://developer.apple.com/documentation/usernotifications/modifying-content-in-newly-delivered-notifications), [фоновые push](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app), [ActivityKit](https://developer.apple.com/documentation/activitykit).

## Почему YDB и куда расти

| Сервис | Роль и ограничение |
| --- | --- |
| YDB Serverless | Выбран: точечный поиск по PK, TTL и батчи без нового сервиса. Запись и аналитика делят ресурсы с бизнес-путём. |
| Cloud Logging | Не нужен как второе хранилище receipt; для новых клиентов закрыт, см. [миграцию](https://yandex.cloud/ru/docs/logging/migration-to-monium). |
| Monitoring / Monium | [Monitoring закрыт с 01.12.2026](https://yandex.cloud/ru/docs/monitoring/pricing). Monium — агрегаты и [алерты](https://yandex.cloud/ru/docs/monium/concepts/alerting/alert), не поиск попыток. [1,5 ₽ за 1000 алерто-часов](https://yandex.cloud/ru/docs/monium/pricing); прочее использование тарифицируется отдельно. |
| DataLens | [Подключается к YDB](https://yandex.cloud/ru/docs/datalens/operations/connection/create-ydb) для дашбордов по агрегатам; не склад и не повод регулярно сканировать горячую таблицу. |
| Object Storage | Пакетное хранение с оплатой места и операций; возможен для обезличенных агрегатов с lifecycle, не для оперативного поиска или архива сырых строк. |
| Data Streams | Платный буфер между записью и аналитикой при росте; не база поиска, требует контроля повторов и срока хранения. |
| Managed ClickHouse / PostgreSQL | ClickHouse — широкие аналитические выборки; PostgreSQL — индексированные разборы и SQL-связи. Оба добавляют стоимость и эксплуатацию кластера, не нужны для первых 48 часов. |

Пример РФ: [24,64 ₽/млн RU](https://yandex.cloud/ru/docs/ydb/pricing/serverless). Серверный [BulkUpsert](https://docs.yandex.cloud/ru/ru/ydb/pricing/ru-special.md#bulk-upsert) — 0,5 RU за KiB, размер **каждой строки** округляется вверх до KiB, затем сумма стоимости батча округляется вверх до целого RU. Для [YQL](https://docs.yandex.cloud/ru/ru/ydb/pricing/ru-yql.md) берётся максимум стоимости I/O и CPU, не сумма. Тариф I/O — 1 RU за операцию чтения и 2 RU за операцию записи; для каждого берётся большее из числа строк и числа блоков. Повтор ack не переписывает запись, но расходует квоту и требует проверок. Оценка: 100 тыс. батчей по четыре строки не больше 1 KiB каждая ≈ 200 тыс. RU; 100 тыс. новых ack при одном чтении и записи на строку и преобладании I/O ≈ 300 тыс. RU. Вместе ≈ 500 тыс. RU или 12,32 ₽ до льгот, без хранения, проверок квот YDB, авторизации, бизнес-операций и отчётов. На пике при 40 серверных строках/сек батчами по четыре и 16 новых ack/сек одна запись диагностики с проверкой PK для ack даст около 68 RU/s до проверок лимитов и основной нагрузки. Маленькие батчи, повторы и отклонённые запросы тоже создают нагрузку; измеряйте фактический расход.

PK начинается с `event_hash`, не со времени или среды. Отчёт делает два полных скана (факты и ack); фильтры окна/TTL ограничивают агрегацию, но не заменяют индекс. Например, при 50 тыс. читаемых строк за проход и преобладании числа строк над числом блоков это порядка 100 тыс. RU по I/O на один отчёт; стоимость будет выше, если преобладает CPU. Предпочитайте точечные запросы и сначала проверьте реальные RU отчёта. [Free tier](https://yandex.cloud/ru/docs/billing/concepts/serverless-free-tier): первые 1 млн RU и 1 ГБ хранения в месяц на платёжный аккаунт. Лимиты общей БД 100 RU/s и 1 GiB не зарезервированы под телеметрию; учитывайте пики и задержку TTL.

Отчёт не содержит ID. Для нагрузки используйте [`api.units.consumed_per_second`](https://yandex.cloud/ru/docs/ydb/metrics). Начинайте с точечных разборов и ручных агрегатов; если бизнес-БД теряет запас, выносите запись, а когда вырастут широкие выборки — поток и агрегаты в отдельный аналитический контур.
