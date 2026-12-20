import MilestoneCelebration
import SwiftUI
import UniformTypeIdentifiers

struct AudioLab: View {
    @Bindable var settings: AudioLabSettings
    let player: CelebrationPlayer
    let payload: MilestoneCelebrationPayload
    let isShowing: Bool
    let onPlay: () -> Void
    let onApply: () -> Void
    let onDismiss: () -> Void

    private enum FileKind: Hashable {
        case theme, wav(String), remove(String)
    }

    private struct FileRequest: Hashable {
        let kind: FileKind
        let url: URL?
    }

    private struct Audition: Equatable {
        let id = UUID()
        let asset: String
        let gain: Double
        let pitch: Double
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var eventAudition: Audition?
    @State private var musicAudition: Audition?
    @State private var importKind = FileKind.theme
    @State private var importing = false
    @State private var exporting = false
    @State private var showingAudioExports = false
    @State private var request: FileRequest?
    @State private var error: String?

    private var eventAudio: AudioDirector {
        settings.eventAudio
    }

    private var musicAudio: AudioDirector {
        settings.musicAudio
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Лаборатория звука")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Закрыть лабораторию", systemImage: "xmark", action: onDismiss)
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("demo.audio.close")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    playback
                    AudioLabTimeline(player: player, payload: payload, silence: settings.theme.silence,
                                     event: settings.event, isShowing: isShowing)
                    mixer
                    eventEditor
                    music
                    kits
                    Button("Экспорт сигналов и микса", systemImage: "square.and.arrow.up") {
                        showingAudioExports = true
                    }
                    .accessibilityIdentifier("demo.audio.exports")
                }
                .disabled(!settings.isReady)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(12)
        .frame(maxHeight: verticalSizeClass == .compact ? 185 : 350)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .fileImporter(isPresented: $importing, allowedContentTypes: importKind == .theme ? [.json] : [.wav]) { result in
            switch result {
            case let .success(url): request = FileRequest(kind: importKind, url: url)
            case let .failure(failure): error = failure.localizedDescription
            }
        }
        .fileExporter(isPresented: $exporting, document: AudioLabThemeDocument(theme: settings.theme),
                      contentType: .json, defaultFilename: "milestone-theme")
        { result in
            if case let .failure(failure) = result {
                error = failure.localizedDescription
            }
        }
        .sheet(isPresented: $showingAudioExports) {
            NavigationStack {
                AudioExportsView(theme: settings.theme, provider: settings.provider)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Готово") { showingAudioExports = false }
                        }
                    }
            }
        }
        .alert("Лаборатория звука", isPresented: Binding(get: { error != nil }, set: {
            if !$0 {
                error = nil
            }
        })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .task(id: request) {
            guard let request else { return }
            await handle(request)
        }
        .task(id: eventAudition) {
            guard let eventAudition else { return }
            await eventAudio.audition(asset: eventAudition.asset, provider: settings.provider,
                                      gain: eventAudition.gain, pitch: eventAudition.pitch)
        }
        .task(id: musicAudition) {
            guard let musicAudition else { return }
            await musicAudio.audition(asset: musicAudition.asset, provider: settings.provider,
                                      gain: musicAudition.gain, pitch: musicAudition.pitch)
        }
        .onAppear { [player] in
            eventAudio.onHeadphonesDisconnected = { [weak player] in player?.soundEnabled = false }
            musicAudio.onHeadphonesDisconnected = { [weak player] in player?.soundEnabled = false }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                stopAuditions()
            }
        }
        .onChange(of: player.soundEnabled) { _, enabled in
            if !enabled {
                stopAuditions()
            }
        }
        .onDisappear {
            eventAudio.onHeadphonesDisconnected = nil
            musicAudio.onHeadphonesDisconnected = nil
            eventAudio.release()
            musicAudio.release()
        }
    }

    private var playback: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Звук анимации", isOn: Binding(
                get: { player.soundEnabled },
                set: { enabled in
                    player.soundEnabled = enabled
                    if enabled {
                        allowAuditionsAfterDisconnect()
                    }
                }
            ))
            .accessibilityIdentifier("demo.audio.enabled")

            if isShowing {
                Button(player.isPlaying ? "Пауза" : "Играть", systemImage: player.isPlaying ? "pause" : "play") {
                    if player.isPlaying {
                        player.pause()
                    } else {
                        player.play()
                        if !player.isPlaying {
                            onPlay()
                        }
                    }
                }
                .accessibilityIdentifier("demo.audio.play")
            } else {
                Button("Запустить анимацию", systemImage: "play", action: onPlay)
                    .accessibilityIdentifier("demo.audio.play")
            }
            if player.speed != 1 {
                Text("На скорости \(player.speed.formatted())× звук анимации выключен. Прослушивание файлов доступно.")
                    .font(.footnote)
            }
            if let loadError = settings.loadError {
                Text(loadError).font(.footnote)
            }
        }
    }

    private var mixer: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("Микшер")
            slider("Общая громкость", value: $settings.theme.master, range: 0 ... 2, step: 0.01)
                .accessibilityIdentifier("demo.audio.master")
            ForEach(AudioChannel.allCases, id: \.self) { channel in
                slider(channel.title, value: Binding(
                    get: { settings.theme.volumes[channel.rawValue] ?? 1 },
                    set: { settings.theme.volumes[channel.rawValue] = $0 }
                ), range: 0 ... 2, step: 0.01)
                    .accessibilityIdentifier("demo.audio.channel.\(channel.rawValue).volume")

                Toggle("Без звука: \(channel.title)", isOn: channelFlag(channel, in: \.muted))
                    .accessibilityIdentifier("demo.audio.channel.\(channel.rawValue).mute")
                Toggle("Соло: \(channel.title)", isOn: channelFlag(channel, in: \.solo))
                    .accessibilityIdentifier("demo.audio.channel.\(channel.rawValue).solo")
            }
        }
    }

    private var mapping: AudioMapping {
        settings.theme.events[settings.event.rawValue] ?? AudioMapping()
    }

    private var eventEditor: some View {
        let index = min(settings.assetSlot, max(0, mapping.assets.count - 1))
        let asset = mapping.assets.isEmpty ? "" : mapping.assets[index]

        return VStack(alignment: .leading, spacing: 8) {
            header("Звуки событий")
            Picker("Событие", selection: $settings.event) {
                ForEach(AudioEvent.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("demo.audio.event")
            .onChange(of: settings.event) { _, _ in
                settings.assetSlot = 0
                eventAudition = nil
                eventAudio.stop()
            }
            Toggle("Событие включено", isOn: Binding(
                get: { mapping.enabled },
                set: { updateMapping(\.enabled, $0); onApply() }
            ))
            .accessibilityIdentifier("demo.audio.event.enabled")
            if mapping.assets.count > 1 {
                Picker("Вариант", selection: Binding(get: { index }, set: { settings.assetSlot = $0 })) {
                    ForEach(mapping.assets.indices, id: \.self) { Text("Вариант \($0 + 1)").tag($0) }
                }
            }
            Picker("Файл события", selection: Binding(get: { asset }, set: { selectAsset($0, at: index) })) {
                if mapping.assets.isEmpty || (mapping.assets.count == 1 && mapping.useSteps != true) {
                    Text("Нет файла").tag("")
                }
                ForEach(settings.assetChoices, id: \.self) { Text($0).tag($0) }
            }
            .accessibilityIdentifier("demo.audio.event.asset")
            slider("Усиление события", value: mappingValue(\.gain), range: 0 ... 2, step: 0.01)
                .accessibilityIdentifier("demo.audio.event.gain")
            slider("Высота, полутоны", value: mappingValue(\.pitch), range: -24 ... 24, step: 1)
                .accessibilityIdentifier("demo.audio.event.pitch")
            slider("Сдвиг, мс", value: mappingValue(\.offsetMS), range: -5000 ... 5000, step: 10)
                .accessibilityIdentifier("demo.audio.event.offset")
            Button("Прослушать событие", systemImage: "speaker.wave.2") {
                guard player.soundEnabled else { return }
                allowAuditionsAfterDisconnect()
                eventAudition = Audition(asset: asset, gain: mapping.gain, pitch: mapping.pitch)
            }
            .disabled(!player.soundEnabled || asset.isEmpty || settings.provider.url(for: asset) == nil)
            .accessibilityIdentifier("demo.audio.event.audition")
            Button("Остановить событие", systemImage: "stop") {
                eventAudition = nil
                eventAudio.stop()
            }
            if !asset.isEmpty {
                wavControls(asset)
            }
        }
    }

    private var music: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("Музыка")
            if settings.theme.tracks.indices.contains(settings.trackIndex) {
                let track = settings.theme.tracks[settings.trackIndex]
                Picker("Дорожка", selection: $settings.trackIndex) {
                    ForEach(settings.theme.tracks.indices, id: \.self) { index in
                        let track = settings.theme.tracks[index]
                        Text("\(track.birthday ? "Год" : "Веха") · \(track.asset)").tag(index)
                    }
                }
                .accessibilityIdentifier("demo.audio.music.track")
                Picker("Файл дорожки", selection: Binding(get: { track.asset }, set: { asset in
                    settings.theme.tracks[settings.trackIndex].asset = asset
                    onApply()
                })) {
                    ForEach(settings.assetChoices, id: \.self) { Text($0).tag($0) }
                }
                .accessibilityIdentifier("demo.audio.music.asset")
                Button("Прослушать музыку", systemImage: "music.note") {
                    guard player.soundEnabled else { return }
                    allowAuditionsAfterDisconnect()
                    musicAudition = Audition(asset: track.asset, gain: track.gain, pitch: 0)
                }
                .disabled(!player.soundEnabled || settings.provider.url(for: track.asset) == nil)
                .accessibilityIdentifier("demo.audio.music.audition")
                Button("Остановить музыку", systemImage: "stop") {
                    musicAudition = nil
                    musicAudio.stop()
                }
                wavControls(track.asset)
            } else {
                Text("В наборе нет музыкальных дорожек.")
            }
        }
    }

    private var kits: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("Звуковые наборы")
            Picker("Набор", selection: Binding(get: { settings.kitID }, set: { id in
                stopAuditions()
                settings.selectKit(id)
                onApply()
            })) {
                Text("Встроенный").tag(nil as UUID?)
                ForEach(settings.kitChoices, id: \.id) { kit in Text(kit.name).tag(Optional(kit.id)) }
            }
            .accessibilityIdentifier("demo.audio.kit")
            Button("Импортировать JSON", systemImage: "square.and.arrow.down") {
                importKind = .theme
                importing = true
            }
            .disabled(request != nil)
            .accessibilityIdentifier("demo.audio.import")
            Button("Экспортировать JSON", systemImage: "square.and.arrow.up") { exporting = true }
                .accessibilityIdentifier("demo.audio.export")
            Button("Сбросить настройки звука", systemImage: "arrow.counterclockwise") {
                stopAuditions()
                settings.resetToBuiltIn()
                player.soundEnabled = true
                allowAuditionsAfterDisconnect()
                player.audioLoop = nil
                onApply()
            }
            .accessibilityIdentifier("demo.audio.reset")
            Text("JSON не содержит WAV. Локальные замены удаляются отдельно у файла.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func wavControls(_ asset: String) -> some View {
        if settings.allowsOverrides {
            Button("Заменить \(asset) файлом WAV", systemImage: "waveform.badge.plus") {
                importKind = .wav(asset)
                importing = true
            }
            .disabled(request != nil)
            if settings.hasOverride(asset) {
                Button("Убрать локальную замену \(asset)", systemImage: "arrow.uturn.backward") {
                    request = FileRequest(kind: .remove(asset), url: nil)
                }
                .disabled(request != nil)
            } else if settings.provider.url(for: asset) == nil {
                Text("Файл не найден. Добавьте локальную замену.")
                    .font(.footnote)
            }
        }
    }

    private func slider(_ name: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(name) · \(value.wrappedValue.formatted())")
                .accessibilityHidden(true)
            Slider(value: value, in: range, step: step) { Text(name) } onEditingChanged: { editing in
                if !editing {
                    onApply()
                }
            }
            .accessibilityValue(value.wrappedValue.formatted())
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
                case .decrement: value.wrappedValue = max(range.lowerBound, value.wrappedValue - step)
                @unknown default: return
                }
                onApply()
            }
        }
    }

    private func channelFlag(_ channel: AudioChannel, in path: WritableKeyPath<AudioTheme, Set<AudioChannel>>)
        -> Binding<Bool>
    {
        Binding(get: {
            settings.theme[keyPath: path].contains(channel)
        }, set: { enabled in
            if enabled {
                settings.theme[keyPath: path].insert(channel)
            } else {
                settings.theme[keyPath: path].remove(channel)
            }
            onApply()
        })
    }

    private func mappingValue(_ path: WritableKeyPath<AudioMapping, Double>) -> Binding<Double> {
        Binding(get: { mapping[keyPath: path] }, set: { updateMapping(path, $0) })
    }

    private func updateMapping<Value>(_ path: WritableKeyPath<AudioMapping, Value>, _ value: Value) {
        var mapping = mapping
        mapping[keyPath: path] = value
        settings.theme.events[settings.event.rawValue] = mapping
    }

    private func selectAsset(_ asset: String, at index: Int) {
        var assets = mapping.assets
        if assets.isEmpty {
            guard !asset.isEmpty else { return }
            assets.append(asset)
        } else if asset.isEmpty {
            assets.remove(at: index)
        } else {
            assets[index] = asset
        }
        updateMapping(\.assets, assets)
        onApply()
    }

    private func allowAuditionsAfterDisconnect() {
        eventAudio.allowSoundAfterDisconnect()
        musicAudio.allowSoundAfterDisconnect()
    }

    private func stopAuditions() {
        eventAudition = nil
        musicAudition = nil
        eventAudio.stop()
        musicAudio.stop()
    }

    private func handle(_ request: FileRequest) async {
        defer { self.request = nil }
        do {
            switch request.kind {
            case .theme:
                guard let url = request.url else { return }
                let theme = try await AudioLabFiles.readTheme(url)
                try Task.checkCancellation()
                settings.importKit(theme, name: url.deletingPathExtension().lastPathComponent)
            case let .wav(asset):
                guard let url = request.url else { return }
                try await AudioLabFiles.replaceWAV(url, asset: asset, directory: AudioLabSettings.overrides)
            case let .remove(asset):
                try await AudioLabFiles.removeWAV(asset: asset, directory: AudioLabSettings.overrides)
            }
            stopAuditions()
            onApply()
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }
}

private extension AudioChannel {
    var title: String {
        switch self {
        case .music: "Музыка"
        case .ambience: "Атмосфера"
        case .sfx: "Эффекты"
        case .accents: "Акценты"
        }
    }
}

extension AudioEvent {
    var title: String {
        switch self {
        case .celebrationAppeared: "Начало поздравления"
        case .magicGather: "Сбор искр"
        case .trumpetsAppeared: "Фанфары"
        case .balloonPop: "Появление цифры"
        case .balloonShimmer: "Блик на цифре"
        case .fireworkBurst: "Залп фейерверка"
        case .subtitleAppeared: "Подзаголовок"
        case .transitionStarted: "Переход к итогам"
        case .progressAppeared: "Появление шкалы"
        case .dayFilled: "Заполнение дня"
        case .itemLaunched: "Предмет взлетает"
        case .itemCollected: "Предмет собран"
        case .energyCharging: "Накопление энергии"
        case .energyCritical: "Пик энергии"
        case .preExplosionSilence: "Пауза перед взрывом"
        case .levelUpExplosion: "Взрыв шкалы"
        case .heroRevealed: "Появление мишки"
        case .statisticsRevealed: "Карточки статистики"
        case .rewardCompleted: "Награда"
        case .postcardAppeared: "Действие «Открытка»"
        case .yearIntro: "Начало дня рождения"
        case .firstWeekRevealed: "Первая неделя"
        case .monthRevealed: "Карточка месяца"
        case .memoryTransition: "Смена воспоминания"
        case .circleAssembled: "Круг из медальонов"
        case .cakeAppeared: "Появление торта"
        case .candleIgnited: "Свеча зажигается"
        case .candleExtinguished: "Свеча гаснет"
        case .birthdayFireworks: "Именинный фейерверк"
        case .yearStatistics: "Статистика за год"
        case .finalMessage: "Финальное поздравление"
        case .yearOutro: "Завершение дня рождения"
        }
    }
}
