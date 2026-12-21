# Настоящие экраны для промоматериалов

Основной набор iPhone и Apple Watch снят с релизного `v1.13.0`, commit `6001cb1bf6413e0ab7d9427ba4044ce96aaf73b5`. Кадры iPhone Duo пересняты с `v1.18.2`, commit `f2e5cb891886c23a4bffeed28a5604c5741ea7a4`: пять сюжетов outer/inner. Источник каждого файла, модель и размер записаны в `capture/provenance.json`. `raw/iphone-medium` содержит предыдущую съёмку 1.12.0 и не используется как источник текущего набора. Рендер двух размеров iPhone использует целые новые снимки Pro Max с сохранением пропорций.

## Изоляция

`capture-iphone.sh` извлекает выбранный git ref в временную папку через `git archive`. Он подключает DEBUG-фикстуру только в эту копию, удаляет CloudKit/APNs entitlements, сохраняет локальную App Group для виджетов и запускает штатное UI-testing хранилище. Исходники релиза не меняются. Apple ID, iCloud и реальные дневники в съёмке не участвуют.

Семейный экран показывает настоящие представления приложения над локальными синтетическими данными общего store. Это демонстрация интерфейса совместного дневника, а не проверка межустройственной синхронизации iCloud. Watch использует штатную схему `WatchLocalState` внутри App Group только выделенного симулятора. WatchConnectivity этим не проверяется.

## Данные

- Ванечка, 107 дней, рождение в 08:26. Синтетические родители Лена (мама) и Миша (папа); авторство хранится в самих событиях.
- Семь дней кормлений грудью и сцеженным молоком, сна и подгузников. Будущие события отбрасываются. Для главного экрана последний сон завершён 70 минут назад, кормление — 40 минут назад, подгузник сменён 18 минут назад.
- Пять замеров: от 3380 г / 51 см / 35 см до 6340 г / 63 см / 41 см. Значения вымышлены и не являются медицинскими рекомендациями.
- Фотоальбом содержит четыре созданные локально иллюстрации игрушек из `album.py`; личные фотографии не используются.
- Напоминание снимается отдельным сценарием: последняя бутылочка была почти три часа назад, обычное системное напоминание наступает примерно через 52 секунды после запуска. Не используется поддельная карточка уведомления.
- PDF создаёт настоящий экран экспорта релиза. DEBUG-хук лишь копирует уже созданный файл в Documents, после чего `raster-pdf.swift` переводит его первую страницу в PNG без изменения содержания.

## Повторная съёмка iPhone

Требуются Xcode с соответствующими simulator runtimes, Python 3, Swift и ImageMagick для разрешённых иллюстраций. Перед созданием устройства проверьте `xcrun simctl list devices`: переиспользуйте свой экземпляр `Malysh – App Store Launch…`. Для этого worktree одновременно допускается один выделенный симулятор. При смене модели удалите только его по UDID. Чужие устройства не выключайте и не удаляйте.

```sh
# Пример для уже созданного/проверенного выделенного устройства.
export MALYSH_CAPTURE_REF=v1.13.0
export MALYSH_CAPTURE_BUILD_DIR=/tmp/malysh-storefront-build
# Если команда выполняется не из рабочего дерева репозитория:
# export MALYSH_CAPTURE_REPO=/absolute/path/to/Malysh
xcrun simctl bootstatus "$CAPTURE_UDID" -b
bash Publication/AppStore/capture/capture-iphone.sh "$CAPTURE_UDID"
bash Publication/AppStore/capture/capture-iphone.sh "$CAPTURE_UDID" \
  Publication/AppStore/raw MalyshUITests/WidgetSystemUITests/testStorefrontWidget \
  MalyshUITests/StorefrontFeatureScenes/testReminder
xcrun simctl shutdown "$CAPTURE_UDID"
```

Третий и последующие аргументы задают XCTest selection. Например, `MalyshUITests/StorefrontScenes/testToday` переснимает только главный экран. Размеры симуляторов: iPhone 18 Pro Max — 1320 × 2868; iPhone 18 Pro — 1206 × 2622. Для нового ref нужен осознанный просмотр результатов: драйвер не меняет production UI при изменении accessibility identifiers.

Для съёмки инструкций Siri с ревизии, где команды открыты всем, выберите
`MalyshUITests/StorefrontScenes/testSiri`. Кадр сохраняется в `raw/18-siri.png`.
Перед рендером проверьте новый кадр и его запись в `capture/provenance.json`.

Для приватного App Review платного выпуска отдельно запустите
`MalyshUITests/StorefrontScenes/testPrivatePaywall` на выделенном симуляторе. Сценарий использует
локальный `Resources/Malysh.storekit`, ждёт цену и обе кнопки и сохраняет кадр в игнорируемом
`.cache/private/19-pro-paywall.png` вне публичного каталога.

## Apple Watch

После удаления своего предыдущего симулятора создайте `com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Ultra-4-49mm` в `com.apple.CoreSimulator.SimRuntime.watchOS-27-2` с именем `Malysh – App Store Launch Watch…`. Скрипт проверяет имя и путь App Group перед записью фикстуры.

```sh
export MALYSH_WATCH_CAPTURE_APP="$MALYSH_CAPTURE_BUILD_DIR/DerivedData/Build/Products/Debug-watchsimulator/MalyshWatch.app"
xcrun simctl bootstatus "$WATCH_UDID" -b
bash Publication/AppStore/capture/capture-watch.sh "$WATCH_UDID"
xcrun simctl shutdown "$WATCH_UDID"
```

Снимаются дневник, активное кормление и активный сон. Размер исходников 422 × 514. Перед запуском выберите этот временный Watch в Device Hub: у фонового watchOS compositor системный заголовок иногда появляется с задержкой. После съёмки обязательно проверьте имя ребёнка и часы в верхней части каждого кадра.

Для кадра сводки «Сегодня» остановите приложение на том же выделенном Watch, запишите
`watch-fixture.py <путь-к-App-Group>/WatchDiary.json today` и снова запустите его. Откройте
сводку нажатием на плитку последнего кормления. В Device Hub должны быть видны заголовок
«Сегодня» и значения кормлений, сна и подгузников. Снимите активный экран через
`xcrun simctl io "$WATCH_UDID" screenshot Publication/AppStore/raw/watch/04-watch-today.png`
и запишите его происхождение через `record-provenance.py` с тем же ref и UDID.

Обе команды автоматически обновляют `capture/provenance.json` только для реально экспортированных файлов: ref разрешается в commit, модель/runtime читаются по UDID, размеры и SHA-256 берутся из файлов. При съёмке `testPDFReport` основной скрипт также автоматически копирует `StorefrontReport.pdf` из Documents выделенного симулятора в `raw/15-pediatrician-report.pdf` и рендерит первую страницу в одноимённый PNG. Для повторной растеризации сохранённого PDF:

```sh
swift Publication/AppStore/capture/raster-pdf.swift \
  Publication/AppStore/raw/15-pediatrician-report.pdf \
  Publication/AppStore/raw/15-pediatrician-report.png
```

## iPhone Duo

Тип `com.apple.CoreSimulator.SimDeviceType.iPhone-Duo`, runtime `com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4`. В Device Hub выберите именно выделенный экземпляр. Состояние корпуса нужно менять штатным переключателем раскрытия Device Hub, а не только питание дисплея. Каждый экран сохраняйте из соответствующего активного дисплея; чёрный кадр нельзя объявлять готовым источником.

Для пяти сюжетов внешнего дисплея после выбора **Closed**:

```sh
bash Publication/AppStore/capture/capture-iphone.sh "$DUO_UDID" \
  Publication/AppStore/raw/duo-outer MalyshUITests/StorefrontScenes/testDuoScreens
```

После нажатия **Open** сначала сохраните диагностический `simctl io "$DUO_UDID" screenshot --display=3` вне `raw` и визуально проверьте, что он содержит приложение. Только после этого снимайте внутреннюю серию. Не копируйте внешние экраны в папку внутренних.

```sh
python3 Publication/AppStore/capture/capture-duo-inner.py "$DUO_UDID"
```

Эта обёртка нужна, потому что `XCUIScreen.main` в этой среде продолжает снимать выключенный внешний дисплей №1. XCTest открывает настоящие экраны и удерживает каждый пять секунд, а обёртка сохраняет именно дисплей №3 через `simctl`. Размер проверяется, чёрный кадр отклоняется, прежние источники заменяются только после проверки всех пяти результатов. Обычный рендер к симулятору не обращается.

В текущем прогоне 8 декабря 2026 штатная кнопка **Open** успешно включила внутренний экран: он показал настоящий UI, в отличие от прежней попытки одного переключения питания.

Версия приложения, модель устройства и размеры исходных кадров записаны в `provenance.json`. Необязательные наборы без настоящего источника остаются явно незавершёнными в генераторе. Изображения настоящего UI не ретушируются. Архивы ZIP не создаются.


## Один настоящий системный кадр Live Activities

Проверенное условие автоматического повтора — **чистый запуск выделенного симулятора**: выключите его по `CAPTURE_UDID`, если он ещё запущен, затем выполните `xcrun simctl boot` и `xcrun simctl bootstatus "$CAPTURE_UDID" -b`. Устройства пользователя не перезапускайте.

```sh
bash Publication/AppStore/capture/capture-iphone.sh "$CAPTURE_UDID" \
  Publication/AppStore/raw MalyshUITests/StorefrontLiveActivityScenes/testNativeLockScreenStates
```

`LiveActivityScene.swift` существует только в временной DEBUG-сборке для симулятора. Флаг `--storefront-live-states` напрямую запрашивает настоящие `CareActivityAttributes` (кормление 12 минут, сон 43 минуты) и `FeedingReminderActivityAttributes` (3 часа). Штатное расширение рисует карточки, а SpringBoard выбирает раскладку и фон. Снимок `raw/16-live-activities-lock-screen.png` сохраняется целиком, без вырезания и перестановки частей.

Это демонстрация системных состояний: обычное приложение отменяет напоминание при старте кормления. Только эта фикстура отключает автоматическое согласование активностей, чтобы проверить возможности нативной презентации. Не следует описывать кадр как обычный одновременный режим дневника. Результаты каждого системного запроса, включая возможный `targetMaximumExceeded`, сохраняются локально в игнорируемый Git файл `raw/16-live-activities-state.json`. Код production-приложения и WidgetKit UI не меняются; CloudKit/APNs удалены из временных entitlements, личные Apple ID не используются.

### Проверенный системный способ и предел автоматизации

Готовый исходник от 8 ноября 2026 получен через прямой запуск изолированной сборки и штатное раскрытие группы в Device Hub. iOS 27.2 действительно отрисовала все три карточки одновременно. Автоматический XCTest-сценарий дополнительно проверяет `isHittable` контролов всех трёх карточек и не сохраняет неполный кадр. Проверка 8 ноября 2026 после перезапуска выделенного симулятора успешна: **1 сценарий, 0 ошибок**, автоматически раскрыты три настоящие карточки. Промоисточник при проверке не перезаписывался. На этой версии симулятора повторный XCTest-запуск после ручного взаимодействия иногда возвращал онбординг вместо подготовленного дневника; чистый перезапуск устранил сбой. У свёрнутой группы accessibility-позиция оказалась `y=0`, поэтому сценарий нажимает на наблюдаемое тело группы, не на кнопки действий. Если пойман повторный сбой старта, перезапустите только выделенный симулятор и повторите эту съёмку, либо используйте проверенный способ ниже.

Если автоматическая съёмка остановилась, установленную временную сборку можно запустить прямо:

```sh
xcrun simctl launch --terminate-running-process "$CAPTURE_UDID" dev.dimensi.malysh \
  --ui-testing --reset-data --storefront-fixture --storefront-live-states --light-mode \
  -AppleLanguages '(ru)' -AppleLocale ru_RU
```

В Device Hub выберите **только выделенный** `Malysh – App Store Launch…`, дождитесь главного экрана Ванечки, затем **Controls → Lock**, **Home**. Нажмите на группу активностей, разрешите их показ, если iOS спросит, и убедитесь, что видны кормление, сон и напоминание. Ничего не вырезайте: сохраняется полный кадр.

```sh
xcrun simctl io "$CAPTURE_UDID" screenshot Publication/AppStore/raw/16-live-activities-lock-screen.png
CAPTURE_DATA=$(xcrun simctl get_app_container "$CAPTURE_UDID" dev.dimensi.malysh data)
cp "$CAPTURE_DATA/Documents/StorefrontLiveActivities.json" Publication/AppStore/raw/16-live-activities-state.json
python3 Publication/AppStore/capture/record-provenance.py --repo "$PWD" --release v1.13.0 --udid "$CAPTURE_UDID" \
  Publication/AppStore/raw/16-live-activities-lock-screen.png
xcrun simctl shutdown "$CAPTURE_UDID"
```

## Локализованная съёмка

Существующие русские пути и команды не меняются. Для en-US и kk-KZ указывайте
`--locale en-US` / `--locale kk-KZ` (студийные коды; аргументы приложения соответственно
`en-US` / `kk-Cyrl` и `en_US` / `kk_KZ`). Нужны macOS, Xcode с нужными runtimes, отдельные
симуляторы и коммит с локализацией приложения. Не используйте старый `v1.13.0` для переводов.

Сначала вычитайте тексты (казахский с носителем), затем зафиксируйте одобренный
коммит. `MALYSH_CAPTURE_REVIEWED_REF` — подтверждение оператора, а не автоматическая
проверка качества перевода. Скрипты отклоняют отсутствующий или несовпадающий
отпечаток коммита и ревизию без каталога нужного языка.

```sh
export MALYSH_CAPTURE_REF='<localized reviewed ref>'
export MALYSH_CAPTURE_REVIEWED_REF="$(git rev-parse "${MALYSH_CAPTURE_REF}^{commit}")"
bash Publication/AppStore/capture/capture-iphone.sh --locale en-US "$CAPTURE_UDID"
bash Publication/AppStore/capture/capture-watch.sh --locale en-US "$WATCH_UDID"
bash Publication/AppStore/capture/capture-iphone.sh --locale en-US "$DUO_UDID" \
  Publication/AppStore/raw/en-US/duo-outer MalyshUITests/StorefrontScenes/testDuoScreens
python3 Publication/AppStore/capture/capture-duo-inner.py "$DUO_UDID" --locale en-US
```

Для казахских изображений сайта повторите с `kk-KZ`, без подготовки метаданных App
Store. Проверьте язык самого устройства: системные подписи на домашнем экране,
экране блокировки и часах зависят от языка симулятора, а не только от аргументов
приложения. Выберите язык на выделенном устройстве, перезапустите его и убедитесь
в языке в Device Hub. Для современной ревизии заранее поместите реальный малый
виджет сна на первый домашний экран, затем снимите
`MalyshUITests/StorefrontWidgetScenes/testStorefrontWidget`; исторический русский
selector для исходной ревизии остаётся доступен. Для четвёртого кадра часов
(`today`) используйте `watch-fixture.py ... today --locale en-US` и записывайте
реальный кадр тем же `record-provenance.py --locale en-US`; перед сохранением
проверьте язык и отсутствие системного диалога.

Каждый нерусский источник лежит в `raw/<locale>/...`, а его запись provenance
включает locale, git ref и commit, SHA-256, модель, runtime и размер PNG.
Проверьте все готовые изображения визуально (включая тексты на самих снимках);
успешный XCTest сам по себе не заменяет вычитку. Не переименовывайте русские
снимки и не подставляйте их как локализованные. Без реальной локализованной
съёмки рендер соответствующих продуктов не готов.

### Ручные кадры виджетов и Pro

Для ручной съёмки используйте тот же проверенный ref, выделенный симулятор и
синтетический дневник. Сохраните исходный PNG для вычитки вне каталога публикации.
Переносить согласованную обрезку и конвертировать формат можно, а перерисовывать
или переводить текст в самом снимке нельзя. Для текущих двух компоновок виджетов
сохраните обычную светлую и тёмную композиции в WebP, а отдельно для слайдов
снимите `widget-now-light.png`, `widget-feeding-dark.png`,
`widget-sleep-dark.png` и `widget-dashboard-dark.png` в том же каталоге локали.

```sh
locale=en-US # или kk-KZ; для русского исторические файлы остаются в raw/
raw="Publication/AppStore/raw/$locale"
mkdir -p "$raw"
# WIDGET_LIGHT_PNG и WIDGET_DARK_PNG — пути к вычитанным реальным кадрам.
magick "$WIDGET_LIGHT_PNG" -define webp:lossless=true "$raw/widget-light.webp"
magick "$WIDGET_DARK_PNG" -define webp:lossless=true "$raw/widget-dark.webp"
python3 Publication/AppStore/capture/record-provenance.py --repo "$PWD" \
  --release "$MALYSH_CAPTURE_REF" --locale "$locale" --udid "$CAPTURE_UDID" \
  "$raw/widget-light.webp" "$raw/widget-dark.webp" "$raw/widget-now-light.png" \
  "$raw/widget-feeding-dark.png" "$raw/widget-sleep-dark.png" "$raw/widget-dashboard-dark.png"
```

Если готовятся дополнительные картинки Pro для сайта (не приватный App Review),
откройте настоящий экран с DEBUG-фикстурой без личных данных и снимите вычитанные
композиции `pro-diary.webp` и `pro-schedule.webp`. Для них используйте те же
конвертацию и путь `"$raw/<file>.webp"`, затем запишите их provenance:

```sh
python3 Publication/AppStore/capture/record-provenance.py --repo "$PWD" \
  --release "$MALYSH_CAPTURE_REF" --locale "$locale" --udid "$CAPTURE_UDID" \
  "$raw/pro-diary.webp" "$raw/pro-schedule.webp"
```

Опциональные картинки Pro для сайта готовятся отдельно; не копируйте в публичный
каталог `.cache/private/<locale>/19-pro-paywall.png`. Не добавляйте картинки к
локализованной странице, пока снимки и тексты не пройдут вычитку.
