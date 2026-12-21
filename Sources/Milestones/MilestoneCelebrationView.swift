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
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var session: Session?
    @State private var unavailable = false
    @State private var closing = false
    @State private var videoRequest: VideoExportRequest?
    @State private var completedVideoRequest: VideoExportRequest?
    @State private var videoProgress = 0.0
    @State private var videoSavingToPhotos = false
    @State private var videoAlert: VideoExportAlert?
    @State private var pendingShare: PendingVideoShare?
    @State private var sharedVideo: MilestoneVideoFile?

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
                    onReplay: replay,
                    onSaveVideo: startVideoExport
                )
            } else {
                fallback
            }
        }
        .accessibilityHidden(videoRequest != nil)
        .allowsHitTesting(videoRequest == nil)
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
        .onDisappear {
            session?.player.pause()
            clearVideoExport()
        }
        .onChange(of: videoAlert?.id) {
            presentPendingShare()
        }
        .task(id: videoRequest) {
            guard let request = videoRequest, !closing, let session else { return }
            videoProgress = 0
            do {
                let file = try await MilestoneVideoExporter.export(.init(
                    payload: session.content.payload,
                    photos: session.content.photos,
                    assets: session.assets,
                    theme: session.content.theme,
                    audioProvider: MilestoneCelebrationAssets.audio(),
                    reduced: systemReduceMotion
                ) { value in
                    videoProgress = value
                })
                try Task.checkCancellation()
                guard isActive(request, session: session) else { return }
                let library = PhotoLibraryService()
                let authorized = await library.authorizeAdding()
                guard isActive(request, session: session), !Task.isCancelled else { return }
                var alert: VideoExportAlert
                if authorized {
                    guard isActive(request, session: session), !Task.isCancelled else { return }
                    videoSavingToPhotos = true
                    do {
                        _ = try await library.saveVideo(file.url, requestPermission: false)
                        videoSavingToPhotos = false
                        guard isActive(request, session: session), !Task.isCancelled else { return }
                        alert = VideoExportAlert(
                            request: request, scope: session.scope,
                            title: "Видео сохранено в «Фото»", message: "", file: file
                        )
                    } catch {
                        videoSavingToPhotos = false
                        guard isActive(request, session: session), !Task.isCancelled else { return }
                        alert = VideoExportAlert(
                            request: request, scope: session.scope,
                            title: "Видео готово",
                            message: "Не удалось сохранить в «Фото»: \(error.localizedDescription)",
                            file: file
                        )
                    }
                } else {
                    guard isActive(request, session: session), !Task.isCancelled else { return }
                    alert = VideoExportAlert(
                        request: request, scope: session.scope,
                        title: "Видео готово",
                        message: "Разрешите добавление видео в настройках iPhone, чтобы сохранить его в «Фото».",
                        file: file
                    )
                }
                guard isActive(request, session: session), !Task.isCancelled else { return }
                completedVideoRequest = request
                videoRequest = nil
                videoAlert = alert
            } catch is CancellationError {
                videoSavingToPhotos = false
                return
            } catch {
                videoSavingToPhotos = false
                guard isActive(request, session: session), !Task.isCancelled else { return }
                completedVideoRequest = nil
                videoRequest = nil
                videoAlert = VideoExportAlert(
                    request: request, scope: session.scope,
                    title: "Не удалось создать видео",
                    message: error.localizedDescription,
                    file: nil
                )
            }
        }
        .alert(item: $videoAlert) { alert in
            if let file = alert.file {
                return Alert(
                    title: Text(alert.title),
                    message: alert.message.isEmpty ? nil : Text(alert.message),
                    primaryButton: .default(Text("Поделиться")) {
                        guard isCurrentShare(file: file, alert: alert) else { return }
                        pendingShare = PendingVideoShare(file: file, alert: alert)
                        videoAlert = nil
                    },
                    secondaryButton: .cancel(Text("Готово")) {
                        finishedVideoAlert(alert)
                    }
                )
            }
            return Alert(title: Text(alert.title), message: Text(alert.message))
        }
        .sheet(item: $sharedVideo) { file in
            MilestoneVideoShareSheet(fileURL: file.url)
        }
        .overlay {
            if videoRequest != nil {
                videoExportOverlay
            }
        }
    }

    private var videoExportOverlay: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 14) {
                if videoSavingToPhotos {
                    ProgressView()
                        .controlSize(.large)
                    Text("Сохраняем в Фото…")
                        .font(.headline)
                } else {
                    ProgressView(value: videoProgress)
                        .frame(maxWidth: 260)
                    Text("Готовим видео… \(Int((videoProgress * 100).rounded()))%")
                        .font(.headline)
                        .monospacedDigit()
                    Button("Отмена") {
                        cancelVideoExport()
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("milestone.video.cancel")
                }
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("milestone.video.progress")
        }
    }

    private func startVideoExport() {
        guard videoRequest == nil, let session else { return }
        completedVideoRequest = nil
        pendingShare = nil
        videoAlert = nil
        videoProgress = 0
        videoSavingToPhotos = false
        videoRequest = VideoExportRequest()
    }

    private func cancelVideoExport() {
        guard !videoSavingToPhotos else { return }
        videoRequest = nil
        videoProgress = 0
    }

    private func isActive(_ request: VideoExportRequest, session: Session) -> Bool {
        videoRequest == request && !closing && session.scope == store?.milestoneScope
    }

    private func isCurrentShare(file _: MilestoneVideoFile, alert: VideoExportAlert) -> Bool {
        completedVideoRequest == alert.request && !closing && alert.file != nil
            && session?.scope == alert.scope && store?.milestoneScope == alert.scope
    }

    private func presentPendingShare() {
        guard let pending = pendingShare else { return }
        pendingShare = nil
        guard completedVideoRequest == pending.alert.request, !closing,
              session?.scope == pending.alert.scope, store?.milestoneScope == pending.alert.scope,
              let file = pending.alert.file
        else { return }
        sharedVideo = file
    }

    private func finishedVideoAlert(_ alert: VideoExportAlert) {
        if videoAlert?.id == alert.id {
            videoAlert = nil
        }
        pendingShare = nil
        completedVideoRequest = nil
    }

    private func clearVideoExport() {
        videoRequest = nil
        videoSavingToPhotos = false
        completedVideoRequest = nil
        pendingShare = nil
        videoAlert = nil
        sharedVideo = nil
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
                let raw = try await provider.image(
                    for: photo, maxPixelSize: featuredIDs.contains(photo.id) ? 1024 : 480
                )
                if let raw {
                    images[photo.id] = await MilestonePhotoCropper.cropped(raw)
                }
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
            finale: "Целый год твоих улыбок, открытий и наших первых разов."
        )
    }

    private func stop(then action: @MainActor () -> Void) {
        guard !closing else { return }
        closing = true
        clearVideoExport()
        session?.player.pause()
        action()
    }
}

private struct VideoExportRequest: Equatable {
    let id = UUID()
}

private struct VideoExportAlert: Identifiable {
    let id = UUID()
    let request: VideoExportRequest
    let scope: MilestoneLifecycle.Scope?
    let title: String
    let message: String
    let file: MilestoneVideoFile?
}

private struct PendingVideoShare {
    let file: MilestoneVideoFile
    let alert: VideoExportAlert
}
