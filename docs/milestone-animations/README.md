# Анимации вех: подключение к приложению

`MilestoneCelebration` — локальный Swift Package для iOS 27 / Swift 6. В Tuist добавьте `.local(path: "Packages/MilestoneCelebration")` в `Project.packages` (путь относительно `Project.swift`) и `.package(product: "MilestoneCelebration")` в зависимости app target. Импортируйте `MilestoneCelebration` в хосте.

## Показ в приложении

1. Возьмите готовый `MilestonePayload` из выбранной вехи по §5 контракта хоста: ветка `feature/milestones`, файл `docs/milestones/integration-contract.md` (`../milestones/docs/milestones/integration-contract.md` из корня этого worktree). Вне `MainActor` выполните `MilestoneJSON.encodePayload(payload)`, затем `MilestoneCelebrationPayload.decode(data)`. Передавайте raw JSON v1 без оболочки `MilestoneSnapshot`; не перечитывайте дневник и не пересчитывайте статистику для анимации.
2. На `MainActor` условно разместите `MilestoneCelebrationView` верхним слоем корневого `ZStack`. На нижний слой, а не на весь `ZStack`, добавьте `.accessibilityHidden(isShowing)` и `.allowsHitTesting(!isShowing)`: пока анимация открыта, экран под ней недоступен для VoiceOver и касаний. Храните payload и, если передаёте свой `CelebrationPlayer`, его экземпляр на время показа. Представление управляет тактами воспроизведения и останавливает их при исчезновении и уходе в фон; хост не запускает второй таймер.
3. Все callbacks вызываются на `MainActor`. `onClose` снимает слой; `onCreatePostcard` сначала снимает слой, затем открывает превью открытки без двух одновременных презентаций. `onReplay` запускает новый показ с тем же payload, без повторного чтения и отметки просмотра. Если подготовка payload ещё идёт, при закрытии или смене выбранной вехи отмените её и не показывайте устаревший результат.

Если хост не передаёт плеер, для повтора достаточно сменить SwiftUI-идентичность представления (`replayCounter` — `@State` хоста):

```swift
MilestoneCelebrationView(
    payload: payload,
    onClose: { isShowing = false },
    onCreatePostcard: {
        isShowing = false
        isShowingPostcard = true
    },
    onReplay: { replayCounter += 1 }
)
.id(replayCounter)
```

Для локального управления храните `@State private var player = CelebrationPlayer()` и передайте `player: player`. Чтобы показать кадр на отметке 2 с, вызовите `player.pause()`, затем `player.seek(2)`; для продолжения — `player.play()`. С переданным плеером повтор запускайте через `player.start(.greeting)` (или `.birthday` для годовой сцены): смена `.id` сама по себе не сбросит внешний экземпляр.

Если арт переопределяется локальными файлами, передайте `CelebrationAssets` в `assets:`. Например, `artURLs` — готовый словарь `[String: URL]`, а `localPhotoURL` — URL необязательного семейного фото для дня рождения:

```swift
let assets = CelebrationAssets(
    provider: { [artURLs] key in artURLs[key] },
    familyPhotoURL: localPhotoURL
)
```

Храните этот экземпляр на время показа, а не создавайте его в `body`. URL фото должен оставаться доступным до завершения подготовки. `MilestoneCelebrationView` самостоятельно вызывает `prepare` и `release`; структуру ключей см. в [Assets.md](Assets.md).

## Демо и границы пакета

Откройте `Examples/MilestoneDemo/MilestoneDemo.xcodeproj` в Xcode, выберите схему **MilestoneDemo** и симулятор iOS 27. Чтобы открыть панель разработчика, коснитесь правого края экрана посередине по высоте; во время анимации кнопка скрыта, но область касания остаётся активной. Демо использует фикстуры и отладочные настройки воспроизведения. Оно не отвечает за чтение и агрегацию дневника, хранение вех, навигацию хоста или создание, сохранение и отправку открыток.

При одинаковых входах, настройках и размере области кадр для заданных времени и seed не зависит от FPS и истории воспроизведения. Переход к нужному времени не воспроизводит пропущенные cues. Это основа для будущего офлайн-рендеринга кадров, а не готовый API экспорта.

Прогоны с синтетическим uptime и сценарии iOS Simulator проверяют логику времени, переходы, доставку cues и интерфейс, но не подтверждают фактическую вибрацию Core Haptics, звук через аудиовыход устройства или частоту кадров на физическом iPhone.

[API.md](API.md) описывает интерфейсы и поведение плеера; [Assets.md](Assets.md) — подготовку и размещение арта. Сценарии проверки перечислены в строке **MA** [матрицы проверок](../../Documentation/TestMatrix.md#риски-и-уровни-проверки).
