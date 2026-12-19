# TestFlight по тегу версии

Workflow `.github/workflows/testflight.yml` предназначен для репозитория `dimensi/malysh`. Обычный выпуск запускается при отправке тега вида `vX.Y.Z`, например `v1.2.3`. Существующий тег можно запустить вручную через workflow из ветки `main`. Перед установкой материалов подписи workflow проверяет формат тега, совпадение выбранного коммита с тегом, наличие коммита в истории `origin/main` и — главное для скорости — наличие успешного Fast CI для идентичного Git Tree SHA. Pull request не запускает TestFlight: обычные проверки PR выполняет Fast CI, полный набор доступен вручную через Full Regression. Обычный push ветки не запускает загрузку.

## Fast CI, Full Regression и переиспользование Tree SHA

Три режима проверок и их состав описаны в [TestMatrix.md](TestMatrix.md#режимы-проверок). Fast CI (`.github/workflows/fast-ci.yml`) запускается на каждом pull request в `main` без path filters: job `Classify changes` определяет, что изменены только `*.md` или `Documentation/**`, и тогда дорогие job (`Static checks`, `Build test products`, `Fast tests`) пропускаются; job `Validated tree` всё равно завершается успешно, чтобы обязательные checks не оставались Pending, но артефакт не публикует. Обычный PR проходит статические проверки и tooling (`Scripts/ci-checks.sh`: SwiftFormat 0.64.6, SwiftLint 0.65.1, Python `Scripts/tests`, CloudKit `check-model`, `fastlane lanes`, Ruby-тесты), одну сборку тестовых продуктов, все 266 unit/integration с существующими условными пропусками и пять критических UI-методов в двух шардах `core`/`timers`. Новый коммит в том же PR отменяет устаревший прогон; push в `main` Fast CI не запускает.

После успеха всех обязательных проверок job `Validated tree` пишет `validated-tree.txt` с единственным Tree SHA checkout, на котором реально выполнялись сборка и тесты (`python3 Scripts/validated_tree.py write`), и публикует его как артефакт `validated-tree-<run_id>-<attempt>` (хранение 30 дней). Для PR это синтетический merge-коммит GitHub Actions, поэтому Tree SHA вычисляется из фактически проверенного checkout. При падении любой обязательной проверки, отмене или документационном прогоне без реальных тестов артефакт не создаётся.

Перед подписанием job `Validate Fast CI for tree` в `testflight.yml`:

1. Определяет commit и Tree SHA релизного коммита из checkout тега: `git rev-parse 'HEAD^{tree}'`.
2. Через GitHub API находит PR, связанный с squash-коммитом (`commits/{commit}/pulls`), и требует единственный merged PR из `main` этого же репозитория с тем же `merge_commit_sha` и head из этого репозитория.
3. Сравнивает конфигурацию Fast CI (`.github/workflows/fast-ci.yml`, `Scripts/`, `.swiftformat`, `.swiftlint.yml`, `Gemfile`, `Gemfile.lock`) в релизном дереве с base-коммитом связанного PR. Если PR менял конфигурацию проверок или base недоступен, результат не переиспользуется.
4. Находит успешный запуск именно канонического `.github/workflows/fast-ci.yml` (совпадают `workflow_id`, path, name, event `pull_request`, repository/head_repository, head SHA/branch PR). Неуспешные, отменённые и чужие запуски не подходят.
5. Через API проверяет, что все обязательные job запуска (`Classify changes`, `Static checks`, `Build test products`, `Fast tests (core)`, `Fast tests (timers)`, `Validated tree`) завершились успешно, а не были skipped.
6. Берёт артефакт `validated-tree-<run_id>-<attempt>` именно из этого запуска, проверяет его привязку к запуску, коммиту и ветке, скачивает zip и принимает только единственный файл `validated-tree.txt` с 40-символьным Tree SHA.
7. Сравнивает Tree SHA артефакта с деревом релизного коммита. При совпадении и неизменной конфигурации повторная сборка тестовых продуктов и тесты не запускаются.
8. При несовпадении, изменении конфигурации, отсутствии артефакта, неуспешном Fast CI или любой невозможности подтвердить результат (`reuse=false`) выполняет обычный Fast CI для точного релизного коммита: job `build` и два шарда `core`/`timers` с тем же `Scripts/test_plan.py fast` и `Scripts/ci-test.sh`. Провал резервной проверки оставляет job `release` пропущенным — выпуск заблокирован.

Конфигурация Fast CI, `Scripts/test_plan.py`, `Scripts/ci-test.sh` и `Scripts/validated_tree.py` входят в дерево; сравнение с base-коммитом PR не даёт переиспользовать прогон, если workflow, скрипты, линтеры или Ruby-зависимости были изменены. Изменение этих файлов — обычное изменение кода доверенного merged PR, проходящее ревью; при выпуске валидатор не читает feature-ветку или локальные отчёты. Проверки, зависящие от метаданных коммита или внешнего состояния (формат тега, принадлежность `main`, статические проверки, release tooling, CloudKit `check-model` и `verify-production`), выполняются в релизном workflow непосредственно перед подписью и не переиспользуются из PR. Локальные отчёты, файлы feature-ветки и артефакты произвольных workflow не принимаются как подтверждение: валидатор читает только артефакт успешного запуска канонического Fast CI этого репозитория для доверенного merged PR и сам считает Tree SHA из checkout релизного коммита. Секреты подписи остаются только в job `release`; job `validate`, `build` и `tests` секретов не получают.

Full Regression — отдельный ручной workflow `.github/workflows/full-regression.yml` (`workflow_dispatch`, вход `ref`). Он запускает те же статические проверки и tooling, одну сборку и прежние четыре шарда (`app-timers`, `app-rest`, `live-activity`, `profile-photos`): все 266 unit/integration и все 30 UI; сохраняет xcresult, логи и диагностику; не имеет расписания, не использует секреты подписи или публикации и сериализует одновременные полные прогоны. Запуск:

```sh
gh workflow run full-regression.yml --ref main -f ref=<branch|tag|sha>
```

Full Regression нужен для миграций, масштабного рефакторинга, изменений тестовой инфраструктуры и диагностики регрессий, а не для каждого PR или выпуска. Выбранный `ref` должен содержать `Scripts/test_plan.py`, `Scripts/ci-test.sh` и `Scripts/ci-checks.sh` — то есть относиться к веткам/тегам после этой перестройки.

## Настройка GitHub Secrets

Добавьте секреты в Settings → Secrets and variables → Actions:

| Секрет | Содержимое |
| --- | --- |
| `IOS_DISTRIBUTION_P12_BASE64` | Base64 сертификата Apple Distribution вместе с закрытым ключом в `.p12` |
| `IOS_DISTRIBUTION_P12_PASSWORD` | Пароль экспорта `.p12` |
| `IOS_PROVISIONING_PROFILE_BASE64` | Base64 профиля распространения App Store Connect для `dev.dimensi.malysh` |
| `IOS_WIDGET_PROVISIONING_PROFILE_BASE64` | Base64 отдельного профиля App Store Connect для `dev.dimensi.malysh.widgets` (обязателен) |
| `IOS_PARTNER_NOTIFICATION_PROVISIONING_PROFILE_BASE64` | Base64 профиля App Store Connect для `dev.dimensi.malysh.partner-notifications` с App Group |
| `WATCHOS_PROVISIONING_PROFILE_BASE64` | Base64 профиля App Store Connect для `dev.dimensi.malysh.watchkitapp` |
| `WATCHOS_WIDGET_PROVISIONING_PROFILE_BASE64` | Base64 профиля App Store Connect для `dev.dimensi.malysh.watchkitapp.widgets` |
| `ASC_PRIVATE_KEY_BASE64` | Base64 закрытого ключа App Store Connect API (`.p8`) |
| `ASC_KEY_ID` | Идентификатор API-ключа |
| `ASC_ISSUER_ID` | Issuer ID команды App Store Connect |

Сертификат, профиль и API-ключ должны относиться к команде `YBBAN7R28K`. Профиль должен разрешать нужные возможности приложения, включая CloudKit в Production. У API-ключа должны быть права на чтение сборок и загрузку приложения. Закрытые ключи и пароли нельзя добавлять в репозиторий, issue, отчёты или журналы.

Для CI созданы ручные профили `Malysh GitHub Actions App Store App Group` и `Malysh Widgets GitHub Actions App Store App Group` с одним уже существующим сертификатом Apple Distribution. Профили, автоматически управляемые Xcode, для ручной подписи CI не используются. Текущий сертификат и оба профиля действуют до **4 декабря 2026**: до этой даты обновите сертификат/профили и соответствующие секреты GitHub, чтобы следующие выпуски продолжали подписываться.

Скрипт `Scripts/ci-signing.sh setup` устанавливает материалы во временные файлы и отдельную связку ключей. Он передаёт следующим шагам через `GITHUB_ENV` значения `PROFILE_UUID`, `PROFILE_NAME`, `WIDGET_PROFILE_UUID`, `WATCH_PROFILE_UUID`, `WATCH_WIDGET_PROFILE_UUID`, `CI_KEYCHAIN_PATH`, `CI_KEYCHAIN_PASSWORD` и `ASC_KEY_PATH`; пароль связки должен быть замаскирован в журнале. Подкоманда `cleanup` выполняется даже после ошибки и должна безопасно работать, если установка не началась или завершилась частично. Профили и сертификаты имеют срок действия: обновляйте секреты до истечения или после отзыва. При отзыве API-ключа замените также его ID и закрытый ключ.

## Расширение и App Group

Для Apple Watch зарегистрируйте ещё два explicit App ID и добавьте их в `group.dev.dimensi.malysh`. Создайте по одному App Store Connect profile для приложения часов и для его расширения с тем же сертификатом Apple Distribution, затем настройте два секрета `WATCHOS_…` из таблицы. Перед загрузкой Fastlane проверяет вложенные `Watch/MalyshWatch.app` и `PlugIns/MalyshWatchWidgets.appex`, их bundle ID, версию, номер сборки, минимальный watchOS 26.0 и ссылку на companion iPhone. Сборка Dev и проверки на устройстве описаны в [AppleWatch.md](AppleWatch.md).


Explicit App ID `dev.dimensi.malysh.widgets` и App Group `group.dev.dimensi.malysh` зарегистрированы в команде `YBBAN7R28K`. Группа назначена обоим App ID: `dev.dimensi.malysh` и `dev.dimensi.malysh.widgets`. Оба distribution-профиля и их GitHub Secrets обновлены под эту группу и проверены выпуском 1.1.6. У расширения нет CloudKit или Push Notifications; у приложения эти возможности сохранены. При следующих изменениях capabilities пересоздавайте нужные профили и обновляйте соответствующие секреты. Изменения кода сами не создают App ID, группу, профиль или секрет.

Для Notification Service Extension зарегистрируйте explicit App ID `dev.dimensi.malysh.partner-notifications` и назначьте `group.dev.dimensi.malysh`. Создайте профиль с тем же сертификатом Apple Distribution и сохраните его в секрете из таблицы. Для физической Dev-сборки регистрируется `dev.dimensi.malysh.dev.partner-notifications` с группой `group.dev.dimensi.malysh.dev`.

Скрипт проверяет пять профилей, устанавливает их без перезаписи существующих файлов и при очистке удаляет только принадлежащие этому запуску файлы. Fastlane передаёт профиль расширения в `MALYSH_PARTNER_NOTIFICATION_PROFILE_UUID`. Каждая цель использует свой `PROVISIONING_PROFILE_SPECIFIER`; экспорт IPA сопоставляет все bundle ID с профилями. Для включения relay передайте проверенный production URL через GitHub Actions Variable `MALYSH_PARTNER_RELAY_URL`. Если переменная пустая, приложение использует только локальную доставку после CloudKit-импорта.

## Выпуск

Из чистого worktree с готовым коммитом в feature-ветке:

```sh
bash Scripts/release.sh v1.8.1
```

Команда отправляет ветку, создаёт или находит PR в `main`, выполняет squash merge, ставит тег на слитый коммит и создаёт GitHub Release. Скрипт отказывается выпускать версию ниже уже существующего тега — версии проверяются до публикации и повторно после слияния; укажите следующую версию. Тег запускает существующий TestFlight workflow; скрипт не ждёт сборку или обработку Apple. Перед подписью workflow проверяет успешный Fast CI для идентичного Git Tree SHA: при совпадении повторных тестов нет, при несовпадении или отсутствии подтверждения выполняется резервный Fast CI для точного релизного коммита, и его провал блокирует выпуск. Полный локальный набор перед выпуском не обязателен. При ошибке CI изменения уже находятся в `main`, а выпуск в TestFlight может не состояться.

Для собственного названия и заметок доступны `--title` и `--notes-file`:

```sh
bash Scripts/release.sh v1.8.1 --title "Малыш 1.8.1" --notes-file /tmp/malysh-notes.md
```

Без заметок GitHub сформирует их из изменений. Скрипт требует чистый worktree и готовый коммит: он не добавляет и не коммитит файлы, не переключает локальные ветки и не удаляет чужие worktree. Публичная отправка требует авторизации и не обходит ограничения среды. После частичного сбоя повторяйте ту же команду с тем же тегом: существующий тег нельзя перемещать или повторно отправлять; скрипт сверяет коммит и продолжает только безопасные шаги. Результат команды подтверждает запуск процесса, а не доступность сборки в TestFlight.

Для ручного повтора сначала проверьте в App Store Connect, что предыдущий запуск не загрузил сборку, в том числе ожидающую обработки. Запускайте существующий тег без его перемещения или пересоздания:

```sh
gh workflow run testflight.yml --ref main -f release_tag=v1.2.3
```

Если GitHub отменил задания с сообщением «The job was not acquired by Runner of type hosted», подождите освобождения hosted Mac и повторите запуск существующего тега. Одновременно допускается только один релизный запуск (`concurrency`, без отмены активного). При повторе workflow заново проверяет Tree SHA: если подтверждение Fast CI доступно, резервные тесты не запускаются; иначе выполняются два шарда обычного Fast CI для того же точного коммита. При повторе отдельных заданий тесты используют артефакт успешной сборки этого же запуска по его ID; если срок хранения артефакта истёк, повторите задание сборки с зависимыми тестами.

Workflow фиксирует один SHA для резервных тестов, проверки и подписанного архива: job `release` после checkout проверяет `git rev-parse HEAD` и `git rev-parse 'HEAD^{tree}'` по выходам `source` до установки материалов подписи. На Apple Silicon runner `xcode-27` используется Xcode 27.2, iPhone 18 Pro с iOS 27.2 и Ruby 4.0; минимум установки приложения остаётся iOS 27.0. Fast CI, Full Regression и резервный Fast CI используют общий `Scripts/ci-test.sh`: один job `build` собирает тестовые продукты (`generic/platform=iOS Simulator`, arm64-only: `ONLY_ACTIVE_ARCH=YES` без `ARCHS=arm64` всё равно собирает x86_64-срезы watch-целей) и публикует `build-products.tar.gz`; тестовые задания скачивают эти продукты, распаковывают в `DerivedData/CI` и выполняют только `test-without-building` из скачанного `.xctestrun`, не пересобирая продукты. Симулятор задания (iPhone 18 Pro / iOS 27.2) выбирается `Scripts/simulator-id.py --ci` и загружается в фоне до скачивания. Шарды задаёт `Scripts/test_plan.py`: Fast CI — `core` (все unit/integration, первый запуск и paywall) и `timers` (таймеры, запись ухода и Live Activity); Full Regression — прежние `app-timers`, `app-rest`, `live-activity`, `profile-photos`, покрывающие все 30 UI-методов ровно один раз. UI-тесты идут в ускоренном режиме: при `--ui-testing` приложение отключает анимации UIKit, а ожидания элементов опрашивают accessibility-дерево с интервалом 0,05 с вместо секундного такта XCTest. Целевое время тестового шага Fast CI — до 5 минут; на сборку отводится 15 минут, на тестовое задание Fast CI — 20, на шаг — 15; в Full Regression — 15/35/30 соответственно (timeout и количество повторов не увеличены). XCTest по-прежнему ограничен `-default-test-execution-time-allowance 600` и `-maximum-test-execution-time-allowance 900`. При падении метода CI извлекает упавшие идентификаторы из `.xcresult` (`Scripts/testflight-test-results.py`) и один раз повторяет только их на том же симуляторе без пересборки; повтор обязан пройти ровно по запрошенным методам. Ошибка сборки, скачивания, загрузки симулятора, неполный отчёт или сбой повтора блокируют результат; документационные изменения не запускают эти job. Артефакты `xcresult`, журналы и `simulators.json` сохраняются для каждого шарда; `build-products` хранится один день в Fast CI и резервной проверке и семь дней в Full Regression. `validated-tree.txt` (`validated-tree-<run>-<attempt>`) хранится 30 дней. CI использует сохранённый `Malysh.xcworkspace` без запуска Tuist; SwiftFormat 0.64.6 и SwiftLint 0.65.1 ставятся через `Scripts/ci-lint-tools.sh`.

Pull request в `main` не запускает TestFlight и не получает секретов подписи: его проверяет Fast CI (при изменении только документации дорогие job пропускаются). Теги и ручные релизные запуски не отменяются; новый коммит в PR отменяет только устаревший Fast CI. Полный набор при необходимости запускается вручную через Full Regression.

Версия приложения берётся из тега без `v`. Первый запуск версии отправляет сборку `1`. Если Apple уже зарегистрировала сборку этой версии, повтор проверяет её доступность и не отправляет новую. Временная ошибка загрузчика сверяется с App Store Connect без повторной отправки. Для тегов, созданных до этих проверок, используйте исходный запуск workflow после проверки отсутствия сборки в App Store Connect. Теги без `Scripts/validated_tree.py`, `Scripts/test_plan.py`, `Scripts/ci-test.sh` и `Scripts/ci-checks.sh` (созданные до перестройки Fast CI) отклоняются job `source` до подписи; для них также нужен исходный workflow.

Подпись ручная, среда CloudKit — Production. Для внутренней группы `parents` включён автоматический доступ к новым сборкам. После загрузки CI до 30 минут проверяет обработку Apple, статус `IN_BETA_TESTING`, доступ группы, минимальную iOS и декларацию шифрования. Успех workflow подтверждает доступность этой сборки. Если подтверждение задержалось, проверьте статус Apple и повторите существующий тег по команде выше. Загрузка идёт только во внутреннюю группу с автоматическим доступом.

## Production Health Sync

GitHub Actions Variable `MALYSH_HEALTH_PRODUCTION_URL` задана как `https://functions.yandexcloud.net/d4es3fsu5lgkajrrtks9?tag=live`; Fastlane передаёт её в `MALYSH_HEALTH_SYNC_URL` при сборке `Release`. Production-функция развёрнута отдельно с YDB `malysh-health-sync-production`, сервисным аккаунтом `malysh-health-sync-production` и бакетом `malysh-health-production-d4es3fsu5lgkajrrtks9`; ресурсы sandbox и push-релея не используются. Health Sync в Release остаётся явным opt-in; без явного включения сетевого обмена нет. Без переменной сборка снова станет локальной, но для production-выпуска с синхронизацией она должна быть задана.

Переменная должна содержать только `https://functions.yandexcloud.net/<function-id>?tag=live`, где ID состоит ровно из 20 строчных ASCII-букв или цифр и не совпадает с ID sandbox, push или настроенного релея. Некорректное значение останавливает выпуск до сборки и подписи приложения.

Перед загрузкой Fastlane сверяет в архиве Health Sync environment (`production`) и URL, а также production bundle ID, контейнер CloudKit и App Group.

## Результаты и ограничения

GitHub хранит отдельные результаты и журналы Fast CI и Full Regression для каждой группы тестов, журнал сборки и `simulators.json` в течение семи дней; подтверждение Fast CI (`validated-tree.txt`) — 30 дней. IPA, архив Xcode и материалы подписи не публикуются как артефакты. Workflow не создаёт исходный ZIP-архив; автоматически предоставляемые GitHub ссылки на исходники тега не являются действием этого workflow.

Ранее подтверждённый полный выпуск — [v1.0.7](https://github.com/dimensi/malysh/actions/runs/41883874325), исходный коммит `c491f3a`, длительность 24 минуты 39 секунд. Прошли 35 тестов (29 unit + 6 UI), установка подписи, сборка, загрузка, очистка временных материалов и сохранение результатов. App Store Connect API подтвердил **1.0.7 (1)**, MinimumOSVersion=26.0, `VALID` / `IN_BETA_TESTING`, `usesNonExemptEncryption=false` и назначение группе `parents`. Номер нового выпуска был выбран автоматически.

[CI v1.0.8](https://github.com/dimensi/malysh/actions/runs/41891802688), исходный коммит `ae74e78`, прошёл 43 unit и 7 UI, но один UI-тест не смог закрыть native popover нажатием снаружи на iOS 26. Подпись, экспорт и загрузка были пропущены; бинарник 1.0.8 не загружен. Cleanup и сохранение артефактов прошли. Подтверждение удаления затем заменено на native alert с видимыми кнопками «Отмена» и удаления; тест обращается к точным кнопкам alert без координат. Целевой локальный сценарий прошёл 1/1, после чего исправление вошло в 1.0.9.

[CI v1.0.9](https://github.com/dimensi/malysh/actions/runs/41896860503), исходный коммит `8b0c1e2b78174e80e6b64da167f269e004d50a5a`, успешно завершился за **25 минут 26 секунд**. Полный набор **51/51** (43 unit + 8 UI), подпись, экспорт, загрузка, cleanup и сохранение артефактов прошли. App Store Connect подтвердил доступность 1.0.9 (1); историческое подтверждение — `Artifacts/TestFlightSetup/testflight-status-109.json`.

Выпуск [1.1.6 (1)](https://github.com/dimensi/malysh/actions/runs/41955049142), исходный коммит `f1828e71671a38fc451409be4716c9b8a5047fe2`. На iPhone 17 Pro Simulator / iOS 26.0.1 / arm64 прошли **106/106** (85 unit + 2 render + 19 UI), 0 ошибок и пропусков. Подпись обеих целей, архив/экспорт, загрузка, cleanup и сохранение результатов успешны. App Store Connect отдельно подтвердил `VALID` / `IN_BETA_TESTING`, MinimumOSVersion=26.0, `usesNonExemptEncryption=false`, назначение группе `parents`; в группе два тестера и автоматический доступ. Подтверждение — `Artifacts/TestFlightSetup/testflight-status-116.json`.

Ошибки сертификата, профиля, прав API или обработки Apple требуют проверки конкретного запуска. Очереди и наличие hosted Mac зависят от GitHub; зелёный тестовый этап не заменяет проверку загрузки и обработки Apple. Этот процесс не развёртывает схему CloudKit Production и сам по себе не подтверждает работу общего дневника на двух физических устройствах.


## Переиспользуемая инструкция

[Инструкция и шаблоны TestFlight](https://gist.github.com/dimensi/60b088b2c3035c0351b68b7b42b866c2#file-00-readme-md) и [готовый промпт](https://gist.github.com/dimensi/60b088b2c3035c0351b68b7b42b866c2#file-01-prompt-md) предназначены для настройки выпуска в других проектах и не содержат секретов. Это отдельный playbook; действующие настройки «Малыша», сроки подписи и проверенные выпуски описаны в этом репозитории.

Минимальная система приложения, расширения и тестовых целей — iOS 27.0. Перед загрузкой Fastlane проверяет MinimumOSVersion=27.0 в архиве вместе с версией, номером сборки и декларацией шифрования приложения; для встроенного `MalyshWidgets.appex` проверяет наличие, bundle ID, ту же версию, номер сборки и MinimumOSVersion=27.0.

## Попытка 1.3.0 — 6 ноября 2026

[CI 1.3.0](https://github.com/dimensi/malysh/actions/runs/42114578413), коммит `325643c`: 62 теста прошли, 1 opt-in PhotoKit пропущен, 2 системных теста виджетов упали при выборе карточки в каталоге iOS. Подпись и загрузка не запускались, сборка 1.3.0 в TestFlight не опубликована. Схема фото CloudKit Production развёрнута отдельно и проверена.

Вложенные screenshot/AX подтвердили: каталог перелистывался, но название карточки предоставлено как Button, а тест искал StaticText. У кнопки Add Widget также есть краевой пробел. Исправлен поиск точной карточки и системной кнопки. Для первого ввода закрывается подсказка клавиатуры. До поиска системный каталог может не содержать карточек — это не используется как условие готовности. Число тестов осталось 65; повторные попытки и пропуски ошибок не добавлены.

Исправление отдельно проверено на копии рабочего iPhone 17 Pro Simulator / iOS 26.0.1 после удаления приложения: оба системных сценария прошли, журнал каждого подтверждает выбор «Быстрые действия» и установку на Home (`Artifacts/Release130/PickerSelectorsFixed.xcresult`). Предыдущие прогоны с уже установленным виджетом не подтверждали каталог. Первая попытка на совершенно новом симуляторе остановилась раньше, на поиске провайдера с открытой подсказкой клавиатуры; ожидание непустого каталога до поиска было отброшено после сверки с AX из CI.

## Выпуск 1.3.1 — 6 ноября 2026

[1.3.1 (1)](https://github.com/dimensi/malysh/releases/tag/v1.3.1), коммит `6b12837`, принят Apple и доступен внутренней группе `parents`. App Store Connect API подтвердил `VALID` / `IN_BETA_TESTING`, `MinimumOSVersion=26.0`, `usesNonExemptEncryption=false` и назначение группе с автоматическим доступом. Подтверждение: `Artifacts/Release131/testflight-status.json`.

[CI](https://github.com/dimensi/malysh/actions/runs/42120714526) успешно выполнил все 65 проверок: 51 unit/integration + 13 UI прошли, 1 opt-in PhotoKit пропущен. Прошли установка обеих подписей, архив, экспорт IPA и проверки версии, bundle ID, минимальной iOS и декларации шифрования в архиве. Загрузчик Apple сначала сообщил HTTP 500 на завершении описания загрузки, затем `UPLOAD SUCCEEDED with no errors`; fastlane сохранил ошибку, поэтому итоговый статус workflow — failure. Отдельная проверка API подтвердила принятие и доступность сборки: повторная отправка не выполнялась. Cleanup и сохранение журналов завершились успешно.

Production-схема фотографий развёрнута через CloudKit Console до выпуска и проверена `verify-production`: семантический diff пуст (`Artifacts/Release131/production-schema-report.json`). Это не заменяет отдельную проверку обмена фотографиями между двумя физическими устройствами/Apple ID.

## Попытки выпуска 1.4.0 · 6 ноября 2026

Тег `v1.4.0` указывает на `691daff` после слияния PR #9. Обе попытки [CI 42132906319](https://github.com/dimensi/malysh/actions/runs/42132906319) отменены до первого теста: первая зависла после сборки тестового приложения, вторая — после установки приложения и запуска тестового процесса на симуляторе. Подпись и загрузка не запускались.

PR #11 (`96c01b2`) добавил отдельный шаг загрузки симулятора с ограничением времени и ручной повтор с существующего тега. В [ручном запуске 42138688645](https://github.com/dimensi/malysh/actions/runs/42138688645) симулятор загрузился за 1 минуту 34 секунды. Из 74 тестов прошли 72, опциональный PhotoKit пропущен, одна проверка кормления в Live Activity завершилась ошибкой в ожидании обновлённой карточки после переключения стороны. Симулятор отклонил нажатие до завершения индексации App Intents. Остальные сценарии, включая системные виджеты, прошли. Подпись и загрузка не запускались. Черновик GitHub Release удалён, тег сохранён.

PR #12 (`a992f7a`) исправил ожидание готовности системной карточки в UI-тесте. Исправление вошло в новый тег `v1.4.1`. Детали локальной проверки приведены в [Validation.md](Validation.md).

## Выпуск 1.4.1 · 6 ноября 2026

[GitHub Actions 42141753755](https://github.com/dimensi/malysh/actions/runs/42141753755) для тега `v1.4.1` остановился по истечении 10 минут на шаге загрузки симулятора. Тесты, подпись и загрузка в этом запуске не начинались.

После успешного локального прогона точного тега собраны и проверены подписи приложения и расширения `1.4.1 (1)` с окружением CloudKit Production. Отчёт проверки — `Artifacts/Release141/release-audit.json`. В 01:29:45 UTC транспорт сообщил `UPLOAD SUCCEEDED` без ошибок, идентификатор доставки — `e569256b-7f04-4d24-b952-6b8905ffa243`. Затем Fastlane завершился с кодом 1 из-за отсутствующего файла состояния загрузчика `CDUploaderStateInfoResumeFilePath`. В 01:30 UTC App Store Connect ещё не показывал сборку. Повторную загрузку не выполняли. Журнал — `Artifacts/Release141/local-beta.log`. Временные профили удалены, связка ключей входа сохранена.

В 01:32:14 UTC App Store Connect подтвердил, что [1.4.1 (1)](https://github.com/dimensi/malysh/releases/tag/v1.4.1) обработана и доступна внутренней группе `parents` (`VALID`, `IN_BETA_TESTING`). Минимальная версия iOS — 26.0, декларация шифрования принята. Подтверждение — `Artifacts/Release141/testflight-status.json`.

## Выпуск 1.5.0 · 6 ноября 2026

[1.5.0 (1)](https://github.com/dimensi/malysh/releases/tag/v1.5.0), коммит `52ef08916275b9f45c09f08e36914d6e8d716b40`, принят Apple и доступен внутренней группе `parents`: `VALID`, `IN_BETA_TESTING`, `MinimumOSVersion=26.0`, декларация шифрования принята. Группа имеет автоматический доступ к новым сборкам. Подтверждение — `Artifacts/Release150/testflight-status.json`.

Выпуск включает редизайн домашних виджетов из [PR #13](https://github.com/dimensi/malysh/pull/13). Перед слиянием полный `Scripts/check.sh` прошёл: **73 passed, 1 skipped, 0 failed** из 74 методов; пропущен только opt-in PhotoKit. Все 17 UI-сценариев прошли. Дополнительно подтверждены оба холодных перехода Medium/Large в выбор кормления, запуск одного таймера, завершение и сохранение одной записи после перезапуска. Жест XCTest по центру видимой системной кнопки сработал без изменений кода приложения; прежняя неопределённость AX-нажатия закрыта проверкой продукта. Результаты — `Artifacts/Release150/LocalFull.xcresult` и `ReleaseRoute.xcresult`. Исходное дерево тега совпадает с проверенной веткой; различается только история squash merge.

[GitHub Actions 42185682874](https://github.com/dimensi/malysh/actions/runs/42185682874) остановился по истечении 10 минут на загрузке hosted Simulator. Тесты, подпись и загрузка в CI не начинались. Использован ранее проверенный локальный резервный путь на точном теге `v1.5.0`, с тем же Fastlane и проверкой полного набора тестов. Перед загрузкой App Store Connect подтвердил отсутствие сборок 1.5.0.

Подписи приложения и расширения, версия и номер сборки, App Group, минимальная iOS, CloudKit Production и отсутствие отладочных entitlements проверены в архиве (`Artifacts/Release150/release-audit.json`). В 11:23:13 МСК транспорт Apple сообщил `UPLOAD SUCCEEDED`, идентификатор доставки — `8995674f-f361-4c17-adbc-8df5f7a5c611`. Fastlane завершился с кодом 1 из-за отсутствующего файла состояния загрузчика `CDUploaderStateInfoResumeFilePath`. Повторную отправку не выполняли: следующая проверка API подтвердила обработку и доступность 1.5.0 (1). Журнал — `Artifacts/Release150/local-beta.log`.

Временные материалы профилей этого запуска удалены, существующая связка ключей входа сохранена. Core Data и схема CloudKit в этом выпуске не менялись. Подробная визуальная проверка — [WidgetRedesignValidation.md](WidgetRedesignValidation.md).

## Исправление hosted CI · 6 ноября 2026

После зависаний `v1.4.1` и `v1.5.0` на `Waiting on BackBoard` runner переведён с `macos-15` на `macos-26`, с сохранением Xcode 26.3. В [проверке PR #15](https://github.com/dimensi/malysh/actions/runs/42190134696) iOS 26.2 загрузилась за 2 минуты 11 секунд. Первый полный прогон: 72 passed, 1 opt-in PhotoKit skipped, 1 failed.

Единственный сбой — строка S матрицы, холодный запуск сна из Small. Системный журнал подтвердил оба нажатия с одним command ID, сохранение таймера и создание Live Activity; dispatch занял около 19 секунд. WidgetKit затем не установил соединение с процессом расширения и повторил обновление; успешный timeline появился примерно через 56 секунд после нажатия, уже после 30-секундного ожидания теста. Для двух холодных переходов сна предел ожидания реальной кнопки увеличен до 90 секунд. Остальные ожидания, двойное нажатие, отсутствие открытия приложения, проверка единственной записи и согласованности с Live Activity сохранены; повторной отправки команды или пропуска проверки нет.

Fastlane обновлён с 2.237.0 до 2.241.2 вместе с lockfile. В старом CI 1.3.1 `altool` сначала сообщил промежуточную HTTP 500, затем `UPLOAD SUCCEEDED with no errors`, но Fastlane оставил промежуточную ошибку итоговым результатом. Новая версия содержит [исправление upstream](https://github.com/fastlane/fastlane/blob/2.241.2/fastlane_core/lib/fastlane_core/itunes_transporter.rb): явное итоговое подтверждение загрузки очищает ошибки этой попытки. Подавление ошибок или повторная загрузка в Fastfile не добавлены. Локальная установка frozen lockfile и `fastlane lanes` прошли. Четыре проверки настоящего парсера Fastlane с локальными журналами подтвердили обычный успех, успех после HTTP 500 и ошибки файла состояния, а также сохранение ошибки при реальном отказе без итогового подтверждения; отправки в Apple эти проверки не выполняют.

Целевой `testColdSleepControlsPersistOneTimerAndAgreeWithLiveActivity` после правки прошёл на локальном iPhone 17 Pro / iOS 26.0.1 за 118 секунд (`Artifacts/CIFix/ColdSleepPrepared.xcresult`); оба перехода обновились примерно за 8 секунд. SwiftFormat, SwiftLint strict, генерация проекта, actionlint и синтаксис shell-блоков прошли. Предшествующая попытка на новом локальном симуляторе остановлена при зависании запуска приложения и не считается успешной проверкой. Итоговый hosted-прогон отслеживается в PR #15.
