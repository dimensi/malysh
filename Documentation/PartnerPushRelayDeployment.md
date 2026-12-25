# Развёртывание push-релея

## Ресурсы

В каталоге Yandex Cloud `b1g1i6l349o1ekr1eg1t` используется одна функция `malysh-partner-push-relay` (`d4e0u3j5f753tl0i484t`), YDB Serverless с тем же именем (`etnln7bp3g9ai40r2p8d`) и один секрет Lockbox `malysh-partner-push-relay-apns` (`e6q6m4ctn1okosr48dgo`). YDB ограничена 100 RU/s и 1 ГиБ. У таблицы `partner_push_relay` установлен TTL по `expires`, схема находится в [schema.sql](../Server/PartnerPushRelay/schema.sql). Системные ежедневные резервные копии YDB сохраняются семь дней согласно конфигурации базы. Yandex Cloud отклоняет отключение системного расписания.

Сервисный аккаунт `malysh-push-relay-runtime` получает `ydb.editor` на одну базу и `lockbox.payloadViewer` на один секрет. `malysh-push-relay-deploy` получает `functions.editor` на одну функцию, `iam.serviceAccounts.user` на её сервисный аккаунт и полный доступ к бакету деплоя (`PERMISSION_FULL_CONTROL` в S3-гранте на аккаунт): скрипт загружает туда ZIP кандидата, а создание версии читает пакет из бакета от имени того же аккаунта. Грант выдаётся один раз:

```sh
yc storage bucket update --name malysh-relay-deploy \
  --grants 'grant-type=grant-type-account,grantee-id=<YC_DEPLOY_SERVICE_ACCOUNT_ID>,permission=permission-full-control'
```

Деплой использует федерацию OIDC GitHub Actions и subject `repo:dimensi@11390039/malysh@1445560166:environment:push-relay-production`. Окружение допускает только ветку `main`.

## Конфигурация

В окружении GitHub `push-relay-production` заданы `YC_FUNCTION_ID`, `YC_RUNTIME_SERVICE_ACCOUNT_ID`, `YC_DEPLOY_SERVICE_ACCOUNT_ID`, `YC_DEPLOY_BUCKET` (бакет Object Storage для ZIP-пакетов версий, например `malysh-relay-deploy-20261208`), `YDB_CONNECTION_STRING`, `YC_APNS_LOCKBOX_ID` и `APNS_TEAM_ID`.

Среды sandbox и production включаются независимо. Для каждой укажите в GitHub Environment переменные `APNS_<ENV>_KEY_ID` и `APNS_<ENV>_SECRET_VERSION_ID` и секрет `CLOUDKIT_<ENV>_API_TOKEN`, где `<ENV>` принимает значение `SANDBOX` или `PRODUCTION`. GitHub маскирует токен CloudKit API в выводе workflow. Токен доступен клиенту через `/v1/config`. Создайте отдельный APNs-ключ для каждой среды и привяжите его к topic приложения этой среды. Для sandbox используйте topic `dev.dimensi.malysh.dev`, для production нужен `dev.dimensi.malysh`. Загружайте .p8 непосредственно в Lockbox с именем поля `APNS_SANDBOX_PRIVATE_KEY` или `APNS_PRODUCTION_PRIVATE_KEY`. Версию закрепляйте явно. При ротации создайте новую версию нужной среды и меняйте только её ID в GitHub.

Пример импорта ключа sandbox с локального файла:

```sh
jq -n --rawfile key "$APNS_P8_PATH" '[{key:"APNS_SANDBOX_PRIVATE_KEY",text_value:$key}]' |
  yc lockbox secret add-version --id "$YC_APNS_LOCKBOX_ID" --payload -
```

Держите production-переменные пустыми до проверки sandbox. Сценарий деплоя отклоняет неполную конфигурацию среды.

## Проверка и выкладка

При подготовке новой базы примените схему один раз с учётной записью, имеющей доступ к DDL. Для существующей базы сценарий безопасен при повторе.

```sh
(
  umask 077
  token_file="$(mktemp)"
  trap 'rm -f "$token_file"' EXIT
  yc iam create-token > "$token_file"
  ydb --endpoint "${YDB_CONNECTION_STRING%%'/?database='*}" \
    --database "${YDB_CONNECTION_STRING#*'/?database='}" --token-file "$token_file" \
    sql -f Server/PartnerPushRelay/schema.sql
)
```

1. До запуска workflow выполните условия раздела [«Защита жизненного цикла и откат»](#защита-жизненного-цикла-и-откат), в том числе для уже публичной функции. Затем выберите workflow **Partner push relay**, ветку `main` и оставьте `promote_version` пустым. Workflow запускает Go-проверки и кросс-сборку статического linux/amd64-бинарника, создаёт через Object Storage версию `bash-2204` с тегом `candidate` (Go-builder не используется: причина и замеры — в [YandexFunctionsBuild.md](YandexFunctionsBuild.md)) и с IAM проверяет `/health`, набор ключей `/v1/config` и передачу заголовка `X-Malysh-Authorization`. Запросы с пустым событием дают `401` без ключа установки и `400` с синтетическим ключом. Они не обращаются к дневнику. ID версии выводится после проверок.
2. Подтвердите проверку APNs с реальным токеном устройства отдельно для каждой включённой среды. Перед выпуском клиента, отправляющего `alertLanguage`, обе используемые среды релея должны поддерживать это поле. Проверки `/health` и `/v1/config` проверяют готовность хранилища и конфигурацию. Ответ APNs о принятии запроса и фактическое получение на устройстве фиксируйте отдельно.
3. После согласования укажите проверенный ID в `promote_version`. Сценарий сверит ID кандидата, SHA текущей сборки и конфигурацию, включая закреплённые версии ключей APNs в Lockbox. После смены конфигурации создайте и проверьте новый кандидат. Сценарий повторит проверки и переведёт тег `live` на проверенную версию. Первичное включение публичного доступа к функции выполняется отдельно через `yc serverless function allow-unauthenticated-invoke --id "$YC_FUNCTION_ID"`. Проверьте клиентский маршрут `https://functions.yandexcloud.net/<function-id>?tag=live&route=/health`. У функции отключено сохранение логов.

Cloud Functions назначает `$latest` новой версии автоматически. Клиент должен использовать тег `live`. Публичный доступ относится ко всей функции, поэтому после включения любой доступный тег должен указывать на обработчик с теми же проверками авторизации. Одноразовый тестовый обработчик сетевой связности следует удалить до открытия доступа.

Для отката переместите `live` на ранее проверенную версию через `yc serverless function version set-tag <version-id> --tag live` только если она совместима с текущим протоколом регистрации, понимает `localizedAlertsV1` и удовлетворяет всем условиям [защиты жизненного цикла](#защита-жизненного-цикла-и-откат), включая остальные публичные теги. После выпуска клиента с `localizedAlertsV1: true` откат на прежний relay без поддержки поля недопустим: он отвечает `400` на регистрацию, worker повторяет запрос, а прежние настройки устройства, включая отключённые виды уведомлений, могут остаться действующими. Если совместимой версии нет, используйте `deny-unauthenticated-invoke` для немедленного выключения релея и подготовьте совместимый патч; убедитесь, что клиент применяет CloudKit fallback.

### Защита жизненного цикла и откат

До выпуска клиента проверьте и выложите совместимый relay: legacy-отзыв и `unregister` без точной цели не должны менять состояние; версия с новым протоколом различает применённый и устаревший отзыв, адресует конкретную семью и поколение регистрации и идемпотентно обрабатывает повтор. Проверьте старые и новые запросы против одного кандидата, включая одинаковый UUID дневника в разных зонах, потерю ответа и повтор после новой регистрации. Одно совпадение UUID не доказывает совпадения семьи. Отдельно проверьте отключение доступа и доставку на тестовых устройствах; локальные Go-тесты не подтверждают YDB, APNs или CloudKit.

Подтверждённое окончательное удаление хранит непросрочиваемый tombstone: в существующей таблице его `expires` равен `NULL`, и TTL его не удаляет. Это дайджест целевой семьи без открытых идентификаторов; учитывайте рост таких строк в лимите YDB и системных семидневных резервных копиях. Проверка кандидата должна подтверждать чтение и сохранение такой строки в YDB, а не только поведение памяти в тестах.

После включения этой защиты **ни `live`, ни другой публично доступный тег не должны указывать на бинарник**, который не распознаёт непросрочиваемые tombstone, позволяет устаревший отзыв или удаляет регистрацию только по UUID. До публичного включения отдельно проверьте все достижимые версии, включая `candidate` и автоматически меняющийся `$latest`. Если функция уже публична, до создания кандидата исключите окно доступности небезопасной версии: не откладывайте проверку до переключения `live`; при неопределённости остановите выкладку. Не включайте и не возобновляйте публичный вызов, пока все условия не подтверждены. Откат клиента допустим только при сохранении серверной защиты; обратная совместимость локальных миграций старого клиента не гарантируется. Для отката сервера выбирайте только версию, на которой отдельно подтверждены все эти свойства. Если такой версии нет, штатно отключите публичный вызов и подготовьте совместимый патч; не возвращайте уязвимую версию. Эти шаги описывают будущую согласованную выкладку и не являются разрешением выполнять её; фактическая проверка публичных версий в рамках этого PR не проводилась.

## Наблюдаемость доставки

Ручной порядок для согласованной выкладки, не отчёт о её выполнении. См. [контракт наблюдаемости и точечное расследование](PushDeliveryObservability.md).

1. До флага примените [schema.sql](../Server/PartnerPushRelay/schema.sql) командой DDL выше. Проверьте таблицу `partner_push_delivery`, ключ `(event_hash, installation_hash, row_id)` и TTL по `expires`; 48 часов отсчитываются от серверного наблюдения, отчёт исключает истёкшие строки до их физического удаления.
2. До включения обновите [App Privacy](PartnerPushRelay.md#app-privacy-для-версии-с-relay) в App Store Connect. Убедитесь, что сохранение логов функции выключено. TTL не стирает записи из системных ежедневных резервных копий YDB (7 дней, расписание не отключается); согласуйте это хранение и не создавайте отдельных копий или выгрузок сырых строк. Проверьте запас общей БД на фоне обычной доставки: 100 RU/s и 1 ГиБ, включая основную таблицу.
3. Зафиксируйте ID текущего `live`. В GitHub → Settings → Environments → `push-relay-production` добавьте переменную `PUSH_DELIVERY_OBSERVABILITY=1`. Соберите `candidate` без `promote_version`, проверьте health/config и выключенное логирование. Только после отдельного согласования проверьте на двух физических iPhone с разными Apple ID в одном тестовом дневнике: alert и `start → update → end`, соответствие APNs `200` с `accepted` и клиентских receipt, отсутствие receipt для локального изменения состояния, fallback. Для `?tag=candidate` используйте согласованные тестовые сборки, отдельные установки Sandbox и тестовый дневник; не переключайте `live` и не переводите существующие рабочие установки между тегами: при смене URL `PartnerPushWorker.installation` отзывает установку на прежнем endpoint, а БД у тегов общая. Раздельно записывайте ответ APNs, receipt и видимый результат на устройстве.
4. Только после успешной проверки и согласования переведите `live` через `promote_version=<ID кандидата>`. Для отката наблюдаемости верните `live` на ранее проверенную версию без флага командой `set-tag` выше, только если она понимает `localizedAlertsV1` и выполняет все условия [защиты жизненного цикла](#защита-жизненного-цикла-и-откат); после выпуска новых клиентов совместимость обязательна. Уберите переменную (или задайте `0`) для следующих кандидатов. Изменение переменной не меняет уже созданную версию. Не удаляйте таблицу при откате; строки истекут по TTL.

### Отчёт и ручная отправка агрегатов в Monium

[Monitoring закрыт с 01.12.2026](https://yandex.cloud/ru/docs/monitoring/pricing). Для Monium используйте [запись custom metrics](https://yandex.cloud/ru/docs/monium/operations/metric/add) и отдельную учётную запись с ролью [`monium.metrics.writer`](https://yandex.cloud/ru/docs/monium/security) только в каталоге метрик. Чтение YDB делегируйте отдельно, только для диагностического отчёта. Для [DataLens → YDB](https://yandex.cloud/ru/docs/datalens/operations/connection/create-ydb) выдавайте доступ только к отдельному набору агрегатов; не подключайте DataLens к основной таблице `partner_push_relay` с секретами или к сырым строкам доставки.

[observability.sql](../Server/PartnerPushRelay/observability.sql) возвращает одну строку JSON с числовыми агрегатами для выбранной среды. `eligible` — попытки с APNs `200`, исходом `accepted`, непустой версией получателя и возрастом 15–75 минут, кроме `cleanup`. `missing_pct` — доля без сопоставленного receipt (**unknown**, не потеря); `ack_p95_ms` — от ответа APNs до первого серверного receipt, включая задержку выгрузки ack. Остальные метрики используют окно 60 минут; `suspect_cards` учитывает только `end` по тем же правилам принятия, версии и `cleanup` и даёт 15 минут на наблюдение завершения. См. [окна и интерпретацию](PushDeliveryObservability.md#агрегированный-отчёт).

Пример только для ручного выполнения после согласования, ничего не отправлено. Нужны YDB CLI, `jq`, `curl`, `YDB_CONNECTION_STRING`, `MONIUM_FOLDER_ID` и защищённые файлы с короткоживущими токенами (`YDB_TOKEN_FILE`, `MONIUM_TOKEN_FILE`, права `0600`). Не включайте трассировку shell. Сначала выполните только YQL и проверьте нагрузку; отправку рассматривайте отдельно.

```bash
(
  set -euo pipefail
  environment=sandbox
  report="$(ydb --endpoint "${YDB_CONNECTION_STRING%%'/?database='*}" \
    --database "${YDB_CONNECTION_STRING#*'/?database='}" \
    --token-file "$YDB_TOKEN_FILE" sql \
    -f Server/PartnerPushRelay/observability.sql \
    -p "\$environment=\"$environment\"" --format json-unicode)"

  payload="$(jq -ces --arg environment "$environment" '
    if length != 1 then error("expected one report row") else .[0] end
    | . as $report
    | {metrics: [
        ["apns_410","apns_429","apns_5xx","eligible","missing_pct","ack_p95_ms",
         "end_without_token","suspect_cards","fallback_delivered"][] as $name
        | $report[$name] as $value
        | if ($value | type) != "number" then error("not numeric: " + $name)
          else {name: ("partner_push_" + $name), labels: {environment: $environment}, value: $value}
          end
      ]}
  ' <<< "$report")"

  printf 'header = "Authorization: Bearer %s"\n' "$(cat "$MONIUM_TOKEN_FILE")" |
    curl --config - --fail-with-body --silent --show-error \
      --header 'Content-Type: application/json' --data-binary "$payload" \
      "https://monitoring.api.cloud.yandex.net/monitoring/v2/data/write?folderId=${MONIUM_FOLDER_ID}&service=custom" |
    jq -e 'if (.writtenMetricsCount | tonumber) == 9 then . else error("expected writtenMetricsCount = 9") end'
)
```

Для production поменяйте `environment=sandbox` на `environment=production`: переменная задаёт и фильтр YQL, и метку Monium. Другие поля отчёта не отправляются. После согласованной отправки проверьте в ответе Monium `writtenMetricsCount = 9`; успешного HTTP-статуса недостаточно. Перед регулярным использованием сравните пики [`api.units.consumed_per_second` и `resources.storage.used_bytes`](https://yandex.cloud/ru/docs/ydb/metrics) до/во время отчёта и проверьте RU самого запроса. Не запускать чаще раза в 15 минут на среду и только при небольшой БД и подтверждённом запасе; при росте RU/троттлинге не продолжать регулярные чтения. Этот пример не создаёт расписание.

### Дашборд и алерты

1. В Monium откройте каталог метрик → «Дашборды» → «Создать», добавьте графики с `service=custom`, префиксом `partner_push_` и фильтром `environment`. Разделите sandbox/production. Покажите `eligible` рядом с `missing_pct`, отдельно `ack_p95_ms`, коды APNs, `end_without_token`, `suspect_cards` и `fallback_delivered`. Рядом добавьте графики RU/s и занятого места YDB. Не суммируйте точки соседних часовых окон: они перекрываются. При `eligible=0` долю и p95 не интерпретируйте; при 100% unknown выборки receipt для p95 нет.
2. Через [Алерты → Создать алерт](https://yandex.cloud/ru/docs/monium/operations/alert/create-alert) выберите production и канал уведомлений ответственных. Стартовые пороги: `apns_410 >= 5` (проверить регистрации и инвалидирование токенов), `apns_429 >= 3` или `apns_5xx >= 5` за окно отчёта; `missing_pct > 30` при `eligible >= 20`; `ack_p95_ms > 120000` при `eligible >= 20` и `missing_pct < 100`; `end_without_token >= 3` или `suspect_cards >= 3` — сигнал на разбор, не доказательство сбоя. Для сигналов отчёта требуйте две последовательные точки. Fallback сначала наблюдайте на графике. Для YDB предупредите при `>80 RU/s` за 5 минут или `>80%` от 1 ГиБ занятого места.
3. Пока публикация ручная, **no-data** означает отсутствие отчёта, не нулевую метрику и не потерю доставки; не отправляйте по нему боевые уведомления о push. Если позднее будет согласована регулярная публикация раз в 15 минут, заведите отдельный сигнал «отчёт отсутствует >30 минут». Проверьте правила, единицы и канал уведомлений до включения оповещений.

## Поэтапный выпуск в Production

Порядок ниже обязателен. Production-функция и подпись расширения проверяются до включения URL в клиенте; публичный invoke открывается только для проверенной версии с тегом `live`.

### 1. Подпись расширения до слияния PR

В Apple Developer для команды `YBBAN7R28K` зарегистрируйте explicit App ID `dev.dimensi.malysh.partner-notifications` и назначьте ему App Group `group.dev.dimensi.malysh`. Создайте App Store distribution profile для этого App ID с тем же сертификатом Apple Distribution, который уже используется в `IOS_DISTRIBUTION_P12_BASE64`. Профиль не должен содержать устройства или `get-task-allow`; App Group должна входить в его entitlements. Base64 профиля сохраните в repository secret `IOS_PARTNER_NOTIFICATION_PROVISIONING_PROFILE_BASE64`.

`Scripts/ci-signing.sh setup` проверяет bundle ID, команду, App Group, срок действия, отсутствие устройств и production-среду iCloud/APNs, если они присутствуют. Пустой секрет останавливает job с сообщением `Missing required environment variable: IOS_PARTNER_NOTIFICATION_PROVISIONING_PROFILE_BASE64` до создания временной связки ключей. Не сливайте PR и не запускайте выпуск, пока этот секрет отсутствует: иначе следующий TestFlight упадёт на подписи.

### 2. Production APNs и CloudKit

Создайте отдельный production APNs-ключ, сохраните его Key ID и Team ID `YBBAN7R28K`. Добавьте `.p8` новой версией Lockbox-секрета `malysh-partner-push-relay-apns` (`e6q6m4ctn1okosr48dgo`) с полем `APNS_PRODUCTION_PRIVATE_KEY` и зафиксируйте ID версии. Sandbox-версию не меняйте.

В GitHub Environment `push-relay-production` задайте:

| Тип | Имя | Значение |
| --- | --- | --- |
| Variable | `APNS_PRODUCTION_KEY_ID` | Key ID production-ключа |
| Variable | `APNS_PRODUCTION_SECRET_VERSION_ID` | ID версии Lockbox с production-ключом |
| Secret | `CLOUDKIT_PRODUCTION_API_TOKEN` | API token контейнера `iCloud.dev.dimensi.malysh` для Production |

CloudKit API token создаётся в CloudKit Console для Production. Он передаётся клиентам через `/v1/config` и сам по себе не даёт доступа к личным данным; не пишите его в логи, issue или документацию. Production-схему не импортируйте и не сбрасывайте: изменения выполняются только вручную через Console, а релизный CI отдельно запускает `verify-production`.

Сценарий деплоя отклоняет неполную конфигурацию среды. Пока production-переменные пусты, функция остаётся sandbox-only.

### 3. Кандидат и проверка

Слейте PR в `main` только после шага 1. Затем запустите workflow **Partner push relay** из `main`, оставив `promote_version` пустым. Workflow соберёт версию с тегом `candidate` и проверит `/health`, набор ключей `/v1/config` и передачу `X-Malysh-Authorization` (401 без ключа, 400 с синтетическим ключом).

До promotion отдельно подтвердите:

- `/health` отвечает `200`, а `/v1/config` содержит ровно настроенные среды;
- production APNs принял запрос с реальным токеном устройства, и уведомление фактически появилось;
- в версии нет сохранения логов, а `YDB_CONNECTION_STRING` указывает на согласованную рабочую базу релея.

После проверки запустите workflow повторно с `promote_version=<ID кандидата>`. Сценарий сверит ID, SHA текущей сборки и fingerprint конфигурации, затем переведёт тег `live` на эту версию. Только после этого выполните:

```sh
yc serverless function allow-unauthenticated-invoke --id "$YC_FUNCTION_ID"
curl --fail 'https://functions.yandexcloud.net/<function-id>?tag=live&route=/health'
```

Публичный доступ относится ко всей функции, поэтому все доступные теги должны указывать на обработчик с теми же проверками авторизации. Убедитесь, что временные тестовые версии и теги удалены.

### 4. Включение клиента и выпуск

Задайте repository variable `MALYSH_PARTNER_RELAY_URL` (не environment variable, потому что TestFlight workflow не использует environment) равной `https://functions.yandexcloud.net/<function-id>?tag=live`. Пока переменная пуста, `MalyshPartnerRelayURL` в Info.plist пустой и `PartnerPushConfiguration.current` равен `nil`: клиент релея не создаёт worker, регистрацию или Live Activity, а локальные уведомления и CloudKit-синхронизация работают как раньше.

Выпустите следующую версию после `1.18.1` командой `bash Scripts/release.sh vX.Y.Z` из чистого worktree. Релизный CI переиспользует успешный Fast CI по Git Tree SHA (при несовпадении выполняет резервный Fast CI для точного коммита), проверяет статические проверки, tooling и Production-схему, подписывает приложение, виджет, расширение и часы, затем загружает сборку. Успех workflow подтверждает запуск и доступность сборки в TestFlight, но не заменяет проверку на двух физических iPhone.

В версии с ADP-совместимым ростером владелец дневника должен установить новую сборку первым: его iPhone публикует принятый состав семьи в `POST /v1/devices`. Гость может остаться на прежней сборке и использовать сохранённый ростер; для проверки лучше обновить оба iPhone. Настройки iCloud и Advanced Data Protection менять не нужно. Сначала разверните релей из `main` и убедитесь, что тег `live` принимает поле `roster`: прежний релей отклоняет неизвестное поле (400), потому что декодирует тело со строгой проверкой ключей. Клиент с ростером выпускайте только после этого подтверждения.

Поле `actorRole` в `/v1/events` требует того же порядка: сначала разверните релей с поддержкой роли и убедитесь, что тег `live` принимает событие с `actorRole`, и только затем выпускайте сборку, отправляющую роль при каждом сохранении записи. Прежний релей так же отклонит неизвестное поле с 400, а мутации без роли (например, удаление) продолжат работать, потому что клиент опускает пустое поле.

Поле `excludedFromReminders` в `/v1/events` — признак кормления «Не учитывать для напоминаний», только для `bottle` и `breast` — требует того же порядка. Сначала переведите на `live` кандидата из `main` с поддержкой поля и сверьте `x-function-version-id` ответа `?tag=live&route=/health` с ID переведённого кандидата, как это делает сценарий для кандидата: запрос с пустым событием даёт `400` и на прежнем релее, поэтому сам по себе поле не подтверждает. Сборку с переключателем выпускайте только после этого. После установки сборки на оба iPhone запишите бутылочку с включённым переключателем и проверьте на втором iPhone: пришёл alert relay, а не обычное локальное уведомление после импорта CloudKit, запись появилась в дневнике, а интервал на «Сегодня» остался на предыдущем учтённом кормлении. Прежний релей отвечает `400` на неизвестное поле, приложение отбрасывает такую мутацию, и запись доезжает только импортом CloudKit.

### 5. Проверка на двух iPhone

Используйте два iPhone с разными Apple ID в одном общем дневнике, в том числе с включённым **Advanced Data Protection** хотя бы на одном аккаунте. Проверьте по матрице: закрытое и смахнутое приложение, Low Power, VPN, alert, Live Activity `start → update → end`, отключение видов и скрытие текста, отзыв доступа, повтор события, недоступный relay с локальным fallback. Для ADP отдельно убедитесь, что регистрация владельца и гостя не возвращает `403 private db access disabled for this account`, что гость получает push по сохранённому ростеру и что после прекращения общего доступа или удаления дневника владелец публикует ростер только с собой, а гость перестаёт получать новые push. Настройки Apple ID и iCloud при этом не меняются. Зафиксируйте, что APNs принял запрос, уведомление появилось и запись открылась. До этого подтверждения не включайте релей для внешних пользователей и не публикуйте описание функции как доступной всем.

### 6. Откат

- Немедленно выключить доставку: `yc serverless function deny-unauthenticated-invoke --id "$YC_FUNCTION_ID"`. Уже установленные сборки продолжат работать с CloudKit и локальными уведомлениями; запросы к relay будут недоступны.
- Вернуть проверенную версию: `yc serverless function version set-tag <previous-version-id> --tag live` — только версию, совместимую с текущим протоколом регистрации и понимающую `localizedAlertsV1` и `alertLanguage`. После выпуска клиента с `alertLanguage` прежний relay без поддержки поля отвечает `400` на регистрацию, поэтому такой откат недопустим. Если предыдущей совместимой production-версии ещё нет, ограничьтесь запретом публичного invoke и подготовьте совместимый патч.
- Для новых сборок очистите `MALYSH_PARTNER_RELAY_URL` и выпустите патч. Сборка без URL при запуске отзывает сохранённую регистрацию по запомненному endpoint и очищает локальное состояние; если сервер уже недоступен, повтор произойдёт при следующем запуске. Установленные сборки сохранят URL, поэтому серверный `deny-unauthenticated-invoke` остаётся основным быстрым откатом.
- При компрометации APNs-ключа добавьте новую версию Lockbox, обновите `APNS_PRODUCTION_SECRET_VERSION_ID`, соберите и проверьте нового кандидата, затем переведите `live`.
- Не выполняйте production-import, reset или удаление записей CloudKit при откате. Доступ и история дневника остаются в CloudKit.
