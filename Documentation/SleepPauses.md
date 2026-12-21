# Паузы сна: локальная сессия и общий дневник (Development)

Локальная реализация работает без CloudKit. Общий дневник имеет отдельный протокол ниже и доступен для проверки в CloudKit Development. Production не менялся. В старых записях поведение прежнее. Черновик не закрывает #152.

## Запись и команды

- Исходный `CareEvent` остаётся адресуемым активным таймером. После первой паузы в его существующем JSON payload появляется `sleepSession`: закрытые фактические отрезки, время текущей паузы или открытого отрезка и ревизия команды. Схема Core Data/CloudKit не меняется.
- Команды паузы и продолжения задают желаемое состояние, ID дневника и таймера, ожидаемую ревизию и UUID команды. Противоречащие более свежей ревизии, повторные и нулевые/обратные по времени переходы не изменяют запись. ID отрезка выделяется при возобновлении и затем хранится, а не пересоздаётся при повторном завершении.
- При завершении в одной транзакции Core Data со строгой проверкой сохранённой версии меняется исходная запись и создаются дополнительные. ID исходной записи остаётся у первого отрезка; все отрезки содержат `sleepSessionID` исходной сессии. Последняя незакрытая пауза не превращается в запись. Повторный финиш видит уже завершённый корень. В UI одна дельта записей, без перегрузки истории. Удаление/изменение отдельной завершённой записи остаётся обычной операцией дневника.
- Суммарное время сна и системный таймер выводятся из абсолютных отметок, не из счётчиков с записью каждую секунду. Состояние переживает переоткрытие по payload.
- Паузы доступны только новому таймеру с признаком локального происхождения (либо восстановленной расширенной сессии из локальной копии). Старый таймер без признака не получает паузы после выключения iCloud: его запись могла уже быть отражена у партнёра. iCloud нельзя включить, пока не завершится любой активный таймер с этим локальным признаком, даже если паузы ещё не было. Признак снимается при завершении и не переносится в архив; хранится локально на живой записи. Импорт такого активного таймера в синхронизируемый дневник отклоняется. Старый удалённый путь завершения не исполняется для extended payload.

## Почему семейный режим не использует обычный mirroring

SQL/Core Data транзакция на одном устройстве не является транзакцией двух офлайн-устройств. CloudKit mirroring различает записи по идентичности строки, а не по UUID внутри payload. Даже одинаковый UUID вставленной части на двух устройствах сам по себе не исключит два зеркальных объекта. Старая сборка при записи может отвергнуть незнакомую команду или не сохранить новые поля. Локальная проверка CAS одного payload не решает ни конфликт двух участвующих хранилищ, ни старое завершение через удалённую карточку.

Перед выдачей локальной версии проверить на настоящих часах длину передач WatchConnectivity после множества пауз. История не обрезается для транспорта; максимальный успешный объём на устройстве не измерен.

Перед установкой прежней сборки на том же устройстве завершите активный сон с паузами. Безопасный downgrade с таким активным таймером не поддержан: старая сборка не знает расширенного payload.

## Shared diary development slice

The shared mode uses app-owned CloudKit records in the family's existing
zone-wide share, not records inserted independently by both devices. A diary
head serializes active start/phase/finalization and immutable command receipts
fence retries, including a lost server acknowledgement and the idle → active →
idle stale-start case. The head and addressed session/receipt are committed in
one zone-atomic CAS. The final session projects real sleep spans into normal
history/statistics/exports, with stable child addresses for edits and deletion,
without mirrored shadow rows. Linked receipts reconcile changed session IDs
since a protected local checkpoint; first load traverses linked session history.

A phone persists one addressed command before attempting delivery. The
confirmed state remains visible while the request is pending; replay never
targets a newer timer. Watch retains its proposal until a definitive receipt;
foreground and best-effort Apple-only head notifications trigger reconciliation.
No custom relay receives shared pause content. Live Activities update from
confirmed state on the running device; do not assume a partner's never-launched
app can push-start a Live Activity on its Lock Screen.

Development only: sign for CloudKit Development and set
`MALYSH_ENABLE_DEVELOPMENT_SHARED_SLEEP=1` in the Debug run scheme on both devices.
The share owner must explicitly enable after both phones
update and any legacy sleep timer finishes. Old versions never mutate the app's
v2 records, but can still create an independent old timer; this is an unsupported
mixed-version state, and the UI must not silently combine the two. Verify both
parent accounts in disposable CloudKit Development before enabling release:
owner/guest write access, readonly/revoked guest, CKShare compatibility alongside
Core Data, offline launch/kill during outbox replay, full terminal edits and exports,
Watch and Live Activity, permission loss and sharing termination. App-owned
records currently live in the share zone: stop-sharing/zone migration must be
verified or safely fenced before any rollout, including owner history continuity.
No Production schema or record operations were performed for this draft.

Before promoting to Release, verify owner retention after Stop Sharing and re-sharing from a fresh installation. Do not assume that moving Core Data rows will move custom records. If CloudKit preserves the old private zone, store a separate owner-private recovery locator and migrate explicitly; otherwise establish a recoverable archive before enabling production. Deleting a diary after confirmation is a different operation from ending team access.
