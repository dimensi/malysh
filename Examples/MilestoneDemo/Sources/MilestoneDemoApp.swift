import MilestoneCelebration
import SwiftUI
import UIKit

@main
struct MilestoneDemoApp: App {
    var body: some Scene {
        WindowGroup { DemoScreen() }
    }
}

struct DemoScreen: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var player: CelebrationPlayer
    @State private var fixture: DemoFixture
    @State private var payload: MilestoneCelebrationPayload
    @State private var isShowing: Bool
    @State private var isPostcard = false
    @State private var showControls = false
    @State private var hideDeveloperIcon = false
    @State private var assets: CelebrationAssets

    private let launch: DemoLaunch

    init(launch: DemoLaunch = DemoLaunch()) {
        self.launch = launch
        _fixture = State(initialValue: launch.fixture)
        _payload = State(initialValue: launch.fixture.payload(kind: launch.kind))
        _isShowing = State(initialValue: launch.scene != nil)
        _assets = State(initialValue: Self.assetSource(for: launch.fixture))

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
            TodayScreen(payload: payload, onOpen: {
                player.autoAdvance = false
                start(payload.kind == "month12" ? .birthday : .greeting)
                if let time = launch.time {
                    player.pause()
                    player.seek(time)
                }
            })
            .accessibilityHidden(isShowing || isPostcard)
            .allowsHitTesting(!isShowing && !isPostcard)

            if isShowing {
                MilestoneCelebrationView(
                    payload: payload,
                    player: player,
                    assets: assets,
                    onClose: close,
                    onCreatePostcard: {
                        close()
                        isPostcard = true
                    },
                    onReplay: { start(payload.kind == "month12" ? .birthday : .greeting) }
                )
            } else if isPostcard {
                postcard
            }
        }
        .overlay(alignment: .trailing) {
            if launch.scene == nil, !showControls, !isPostcard {
                Button("Панель демо", systemImage: "slider.horizontal.3") {
                    hideDeveloperIcon = false
                    showControls = true
                }
                .labelStyle(.iconOnly)
                .font(.footnote)
                .foregroundStyle(isShowing || hideDeveloperIcon ? Color.clear : .purple)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityIdentifier("demo.controls")
            }
        }
        .overlay(alignment: .bottom) {
            if showControls {
                DemoControls(
                    player: player,
                    kind: Binding(get: { payload.kind }, set: { select(fixture, kind: $0) }),
                    fixture: Binding(get: { fixture }, set: { select($0, kind: $0.suggestedKind ?? payload.kind) }),
                    onStart: start,
                    onAutoAdvance: {
                        player.autoAdvance = true
                        start(payload.kind == "month12" ? .birthday : .greeting)
                    },
                    onHide: {
                        showControls = false
                        hideDeveloperIcon = true
                    },
                    onDismiss: { showControls = false }
                )
                .padding(.horizontal, 12)
            }
        }
        .onChange(of: systemReduceMotion, initial: true) { _, reduced in
            player.reduceMotion = reduced || launch.reduceMotion
        }
    }

    private var postcard: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.largeTitle)
                        .foregroundStyle(.yellow)
                        .accessibilityHidden(true)
                    Text(payload.babyName)
                        .font(.largeTitle.bold())
                    Text(payload.period)
                        .font(.subheadline)
                    if let weight = payload.totals.weightGrams {
                        Text("Вес: +\(weight.formatted()) г")
                    }
                    if let height = payload.totals.heightCM {
                        Text("Рост: +\(height.formatted()) см")
                    }
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity)
                .background(.background, in: RoundedRectangle(cornerRadius: 24))

                Button("Повторить") { start(payload.kind == "month12" ? .birthday : .greeting) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("demo.postcard.replay")
                Button("Закрыть") { isPostcard = false }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("demo.postcard.close")
            }
            .padding(20)
        }
        .safeAreaInset(edge: .top, alignment: .leading) {
            Text("Открытка")
                .font(.largeTitle.bold())
                .padding(.horizontal, 20)
                .accessibilityIdentifier("demo.postcard")
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .tint(.purple)
    }

    private func start(_ scene: CelebrationScene, effect: CelebrationEffect? = nil) {
        player.effect = effect
        player.start(scene)
        isPostcard = false
        isShowing = true
    }

    private func close() {
        player.effect = nil
        player.pause()
        showControls = false
        hideDeveloperIcon = false
        isShowing = false
    }

    private func select(_ fixture: DemoFixture, kind: String) {
        if self.fixture != fixture {
            assets = Self.assetSource(for: fixture)
        }
        self.fixture = fixture
        payload = fixture.payload(kind: kind)
        if isShowing {
            start(kind == "month12" ? .birthday : .greeting)
        }
    }

    private static func assetSource(for fixture: DemoFixture) -> CelebrationAssets {
        CelebrationAssets(bundle: fixture == .missing ? Bundle(for: UIView.self) : .main)
    }
}

#Preview("Сегодня") {
    DemoScreen(launch: DemoLaunch(arguments: []))
}

#Preview("Итоги") {
    DemoScreen(launch: DemoLaunch(arguments: ["-demo", "summary", "-time", "3"]))
}
