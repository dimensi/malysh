# Малыш Pro: StoreKit, проверка и публикация

Apple ID существующего товара в App Store Connect: **6847313662**. SKU `dev.dimensi.malysh.pro` — разовая покупка типа **Non-Consumable**, не подписка. `$0.99` — цена в локальной конфигурации для витрины США; приложение показывает `Product.displayPrice`.

## Право доступа

| Действующее подтверждённое право StoreKit | Витрина App Store | Доступ |
| --- | --- | --- |
| Собственное или семейное | Любая, в том числе неизвестная | `purchased` |
| Нет | `RUS` | `regional`: бесплатно, не переносится при смене витрины |
| Нет, последняя подтверждённая транзакция отозвана | Другая или неизвестная | `revoked` |
| Нет | Другая или неизвестная | `locked` |

До первого чтения — `checking`, без права отправки. `RUS` — [трёхбуквенный код витрины Apple](https://developer.apple.com/documentation/storekit/storefront/countrycode), не язык, часовой пояс или регион iPhone. В `RUS` отзыв лишает покупки, а не независимого регионального доступа. Семейная покупка не даёт прав на чужой дневник. Отмена, ожидание и неподтверждённая транзакция не открывают Pro. Полный и компактный ручной JSON бесплатны.

Приложение и холодный запуск из «Команд» одинаково читают [currentEntitlements](https://developer.apple.com/documentation/storekit/transaction/currententitlements) и текущую витрину, без загрузки SKU. Подписка [Transaction.updates](https://developer.apple.com/documentation/storekit/transaction/updates) принимает и незавершённые транзакции при запуске. Подтверждённая покупка предоставляет доступ до вызова [finish()](https://developer.apple.com/documentation/storekit/transaction/finish()). Цена связана с ID витрины StoreKit; если витрина меняется во время подтверждения, [StoreKit останавливает покупку](https://developer.apple.com/documentation/storekit/product/purchaseoption/onstorefrontchange(shouldcontinuepurchase:)), а приложение обновляет цену и доступ. [AppStore.sync()](https://developer.apple.com/documentation/storekit/appstore/sync()) вызывается только по кнопке восстановления: система может запросить аутентификацию.

## Проверка PL

Обычная схема проверяет таблицу доступа в `MalyshProTests`. Для локальной интеграции после штатной генерации выберите схему `MalyshStoreKit`. Run использует `Resources/Malysh.storekit`, а Test передаёт `MALYSH_STOREKIT_TESTS=1` в существующий `MalyshTests`, где `SKTestSession` открывает тот же файл из тестового bundle. Без флага интеграционные тесты пропускаются, в `Malysh.app` файла нет.

На iOS 27 `SKTestSession` нужно создать до первого обращения тестового процесса к StoreKit: уже открытое Sandbox-соединение может не переключиться. Перед покупкой и восстановлением тесты проверяют подписанную `AppTransaction` с окружением `.xcode`, наличие SKU и текущую витрину. При ошибке не входите в Sandbox: проверьте ранние обращения к StoreKit в тестовом процессе и повторите локальную схему из Xcode.

```sh
xcodebuild -workspace Malysh.xcworkspace -scheme MalyshStoreKit \
  -destination 'platform=iOS Simulator,id=<UDID симулятора worktree>' \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- -parallel-testing-enabled NO \
  -only-testing:MalyshTests/MalyshStoreKitTests test
```

- **Локально:** покупка и завершение транзакции; чтение на новом экземпляре и восстановление; отказ и отмена; ошибка загрузки SKU и повтор; Ask to Buy с подтверждением; возврат и закрытие доступа; региональный доступ при смене витрины без покупки. Вручную проверьте системное окно и отмену, возврат и отказ Ask to Buy через **Debug → StoreKit → Manage Transactions**. Проверьте также смену витрины во время подтверждения: покупка по старой цене не проходит; цена и доступ обновляются без сообщения об ошибке оплаты. После утраты права проверьте, что ручной JSON работает, а отправка больше не выполняется.
- **Sandbox на iPhone / TestFlight:** без локальной конфигурации, с идентичностью `dev.dimensi.malysh` (`.dev` — другое приложение). С Sandbox Apple Account проверьте фактический SKU и цену, покупку, восстановление после переустановки, холодную команду, Ask to Buy и смену витрины. В TestFlight покупки также проходят в Sandbox без списания, но проверяется уже доставленная beta-сборка.
- **Family Sharing:** локальный файл проверяет флаг, но `SKTestSession` не создаёт семейство Apple Accounts. Создайте Sandbox Test Family с аккаунтами одной витрины вне `RUS`, включите Share Purchases. Купите на аккаунте организатора, проверьте доступ участника без новой покупки, затем выключите sharing или исключите участника и проверьте отзыв у него при сохранённом доступе владельца. Это не проверка CloudKit sharing.

Apple: [StoreKit Testing in Xcode](https://developer.apple.com/documentation/xcode/setting-up-storekit-testing-in-xcode), [Xcode, Sandbox и TestFlight](https://developer.apple.com/documentation/storekit/testing-at-all-stages-of-development-with-xcode-and-the-sandbox), [Sandbox Test Families](https://developer.apple.com/help/app-store-connect/test-in-app-purchases/manage-sandbox-apple-account-settings).

## App Store Connect (вручную)

1. **Business:** Account Holder принимает Paid Apps Agreement и заполняет банковские и налоговые данные. Для Sandbox соглашение должно быть **Active**. [Документация Apple](https://developer.apple.com/help/app-store-connect/configure-in-app-purchase-settings/overview-for-configuring-in-app-purchases).
2. **Apps → Малыш → Monetization → In-App Purchases:** открыть существующий товар `dev.dimensi.malysh.pro` (Apple ID товара `6847313662`), проверить тип **Non-Consumable**, Reference Name `Malysh Pro`, цену и территории. Дозаполнить локализации (имя 2–30 символов, описание до 45): `Малыш Про` / `Автоэкспорт дневника на ваш сервер`, `Malysh Pro` / `Automate diary exports to your server`. Перед включением Family Sharing подтвердить решение: выключить его после включения нельзя. [Редактировать IAP](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/view-and-edit-in-app-purchase-information) · [Family Sharing](https://developer.apple.com/help/app-store-connect/configure-in-app-purchase-settings/turn-on-family-sharing-for-in-app-purchases).
3. **Review Information:** приложить приватный App Review Screenshot по шагам ниже. Вставить Review Notes и приложить первый IAP к новой версии приложения перед отправкой. Региональная льгота основана только на витрине StoreKit и раскрывается Apple; её приемлемость решает App Review. [Метаданные](https://developer.apple.com/help/app-store-connect/reference/in-app-purchase-information) · [Отправить IAP](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase).
4. **Privacy:** сверить политику сайта, App Privacy и реализацию. Данные идут напрямую на HTTPS-сервер пользователя; получатель может их хранить по своим правилам. Отметки App Privacy сверяются со всеми потоками, включая партнёров, а не меняются автоматически из-за IAP. [App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/) · [Manage app privacy](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy).
5. **Offer Codes (опционально):** создать предложение у Non-Consumable и проверить Sandbox Code. Для генерации one-time-use и custom codes приложение должно быть **Ready for Distribution**, а IAP — **Approved**. Использовать погашение в App Store или Apple redemption URL; это право StoreKit, не внешний платёж и не собственный код разблокировки. [Create offer codes](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/create-offer-codes-for-in-app-purchases).

[HIG: Apple In-App Purchase](https://developer.apple.com/design/human-interface-guidelines/apple-in-app-purchase) · [App Review Guidelines (3.1, 4.10, 5.1)](https://developer.apple.com/app-store/review/guidelines/).

Экран «Малыш Про» объясняет пользу автоэкспорта и заранее сообщает, что для него нужен свой HTTPS-сервер. Главная кнопка показывает локализованную цену StoreKit; рядом указано, что покупка разовая, без подписки. «Восстановить покупку» — вторичное действие, а ручной экспорт JSON и PDF остаётся бесплатным. В стеке навигации используется системная кнопка «Назад», в модальном экране — крестик. См. [Apple HIG: Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons).

Покупку подтверждает системное окно StoreKit, без дополнительного диалога приложения. Ожидание, отмена и ошибки отображаются на самом экране, не прерывая навигацию. Подтверждённым доступом и восстановлением по-прежнему управляет `MalyshPro`: когда доступ появляется, можно перейти к настройке получателя. См. [Apple HIG: Alerts](https://developer.apple.com/design/human-interface-guidelines/alerts).

### App Review Screenshot

1. В Xcode выберите `MalyshStoreKit` и уже выделенный этому worktree iPhone Simulator. В локальном StoreKit используйте витрину вне `RUS` (например, `USA`); перед съёмкой удалите тестовые покупки из **Debug → StoreKit → Manage Transactions**.
2. Запустите приложение, создайте тестовый дневник без реальных данных ребёнка и откройте **Настройки → Экспорт дневника → Автоэкспорт · Про**. На экране должны быть видны предложение Pro, цена и кнопка покупки.
3. Нажмите кнопку снимка экрана симулятора в [Device Hub](https://developer.apple.com/documentation/xcode/capturing-screenshots-and-videos-from-devices) и сверьте нативное разрешение снимка с [поддерживаемыми спецификациями App Store](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/). Не снимайте окно Simulator с рамкой и не изменяйте размер изображения вручную. Загрузите снимок в **Review Information**, не в публичные скриншоты приложения.

### App Review Notes (EN)

**Перед отправкой на ревью:** владелец продукта предоставляет действующий приватный HTTPS URL тестового получателя (и тестовый токен, если он нужен). Проверьте, что URL доступен ревьюеру и принимает тестовый POST и выгрузку из демонстрационного дневника с `2xx`. Подставьте рабочий URL и необходимые инструкции доступа в приватные Review Notes. Не отправляйте шаблон с нерабочим URL; создание или публикация сервера не входят в MVP.

> Malysh Pro (`dev.dimensi.malysh.pro`) is a one-time, non-consumable In-App Purchase for Malysh’s own automated diary export workflow. Shortcuts is only a system trigger for our own HTTPS feature, not a purchase of Shortcuts or any built-in Apple capability (Guideline 4.10). Both the full manual JSON export and the manual JSON report for a selected period are free.
>
> Open Settings → Diary Export → Auto Export · Pro (Настройки → Экспорт дневника → Автоэкспорт · Про) to see the feature, StoreKit price, Buy and Restore Purchases. On the Russian App Store storefront (StoreKit country code RUS), we make the same automation available at no charge and explicitly identify it as regional access, not a purchase. Use a non-RUS storefront to review the purchase flow. There are no external payments, purchase links, or other purchase mechanisms.
>
> To review delivery, create a test diary with fictional entries only. After unlocking Pro, enter the private HTTPS receiver URL supplied in these review notes and run the connection test. The first POST contains only built-in synthetic data, not records from the diary. After the test succeeds, explicitly consent to sending diary data, then use Send Now to send a second POST containing the selected test diary’s report. Both requests go directly to the configured receiver; no developer proxy receives the exports. A Shortcuts run uses the same access and consent checks. Do not use real child data for review.
