# Развёртывание push-релея

## Ресурсы

В каталоге Yandex Cloud `b1g1i6l349o1ekr1eg1t` используется одна функция `malysh-partner-push-relay` (`d4e0u3j5f753tl0i484t`), YDB Serverless с тем же именем (`etnln7bp3g9ai40r2p8d`) и один секрет Lockbox `malysh-partner-push-relay-apns` (`e6q6m4ctn1okosr48dgo`). YDB ограничена 100 RU/s и 1 ГиБ. У таблицы `partner_push_relay` установлен TTL по `expires`, схема находится в [schema.sql](../Server/PartnerPushRelay/schema.sql). Системные ежедневные резервные копии YDB сохраняются семь дней согласно конфигурации базы. Yandex Cloud отклоняет отключение системного расписания.

Сервисный аккаунт `malysh-push-relay-runtime` получает `ydb.editor` на одну базу и `lockbox.payloadViewer` на один секрет. `malysh-push-relay-deploy` получает `functions.editor` на одну функцию и `iam.serviceAccounts.user` на её сервисный аккаунт. Деплой использует федерацию OIDC GitHub Actions и subject `repo:dimensi@11390039/malysh@1445560166:environment:push-relay-production`. Окружение допускает только ветку `main`.

## Конфигурация

В окружении GitHub `push-relay-production` заданы `YC_FUNCTION_ID`, `YC_RUNTIME_SERVICE_ACCOUNT_ID`, `YC_DEPLOY_SERVICE_ACCOUNT_ID`, `YDB_CONNECTION_STRING`, `YC_APNS_LOCKBOX_ID` и `APNS_TEAM_ID`.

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

1. Выберите workflow **Partner push relay**, ветку `main` и оставьте `promote_version` пустым. Workflow запускает Go-проверки, создаёт версию с тегом `candidate` и с IAM проверяет `/health`, набор ключей `/v1/config` и передачу заголовка `X-Malysh-Authorization`. Запросы с пустым событием дают `401` без ключа установки и `400` с синтетическим ключом. Они не обращаются к дневнику. ID версии выводится после проверок.
2. Подтвердите проверку APNs с реальным токеном устройства отдельно для каждой включённой среды. Проверки `/health` и `/v1/config` проверяют готовность хранилища и конфигурацию. Ответ APNs о принятии запроса и фактическое получение на устройстве фиксируйте отдельно.
3. После согласования укажите проверенный ID в `promote_version`. Сценарий сверит ID кандидата, SHA текущей сборки и конфигурацию, включая закреплённые версии ключей APNs в Lockbox. После смены конфигурации создайте и проверьте новый кандидат. Сценарий повторит проверки и переведёт тег `live` на проверенную версию. Первичное включение публичного доступа к функции выполняется отдельно через `yc serverless function allow-unauthenticated-invoke --id "$YC_FUNCTION_ID"`. Проверьте клиентский маршрут `https://functions.yandexcloud.net/<function-id>?tag=live&route=/health`. У функции отключено сохранение логов.

Cloud Functions назначает `$latest` новой версии автоматически. Клиент должен использовать тег `live`. Публичный доступ относится ко всей функции, поэтому после включения любой доступный тег должен указывать на обработчик с теми же проверками авторизации. Одноразовый тестовый обработчик сетевой связности следует удалить до открытия доступа.

Для отката переместите `live` на ранее проверенную версию через `yc serverless function version set-tag <version-id> --tag live`. Для немедленного выключения релея выполните `yc serverless function deny-unauthenticated-invoke --id "$YC_FUNCTION_ID"` и убедитесь, что клиент применяет CloudKit fallback.
