# Вехи первого года: контракт интеграции

Контракт для шести параллельных исполнителей. Ниже новые сигнатуры, а не описание уже существующих API. Блоки Swift задают имена, типы, изоляцию и параметры; тела опущены. Типы значений — `struct` с неизменяемыми полями, указанными conformances и `internal` memberwise-init без значений по умолчанию (если не оговорено иное). Порядок параметров — порядок полей. Сначала согласуем изменения этого файла, затем меняем обе стороны границы.

## Флаг запуска

В Release `MilestoneFeature.isEnabled` всегда `true`: аргументы `--enable-milestones` и `--disable-milestones` и сохранённый выбор Debug на него не влияют. В Debug вехи по умолчанию выключены. Только Debug-приложение с bundle ID `dev.dimensi.malysh.dev` запоминает явный запуск с `--enable-milestones` в локальных настройках и сохраняет доступ к вехам при следующем запуске без аргументов. `--disable-milestones` очищает сохранённый выбор и имеет приоритет при наличии обоих аргументов. В тестовых режимах, при инициализации схемы CloudKit и в остальных Debug-сборках вехи включаются только аргументом `--enable-milestones`, без чтения и записи сохранённого выбора. `--milestone-fixture` только подготавливает дневник с подтверждённой датой рождения и сам по себе вехи не включает.

`AppStore` и `WidgetRouteInbox` принимают `milestonesEnabled: Bool = MilestoneFeature.isEnabled` для изолированных проверок. При выключенном флаге lifecycle не обращается к репозиторию вех, карточка, коллекция и настройка уведомлений скрыты, а входящий маршрут вехи игнорируется и не вытесняет маршруты дневника и здоровья. Очистка ранее запланированных и доставленных уведомлений затрагивает только идентификаторы с префиксом `milestone.`.

## 0. Основание в текущем коде

- [`Domain.swift`](../../Sources/Domain.swift): `Baby.id: UUID`, `name: String`, `birthDate: Date`, `birthDateConfirmed: Bool`, `birthDay: CivilDay?`, `birthTime: CivilTime?`, `birthTimeZoneIdentifier: String?`; `CivilDay` уже `Codable, Sendable, Equatable` и содержит `year/month/day: Int`. `CareEvent` — `Codable, Sendable, Equatable`; виды ровно `.breast`, `.bottle`, `.diaper`, `.sleep`.
- [`ChildProfile.swift`](../../Sources/ChildProfile.swift): `ChildMeasurement.type: MeasurementType` (`.weight`, `.height`, `.headCircumference`), `measuredAt: Date`, `value: Double` (граммы / сантиметры). `Baby.ageLabel` форматирует возраст, а не определяет границы вех.
- [`CompactDiaryRead.swift`](../../Sources/CompactDiaryRead.swift): образец адресного фонового чтения `BabyRecord` / `EventRecord` / `MeasurementRecord`, ограничения по физическому store, отмены и проверки `Persistence.generation`. Core Data payload исходного дневника декодируется существующим способом; V6 `kind/endAt` не авторитетны для legacy/mixed-client строк.
- [`Architecture.md`](../../Documentation/Architecture.md): `DiaryReader` — фоновые durable-snapshot/history; `AppStore` — `@MainActor` UI-проекция; `DiaryOutputCoordinator` — системные outputs. Pending partner overlay не является сохранённым дневником. Навигация: `DiaryRootView` ждёт готовности, `ContentView` владеет вкладками/modal, `ChildProfileView` — destination профиля, `MalyshApp` / delegate получает ответы `UNUserNotificationCenter`.

## 1. Домен, календарь, wire-типы и отметка просмотра

```swift
enum MilestoneKind: String, Codable, CaseIterable, Hashable, Sendable {
    case week01, month01, month02, month03, month04, month05, month06
    case month07, month08, month09, month10, month11, month12
}
struct MilestoneID: Codable, Hashable, Sendable {
    let babyID: UUID
    let kind: MilestoneKind
}
struct MilestonePeriod: Codable, Equatable, Sendable {
    let startDay: CivilDay
    let endDayExclusive: CivilDay
    let start: Date
    let endExclusive: Date
}
struct MilestoneWindow: Codable, Equatable, Sendable, Identifiable {
    let id: MilestoneID
    let timeZoneIdentifier: String
    let birthDay: CivilDay
    let period: MilestonePeriod
    let monthPeriods: [MilestonePeriod]
}
enum MilestoneCalendar {
    static func windows(for baby: Baby) -> [MilestoneWindow]
}
enum MilestoneStatus: String, Codable, Sendable, Equatable {
    case preliminary, complete
}
struct MilestonePayload: Codable, Equatable, Sendable, Identifiable {
    let schemaVersion: Int
    let window: MilestoneWindow
    let babyName: String
    let asOf: Date
    let status: MilestoneStatus
    let illustrationID: String
    let totalDays: Int
    let livedDays: Int
    let coverage: MilestoneCoverage
    let totals: MilestoneMetrics
    let daily: [MilestoneDaySummary]
    let months: [MilestoneMonthSummary]
    let yearlyStatistics: MilestoneMetrics?
    var id: MilestoneID { get }
}
struct MilestoneSnapshot: Codable, Equatable, Sendable, Identifiable {
    let payload: MilestonePayload
    let generatedAt: Date
    let revision: Int
    var id: MilestoneID { get }
}
struct MilestoneViewerID: Codable, Hashable, Sendable {
    let rawValue: String
}
struct MilestonePersonalState: Codable, Equatable, Sendable {
    let viewedAt: Date?
    let offeredNotificationAt: Date?
}
@MainActor protocol MilestonePersonalStoring {
    func state(for id: MilestoneID, viewer: MilestoneViewerID) -> MilestonePersonalState
    func markViewed(_ id: MilestoneID, viewer: MilestoneViewerID, at: Date)
    func markNotificationOffered(_ id: MilestoneID, viewer: MilestoneViewerID, at: Date)
}
```

Домен владеет оболочками payload/snapshot; типы полей расчёта из §2 владеет исполнитель 2. Обе вычисляемые `id` делегируют `window.id`; в JSON не дублируются. `schemaVersion == 1`.

Григорианский календарь; зона — валидная `Baby.birthTimeZoneIdentifier`, иначе фиксированная UTC (согласованность устройств важнее зоны устройства). День рождения — подтверждённый `birthDay`, иначе для подтверждённого legacy-профиля `CivilDay(date: birthDate, timeZone: zone)`. Неподтверждённый профиль даёт `[]`. Вехи используют **начало гражданского дня**, не час рождения. Границы `A(n)` вычисляются независимо от исходного дня рождения: сдвиг года/месяца на `n`, день `min(день рождения, число дней целевого месяца)`; не цепочкой от предыдущего clamp. Пример 31.01 → 28/29.02 → 31.03. Даты `Date` — начала соответствующих гражданских дней в закреплённой зоне, дни добавляются календарём, не `86_400` секундами.

В порядке `week01, month01…month12`: неделя `[A(0), день рождения + 7 дней)`; каждый месяц, **включая `month12`**, — `[A(n-1), A(n))`. У `month12` ровно 12 отдельных `[A(n-1), A(n))` в `monthPeriods`; у остальных `monthPeriods == []`. Веха наступила, когда `CivilDay(asOf)` в локальной зоне устройства равна или позже `endDayExclusive`; это условие показа/генерации, не сдвиг границ статистики. Если по часам устройства дата уже наступила, но `asOf < period.endExclusive` в закреплённой зоне, расчёт обрезается по фактическому `asOf` и новый снимок остаётся preliminary до закрытия периода. День конца не входит; неделя намеренно пересекается с первым месяцем. Правка рождения пересчитывает окно того же ID; состояние просмотра этим не сбрасывается. `illustrationID == kind.rawValue`; `totalDays` — календарное число дней в `period`; `livedDays` — календарное число дней от `window.birthDay` до `period.endDayExclusive`, не возраст на момент позднего refresh.

Персональное состояние локально, не в Core Data/CKShare и не в JSON payload: ключ `(viewer, babyID, kind)`, даты монотонно сохраняют первое действие. Исполнитель 1 предоставляет реализацию в `UserDefaults` и инициализатор `MilestonePersonalStore.init(defaults: UserDefaults)`; исполнитель 4 передаёт стабильный ID подтверждённого аккаунта в отдельном namespace, для действительно локального режима — отдельный стабильный локальный ID. Не подставлять локального пользователя вместо ещё не определённого iCloud-аккаунта, не использовать имя родителя и не обещать синхронизацию просмотров между устройствами. Открытие детали/празднования фиксирует просмотр после разрешения маршрута; доставка, тап по ещё не разрешённой ссылке, построение карточки и replay отметку не создают.

## 2. Чистая агрегация и JSON

```swift
struct MilestoneFeedingMetrics: Codable, Equatable, Sendable {
    let breastCount: Int
    let breastLeftSeconds: Double
    let breastRightSeconds: Double
    let formulaCount: Int
    let formulaML: Int
    let expressedCount: Int
    let expressedML: Int
}
struct MilestoneDiaperMetrics: Codable, Equatable, Sendable {
    let wetOnlyCount: Int
    let dirtyOnlyCount: Int
    let mixedCount: Int
    let stoolColors: [String: Int]
    let stoolConsistencies: [String: Int]
    let bloodReportedCount: Int
    let mucusReportedCount: Int
}
struct MilestoneSleepMetrics: Codable, Equatable, Sendable {
    let count: Int
    let totalSeconds: Double
    let longestSeconds: Double
}
struct MilestoneMeasurementPoint: Codable, Equatable, Sendable {
    let measuredAt: Date
    let value: Double
}
struct MilestoneMeasurementSummary: Codable, Equatable, Sendable {
    let count: Int
    let first: MilestoneMeasurementPoint?
    let last: MilestoneMeasurementPoint?
}
struct MilestoneGrowthMetrics: Codable, Equatable, Sendable {
    let weight: MilestoneMeasurementSummary
    let height: MilestoneMeasurementSummary
    let headCircumference: MilestoneMeasurementSummary
}
struct MilestoneMetrics: Codable, Equatable, Sendable {
    let feeding: MilestoneFeedingMetrics
    let diapers: MilestoneDiaperMetrics
    let sleep: MilestoneSleepMetrics
    let growth: MilestoneGrowthMetrics
}
struct MilestoneDaySummary: Codable, Equatable, Sendable {
    let dayIndex: Int
    let day: CivilDay
    let metrics: MilestoneMetrics
}
struct MilestoneCoverage: Codable, Equatable, Sendable {
    let daysWithEvents: Int
    let daysWithMeasurements: Int
    let daysWithAnyData: Int
    let eventCount: Int
    let measurementCount: Int
}
struct MilestoneMonthSummary: Codable, Equatable, Sendable {
    let ageMonth: Int
    let period: MilestonePeriod
    let metrics: MilestoneMetrics
}
enum MilestoneAggregation {
    static func makePayload(
        window: MilestoneWindow, babyName: String, events: [CareEvent],
        measurements: [ChildMeasurement], asOf: Date, status: MilestoneStatus
    ) -> MilestonePayload
}
enum MilestoneJSON {
    static func encodePayload(_ payload: MilestonePayload) throws -> Data
    static func decodePayload(_ data: Data) throws -> MilestonePayload
    static func encode(_ snapshot: MilestoneSnapshot) throws -> Data
    static func decode(_ data: Data) throws -> MilestoneSnapshot
}
```

- Вызов `makePayload` только для наступившего окна. Фильтровать `babyID == window.id.babyID`. Передавать сохранённые уникальные записи, включая начатый до окна сон. `daily` включает пустые дни (нули, пустые словари, `nil`), `dayIndex` — от 0 внутри `period`. У `month12` `period/daily/totals/coverage` относятся только к 12-му месяцу, `months` — все 12 месяцев возраста (1…12), `yearlyStatistics` — `[A(0), A(12))`; иначе `months == []`, `yearlyStatistics == nil`. Итоги вычисляются по исходным записям, не сложением дневных summary. `coverage` — счётчики, не проценты: `eventCount` и `measurementCount` по правилам включения в totals, `daysWithEvents`/`daysWithMeasurements` — дни с ненулевым соответствующим дневным счётчиком, `daysWithAnyData` — их объединение.
- Бутылочка относится к `start`: `.formula` / `.expressed`, `volumeML` в мл, независимо от `end`; `excludedFromReminders` не исключает кормление из статистики. Завершённая грудь относится целиком ко дню `start`, `leftSeconds/rightSeconds` — сохранённые секунды сторон, без пропорционального распределения и без живого пересчёта. Незавершённую грудь не включать в count/seconds. Запись груди с `end > asOf` ещё не завершена для этого снимка.
- Подгузник относится к `start`; общее число — сумма трёх полей, мокрых — `wetOnlyCount + mixedCount`, стул — `dirtyOnlyCount + mixedCount`. Считать указанные `stoolDetails.color/consistency` по их raw wire-кодам (включая `.unknown`), для `containsBlood/containsMucus` только явно `true`. Отсутствие данных не интерпретировать как отрицание.
- Сон: обрезать `[start, min(end ?? asOf, asOf))` до среза и отбросить пустые интервалы. `count` — число записей с ненулевым пересечением, дневные counts неаддитивны. `totalSeconds` и `longestSeconds` — сумма и максимум объединённых перекрывающихся интервалов; соседство без пересечения не удлиняет отдельный сон. Активный сон даёт предварительные секунды. Агрегатор переносит переданный `status` без изменений; критерии `.complete` задаёт репозиторий (§3).
- Измерения — по `measuredAt`, в каждом типе first/last по `(measuredAt, UUID.uuidString)` по возрастанию. Единицы: `weight` — г, `height/headCircumference` — см. Все моментальные записи учитываются при `start/measuredAt <= asOf` и принадлежности `[slice.start, slice.endExclusive)`. Заметки, имена авторов, фото, Health и наблюдения вне `CareEvent`/`ChildMeasurement` в payload не включаются.
- JSON: `JSONEncoder`/`JSONDecoder` с `.iso8601` для каждого `Date` (UTC, точность секунды); `CivilDay` — объект `{year,month,day}`. `.sortedKeys` для вывода; отсутствующие optional-поля обычным Codable. `decode` отклоняет версию, отличную от 1. Это отдельный формат, не замена JSON дневника. Сравнение для refresh исключает `generatedAt/asOf` и сравнивает поля значений, а не порядок JSON; одно течение часов без изменения смысла не пишет запись заново.

## 3. Shared Core Data repository

```swift
@MainActor protocol MilestoneRepository: AnyObject {
    func fetch(babyID: UUID, generation: UUID) async throws -> [MilestoneSnapshot]
    func generate(babyID: UUID, generation: UUID, asOf: Date) async throws -> [MilestoneSnapshot]
    func refresh(id: MilestoneID, generation: UUID, asOf: Date) async throws -> MilestoneSnapshot
    func waitForPendingOperations() async
}
// Реализация: @MainActor final class CoreDataMilestoneRepository: MilestoneRepository
// init(persistence: Persistence)
```

`fetch` и `generate` возвращают полную коллекцию одного ребёнка по порядку `MilestoneKind.allCases`. `fetch` читает канонические строки, не читает историю и не пишет. `generate` создаёт отсутствующие наступившие вехи, пересчитывает изменившиеся окна и после готовности импорта проверяет preliminary. `generate` ставит `.complete`, если дневник локальный или подтверждён успешный начальный импорт CloudKit для физического store этого дневника, и нет активного таймера груди или сна, пересекающего период (весь год для `month12`). Пока импорт не подтверждён, новый снимок — `.preliminary`, а существующий preliminary с тем же окном не требует повторного чтения истории. Завершение импорта запускает `generate`. Валидный `.complete` не пересчитывается даже при смене имени: только изменение окна или ручной `refresh` запускает новый расчёт. Ручной `refresh` пересчитывает один наступивший `id`, оставляет `.preliminary` при пересекающемся активном таймере и возвращает ошибку готовности, пока ожидается initial import. Возвращать запись после durable save. Read-only может читать; `generate` не пишет, ручной `refresh` отклоняется. Подтверждённый отзыв и смена generation — ошибка, не пустой успешный fetch. Скрывать окна, больше не соответствующие профилю/возрасту; writer удаляет ставшие недоступными строки.

Следующая модель после V6: `MilestoneRecord` с nullable `babyID: UUID`, `kind: String`, `payload: Data`, `generatedAt: Date`, inverse `baby` → `BabyRecord.milestones` (to-many, cascade от ребёнка). Индексы для `babyID`, `kind`; без CloudKit unique constraints. Назначить запись **тому же физическому private/shared store**, что и root, связать до save. Скалярные ключи — для запросов, payload — полная атомарная запись. Изолировать собственный transaction author (`Malysh.milestones`) от partner notification; reader должен уметь пройти новую entity и продвинуть history cursor без resync/подложных изменений дневника. Не включать в обычный diary export/import; удаление/замена корня проверяются через существующий lifecycle.

Граница `@MainActor` только для входа, доступа, захвата generation и владения операциями. Адресный fetch/decode, расчёт, кодирование и сохранение — на private queue/вне MainActor. Для генерации читать согласованный снимок `Baby` и сохранённых `CareEvent`/`ChildMeasurement` в physical store корня, с верхней границей start и без нижней отсечки начала сна; кешировать/переиспользовать вход внутри одного прохода. Модель, проект, доступ и проверка CloudKit-снимка — ответственность исполнителя 3 по [CloudKitSchema.md](../../Documentation/CloudKitSchema.md); не публиковать незаведённую production-схему выпуском приложения.

Дедупликация по `(babyID, kind)` внутри store ребёнка; порядок победителя: большее `revision`, затем `.complete` перед `.preliminary`, затем большее `payload.asOf`, затем лексикографически меньшие канонические байты `MilestoneJSON.encodePayload`. URI не участвует; при равных байтах и ключах payload эквивалентен, в UI видна одна веха. Первая ревизия — `1`, смысловая замена — `max(revision всех кандидатов) + 1`, no-op сохраняет ревизию. Сериализовать read–compute–write и перепроверять доступ, generation и identity корня перед записью/публикацией. Writer удаляет лишние строки в той же транзакции, read-only только выбирает. Не обещать глобальную уникальность до импорта; не переносить object IDs/managed objects между акторами. Ошибка decode/save не заменяет предыдущую коллекцию пустой.

`Task` отменяется на смене выбора/доступа/режима; проверка отмены между batch, перед save и после `await`; очистка контекста после завершения. При закрытии stores сначала прекратить приём работы, отменить задачу lifecycle и дождаться `waitForPendingOperations()` перед их снятием; отмена после commit не откатывает durable save. Репозиторий не владеет бесконечным stream и не подписывается на notification center.

## 4. Lifecycle, уведомления, маршрут «Сегодня»

```swift
struct MilestoneRoute: Codable, Hashable, Sendable {
    let id: MilestoneID
}
enum MilestoneRefreshReason: Sendable {
    case bootstrap, foreground, calendar, selection, profile, diary, access, remote
}
// @MainActor extension AppStore — новые члены
var milestones: [MilestoneSnapshot] { get }
var todayMilestone: MilestoneSnapshot? { get }
var milestonesLoaded: Bool { get }
var milestoneViewer: MilestoneViewerID? { get }
var milestoneRouteAccessPending: Bool { get }
func canOpenMilestones(for id: UUID) -> Bool
func milestonesGenerated(on day: CivilDay) -> Bool
func scheduleMilestoneRefresh(_ reason: MilestoneRefreshReason)
func milestoneSnapshot(for id: MilestoneID) -> MilestoneSnapshot?
func markMilestoneViewed(_ id: MilestoneID)
func dismissTodayMilestone(_ id: MilestoneID)
func refreshMilestone(_ id: MilestoneID) async throws
func setMilestoneNotificationsEnabled(_ enabled: Bool)
// @MainActor Inbox API в существующем WidgetRouteInbox
var pendingMilestone: MilestoneRoute? { get }
func receive(_ route: MilestoneRoute)
func takeMilestone() -> MilestoneRoute?
// В адаптере уведомлений (UserNotifications)
enum MilestoneNotification {
    static func identifier(for id: MilestoneID) -> String
    static func request(for window: MilestoneWindow, timeZone _: TimeZone) -> UNNotificationRequest
    static func route(from request: UNNotificationRequest) -> MilestoneRoute?
}
```

`AppStore` владеет одним coalescing worker. В конец существующего `AppStore.init` добавить `milestoneRepository: (any MilestoneRepository)? = nil, milestonePersonalStore: (any MilestonePersonalStoring)? = nil`; production использует реализации §1/§3. Публиковать только снимки текущей пары `selectedID/generation` при действующем доступе; на переключении очищать проекцию. Bootstrap/selection: `fetch`, затем `generate`. Foreground, граница дня, правка профиля, локальный commit и применённая durable history delta вызывают `generate`, не ручной `refresh`. На remote/import после drain сверять также сохранённые вехи (может не быть дельты событий); не реагировать новым расчётом на собственную запись вех или CloudKit export. Ручной `refreshMilestone(_:)` вызывается только кнопкой детали; проверяет доступ и selection до/после `await`, вызывает `refresh(id:generation:asOf:)` для одного ID и заменяет один снимок. Ошибка не меняет старый снимок и возвращается вызывающему UI. Повтор сигнала во время фоновой работы даёт один следующий проход с актуальным `asOf`; отменённый/устаревший результат не публикуется.

Проекция привязана к `MilestoneLifecycle.Scope` (ребёнок, generation, viewer и поля профиля). Viewer — `local` только в действительно локальном режиме, `icloud:<recordName>` для подтверждённого аккаунта; fallback iCloud не открывает вехи. Различать ожидание разрешения аккаунта (`milestoneRouteAccessPending`), разрешённый доступ (`canOpenMilestones`), загруженную коллекцию (`milestonesLoaded`) и успешный `generate` на текущий гражданский день (`milestonesGenerated(on:)`). `fetch` может показать сохранённый снимок раньше; отсутствие ID окончательно для маршрута только после успешной генерации на этот день. `.remote` перечитывает канонические записи; у уже загруженной проекции отдельные `.remote`/`.access` сами по себе не запускают `generate`.

`milestones` включает preliminary и просмотренные. `todayMilestone` — непросмотренная и не скрытая на сеанс веха выбранного ребёнка, только если текущая дата устройства равна её `endDayExclusive`. При равенстве сроков побеждает более поздний `MilestoneKind.allCases`. Скрытие карточки не равно просмотру. Не подменять фактическое `asOf` будущей датой, если зона расчёта ещё не достигла полуночи. `milestoneSnapshot(for:)` читает только проекцию. У статуса снимка нет значения `active`: речь об открытом сохранённом таймере (`.breast`/`.sleep`, `end == nil`), не о третьем wire-статусе. Деталь подписывает preliminary «Предварительные итоги», у complete этой пометки нет.

Уведомления — отдельный локальный output через `DiaryOutputCoordinator`, без remote push и запроса прав на старте. Настройка `milestones.notificationsEnabled` и системная авторизация управляют предварительным расписанием **для всех доступных детей**, не только выбранного. Trigger — одноразовый `UNCalendarNotificationTrigger`: `DateComponents(year:month:day:hour:minute:)` с `endDayExclusive`, часом `10` и минутой `0`, **без `calendar` и `timeZone`** (floating 10:00 устройства); переданная зона нужна сверке будущих дат и сортировке, не закрепляется в trigger. Без немедленной/догоняющей доставки. Лимит — ближайшие до 48 запросов в рамках общей ёмкости iOS 64, с учётом других pending. ID `milestone.<babyUUID>.<kind>`, `userInfo` — строки `milestoneBabyID`, `milestoneKind`; парсер сверяет идентификатор. Заголовок зависит только от периода, без имени или метрик. Пока аккаунт разрешается, не очищать расписание преждевременно. После подтверждения сверять pending/delivered: сохранить совпадающие, убрать утратившие право, при смене viewer сбросить; `offeredNotificationAt` фиксирует первый успешный `add`, но не блокирует будущую перепостановку. Карточка не зависит от разрешения.

`MalyshApp`/delegate вызывает `MilestoneNotification.route(from:)` и передаёт `MilestoneRoute` в inbox; в foreground не дублирует карточку баннером этого уведомления. Inbox хранит последний запрос пользователя (новый маршрут вытесняет старые health/widget/milestone и наоборот); не расходует его до ready/access и окончания блокирующего presentation. `ContentView` выбирает доступный целевой дневник существующим `AppStore.select(_:)`, переключает на «Сегодня», ждёт проекции *этого* ребёнка и предлагает открыть celebration по снимку. После подтверждённой загрузки отсутствие записи/доступа завершает маршрут без показа чужих данных; не оставлять устаревшую ссылку, которая откроется при следующей смене дневника. Карточка «Сегодня» запускает тот же путь. При отзыве или смене selection закрыть несоответствующую презентацию и отменить подготовку postcard.

## 5. Профиль, celebration, открытка и ресурсы

```swift
// case milestones(UUID)
// case milestone(MilestoneID)
// ↑ новые cases в ChildProfileView.Destination
@MainActor struct MilestoneCollectionView: View {
    init(store: AppStore, babyID: UUID)
}
@MainActor struct MilestoneDetailView: View {
    init(store: AppStore, id: MilestoneID)
}
@MainActor struct MilestoneCelebrationView: View {
    init(payload: MilestonePayload, onClose: @escaping @MainActor () -> Void,
         onCreatePostcard: @escaping @MainActor () -> Void, onReplay: @escaping @MainActor () -> Void)
}
@MainActor struct MilestonePostcardView: View {
    init(payload: MilestonePayload, viewer: MilestoneViewerID? = nil,
         isPushed: Bool = false, store: AppStore? = nil)
}
enum MilestoneArtRole: String, CaseIterable, Sendable {
    case hero, postcard, background, foreground, thumbnail
}
enum MilestoneArt {
    static func url(for kind: MilestoneKind, role: MilestoneArtRole, bundle: Bundle) -> URL?
}
```

Профиль открывает «Первый год» через типизированную destination; коллекция читает `store.milestones` только для своего `babyID` и ведёт к `MilestoneDetailView`. Деталь берёт `store.milestoneSnapshot(for:)`, отмечает фактический показ и даёт replay / открытку; не делает fetch. Имя в детали, праздновании и открытке — `payload.babyName`, не текущее имя из профиля поверх готового снимка. «Сегодня» и маршрут уведомления показывают праздник в корневом overlay, деталь — в `fullScreenCover`. `onClose` закрывает презентацию; окончание анимации само её не закрывает. `onCreatePostcard` скрывает overlay и открывает редактор в навигации «Сегодня», а из детали сначала закрывает праздник. Кнопка «Закрыть» в редакторе «Сегодня» завершает всю презентацию. `onReplay` создаёт новую сессию с тем же снимком без пересчёта вехи.

Каждый вход с «Сегодня», из уведомления или детали сначала показывает нативный alert «Открыть поздравление?» с кнопками «Со звуком», «Без звука» и «Отмена». До выбора плеер не создаётся. «Отмена» не открывает праздник и не отмечает веху просмотренной, поэтому не расходует карточку «Сегодня». Внутренний `onReplay` не показывает alert и переносит текущее состояние переключателя звука, а не первоначальный выбор.

В обоих входах в редактор передавать `store.milestoneViewer` и `store`; для push из «Сегодня» — также `isPushed: true`. Формат, скрытые поля, подпись, источник фото и кадрирование хранятся только на устройстве для `(babyID, kind, viewer)` и восстанавливаются при повторном открытии. Без viewer редактор не сохраняет черновик. Ни источник, ни кадрирование не входят в `MilestonePayload` и не синхронизируются.

Представление пакета не принимает `AppStore`, `Persistence`, `Binding`, навигацию или сервисы; callbacks без параметров вызываются на `MainActor`. Публичное имя wire-совместимого payload в пакете — `MilestoneCelebrationPayload`; app использует `MilestonePayload`. Открытка использует payload и `postcard`-арт. Необязательное фото из медиатеки (`PhotosPicker`) хранится в приватной локальной копии черновика; для фото из дневника черновик хранит только точный UUID исходного фото. При замене или удалении фото прежняя приватная копия очищается. Если источник недоступен или удалён, редактор открывается без фото, сохраняя остальные настройки и не подставляя другой снимок. Кадр подгоняется перетаскиванием и щипком прямо в предпросмотре открытки; отмена выбора фото сохраняет предыдущий выбор. Два явных действия с итоговым PNG: «Сохранить в Фото» (PhotoKit add-only, отказ не блокирует Share) и системный Share. Не импортировать фото в дневник и не экспортировать открытку автоматически. Временный файл экспорта принадлежит presentation, удерживается до завершения Share, очищается при закрытии/отмене; отменять незавершённую загрузку выбранного фото и рендер при смене выбора/уходе.

При подтверждённом отзыве доступа очищать черновики только потерявшего доступ гостя в этом дневнике, не затрагивая черновики владельца. При замене фото из медиатеки записывать новую приватную копию с новым UUID, не перезаписывая файл прежнего черновика.

Деталь каждого достижения всегда показывает карточку «На память» (в том числе пустую). Пользователь может выбрать фото из дневника за период достижения или из «Фото» (`PhotosPicker`), заменить его или вернуть автовыбор. Выбор хранится только на устройстве для `(babyID, kind, viewer)` в `MilestonePhotoOverrideStore`; без viewer не сохраняется. Библиотечная копия нормализуется до пикселей без метаданных и пишется атомарно с полной защитой файла и исключением из резервной копии; замена перезаписывает только запись этого достижения. При удалённом, чужом или недоступном источнике используется автовыбор. Подтверждённый отзыв доступа гостя очищает только его выбор в этом дневнике; очистка привязывается к подтверждённой identity потерявшего доступ зрителя и повторяется после проверки аккаунта, не затрагивая новый аккаунт. Удаление дневника (включая удаление корня из CloudKit) очищает выбор всех зрителей личного дневника или только потерявшего доступ гостя для общего; сброс — весь локальный каталог. При запуске удаляются осиротевшие приватные копии черновиков открыток. Незавершённый импорт не восстанавливает запись после очистки.

Годовой фильм и деталь используют один и тот же выбор: `week01` заменяет кадр новорождённого и «Тогда», `month01…month12` — соответствующие месяцы, `month12` также кадр «Сейчас». В годовой открытке (`circle`/`album`) приоритет: явная иллюстрация → валидный пин месяца в черновике открытки → фото достижения → автовыбор; сброс/удаление в открытке не удаляет фото достижения. Для одиночных шаблонов доступны «Использовать фото из дневника» и «Использовать фото достижения» (тот же резолвер детали, включая автовыбор и библиотечное фото); явный выбор в черновике остаётся приоритетным.

Пути ресурсов коллекции и открытки в app bundle: `Milestones/{Shared,week01,month01,…,month12}/{hero,postcard,background,foreground,thumbnail}.png`. Для **каждой** роли искать `<kind>/<role>.png`, затем `Shared/<role>.png`, затем вернуть `nil`; при нечитаемом изображении пробовать следующий вариант. Без изображения: семантический фон, SF Symbol и текст (foreground может отсутствовать); открытка и навигация работают. Слои анимации лежат отдельно в `MilestoneAnimation` в bundle хоста; см. [ресурсы сцен](../milestone-animations/Assets.md).

Квадратный `thumbnail` показывается цветным в открытых ячейках и приглушённым в остальных; деталь показывает ту же готовую миниатюру. `postcard` — готовая прозрачная композиция 480:400 (1080 × 900 px). Редактор помещает её в область иллюстрации одним изображением, без сборки из слоёв. Artwork читается и декодируется вне MainActor; экспорт доступен после загрузки, включая случай, когда вместо отсутствующей иллюстрации используется SF Symbol.

### Адаптер локального пакета

В `Project.swift` продукт локального `Packages/MilestoneCelebration` подключён к `Malysh`.

App-адаптер вне `MainActor` преобразует сырой payload через `MilestoneCelebrationPayload.decode(MilestoneJSON.encodePayload(payload))`, без `MilestoneSnapshot`, и передаёт плеер, ресурсы и три callbacks в `MilestoneCelebration.MilestoneCelebrationView` с `hostOverlay: true`. Неделя и месяцы 1–11 остаются в `greeting` до нажатия «Посмотреть итоги», в том числе при повторе; месяц 12 сразу начинает `birthday` ([таймлайн](../milestone-animations/API.md#core)). Для годовой сцены хост передаёт необязательные `CelebrationPhotos` из [фотопровайдера](photo-provider.md); отсутствие кадров не блокирует сцену. При смене scope подготовка отменяется, презентация закрывается. Адаптер использует `manualPlayback: true`: [звук V1](../milestone-animations/Audio.md) использует `.playback` с `.mixWithOthers` только после «Со звуком» или включения переключателем. Выбор не сохраняется и не восстанавливается; отдельного сигнала при включении нет.

### Запуск отдельного demo

1. Открыть `Examples/MilestoneDemo/MilestoneDemo.xcodeproj`, выбрать shared scheme **MilestoneDemo** и iOS 27 Simulator. Если нужен пересозданный проект, выполнить `xcodegen generate` из `Examples/MilestoneDemo`; `project.yml` ссылается на `../../Packages/MilestoneCelebration`.
2. Запустить demo, нажать карточку на «Сегодня». Кнопка с ползунками в середине правого края открывает выбор сцены/эффекта, вехи и синтетических данных. Проверить приветствие → итоги → пропуск → внешняя открытка → replay → закрытие. Для воспроизводимого входа задать launch arguments `-demo month` или `-demo year`; пример фиксированного кадра: `-demo experience -time 6.3 -fixture long`. `-reduceMotion` включает соответствующий режим.
3. Demo использует свои встроенные synthetic fixtures, не читает дневник и не является проверкой app-интеграции. Его UI-проверки идут в shared scheme отдельно от тестов пакета и `Malysh`.

## 6. Fixtures и интеграция

`docs/milestones/fixtures/*.json` — **один корневой `MilestonePayload`** (`MilestoneCelebrationPayload` в пакете) на файл, без wrapper, `generatedAt` или `revision`. Ключи корня: `schemaVersion`, `window`, `babyName`, `asOf`, `status`, `illustrationID`, `totalDays`, `livedDays`, `coverage`, `totals`, `daily`, `months` и необязательный `yearlyStatistics`. `window` содержит `id: {babyID, kind}`, `timeZoneIdentifier`, `birthDay`, `period`, `monthPeriods`; каждый period содержит `startDay`, `endDayExclusive`, `start`, `endExclusive`. Примеры: `"kind":"week01"`, `"status":"preliminary"`, `"illustrationID":"week01"`, `"start":"2024-01-31T00:00:00Z"`, `"startDay":{"year":2024,"month":1,"day":31}`. Вложенные ключи метрик/coverage — имена полей §2; `daily` и `months` всегда массивы, в недельной фикстуре `months` и `window.monthPeriods` равны `[]`. Отсутствующие `first`, `last` и `yearlyStatistics` опускаются. UUID — строка стандартного `UUID` Codable. Файлы fixtures реализует отдельный исполнитель.

```swift
// Только в существующем unit/integration target.
struct MilestoneFixture: Sendable {
    let baby: Baby
    let asOf: Date
    let events: [CareEvent]
    let measurements: [ChildMeasurement]
    static func edgeCases() -> Self
}
```

Опубликованные fixtures: [week01](fixtures/week01.json) — обычная неделя; [month-28](fixtures/month-28.json) и [month-29](fixtures/month-29.json) — 28/29 дней; [month01-31](fixtures/month01-31.json) — 31 день; [month06](fixtures/month06.json) — полгода; [month12](fixtures/month12.json) — 12-й месяц и годовой блок; [empty](fixtures/empty.json) — пустые данные; [partial](fixtures/partial.json) — preliminary; [large](fixtures/large.json) — большие значения; [long-name](fixtures/long-name.json) — длинное имя.

Фикстура с фиксированными UUID/часами и именованной зоной: 31-е, високосный февраль, DST, события на обеих границах, пустой день, перекрывающийся сон через полночь (включая legacy start до окна), открытый таймер → закрытый, исключённое из напоминаний кормление, смешанный подгузник, несколько типов измерений, посторонний ребёнок. Не использовать wall clock, действующий Apple ID или случайный порядок как oracle. Перед изменением тестов исполнитель 6 добавляет конкретный риск в [TestMatrix.md](../../Documentation/TestMatrix.md) (затрагивает **C/D**, **P/H/K**, **U**):

1. Домен/агрегация: границы, независимый clamp, стабильность к зоне устройства, пустой daily, все 12 месячных срезов и годовые totals, ISO8601 round-trip на целых секундах.
2. Реальная SQLite/Core Data: V6 → новая модель без потерь; private/shared root, pending initial import → preliminary без повторного чтения, после импорта при отсутствии пересекающего таймера → complete; ручной refresh одной вехи; поздние правки/удаление, дубликат от второго контекста, read-only, смена generation/rollback без утечки. Локальная shared fixture не доказывает живой CloudKit; сходимость двух Apple ID и повторное открытие после сетевого импорта — ручная проверка.
3. AppStore с подставными `MilestoneRepository` и `MilestonePersonalStoring`: показ Today, смена выбора/пользователя и отзыв при незавершённом запросе, cold route, отмена/дедуп уведомления, без прочтения чужой карточки. В существующем UI-наборе покрыть один связный сценарий «Сегодня → празднование → профиль/коллекция → деталь → открытка»; системная доставка, темы, крупный текст, Reduce Motion и fallback ресурсов — ручная проверка.

Запуск по правилам репозитория: `rtk proxy bash Scripts/check.sh --status`, затем тот же скрипт для целевых тестов с закреплённым устройством. Приёмка реализации — реальная сборка и сценарий в приложении, результаты отдельно от пропусков. Этот документ сам по себе не реализует ни одного сценария и требует только документационной проверки.
