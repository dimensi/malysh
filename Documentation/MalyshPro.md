# Малыш Pro: StoreKit, проверка и публикация

Все функции, включая весь раздел [«Здоровье»](Health.md), бесплатны. В `Sources/MalyshPro.swift` у `MalyshPro.shared` выключен `monetizationEnabled`. Режим `.free` даёт тот же функциональный доступ, что `.purchased`, без транзакции, экрана покупки и обращений к StoreKit. Проверки доступа к дневнику и согласия на отправку данных остаются в силе. Локальные тесты StoreKit используют отдельные экземпляры с включённой монетизацией.

## На случай возврата покупок

Перед платным выпуском проверьте статус Active у Paid Apps Agreement, покупку и восстановление в Sandbox. Пересмотрите сценарии бесплатного доступа PL и UI, тексты сайта и магазина и скриншоты. Далее описан только платный режим.

Apple ID существующего товара в App Store Connect: **6847313662**. SKU `dev.dimensi.malysh.pro` — разовая покупка типа **Non-Consumable**, не подписка. `$0.99` — цена в локальной конфигурации для витрины США; приложение показывает `Product.displayPrice`.

## Право доступа

| Действующее подтверждённое право StoreKit | Доступ |
| --- | --- |
| Собственное или семейное | `purchased` |
| Нет, последняя подтверждённая транзакция отозвана | `revoked` |
| Нет | `locked` |

До первого чтения — `checking`, без права отправки. Во всех витринах, даже если цена товара равна нулю, требуется подтверждённая транзакция StoreKit для того же Non-Consumable. Семейная покупка не даёт прав на чужой дневник. Отмена, ожидание и неподтверждённая транзакция не открывают Pro.

В разовую покупку входят [15 действий](DiaryExportShortcuts.md): одно для отправки на сервер и 14 действий ухода в Siri и «Командах». Действия ухода открывают экраны кормления, подгузника, сна и истории, управляют таймерами кормления грудью и сна, записывают мокрый подгузник и бутылочку с объёмом в мл, показывают последнее кормление, сон за сегодня и сводку за период. Список доступен в **Настройки → Команды Siri**. Эти 14 действий используют выбранный в приложении дневник, требуют локальной аутентификации и не требуют сервера или профиля выгрузки. Право на Pro проверяется при каждом запуске действия. Виджеты остаются бесплатными.

В режиме монетизации покупка открывает весь раздел [«Здоровье»](Health.md): прививки, осмотры и визиты, историю, настройки, зашифрованные копии, ссылки на визиты, напоминания и фоновые операции, включая синхронизацию там, где она доступна. Отзыв покупки закрывает доступ и сохранение из открытых редакторов, останавливает фоновые операции и снимает запланированные напоминания, но не удаляет сохранённую историю. Обычный импорт и экспорт дневника и PDF не требуют «Малыш Про».

В разделе **Настройки → Данные дневника** экспорт и импорт полного JSON бесплатны, как и PDF-отчёт в профиле ребёнка. **Расширенный экспорт** (`diary.export.auto`) открывает экран, на котором сразу доступны настройки компактного отчёта и автоэкспорта: отдельного экрана отчёта нет. Помимо календарных дат можно выбрать скользящие последние 1, 2, 3, 4, 5, 6, 8, 10, 12 или 24 часа. Без Pro обе возможности скрыты за кликабельными замками. Нажатие открывает модальный экран Pro (`.sheet`), крестик `diary.pro.dismiss` возвращает на экран расширенного экспорта. Кнопка справки `diary.auto.guide` открывает знакомство с автоэкспортом.

Отправку по расписанию запускает только [автоматизация iOS в «Командах»](DiaryExportShortcuts.md). У действия «Отправить дневник на сервер» два обязательных параметра: «Дневник» из настроенных дневников с включённым автоэкспортом и «Период» без значения по умолчанию. Для автоматизации оба параметра задают заранее. Вариант «Весь дневник» отправляет тот же компактный JSON со всеми записями и замерами, что и ручная кнопка «Выгрузить весь дневник»; отправку можно повторять без ограничения числа выгрузок. Ручная кнопка «Отправить сейчас» использует период из блока «Отчёт за период» (по умолчанию «Последние 7 дней», можно задать свои даты). С версии 1.25.1 [компактный JSON](DiaryExportAPI.md) включает заметки к записям и замерам за любой период, в том числе в ручных отправках и ранее настроенных автоматизациях. Отдельного переключателя для заметок нет. Исходный архив и фотографии не отправляются.

В форме сервера периода нет. Валидные изменения сохраняются автоматически после ввода, а подключение можно проверить одним нажатием. Владелец настройки видит и редактирует [HTTP-заголовки](DiaryExportAPI.md#http-доставка) прямо в форме, без отдельного поля токена и кнопок показа или скрытия; заголовки хранятся в Keychain. После проверки на вымышленных данных достаточно включить переключатель «Автоэкспорт». Смена адреса или заголовков сбрасывает журнал отправок и привязку команд: после новой проверки и включения автоэкспорта заново выберите «Дневник» в «Командах».

Приложение и холодный запуск из «Команд» одинаково читают [currentEntitlements](https://developer.apple.com/documentation/storekit/transaction/currententitlements) без загрузки SKU. Подписка [Transaction.updates](https://developer.apple.com/documentation/storekit/transaction/updates) принимает и незавершённые транзакции при запуске. Подтверждённая покупка предоставляет доступ до вызова [finish()](https://developer.apple.com/documentation/storekit/transaction/finish()). Цена связана с ID витрины StoreKit; если витрина меняется во время подтверждения, [StoreKit останавливает покупку](https://developer.apple.com/documentation/storekit/product/purchaseoption/onstorefrontchange(shouldcontinuepurchase:)), а приложение обновляет цену. [AppStore.sync()](https://developer.apple.com/documentation/storekit/appstore/sync()) вызывается только по кнопке восстановления: система может запросить аутентификацию.

## Проверка PL

В Dev с включённой монетизацией: **Настройки → Тестирование → StoreKit / Без покупки / С доступом**. Два последних режима проверяют интерфейс без покупки; для проверки транзакций используйте StoreKit. Для UI-тестов `--ui-testing` без флагов Pro оставляет обычное состояние `.free`; `--pro-locked` и `--pro-unlocked` явно подменяют его для проверки платного интерфейса.

Обычная схема проверяет таблицу доступа в `MalyshProTests`. Для локальной интеграции после штатной генерации выберите схему `MalyshStoreKit`. Run использует `Resources/Malysh.storekit`, а Test передаёт `MALYSH_STOREKIT_TESTS=1` в существующий `MalyshTests`, где `SKTestSession` открывает тот же файл из тестового bundle. Без флага интеграционные тесты пропускаются, в `Malysh.app` файла нет.

На iOS 27 `SKTestSession` нужно создать до первого обращения тестового процесса к StoreKit: уже открытое Sandbox-соединение может не переключиться. Перед покупкой и восстановлением тесты проверяют подписанную `AppTransaction` с окружением `.xcode`, наличие SKU и текущую витрину. При ошибке не входите в Sandbox: проверьте ранние обращения к StoreKit в тестовом процессе и повторите локальную схему из Xcode.

```sh
xcodebuild -workspace Malysh.xcworkspace -scheme MalyshStoreKit \
  -destination 'platform=iOS Simulator,id=<UDID симулятора worktree>' \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- -parallel-testing-enabled NO \
  -only-testing:MalyshTests/MalyshStoreKitTests test
```

- **Локально:** покупка и завершение транзакции; чтение на новом экземпляре и восстановление; отказ и отмена; ошибка загрузки SKU и повтор; Ask to Buy с подтверждением; возврат и закрытие доступа. Вручную проверьте системное окно и отмену, возврат и отказ Ask to Buy через **Debug → StoreKit → Manage Transactions**. При смене витрины во время подтверждения цена обновляется, а покупка по старой цене не проходит. После утраты права проверьте, что полный JSON и PDF по-прежнему доступны, а компактный отчёт и отправка закрыты.
- **Sandbox на iPhone / TestFlight:** без локальной конфигурации, с идентичностью `dev.dimensi.malysh` (`.dev` — другое приложение). С Sandbox Apple Account проверьте фактический SKU и цену, покупку, восстановление после переустановки, холодную команду, Ask to Buy и смену витрины. В TestFlight покупки также проходят в Sandbox без списания, но проверяется уже доставленная beta-сборка.
- **Family Sharing:** локальный файл проверяет флаг, но `SKTestSession` не создаёт семейство Apple Accounts. Создайте Sandbox Test Family с аккаунтами одной витрины, включите Share Purchases. Купите на аккаунте организатора, проверьте доступ участника без новой покупки, затем выключите sharing или исключите участника и проверьте отзыв у него при сохранённом доступе владельца. Это не проверка CloudKit sharing.

Apple: [StoreKit Testing in Xcode](https://developer.apple.com/documentation/xcode/setting-up-storekit-testing-in-xcode), [Xcode, Sandbox и TestFlight](https://developer.apple.com/documentation/storekit/testing-at-all-stages-of-development-with-xcode-and-the-sandbox), [Sandbox Test Families](https://developer.apple.com/help/app-store-connect/test-in-app-purchases/manage-sandbox-apple-account-settings).

## App Store Connect (вручную)

Локализации карточки и товара подготовлены в `Publication/AppStore/metadata/` (см. README рядом): основной язык публикации не меняется, добавляется американский английский. Казахский интерфейс приложения поставляется в сборке, но App Store Connect не поддерживает казахский язык метаданных; карточка для Казахстана использует доступную локализацию магазина. Загрузка метаданных и production-развёртывание выполняются только при наличии авторизации App Store Connect.

1. **Business:** Account Holder принимает Paid Apps Agreement и заполняет банковские и налоговые данные. Для Sandbox соглашение должно быть **Active**. [Документация Apple](https://developer.apple.com/help/app-store-connect/configure-in-app-purchase-settings/overview-for-configuring-in-app-purchases).
2. **Apps → Малыш → Monetization → In-App Purchases:** открыть существующий товар `dev.dimensi.malysh.pro` (Apple ID товара `6847313662`), проверить тип **Non-Consumable**, Reference Name `Malysh Pro`, цену и территории. Дозаполнить локализации (имя 2–30 символов, описание до 45): `Малыш Про` / `Отчёты за период и автоэкспорт дневника`, `Malysh Pro` / `Diary period reports and automated export`. Перед включением Family Sharing подтвердить решение: выключить его после включения нельзя. [Редактировать IAP](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/view-and-edit-in-app-purchase-information) · [Family Sharing](https://developer.apple.com/help/app-store-connect/configure-in-app-purchase-settings/turn-on-family-sharing-for-in-app-purchases).
3. **Review Information:** приложить приватный App Review Screenshot по шагам ниже. Вставить Review Notes и приложить первый IAP к новой версии приложения перед отправкой. [Метаданные](https://developer.apple.com/help/app-store-connect/reference/in-app-purchase-information) · [Отправить IAP](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase).
4. **Privacy:** сверить политику сайта, App Privacy и реализацию. Данные идут напрямую на HTTPS-сервер пользователя; получатель может их хранить по своим правилам. Отметки App Privacy сверяются со всеми потоками, включая партнёров, а не меняются автоматически из-за IAP. [App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/) · [Manage app privacy](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy).
5. **Offer Codes (опционально):** создать предложение у Non-Consumable и проверить Sandbox Code. Для генерации one-time-use и custom codes приложение должно быть **Ready for Distribution**, а IAP — **Approved**. Использовать погашение в App Store или Apple redemption URL; это право StoreKit, не внешний платёж и не собственный код разблокировки. [Create offer codes](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/create-offer-codes-for-in-app-purchases).

[HIG: Apple In-App Purchase](https://developer.apple.com/design/human-interface-guidelines/apple-in-app-purchase) · [App Review Guidelines (3.1, 4.10, 5.1)](https://developer.apple.com/app-store/review/guidelines/).

Экран «Малыш Про» перечисляет преимущества, в том числе «Здоровье: прививки, осмотры и визиты», и заранее сообщает, что для автоэкспорта нужен свой HTTPS-получатель. Главная кнопка показывает локализованную цену StoreKit; рядом указано, что покупка разовая, без подписки. «Восстановить покупку» — вторичное действие. См. [Apple HIG: Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons).

Покупку подтверждает системное окно StoreKit, без дополнительного диалога приложения. Ожидание, отмена и ошибки отображаются на самом экране, не прерывая навигацию. Подтверждённым доступом и восстановлением по-прежнему управляет `MalyshPro`: когда доступ появляется, можно перейти к настройке получателя. См. [Apple HIG: Alerts](https://developer.apple.com/design/human-interface-guidelines/alerts).

### App Review Screenshot

1. В Xcode выберите `MalyshStoreKit` и уже выделенный этому worktree iPhone Simulator. Перед съёмкой удалите тестовые покупки из **Debug → StoreKit → Manage Transactions**.
2. Запустите приложение, создайте тестовый дневник без реальных данных ребёнка и откройте **Настройки → Данные дневника → Расширенный экспорт**. Нажмите одну из заблокированных возможностей. На модальном экране должны быть видны предложение Pro, цена и кнопка покупки.
3. Нажмите кнопку снимка экрана симулятора в [Device Hub](https://developer.apple.com/documentation/xcode/capturing-screenshots-and-videos-from-devices) и сверьте нативное разрешение снимка с [поддерживаемыми спецификациями App Store](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/). Не снимайте окно Simulator с рамкой и не изменяйте размер изображения вручную. Загрузите снимок в **Review Information**, не в публичные скриншоты приложения.

### App Review Notes (EN)

**Перед отправкой на ревью:** владелец продукта предоставляет действующий приватный HTTPS URL тестового получателя и, если нужны, тестовые заголовки. Проверьте, что URL доступен ревьюеру и принимает синтетическую проверку и выгрузку из демонстрационного дневника с `2xx`. Подставьте рабочий URL, метод и необходимые инструкции доступа в приватные Review Notes. Не отправляйте шаблон с нерабочим URL.

> Malysh Pro (`dev.dimensi.malysh.pro`) is a one-time, non-consumable In-App Purchase for Malysh’s Health section (vaccinations, checkups, and visits), compact JSON reports for a selected period, one server export action in Shortcuts, and 14 care actions in Siri and Shortcuts. Full JSON export and import, PDF reports, and widgets are free. Siri and Shortcuts invoke Malysh features; the purchase does not unlock Siri, Shortcuts, or any built-in Apple capability (Guideline 4.10).
>
> Open Settings → Diary Data → Advanced Export (Настройки → Данные дневника → Расширенный экспорт). Tap either locked feature to open the Pro sheet with the StoreKit price, purchase and Restore Purchases. Use the close button to return to Advanced Export. Access always requires a verified StoreKit entitlement, even if the configured price is zero. There are no external payments, purchase links, or other purchase mechanisms.
>
> Open Settings → Siri Shortcuts (Настройки → Команды Siri) to find the additional actions: open feeding, diaper, sleep, or history; control nursing and sleep timers; log a wet diaper or a bottle amount in mL; and retrieve the latest feeding, today's sleep, or a period summary. Each run checks the Pro entitlement. These actions use the diary selected in Malysh and require local device authentication, but no export profile or receiver.
>
> To review delivery, create a test diary with fictional entries and measurements, including fictional notes. After unlocking Pro, enter the private HTTPS receiver supplied in these notes, its method (POST, PUT or PATCH), and any required headers. Valid edits are saved automatically after entry, or you can run the connection test with one tap without saving separately. Header values are visible and editable in the owner's form without show/hide controls and are stored in the device Keychain. The connection test sends only built-in synthetic data and does not read the diary. After it succeeds, turn on Auto Export (Автоэкспорт); there is no separate consent prompt. With Auto Export on, tap Export Entire Diary (Выгрузить весь дневник) to manually send all entries and measurements as compact JSON, not the original archive. Both requests go directly to the configured receiver; no developer proxy receives the exports.
>
> Starting in version 1.25.1, compact JSON includes entry and measurement notes when present (the optional `note` field). This applies to every period, manual exports and deliveries, and existing Shortcuts automations. There is no separate toggle for notes. The JSON does not include photos or separate fields for profile names and IDs. Note text may contain personal information. The local delivery log does not store notes.
>
> To review Shortcuts, add Send Diary to Server (Отправить дневник на сервер), the only server export action. Explicitly select Diary (Дневник) and Period (Период); both are required and Period has no default. Set both in advance for an automation. Choose Entire Diary (Весь дневник) as the period to send the same compact JSON with all entries and measurements as Export Entire Diary. You can run it repeatedly without a limit on the number of exports. Only configured diaries with Auto Export enabled are offered. There is no period setting in the server form. Changing the address or headers resets the delivery history and invalidates the shortcut’s diary selection. Secrets are not carried over to a changed URL. Test the connection again, turn Auto Export back on, and reselect Diary in Shortcuts. Do not use real child data for review.
