# Подготовка схемы CloudKit

Команды запускаются из корня репозитория на Mac с Xcode и Python 3. Контейнер фиксирован: `iCloud.dev.dimensi.malysh`, Team `YBBAN7R28K`. Они управляют только схемой, не записями и не локальными базами приложения.

```sh
bash Scripts/cloudkit-schema.sh
```

По умолчанию `prepare` экспортирует живые Development и Production, разбирает CKDB, выполняет `cktool validate-schema` для Development и проверяет совместимость с Production. Только после успеха настоящий экспорт атомарно сохраняется в `CloudKit/development.ckdb`. Повторный запуск не перезаписывает файл при изменении только порядка или комментариев. Первый экспорт нужно добавить в Git вручную; выдуманного начального снимка в репозитории нет.

```sh
bash Scripts/cloudkit-schema.sh check
bash Scripts/cloudkit-schema.sh prepare --dry-run
```

Обе команды проверяют **живую Development** относительно живой Production, не импортируют схему и не изменяют версионируемые файлы. Временные экспорты удаляются. Отчёт и семантический diff сохраняются локально в исключённый из Git `Artifacts/CloudKit/report.json`. При неудаче до завершения проверки отчёт имеет статус `incomplete`; это не успешная проверка.

## Инварианты

1. `CloudKit/development.ckdb` — версионируемый эталон. Текущая Core Data-модель и снимок обязаны совпадать; расхождение — ошибка, а не повод молча обновить один из файлов.
2. `prepare` — штатный путь обновления снимка. Ручной `workflow_dispatch` не блокируется устаревшим снимком, чтобы новый снимок можно было подготовить; автоматические гейты Fast CI, еженедельного drift-запуска и релиза при расхождении падают.
3. `import-development` применяет только снимок, прошедший `check-model`; при расхождении модели и снимка импорт не выполняется.
4. Production read-only: deploy только вручную в CloudKit Console, `verify-production` обязателен перед релизом.
5. Индексы: CloudKit ставит `QUERYABLE` и `SORTABLE` всем скалярным полям, строкам ещё `SEARCHABLE`, независимо от `indexed`. Проверка требует опции только для `indexed="YES"`, отсутствие опций у неиндексированных полей не требуется; подробности — в «Проверка модели Core Data».
6. При падении проверки исправляйте модель или снимок по отчёту; не ослабляйте checker, allowlist или unit-тесты ради зелёного CI.

## Проверка модели Core Data

`check-model` работает офлайн, без cktool и сети. Она читает текущую версию из `Resources/Malysh.xcdatamodeld/.xccurrentversion`, разбирает XML `contents` и сравнивает её с версионируемым `CloudKit/development.ckdb`:

```sh
bash Scripts/cloudkit-schema.sh check-model
```

Проверяются record types `CD_<Entity>`, поля `CD_<attribute>` и типы: `String`/`UUID` → `STRING`, `Date` → `TIMESTAMP`, `Binary` → `BYTES`, `Boolean`/`Integer 16/32/64` → `INT64`, `Double`/`Float`/`Decimal` → `DOUBLE`. Неизвестный тип останавливает проверку с ошибкой. Отношения `to-one` попадают в CloudKit как `CD_<relationship>` типа `STRING`; отношения `to-many` в CKDB не экспортируются и не ожидаются.

Системные поля `___*`, `CD_entityName`, `CD_moveReceipt`, `CD_moveReceipt_ckAsset` и любые `CD_*_ckAsset`, а также record types `Users` и `cloudkit.share` исключены явным allowlist. Лишние поля и record types, отсутствующие поля и несовпадение типов считаются ошибкой. Необязательность полей не сравнивается: в текстовой схеме нет такого признака, модель задаёт состав и тип.

Индексы проверяются только для атрибутов с `indexed="YES"`: ожидаются `QUERYABLE` и `SORTABLE`, для строк дополнительно `SEARCHABLE`. Это отклонение от буквального требования issue «неиндексированные — без опций»: `NSPersistentCloudKitContainer` ставит `QUERYABLE SORTABLE` всем скалярным полям, а строкам ещё и `SEARCHABLE`, независимо от `indexed`. Поэтому наличие опций у неиндексированного поля допустимо, а требование их отсутствия давало бы ложные падения на реальном экспорте. Для отношений индексы не проверяются.

Отчёт `Artifacts/CloudKit/report.json` имеет статус `checked`, `compatible`, список `errors` и `next_action`. При ошибке команда завершается ненулевым кодом и не изменяет снимок.

## Дрейф живой Development

`check-development` экспортирует только живую Development и сравнивает её с версионируемым снимком без импорта и без Production:

```sh
bash Scripts/cloudkit-schema.sh check-development
```

Команда нужна для scheduled-проверки дрейфа: если Development изменили в обход снимка, job падает. Отчёт сохраняется в том же `Artifacts/CloudKit/report.json`; при расхождении нужно либо сохранить новый проверенный снимок через `prepare`, либо применить версионируемый снимок через явный `import-development`.

## Запуск через GitHub Actions

Workflow [CloudKit schema tooling](../.github/workflows/cloudkit-schema.yml) не запускается на pull request и push: офлайн-тесты `Scripts/tests` и `check-model` на PR выполняет Fast CI (`Scripts/ci-checks.sh`), а перед релизом — job `schema` в [TestFlight workflow](../.github/workflows/testflight.yml). Еженедельно по расписанию (`0 6 * * 1`) job `test` проверяет модель и офлайн-тесты, а отдельный job `drift` с `CLOUDKIT_MANAGEMENT_TOKEN` выполняет `check-development` и падает при расхождении живой Development со снимком; отчёт загружается artifact'ом. Для живого контейнера используйте GitHub Actions → CloudKit schema tooling → Run workflow: операция `prepare` выбрана по умолчанию, также доступны `check`, `check-development`, `import-development` и `verify-production`. Нужен repository secret `CLOUDKIT_MANAGEMENT_TOKEN`; PR-тесты его не получают. Все ручные операции выполняются последовательно и после успешных тестов.

`prepare` — это путь обновления снимка после изменения модели, поэтому при ручном `workflow_dispatch` строгий `check-model` в job `test` пропускается: иначе новый снимок нельзя было бы подготовить, пока в репозитории лежит старый. По той же причине unit-тест реальной V6-модели скипается при `MALYSH_CLOUDKIT_ALLOW_STALE_SNAPSHOT=1`, который job выставляет только для `workflow_dispatch`. В Fast CI, еженедельном schedule и релизном `testflight.yml` модельный гейт остаётся обязательным. `import-development` по-прежнему выполняет собственный `check-model` и падает при расхождении модели и снимка.

Зарегистрированный workflow можно запустить через CLI с выбранной веткой, содержащей workflow и нужную схему. Для текущей ветки:

```sh
gh workflow run cloudkit-schema.yml --ref dimensi/auto-cloudkit-deploy -f operation=prepare
```

После merge используйте `--ref main`. 5 ноября 2026 GitHub принял ручной запуск `check` из ветки `dimensi/auto-cloudkit-deploy` после регистрации workflow автоматическим PR-запуском: [run 42074947610](https://github.com/dimensi/malysh/actions/runs/42074947610). Сам факт создания run не доказывает успешную проверку контейнера: смотрите результат job. Для запуска настроен repository secret `CLOUDKIT_MANAGEMENT_TOKEN`.

В завершённом run скачайте artifact `cloudkit-schema-<run_id>`; он хранится 7 дней. Отчёт находится в `report.json`. Только **успешный `prepare`** добавляет проверенный снимок `snapshot/development.ckdb`: проверьте успешный результат job, статус отчёта и diff, затем скопируйте этот снимок в `CloudKit/development.ckdb` рабочей копии и добавьте его в Git обычным commit. У `check`, остальных операций и неуспешного `prepare` artifact содержит только отчёт, если он был создан; эти запуски не дают снимок для commit. Workflow сам исходники не публикует. После ручного Deploy Schema Changes в Console выполните:

```sh
gh workflow run cloudkit-schema.yml --ref dimensi/auto-cloudkit-deploy -f operation=verify-production
```

Доступны также `check`, `check-development` и `import-development`. Последний требует отдельного boolean-подтверждения в Run workflow или `-f confirm_development_import=true` в CLI, проходит `check-model` и импортирует только версионируемый снимок выбранного ref в Development. Production во всех операциях остаётся read-only; схема не сбрасывается, записи не изменяются. Отчёт может сохраняться и при ошибке: успех определяйте по результату job и статусу отчёта.

## Если проверка не прошла

- `check-model`: в отчёте указаны отсутствующий или лишний record type, отсутствующее или лишнее поле, несовпадение типа или нехватка опции индекса. Если изменилась модель, выполните DEBUG-подготовку Development, `prepare` через workflow, проверьте artifact и сохраните `snapshot/development.ckdb` в `CloudKit/development.ckdb`. Ручной `workflow_dispatch` с `prepare` не блокируется старым снимком; строгий гейт действует в Fast CI, еженедельном schedule и в релизе. Если снимок верен, исправьте модель.
- `check-development`: живая Development отличается от снимка. Экспортируйте её через `prepare`/`check`, просмотрите diff и либо закоммитьте новый проверенный снимок, либо примените версионируемый снимок через `import-development`.
- `verify-production`: Production не совпадает со снимком. Разверните схему в CloudKit Console → Development → Deploy Schema Changes и повторите `verify-production`.

## Доступ

Создайте Management Token для нужной команды в CloudKit Console и сохраните через скрытый интерактивный ввод:

```sh
xcrun cktool save-token --type management --method keychain
```

Скрипт использует штатную авторизацию cktool: `CLOUDKIT_MANAGEMENT_TOKEN` либо ранее сохранённый токен, включая Keychain. Не передавайте токен в аргументах, не сохраняйте в репозитории и не вставляйте в чат. Скрипт не читает `.env`, не использует `--token` и не печатает вывод subprocess с возможными секретами. При ошибке он указывает операцию; её диагностику смотрите локально через cktool.

5 ноября 2026 проверены Xcode 27.2 (27B52), cktool 1.0.23001 и доступ к Team `YBBAN7R28K`. Живой `check` успешно экспортировал обе среды, выполнил validation и подтвердил семантическое совпадение Development и Production. Отдельная проверка заведомо неверной синтетической схемы завершилась ненулевым кодом validation. Импорт схем, прямой production-import и операции с записями не выполнялись.

## Перенос в Production

После `prepare` просмотрите diff, откройте CloudKit Console → нужный контейнер → Development → Deploy Schema Changes и подтвердите перенос в Production. Затем:

```sh
bash Scripts/cloudkit-schema.sh verify-production
```

Команда повторно экспортирует обе среды и сравнивает Production с версионируемым снимком. Успех означает совпадение схемы, а не доказанную синхронизацию двух устройств. Данные между средами не переносятся.

Импорт или автоматический deploy в Production намеренно отсутствует. Apple описывает импорт CKDB через CLI в sandbox/Development, а promotion в Production — через Console. Аргумент `--environment` в установленном man не доказывает поддержку production-import. См. [cktool](https://developer.apple.com/icloud/ck-tool/), [текстовую схему](https://developer.apple.com/documentation/cloudkit/integrating-a-text-based-schema-into-your-workflow) и [развёртывание контейнера](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema).

## Явный импорт Development

Для восстановления или применения **версионируемого** файла в Development:

```sh
bash Scripts/cloudkit-schema.sh import-development --confirm-import-development --dry-run
bash Scripts/cloudkit-schema.sh import-development --confirm-import-development
```

Импорт требует отдельного флага, validation и совместимости с обеими живыми средами. Перед импортом команда обязательно выполняет `check-model` и останавливается, если модель и снимок расходятся: импортировать можно только проверенный снимок. При совпадении с Development операция пропускается. После изменения Development повторно экспортируется и сверяется с файлом. Reset схемы и операции с записями не вызываются.

## Границы проверки

Локальная проверка запрещает удаление/переименование типов и полей, изменение типа или шифрования, удаление индексов и любые изменения прав существующего типа. Политика индексов и прав намеренно строже допустимого в Apple. Добавление типов, полей, индексов и ролей допускается, если cktool validation успешно.

Парсер понимает DEFINE SCHEMA, CREATE ROLE, RECORD TYPE, quoted identifiers, комментарии, примитивы, LIST, ENCRYPTED, NUMBER PREFERRED AS, индексы и GRANT. Неизвестная конструкция останавливает проверку; обхода нет. Порядок, комментарии и неявные системные поля/роли нормализуются. `prepare`, `check` и `verify-production` проверяют живые среды и не анализируют Core Data модель; соответствие модели и снимка проверяет отдельная офлайн-команда `check-model`. Для новых полей сначала выполните DEBUG-подготовку Development из [CloudKit.md](CloudKit.md), затем `prepare`, сохраните снимок и убедитесь, что `check-model` проходит.

Локальный `Scripts/release.py` перед отправкой ветки, PR, слиянием и тегом запускает `check-model`; при расхождении модели и снимка выпуск останавливается до тега. Сетевой `verify-production` локально не запускается — его выполняет job `schema` в [TestFlight workflow](../.github/workflows/testflight.yml) непосредственно перед подписью и загрузкой для push тега и `workflow_dispatch`. Fast CI выполняет только офлайн `check-model` и не получает секрета. Job `schema` также проверяет release tooling; `build` и резервные `tests`, а затем `release` зависят от него, поэтому при расхождении Production релиз не доходит до `Install temporary signing material` и Fastlane. При уже подтверждённом Fast CI дереве сборка и тесты не запускаются, но `schema` и `validate` всё равно выполняются перед подписью.

Без доступа к Apple можно запустить регрессии на синтетических схемах и моделях:

```sh
python3 -m unittest discover -s Scripts/tests -p 'test_cloudkit*.py'
```
