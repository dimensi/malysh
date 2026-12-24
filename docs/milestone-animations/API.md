# Анимации вех: контракт интеграции

Один пакет Swift 6 для iOS 27: `Packages/MilestoneCelebration`. Один модуль `Sources/MilestoneCelebration` с каталогами `Core`, `Effects`, `Experience`, `Scenes`, `Audio`. Ниже сигнатуры, не реализации. Приложение и демо используют общие ресурсы, включая [звук V1](Audio.md); демо отдельно поставляет синтетические фикстуры и отладочный UI. Проверки — строки **MA** и **MA-A** [матрицы](../../Documentation/TestMatrix.md#риски-и-уровни-проверки).

## Core

Владеет `Package.swift`, плеером, cues и вибрацией. Payload — проекция raw JSON `MilestonePayload` v1, без оболочки `MilestoneSnapshot`; исходный [контракт](../milestones/integration-contract.md) — §1–2.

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

public enum CelebrationScene: String, CaseIterable, Codable, Sendable {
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
    public var activeVoices: Int { get }
    public var audioLoop: ClosedRange<Double>?
    public var onSoundCue: (@MainActor (String) -> Void)?

    public func configureAudio(
        theme: AudioTheme, provider: AudioAssetProvider, userID: String,
        defaultEnabled: Bool = false, managesSession: Bool = true, manualPlayback: Bool = false
    )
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

Номинальные длительности `greeting`, `experience`, `summary`, `birthday`: 4, 8, 3 и 50 секунд. Плеер изначально воспроизводит. С `autoAdvance` приветствие переходит к итогам через `experience` на 4-й секунде; без него и без Reduce Motion декоративное движение продолжается до 8 секунд, затем кадр удерживается. С Reduce Motion ожидание начинается на 4-й секунде. `experience` переходит в `summary`, перенося остаток времени; `summary` и `birthday` держат финальный кадр. Эффекты галереи изолированы от переходов сцен; у `.cake` локальное время 0…6 с, соответствующее 34…40 с в `BirthdayStage`.

Таймлайны общие для всех вех: API не задаёт длительность отдельно для каждой темы или сцены. Тема меняет длительность подъёма героя внутри сцены, а `speed` меняет скорость всего воспроизведения, не границы таймлайна.

Хост «Малыша» оставляет `autoAdvance` выключенным: неделя и месяцы 1–11 ждут нажатия «Посмотреть итоги» в `greeting`, в том числе при повторе. Месяц 12 сразу запускает `birthday`. В годовой сцене вступление начинается на 0 с, первая неделя — на 2 с, месяцы — на 4–24 с, созвездие — на 24 с, тёплые факты — на 28 с, торт — на 34 с, финал — на 41 с. В финале «Тогда» появляется на 41,2 с, «Сейчас» — на 42,7 с (пауза 1,5 с), поздравление — на 44,0 с; слоты фотографий зарезервированы заранее, при Reduce Motion кадры сменяются без движения. Тёплые факты используют нейтральные формулировки и русские формы числительных, скрывают нулевые и неположительные прибавки. При Reduce Motion отдельные месячные кадры пропускаются, созвездие начинается на 4 с; торт, факты и финал сохраняют свои отметки. Месячные фото показываются на полароидах с фигурными наклейками мишек и медленной камерой; при отсутствии фото используются иллюстрации. Фото для фильма можно кадрировать локально через Vision вне MainActor.

На 36,4 с фильм и звук плавно затихают с горящей свечой до нажатия «Желание загадано ✨» или «Пропустить». После подтверждения мишка вдыхает, закрывает глаза, задувает свечу на 37,3 с, дым превращается в золотые искры и салют, затем поднимает лапки. Время ожидания не входит в 50 секунд фильма. При включённом `autoAdvance`, в режиме зацикленного предпросмотра и при экспорте видео паузы нет: свеча задувается автоматически. «Пропустить» перематывает сразу к концу 50-секундного фильма, не проигрывая промежуточные cue. «Сохранить видео» доступно хосту через `onSaveVideo` в финале; пустые `CelebrationPhotos` нормализуются через `hasImages` одинаково для интерактивной сцены и MP4.

`tick(_:days:)` принимает монотонный uptime в секундах (представление передаёт `CADisplayLink.timestamp`) и `payload.totalDays`; первый вызов задаёт точку отсчёта. Не передавайте календарное время и не вызывайте `tick` параллельно со встроенными часами представления.

Внутренний `CelebrationCue` — событие пересечения порога. За один `tick` выбирается не более одного такого события; `seek` не вызывает пропущенные события, но при последующем воспроизведении порог можно пересечь снова. Вибрация подчиняется `haptics` и Reduce Motion. При `soundEnabled = true` `onSoundCue` получает строковый ключ: `number`, `firstSegment`, `accent`, `energyBuild`, `explosion`, `award`, `candleIgnite` или `candleOut`. Это отдельный callback, а не источник тайминга встроенного звука.

## Audio

Штатный путь — `configureAudio` на плеере, затем передача плеера в представление. `soundEnabled` по умолчанию `false`; обычная конфигурация читает выбор для `userID` или использует `defaultEnabled`, сохраняет изменения и использует политику `.ambient`. При `manualPlayback: true` новый плеер начинает без звука и не читает и не записывает выбор; повторная ручная конфигурация того же плеера для того же зрителя сохраняет текущее согласие. Хост может задать `soundEnabled` после конфигурации, если получил явный выбор пользователя; ручной вывод с управляемой сессией использует `.playback` с `.mixWithOthers`. `activeVoices` — диагностический счётчик. `audioLoop` зацикливает воспроизведение в локальном времени сцены, если `0 ≤ lowerBound < upperBound ≤ duration`; это не `loop` самих WAV. Тема, файлы, аудиосессия и пример подключения — в [Audio.md](Audio.md).

- `AudioTheme` (`Codable`, `Sendable`): `init()`, `validate() throws`, `assetNames`. Вложенные настройки описывают отдельные типы `AudioMapping`, `AudioTrack`, `AudioSteps`; `AudioChannel` и `AudioEvent` — строковые перечисления.
- `AudioAssetProvider` (`Sendable`): `init(directory: URL)` или `init(resolve: @escaping @Sendable (String) -> URL?)`; `url(for:)` принимает ключ без расширения.
- `AudioTimeline(payload:birthday:seed:intensity:reduced:silence:)`: `seed = 1`, `intensity = 1`, `reduced = false`, `silence = 0`. Возвращает неизменяемый таймлайн с `cues: [AudioCue]`, `duration` и `birthday`. `AudioCue` — публичное `Codable` событие, отсортированное в таймлайне по абсолютному времени, затем по убыванию приоритета и по ID.
- `AudioMixer(timeline:theme:provider:) throws`: декодирует файлы синхронно, вызывайте вне `MainActor`. Предоставляет `duration`, `isEmpty`, `missingAssets`, `activeVoices(at:ignoreEffectsBefore:)`, `render(startFrame:count:ignoreEffectsBefore:)` (стерео Float32, 48 кГц) и `exportWAV(to:) throws` (синхронно, также вне `MainActor`). `ignoreEffectsBefore: Double = 0` задаёт нижнюю границу запуска `ui` и `reward` в секундах таймлайна и одинаково учитывается при подсчёте голосов и рендеринге. Каналы темы — `music`, `ui`, `celebration`, `reward`; `AudioMapping.ducksMusic` включает плавное приглушение музыки для ключевых акцентов. Выход ограничивается общим мягким лимитером без жёсткого клиппинга.
- `@MainActor AudioDirector(managesSession: Bool = true, manualPlayback: Bool = false)` нужен при самостоятельном управлении выводом; `manualPlayback` выбирает политику аудиосессии, а разрешение на вывод задаёт вызывающий код. `prepare(timeline:theme:provider:warmUp:) async` готовит микс; `warmUp: Bool = false` — опциональная предварительная подготовка вывода. `sync(time:playing:speed:until:discontinuity:effectsFrom:)` синхронизирует вывод; при разрыве (`discontinuity: Bool = false`) граница запуска эффектов задаётся `effectsFrom: Double? = nil`, а при `nil` используется `time`. `allowSoundAfterDisconnect()` снимает блокировку вывода после отключения наушников, но сам не запускает воспроизведение. `stop()` останавливает вывод, `release()` также отменяет подготовку и освобождает ресурсы.
- `AudioDirector.audition(asset:provider:gain:pitch:) async` заменяет подготовленный микс предпрослушиванием. Как и в `AudioMixer.audition(asset:provider:gain:pitch:) throws -> AudioMixer` и в теме, `pitch` задаётся в полутонах (`−24…24`, `0` без изменения).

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
    public init(
        payload: MilestoneCelebrationPayload, player: CelebrationPlayer? = nil,
        assets: CelebrationAssets? = nil, photos: CelebrationPhotos? = nil,
        hostOverlay: Bool = false, onClose: @escaping @MainActor () -> Void,
        onCreatePostcard: @escaping @MainActor () -> Void, onReplay: @escaping @MainActor () -> Void,
        onSaveVideo: (@MainActor () -> Void)? = nil
    )
}

@MainActor public struct MilestoneCelebrationFilmView: View {
    public init(
        payload: MilestoneCelebrationPayload, time: Double, assets: CelebrationAssets,
        photos: CelebrationPhotos?, seed: UInt64 = 1, intensity: Double = 1, reduceMotion: Bool = false
    )
}

public struct CelebrationPhotos {
    public let first: CGImage?
    public let last: CGImage?
    public let newborn: CGImage?
    public let months: [Int: CGImage]
    public let finale: String

    public init(first: CGImage?, last: CGImage?, newborn: CGImage?, months: [Int: CGImage], finale: String)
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

`photos` — необязательные готовые кадры для годовой сцены; ключи `months` — 1…12. Без кадров сцена использует иллюстрации. Фото не входят в wire payload: приложение подбирает и уменьшает их через [фотопровайдер](../milestones/photo-provider.md).

`hostOverlay: true` включает оформление для презентации хостом. По запросу закрытия представление останавливает свои часы и вызывает `onClose`; конец таймлайна не закрывает сцену. Закрытие, переход к открытке и создание новой сессии при повторе принадлежат хосту.

`prepare` заменяет текущий набор, читает и декодирует изображения вне `MainActor`; `image` читает только готовый кеш. `release` отменяет текущую подготовку и освобождает кеш. Представление само вызывает подготовку при смене запроса и освобождает ресурсы при исчезновении. При самостоятельном использовании `CelebrationAssets` эти вызовы принадлежат потребителю.

При `nil` представление хранит собственный плеер или кеш ассетов на протяжении своей SwiftUI-идентичности. Переданные снаружи экземпляры можно заменить без пересоздания представления. `Provider` вызывается вне `MainActor`, принимает ключ без расширения и возвращает URL локального файла или `nil`. Роли, пути и fallback описаны в [Assets.md](Assets.md).
