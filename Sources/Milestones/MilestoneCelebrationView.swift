import CoreGraphics
import MilestoneCelebration
import SwiftUI

extension EnvironmentValues {
    @Entry var milestoneCelebrationStore: AppStore?
    @Entry var milestoneReplayHandoff: MilestoneReplayHandoff?
    @Entry var milestoneInitialSound = false
}

extension View {
    func milestoneSoundAlert(isPresented: Binding<Bool>, onChoose: @escaping @MainActor (Bool) -> Void) -> some View {
        alert("Открыть поздравление?", isPresented: isPresented) {
            Button("Со звуком") { onChoose(true) }
            Button("Без звука") { onChoose(false) }
            Button("Отмена", role: .cancel) {}
        }
    }
}

struct PreparedMilestoneCelebration {
    let payload: MilestoneCelebrationPayload
    let photos: CelebrationPhotos?
    let theme: AudioTheme?
}

@MainActor final class MilestoneReplayHandoff {
    struct Playback {
        let content: PreparedMilestoneCelebration
        let soundEnabled: Bool
    }

    private struct Pending {
        let payload: MilestonePayload
        let scope: MilestoneLifecycle.Scope
        let playback: Playback
    }

    private var pending: Pending?
    private var expiration: Task<Void, Never>?

    func stage(
        _ playback: Playback, for payload: MilestonePayload, scope: MilestoneLifecycle.Scope
    ) {
        clear()
        pending = Pending(payload: payload, scope: scope, playback: playback)
        // The replacement normally consumes this on appearance. If the cover vanishes
        // before it mounts, don't hold album images for the lifetime of ContentView.
        expiration = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.clear()
        }
    }

    func take(for payload: MilestonePayload, scope: MilestoneLifecycle.Scope?) -> Playback? {
        guard let pending else { return nil }
        clear()
        guard pending.payload == payload, pending.scope == scope else { return nil }
        return pending.playback
    }

    func clear() {
        expiration?.cancel()
        expiration = nil
        pending = nil
    }
}

@MainActor struct MilestoneCelebrationView: View {
    let payload: MilestonePayload
    let onClose: @MainActor () -> Void
    let onCreatePostcard: @MainActor () -> Void
    let onReplay: @MainActor () -> Void

    @Environment(\.milestoneCelebrationStore) private var store
    @Environment(\.milestoneReplayHandoff) private var replayHandoff
    @Environment(\.milestoneInitialSound) private var initialSound
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var session: Session?
    @State private var unavailable = false
    @State private var closing = false

    private struct Session {
        let content: PreparedMilestoneCelebration
        let player: CelebrationPlayer
        let assets: CelebrationAssets
        let scope: MilestoneLifecycle.Scope?
    }

    var body: some View {
        Group {
            if let session, session.scope == store?.milestoneScope {
                MilestoneCelebration.MilestoneCelebrationView(
                    payload: session.content.payload,
                    player: session.player,
                    assets: session.assets,
                    photos: session.content.photos,
                    hostOverlay: true,
                    onClose: { stop(then: onClose) },
                    onCreatePostcard: { stop(then: onCreatePostcard) },
                    onReplay: replay
                )
            } else {
                fallback
            }
        }
        .background {
            ZStack {
                if reduceTransparency {
                    Color.black
                } else {
                    Rectangle().fill(.regularMaterial)
                    Color.black.opacity(0.45)
                }
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .presentationBackground(.clear)
        .task(id: closing) {
            guard !closing, session == nil, !Task.isCancelled else { return }
            await prepare()
        }
        .onChange(of: store?.milestoneScope) {
            stop(then: onClose)
        }
        .onDisappear { session?.player.pause() }
    }

    private var fallback: some View {
        ViewThatFits(in: .vertical) {
            fallbackMessage
            ScrollView { fallbackMessage }
        }
        .padding(AppDesign.Spacing.contentInset)
        .padding(.top, AppDesign.Metrics.minimumTouch)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            Button {
                stop(then: onClose)
            } label: {
                MilestoneCelebration.MilestoneCelebrationView.loadingCloseLabel(
                    kind: payload.id.kind.rawValue, reduceTransparency: reduceTransparency
                )
            }
            .buttonStyle(.plain)
            .padding(.trailing, AppDesign.Spacing.actionInset)
            .padding(.top, 6)
            .accessibilityIdentifier("milestone.celebration.close")
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { stop(then: onClose) }
    }

    @ViewBuilder private var fallbackMessage: some View {
        if unavailable {
            VStack(spacing: AppDesign.Spacing.row) {
                Text("Не удалось открыть поздравление")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if store?.milestoneScope?.babyID == payload.id.babyID {
                    Button("Открыть открытку") { stop(then: onCreatePostcard) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("milestone.celebration.postcard")
                }
            }
            .multilineTextAlignment(.center)
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }

    private func prepare() async {
        let scope = store?.milestoneScope
        let payload = payload
        guard store == nil || scope?.babyID == payload.id.babyID else {
            unavailable = true
            return
        }
        if let playback = replayHandoff?.take(for: payload, scope: scope) {
            start(playback.content, scope: scope, soundEnabled: playback.soundEnabled)
            return
        }
        let themeURL = MilestoneCelebrationAssets.audioThemeURL()
        let worker = Task.detached(priority: .userInitiated) {
            let decoded = try MilestoneCelebrationPayload.decode(MilestoneJSON.encodePayload(payload))
            try Task.checkCancellation()
            let theme = themeURL.flatMap { url in
                try? JSONDecoder().decode(AudioTheme.self, from: Data(contentsOf: url))
            }
            return (decoded, theme)
        }

        do {
            let (decoded, theme) = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            try Task.checkCancellation()
            let birthday = payload.id.kind == .month12
            let photos = if birthday, let store {
                try await loadPhotos(store: store, payload: payload)
            } else {
                nil as CelebrationPhotos?
            }
            try Task.checkCancellation()
            guard !closing, scope == store?.milestoneScope else { return }

            start(PreparedMilestoneCelebration(payload: decoded, photos: photos, theme: theme), scope: scope,
                  soundEnabled: initialSound)
        } catch is CancellationError {
            return
        } catch {
            guard !closing, !Task.isCancelled, scope == store?.milestoneScope else { return }
            unavailable = true
        }
    }

    private func start(
        _ content: PreparedMilestoneCelebration, scope: MilestoneLifecycle.Scope?, soundEnabled: Bool
    ) {
        let birthday = payload.id.kind == .month12
        let player = CelebrationPlayer(scene: birthday ? .birthday : .greeting)
        if let theme = content.theme, let viewer = scope?.viewer {
            player.configureAudio(
                theme: theme, provider: MilestoneCelebrationAssets.audio(), userID: viewer.rawValue,
                manualPlayback: true
            )
            player.soundEnabled = soundEnabled
        }
        session = Session(content: content, player: player, assets: MilestoneCelebrationAssets.make(), scope: scope)
    }

    private func replay() {
        guard !closing, let session, session.scope == store?.milestoneScope else { return }
        if let scope = session.scope {
            replayHandoff?.stage(
                .init(content: session.content, soundEnabled: session.player.soundEnabled), for: payload, scope: scope
            )
        }
        stop(then: onReplay)
    }

    private func loadPhotos(store: AppStore, payload: MilestonePayload) async throws -> CelebrationPhotos? {
        let provider = MilestonePhotoProvider(store: store, payload: payload)
        let selection: MilestonePhotoSelection
        do {
            selection = try await provider.selection()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }

        let featured = [selection.first, selection.last, selection.newborn].compactMap(\.self)
        let featuredIDs = Set(featured.map(\.id))
        var images: [UUID: CGImage] = [:]
        var attempted: Set<UUID> = []
        for photo in featured + Array(selection.months.values) where attempted.insert(photo.id).inserted {
            try Task.checkCancellation()
            do {
                images[photo.id] = try await provider.image(
                    for: photo, maxPixelSize: featuredIDs.contains(photo.id) ? 1024 : 480
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A missing image must not block the remaining photos or the celebration.
                continue
            }
        }

        return CelebrationPhotos(
            first: selection.first.flatMap { images[$0.id] },
            last: selection.last.flatMap { images[$0.id] },
            newborn: selection.newborn.flatMap { images[$0.id] },
            months: selection.months.compactMapValues { images[$0.id] },
            finale: String(localized: "Посмотри, сколько нового за год!")
        )
    }

    private func stop(then action: @MainActor () -> Void) {
        guard !closing else { return }
        closing = true
        session?.player.pause()
        action()
    }
}
