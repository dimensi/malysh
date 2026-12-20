import MilestoneCelebration
import SwiftUI
import UIKit

@main
struct MilestoneDemoApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
                let arguments = ProcessInfo.processInfo.arguments
                if arguments.contains("-exportAudio") {
                    AudioExportScreen()
                } else if let index = arguments.firstIndex(of: "-duoPreview"),
                          let value = arguments.dropFirst(index + 1).first,
                          let mode = DuoPreview.Mode(rawValue: value)
                {
                    DuoPreview(mode: mode)
                } else if arguments.contains("-compactPreview") {
                    DemoScreen()
                        .frame(width: 466, height: 550)
                        .clipped()
                        .scaleEffect(0.84)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay { AudioCaptureMarker() }
                } else {
                    DemoScreen()
                        .overlay { AudioCaptureMarker() }
                }
            #else
                DemoScreen()
            #endif
        }
    }
}

#if DEBUG
    private struct DuoPreview: View {
        enum Mode: String {
            case folded, wide, portrait, resize

            var size: CGSize {
                switch self {
                case .folded, .resize: CGSize(width: 466, height: 600)
                case .wide: CGSize(width: 951, height: 590)
                case .portrait: CGSize(width: 669, height: 866)
                }
            }
        }

        let mode: Mode
        @State private var isWide = false

        var body: some View {
            GeometryReader { geometry in
                let size = isWide ? Mode.wide.size : mode.size
                let scale = min(geometry.size.width / size.width, geometry.size.height / size.height)

                DemoScreen()
                    .safeAreaInset(edge: .trailing, spacing: 0) {
                        Color.clear
                            .frame(width: 84)
                            .overlay(alignment: .topTrailing) {
                                Text(verbatim: "04:40")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(8)
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .scaleEffect(scale)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
            .task {
                guard mode == .resize else { return }
                let clock = ContinuousClock()
                let start = clock.now

                for (seconds, wide) in [(3, true), (7, false), (10, true)] {
                    let elapsed: Void? = try? await clock.sleep(until: start + .seconds(seconds))
                    guard elapsed != nil else { return }
                    isWide = wide
                }
            }
        }
    }
#endif

struct DemoScreen: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var player: CelebrationPlayer
    @State private var fixture: DemoFixture
    @State private var payload: MilestoneCelebrationPayload
    @State private var isShowing: Bool
    @State private var showSettings = false
    @State private var showAudioLab = false
    @State private var audio = AudioLabSettings()
    @State private var hideControls = false
    @State private var assets: CelebrationAssets
    @State private var section = DemoSection.milestones
    @State private var kind: String
    @State private var selected: DemoItem?

    private let launch: DemoLaunch

    init(launch: DemoLaunch = DemoLaunch()) {
        self.launch = launch
        _fixture = State(initialValue: launch.fixture)
        _kind = State(initialValue: launch.kind)
        _payload = State(initialValue: launch.fixture.payload(kind: launch.kind))
        _isShowing = State(initialValue: launch.scene != nil)
        _assets = State(initialValue: Self.assetSource(for: launch.fixture))
        #if DEBUG
            _showAudioLab = State(initialValue: ProcessInfo.processInfo.arguments.contains("-audioLab"))
        #endif

        let player = CelebrationPlayer(scene: launch.scene ?? .greeting)
        player.autoAdvance = launch.autoAdvance
        player.reduceMotion = launch.reduceMotion
        player.effect = launch.effect
        if let time = launch.time {
            player.pause()
            player.seek(time)
        } else if let start = launch.effect?.demoStartTime {
            player.seek(start)
        }
        _player = State(initialValue: player)
    }

    var body: some View {
        ZStack {
            Color(red: 0.22, green: 0.17, blue: 0.34).ignoresSafeArea()

            if isShowing, audio.isReady {
                MilestoneCelebrationView(
                    payload: payload,
                    player: player,
                    assets: assets,
                    onClose: close,
                    onCreatePostcard: close,
                    onReplay: repeatPlayback
                )
                .overlay(alignment: .topLeading) {
                    if launch.scene == nil, hideControls {
                        Color.clear
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                            .onLongPressGesture { hideControls = false }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Показать управление")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { hideControls = false }
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if launch.scene == nil, !hideControls, let selected {
                        playbackControls(selected)
                    } else if showsDirectAudioControl, !showAudioLab {
                        HStack {
                            Spacer()
                            audioLabControl
                        }
                        .padding(.horizontal, 12)
                        .background(.bar)
                    }
                }
            } else if launch.scene == nil {
                DemoLauncher(section: $section, kind: $kind, selected: selected) { item in
                    showSettings = false
                    showAudioLab = false
                    if audio.manualPlayback {
                        player.soundEnabled = false
                    }
                    play(item)
                } onSettings: {
                    showAudioLab = false
                    showSettings.toggle()
                } onAudioLab: {
                    showSettings = false
                    showAudioLab.toggle()
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showAudioLab {
                AudioLab(
                    settings: audio,
                    player: player,
                    payload: isShowing ? payload : fixture.payload(kind: kind),
                    isShowing: isShowing,
                    onPlay: {
                        if isShowing {
                            repeatPlayback()
                        } else {
                            play(selected ?? .milestone(kind))
                        }
                    },
                    onApply: { audio.apply(to: player) },
                    onDismiss: { showAudioLab = false }
                )
                .padding(.horizontal, 12)
            } else if showSettings {
                settings
            }
        }
        .task { await audio.load(for: player) }
        .overlay {
            #if DEBUG
                if AudioCapture.isEnabled {
                    AudioLabCaptureObserver(player: player)
                } else if let mode = AudioLabProbe.mode {
                    AudioLabProbe(player: player, mode: mode)
                }
            #endif
        }
        .onChange(of: systemReduceMotion, initial: true) { _, reduced in
            player.reduceMotion = reduced || launch.reduceMotion
        }
        .onChange(of: showAudioLab) { _, showing in
            if !showing, !isShowing, audio.manualPlayback {
                player.soundEnabled = false
            }
        }
    }

    private var showsDirectAudioControl: Bool {
        #if DEBUG
            if AudioCapture.isEnabled || AudioLabProbe.mode != nil {
                return false
            }
        #endif
        return launch.scene != nil && launch.autoAdvance
    }

    private func playbackControls(_ item: DemoItem) -> some View {
        let title = Text(item.title)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("demo.playback.title")

        return ViewThatFits(in: .horizontal) {
            if dynamicTypeSize <= .large {
                HStack(spacing: 8) {
                    title.fixedSize()
                    playbackButtons
                }
            }

            VStack(spacing: 2) {
                title
                playbackButtons
            }
        }
        .padding(.horizontal, 12)
        .background(.bar)
    }

    private var playbackButtons: some View {
        HStack(spacing: 0) {
            control("Назад", icon: "chevron.left", id: "previous") { step(-1) }
            control("Повторить", icon: "arrow.counterclockwise", id: "repeat", action: repeatPlayback)
            control("Дальше", icon: "chevron.right", id: "next") { step(1) }
            Spacer(minLength: 0)
            control("Настройки демо", icon: "slider.horizontal.3", id: "settings") {
                showAudioLab = false
                showSettings.toggle()
            }
            if !showSettings, !showAudioLab {
                audioLabControl
            }
            control("Скрыть управление", icon: "eye.slash", id: "hide", action: hidePlaybackControls)
        }
    }

    private var audioLabControl: some View {
        Button {
            showAudioLab = true
        } label: {
            Label("Лаборатория звука", systemImage: "waveform")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("demo.audioLab")
    }

    private func control(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("demo.playback.\(id)")
    }

    private var settings: some View {
        let onHide: (() -> Void)? = isShowing ? { hidePlaybackControls() } : nil

        return DemoControls(
            player: player,
            kind: Binding(get: { kind }, set: { select(fixture, kind: $0) }),
            fixture: Binding(get: { fixture }, set: { select($0, kind: $0.suggestedKind ?? kind) }),
            onStart: { scene, effect in
                if let effect {
                    section = .effects
                    play(.effect(effect))
                } else {
                    section = .scenes
                    play(.scene(scene))
                }
            },
            onAutoAdvance: {
                section = .milestones
                play(.milestone(kind))
            },
            onRepeat: { start(player.scene, effect: player.effect) },
            onHide: onHide,
            onAudioLab: isShowing ? { showAudioLab = true } : nil,
            onDismiss: { showSettings = false }
        )
        .padding(.horizontal, 12)
    }

    private func play(_ item: DemoItem) {
        selected = item
        let playbackKind: String
        let scene: CelebrationScene
        let effect: CelebrationEffect?
        switch item {
        case let .milestone(milestoneKind):
            kind = milestoneKind
            playbackKind = milestoneKind
            scene = .greeting
            effect = nil
        case .birthday, .scene(.birthday):
            playbackKind = "month12"
            scene = .birthday
            effect = nil
        case let .scene(value):
            playbackKind = kind
            scene = value
            effect = nil
        case let .effect(value):
            playbackKind = kind
            scene = value.demoScene(kind: kind)
            effect = value
        }

        payload = fixture.payload(kind: playbackKind)
        if case .milestone = item {
            player.autoAdvance = true
        } else {
            player.autoAdvance = false
        }
        start(scene, effect: effect)
        if let time = launch.time {
            player.pause()
            player.seek(time)
        }
        isShowing = true
    }

    private func start(_ scene: CelebrationScene, effect: CelebrationEffect?) {
        player.audioLoop = nil
        player.effect = effect
        player.start(scene)
        if let time = effect?.demoStartTime {
            player.seek(time)
        }
    }

    private func step(_ offset: Int) {
        let items = section.items
        guard let index = items.firstIndex(where: { $0 == selected }) else { return }
        play(items[(index + offset + items.count) % items.count])
    }

    private func repeatPlayback() {
        if let selected {
            play(selected)
        } else {
            start(launch.scene ?? player.scene, effect: launch.effect ?? player.effect)
        }
    }

    private func close() {
        player.pause()
        player.audioLoop = nil
        showSettings = false
        showAudioLab = false
        hideControls = false
        isShowing = false
    }

    private func hidePlaybackControls() {
        showSettings = false
        showAudioLab = false
        hideControls = true
    }

    private func select(_ fixture: DemoFixture, kind: String) {
        if self.fixture != fixture {
            assets = Self.assetSource(for: fixture)
        }
        self.fixture = fixture
        self.kind = kind
        if isShowing {
            section = .milestones
            play(.milestone(kind))
        }
    }

    private static func assetSource(for fixture: DemoFixture) -> CelebrationAssets {
        CelebrationAssets(bundle: fixture == .missing ? Bundle(for: UIView.self) : .main)
    }
}

#Preview("Анимации вех") {
    DemoScreen(launch: DemoLaunch(arguments: []))
}

#Preview("Итоги") {
    DemoScreen(launch: DemoLaunch(arguments: ["-demo", "summary", "-time", "3"]))
}
