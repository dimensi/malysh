# Анимации вех: контракт интеграции

Один пакет Swift 6 для iOS 27: `Packages/MilestoneCelebration`. Один модуль `Sources/MilestoneCelebration` с каталогами `Core`, `Effects`, `Experience`, `Scenes`. Ниже сигнатуры, не реализации. Демо `Examples/MilestoneDemo` владеет фикстурами и отладочным UI. Проверка всех модулей — централизованно по [MA](../../Documentation/TestMatrix.md#риски-и-уровни-проверки).

## Core

Владеет `Package.swift`, плеером, cues и вибрацией. Payload — проекция raw JSON `MilestonePayload` v1, без оболочки `MilestoneSnapshot`; исходный контракт — `docs/milestones/integration-contract.md` на ветке `feature/milestones`, §1–2.

```swift
public struct MilestoneCelebrationPayload: Decodable, Equatable, Sendable {
    public let kind: String
    public let babyName: String
    public let period: String
    public let totalDays: Int
    public let livedDays: Int
    public let daily: [CelebrationMetrics]
    public let totals: CelebrationMetrics
    public let yearlyStatistics: CelebrationMetrics?

    public static func decode(_ data: Data) throws -> Self
    public init(kind: String, babyName: String, period: String, totalDays: Int, livedDays: Int, daily: [CelebrationMetrics], totals: CelebrationMetrics, yearlyStatistics: CelebrationMetrics? = nil)
}

public struct CelebrationMetrics: Equatable, Sendable {
    public let feedings: Int
    public let sleepSeconds: Double
    public let diapers: Int
    public let weightGrams: Double?
    public let heightCM: Double?

    public init(feedings: Int = 0, sleepSeconds: Double = 0, diapers: Int = 0, weightGrams: Double? = nil, heightCM: Double? = nil)
}

public enum CelebrationScene: String, CaseIterable {
    case greeting, experience, summary, birthday
    public var duration: Double { get }
}

public enum CelebrationEffect: String, CaseIterable {
    case fireworks, confetti, number, trumpets, bar, bottle, moon, diaper, explosion, hero, cake
}

@MainActor @Observable public final class CelebrationPlayer {
    public init(scene: CelebrationScene = .greeting)
    public var scene: CelebrationScene { get }
    public var time: Double { get }
    public var isPlaying: Bool { get }
    public var speed: Double
    public var seed: UInt64
    public var intensity: Double
    public var haptics: Bool
    public var reduceMotion: Bool
    public var systemReduceMotion: Bool
    public var autoAdvance: Bool
    public var effect: CelebrationEffect?
    public var fps: Double
    public var activeParticles: Int
    public var soundEnabled: Bool
    public var onSoundCue: (@MainActor (String) -> Void)?

    public func play()
    public func pause()
    public func restart()
    public func start(_ scene: CelebrationScene)
    public func seek(_ time: Double)
    public func setActive(_ active: Bool)
    public func tick(_ uptime: Double, days: Int)
}

enum Motion {
    static func unit(_ x: Double) -> Double
    static func smooth(_ a: Double, _ b: Double, _ t: Double) -> Double
}

struct SeededRandom {
    init(seed: UInt64)
    mutating func unit() -> Double
}
```

Номинальные длительности `greeting`, `experience`, `summary`, `birthday`: 4, 8, 3 и 40 секунд. Плеер изначально воспроизводит. С `autoAdvance` приветствие переходит к итогам через `experience` на 4-й секунде; без него и без Reduce Motion декоративное движение продолжается до 8 секунд, затем кадр удерживается. С Reduce Motion ожидание начинается на 4-й секунде. `experience` переходит в `summary`, перенося остаток времени; `summary` и `birthday` держат финальный кадр. Эффекты галереи изолированы от переходов сцен; у `.cake` локальное время 0…6 с, соответствующее 22…28 с в `BirthdayStage`.

Таймлайны общие для всех вех: API не задаёт длительность отдельно для каждой темы или сцены. Тема меняет длительность подъёма героя внутри сцены, а `speed` меняет скорость всего воспроизведения, не границы таймлайна.

`tick(_:days:)` принимает монотонный uptime в секундах (представление передаёт `CADisplayLink.timestamp`) и `payload.totalDays`; первый вызов задаёт точку отсчёта. Не передавайте календарное время и не вызывайте `tick` параллельно со встроенными часами представления.

Cue — внутреннее событие пересечения порога, не публичный тип. За один `tick` выбирается не более одного события; `seek` не вызывает пропущенные cues, но при последующем воспроизведении порог можно пересечь снова. Вибрация подчиняется `haptics` и Reduce Motion. При `soundEnabled = true` (по умолчанию `false`) `onSoundCue` на `MainActor` получает строковый ключ: `number`, `firstSegment`, `accent`, `energyBuild`, `explosion`, `award`, `candleIgnite` или `candleOut`. Пакет сам звук не воспроизводит.

## Effects

Владеет частицами. Отрисовка и счётчик используют одинаковые входы и пределы, не зависят от истории кадров.

```swift
enum ParticleMode {
    case greetingBack, greetingFront, stars, fireworks, confetti
}

struct ParticleLayer: View {
    init(mode: ParticleMode, time: Double, seed: UInt64, intensity: Double, tint: Color)
    nonisolated static func count(mode: ParticleMode, time: Double, seed: UInt64, intensity: Double) -> Int
}
```

## Experience

Владеет полосой, статистикой, тремя летящими иконками и режимами галереи `bar`, `bottle`, `moon`, `diaper`, `explosion`.

В `experience` время 0…8 с; `summary` продолжает ту же сцену с `time = 8 + summaryTime`.

- **Широкая компоновка:** при стандартном размере текста нужна ширина сцены от 652 pt и высота от 500 pt. Порог ширины масштабируется с Dynamic Type. Полоса начинается по центру, а после всплеска иллюстрация и итоги расходятся по двум колонкам. При Reduce Motion переход к двум колонкам происходит без плавного перемещения.
- **Узкая компоновка:** иллюстрация, полоса и итоги остаются в одной колонке. Если содержимое не помещается по высоте, используется прокрутка; для accessibility-размеров текста предусмотрена отдельная одноколоночная компоновка с системным индикатором прогресса.

При изменении размеров окна сцена перекомпоновывается по текущему времени воспроизведения, без перезапуска. Размещайте `MilestoneCelebrationView` как overlay на корневом представлении содержимого окна, а не внутри отдельной панели. Не привязывайте `.id` к ширине или режиму компоновки: это пересоздаст представление при изменении размеров.

## Scenes

Компонует арт и подключает эффекты. Управляет display link и его остановкой при уходе со сцены или в фон, передаёт активность плееру и маршрутизирует галерею.

```swift
@MainActor public struct MilestoneCelebrationView: View {
    public init(payload: MilestoneCelebrationPayload, player: CelebrationPlayer? = nil, assets: CelebrationAssets? = nil, onClose: @escaping @MainActor () -> Void, onCreatePostcard: @escaping @MainActor () -> Void, onReplay: @escaping @MainActor () -> Void)
}

@MainActor @Observable public final class CelebrationAssets {
    public typealias Provider = @Sendable (String) -> URL?
    public convenience init(bundle: Bundle = .main)
    public init(bundle: Bundle = .main, provider: Provider?, familyPhotoURL: URL? = nil)
    public func image(_ name: String) -> UIImage?
    public func prepare(kind: String, birthday: Bool) async
    public func release()
}
```

`prepare` заменяет текущий набор, читает и декодирует изображения вне `MainActor`; `image` читает только готовый кеш. `release` отменяет текущую подготовку и освобождает кеш. Представление само вызывает подготовку при смене запроса и освобождает ресурсы при исчезновении. При самостоятельном использовании `CelebrationAssets` эти вызовы принадлежат потребителю.

При `nil` представление хранит собственный плеер или кеш ассетов на протяжении своей SwiftUI-идентичности. Переданные снаружи экземпляры можно заменить без пересоздания представления. `Provider` вызывается вне `MainActor`, принимает ключ без расширения и возвращает URL локального файла или `nil`. Роли, пути и fallback описаны в [Assets.md](Assets.md).
