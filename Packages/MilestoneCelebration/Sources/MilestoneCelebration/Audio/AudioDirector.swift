import AVFoundation
import Foundation
import os
import UIKit

@MainActor public final class AudioDirector {
    public var onHeadphonesDisconnected: (@MainActor () -> Void)?
    public private(set) var activeVoices = 0
    public private(set) var missingAssets: [String] = []

    private let output: AudioOutput
    private var preparation: Task<AudioMixer?, Never>?
    private var preparingAudition = false
    private var loadID = 0
    private var revision = 0

    /// In manual playback mode, request warmup, playing syncs, and auditions only after explicit unmute.
    public init(managesSession: Bool = true, manualPlayback: Bool = false) {
        output = AudioOutput(managesSession: managesSession, manualPlayback: manualPlayback,
                             resignActive: UIApplication.willResignActiveNotification)
        output.enqueue { [weak self] output in
            output.reportVoices = { [weak self] revision, count in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.revision == revision else { return }
                    activeVoices = count
                }
            }
            output.headphonesDisconnected = { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    self?.onHeadphonesDisconnected?()
                }
            }
        }
    }

    deinit {
        preparation?.cancel()
        output.invalidateTransport()
        output.enqueue { $0.release() }
    }

    public func prepare(
        timeline: AudioTimeline, theme: AudioTheme, provider: AudioAssetProvider, warmUp: Bool = false
    ) async {
        await load(warmUp: warmUp) {
            try AudioMixer(timeline: timeline, theme: theme, provider: provider)
        }
    }

    public func sync(
        time: Double, playing: Bool, speed: Double, until: Double, discontinuity: Bool = false,
        effectsFrom: Double? = nil
    ) {
        let uptime = ProcessInfo.processInfo.systemUptime
        output.noteTransport(playing: playing && speed == 1, uptime: uptime)
        output.enqueue {
            $0.sync(time: time, playing: playing && speed == 1, until: until, uptime: uptime,
                    discontinuity: discontinuity, effectsFrom: effectsFrom, canDrain: speed == 1)
        }
    }

    public func allowSoundAfterDisconnect() {
        output.enqueue { $0.allowSoundAfterDisconnect() }
    }

    public func stop() {
        output.invalidateTransport()
        if preparingAudition {
            loadID += 1
            preparation?.cancel()
            preparation = nil
            preparingAudition = false
        }
        revision += 1
        activeVoices = 0
        let revision = revision
        output.enqueue { $0.stop(revision: revision) }
    }

    public func release() {
        output.invalidateTransport()
        loadID += 1
        revision += 1
        preparation?.cancel()
        preparation = nil
        preparingAudition = false
        activeVoices = 0
        missingAssets = []
        output.enqueue { $0.release() }
    }

    /// Plays one asset at the given pitch in semitones, and returns when playback stops.
    public func audition(asset: String, provider: AudioAssetProvider, gain: Double, pitch: Double) async {
        let id = loadID + 1
        let finished = AsyncStream<Void>.makeStream()
        await withTaskCancellationHandler {
            await load(auditionFinished: { finished.continuation.finish() }) {
                try AudioMixer.audition(asset: asset, provider: provider, gain: gain, pitch: pitch)
            }
            for await _ in finished.stream {}
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, loadID == id else { return }
                stop()
            }
        }
    }

    private func load(
        auditionFinished: (@Sendable () -> Void)? = nil,
        warmUp: Bool = false,
        makeMixer: @escaping @Sendable () throws -> AudioMixer
    ) async {
        loadID += 1
        revision += 1
        preparation?.cancel()
        preparingAudition = auditionFinished != nil
        activeVoices = 0
        missingAssets = []
        let loadID = loadID
        let revision = revision
        let warmUpID = output.cancelWarmUp()
        output.enqueue { $0.beginPreparation(revision: revision) }
        let task = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return nil as AudioMixer? }
            return try? makeMixer()
        }
        preparation = task
        let mixer = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard self.loadID == loadID else {
            auditionFinished?()
            return
        }
        preparation = nil
        preparingAudition = false
        guard !Task.isCancelled, let mixer,
              auditionFinished == nil || UIApplication.shared.applicationState == .active
        else {
            auditionFinished?()
            return
        }

        missingAssets = mixer.missingAssets
        let output = output
        let shouldWarm = warmUp && UIApplication.shared.applicationState == .active
        await withTaskCancellationHandler {
            await withCheckedContinuation { (installed: CheckedContinuation<Void, Never>) in
                let cancelled = Task.isCancelled
                output.enqueue {
                    defer { installed.resume() }
                    guard !cancelled else {
                        auditionFinished?()
                        return
                    }
                    $0.install(mixer, auditionFinished: auditionFinished, preparationID: warmUpID, warmUp: shouldWarm)
                }
            }
        } onCancel: {
            output.cancelWarmUp(id: warmUpID)
        }
    }
}

/// All mutable state and AVAudioEngine operations are confined to queue.
private final class AudioOutput: @unchecked Sendable {
    private struct Run {
        let startFrame: Int
        let startedAt: Double
        var limit: Int
        var nextFrame: Int
        var pending = 0
        var clockOffset: Double?
    }

    private struct TransportInput {
        var latestSync = -Double.infinity
        var lastPause = -Double.infinity
        var warmUpID = 0
    }

    private static let sampleRate = 48000.0
    private static let chunkFrames = 3840
    private static let lookaheadChunks = 3
    private static let staleInterval = 0.25
    private static let driftTolerance = 0.04

    // The process has one audio session, including when the Lab has multiple engines.
    private static let queue = DispatchQueue(label: "MilestoneCelebration.audio", qos: .userInitiated)
    private nonisolated(unsafe) static var sessionUsers: [ObjectIdentifier: AudioOutput] = [:]
    private nonisolated(unsafe) static var ownsPlaybackCategory = false

    private let input = OSAllocatedUnfairLock(initialState: TransportInput())
    private let managesSession: Bool
    private let manualPlayback: Bool
    private let resignActive: Notification.Name
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var observers: [NSObjectProtocol] = []
    private var lifecycleObserver: NSObjectProtocol?
    private var mixer: AudioMixer?
    private var run: Run?
    private var auditionFinished: (@Sendable () -> Void)?
    private var warmedFor: Int?
    private var setupDuration = 0.0
    private var interruptedAt: Double?
    private var resumeBlocked = false
    private var routeBlocked = false
    private var hadHeadphones = false
    private var startFailed = false
    private var generation = 0
    private var observationID = 0
    private var revision = 0
    private var lastSync = -Double.infinity
    private var acceptSyncAfter = -Double.infinity
    private var visualTime: Double?
    private var visualLimit: Double?
    private var visualMovedAt = 0.0
    private var effectsFloor = 0.0
    private var pendingEffectsFrom: Double?
    private var completedFrame = 0
    private var voiceCount = 0
    var reportVoices: (@Sendable (Int, Int) -> Void)?
    var headphonesDisconnected: (@Sendable () -> Void)?

    init(managesSession: Bool, manualPlayback: Bool, resignActive: Notification.Name) {
        self.managesSession = managesSession
        self.manualPlayback = manualPlayback
        self.resignActive = resignActive
    }

    func enqueue(_ work: @escaping @Sendable (AudioOutput) -> Void) {
        Self.queue.async { work(self) }
    }

    func noteTransport(playing: Bool, uptime: Double) {
        input.withLock {
            $0.latestSync = max($0.latestSync, uptime)
            if !playing {
                $0.lastPause = max($0.lastPause, uptime)
                $0.warmUpID += 1
            }
        }
    }

    @discardableResult
    func cancelWarmUp() -> Int {
        input.withLock {
            $0.warmUpID += 1
            return $0.warmUpID
        }
    }

    func cancelWarmUp(id: Int) {
        input.withLock {
            if $0.warmUpID == id {
                $0.warmUpID += 1
            }
        }
        enqueue {
            if $0.warmedFor == id {
                $0.halt()
            }
        }
    }

    func invalidateTransport() {
        noteTransport(playing: false, uptime: now)
    }

    func beginPreparation(revision: Int) {
        stop(revision: revision)
        mixer = nil
        if lifecycleObserver == nil {
            let observationID = observationID
            lifecycleObserver = NotificationCenter.default.addObserver(
                forName: resignActive, object: nil, queue: nil
            ) { [weak self] _ in
                let uptime = ProcessInfo.processInfo.systemUptime
                self?.noteTransport(playing: false, uptime: uptime)
                self?.enqueue {
                    guard $0.observationID == observationID else { return }
                    $0.invalidatePlayback(at: uptime)
                }
            }
        }
    }

    func allowSoundAfterDisconnect() {
        guard routeBlocked else { return }
        routeBlocked = false
        hadHeadphones = false
    }

    private var auditioning: Bool {
        auditionFinished != nil
    }

    func install(_ mixer: AudioMixer, auditionFinished: (@Sendable () -> Void)?, preparationID: Int, warmUp: Bool) {
        guard !mixer.isEmpty else {
            auditionFinished?()
            return
        }
        self.mixer = mixer
        visualTime = nil
        self.auditionFinished = auditionFinished
        if auditioning, interruptedAt == nil, !resumeBlocked, !routeBlocked {
            start(frame: 0, limit: frame(at: mixer.duration), auditionID: manualPlayback ? preparationID : nil)
            if run == nil {
                finishAudition()
            } else {
                updateVoices(mixer.activeVoices(at: 0, ignoreEffectsBefore: effectsFloor))
            }
        } else {
            finishAudition()
            if warmUp, interruptedAt == nil, !resumeBlocked, !routeBlocked,
               input.withLock({ $0.warmUpID == preparationID })
            {
                warmedFor = preparationID
                let started = ensureEngineRunning()
                if !started || !input.withLock({ $0.warmUpID == preparationID }) {
                    halt()
                }
            }
        }
    }

    func sync(
        time: Double, playing: Bool, until: Double, uptime: Double, discontinuity: Bool,
        effectsFrom: Double?, canDrain: Bool
    ) {
        guard uptime >= lastSync, uptime > acceptSyncAfter, !auditioning else { return }
        if playing, !discontinuity, !input.withLock({ $0.latestSync == uptime }) {
            return
        }
        lastSync = uptime
        if visualTime != time || visualLimit != until || discontinuity {
            visualTime = time
            visualLimit = until
            visualMovedAt = uptime
        }
        if discontinuity {
            halt(keepEngine: playing && !routeBlocked && interruptedAt == nil && !resumeBlocked)
            completedFrame = 0
            effectsFloor = effectsFrom ?? time
            pendingEffectsFrom = effectsFrom
        }
        let limit = frame(at: min(until, mixer?.duration ?? until))
        let position = frame(at: time)
        if canDrain, position >= limit, let run, run.limit == limit, run.nextFrame == limit {
            // No samples were queued beyond the cutoff. Let the terminal completion drain the device.
            updateVoices(0)
            return
        }
        guard playing else {
            halt()
            completedFrame = 0
            effectsFloor = time
            pendingEffectsFrom = nil
            startFailed = false
            visualTime = nil
            if interruptedAt == nil {
                resumeBlocked = false
            }
            return
        }
        guard let mixer, interruptedAt == nil, !resumeBlocked, !routeBlocked, !startFailed,
              input.withLock({ $0.latestSync == uptime }) else { return }
        guard now - uptime <= Self.staleInterval else {
            if run == nil {
                halt()
            }
            return
        }

        guard position < limit else {
            halt()
            return
        }

        var catchUp = false
        if let run {
            let renderTime = playerTime(in: run)
            let latency = node?.outputPresentationLatency ?? 0
            let expected = time + (now - uptime)
            // hostTime dates the render sample; downstream presentation latency is separate.
            let offset = renderTime.map { $0 - latency - expected }
            let settled = uptime - run.startedAt > max(0.12, latency)
            if settled, run.clockOffset == nil, let offset {
                // Measure the fixed device/transport offset once. Only changes in it indicate drift.
                self.run?.clockOffset = offset
            }
            let moved = offset.flatMap { offset in run.clockOffset.map { abs(offset - $0) > Self.driftTolerance } }
            let correctionFrame = settled && moved == true ? frame(at: expected + restartLead) : limit
            let drifted = correctionFrame < limit
            if limit < run.limit || drifted {
                catchUp = drifted
                effectsFloor = max(effectsFloor, time, renderTime ?? time)
                halt(keepEngine: true)
            } else {
                self.run?.limit = limit
                fill()
            }
        }

        if run == nil, uptime - visualMovedAt <= 0.12 {
            let startFrame = max(position, completedFrame)
            if pendingEffectsFrom == nil, !discontinuity {
                effectsFloor = max(effectsFloor, time)
            }
            start(frame: startFrame, limit: limit, transportUptime: uptime, catchUpFrom: catchUp ? time : nil)
        } else if run == nil {
            halt()
        }
        if run != nil {
            updateVoices(mixer.activeVoices(at: time, ignoreEffectsBefore: effectsFloor))
        }
    }

    func stop(revision: Int) {
        self.revision = revision
        halt()
        finishAudition()
        startFailed = false
        if interruptedAt == nil {
            resumeBlocked = false
        }
        visualTime = nil
        completedFrame = 0
        effectsFloor = 0
        pendingEffectsFrom = nil
    }

    func release() {
        stop(revision: revision)
        mixer = nil
        observationID += 1
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if let lifecycleObserver {
            NotificationCenter.default.removeObserver(lifecycleObserver)
            self.lifecycleObserver = nil
        }
        node = nil
        engine = nil
        interruptedAt = nil
        resumeBlocked = false
    }

    private var now: Double {
        ProcessInfo.processInfo.systemUptime
    }

    private func frame(at time: Double) -> Int {
        Int(max(0, time) * Self.sampleRate)
    }

    private func playerTime(in run: Run) -> Double? {
        guard let node, node.isPlaying, let renderTime = node.lastRenderTime, renderTime.isHostTimeValid,
              let audioTime = node.playerTime(forNodeTime: renderTime), audioTime.isSampleTimeValid else { return nil }
        let renderUptime = AVAudioTime.seconds(forHostTime: renderTime.hostTime)
        return Double(run.startFrame) / Self.sampleRate + Double(audioTime.sampleTime) / audioTime.sampleRate
            + (now - renderUptime)
    }

    private var restartLead: Double {
        setupDuration + 2 * AVAudioSession.sharedInstance().ioBufferDuration + (node?.outputPresentationLatency ?? 0)
    }

    private func start(
        frame requestedFrame: Int, limit: Int, transportUptime: Double? = nil, catchUpFrom: Double? = nil,
        auditionID: Int? = nil
    ) {
        guard requestedFrame < limit, auditionID.map(isCurrentPreparation) != false else {
            halt()
            return
        }
        guard ensureEngineRunning(), let node else { return }
        if let transportUptime {
            // A newer playing tick can reuse the engine at its own position; a pause revokes it.
            let transport = input.withLock { $0 }
            guard transport.lastPause <= transportUptime else {
                halt()
                return
            }
            guard transport.latestSync == transportUptime else { return }
            guard now - transportUptime <= Self.staleInterval else {
                halt()
                return
            }
        }

        let setupStarted = now
        let frame = if let catchUpFrom, let transportUptime {
            max(requestedFrame, self.frame(at: catchUpFrom + (setupStarted - transportUptime) + restartLead))
        } else {
            requestedFrame
        }
        guard frame < limit else {
            halt()
            return
        }
        if catchUpFrom != nil {
            effectsFloor = max(effectsFloor, Double(frame) / Self.sampleRate)
        }

        let session = AVAudioSession.sharedInstance()
        let hasHeadphones = Self.hasHeadphones(session.currentRoute)
        run = Run(startFrame: frame, startedAt: setupStarted, limit: limit, nextFrame: frame)
        fill(upTo: 1)
        if auditionID.map(isCurrentPreparation) == false
            || transportUptime.map({ uptime in input.withLock { $0.lastPause > uptime } }) == true
        {
            halt()
            return
        }
        guard acceptsSession(session) else {
            startFailed = true
            halt()
            return
        }
        let currentHeadphones = Self.hasHeadphones(session.currentRoute)
        if hadHeadphones || hasHeadphones, !currentHeadphones {
            disconnectHeadphones(at: now)
            return
        }
        do {
            let prePlayDuration = now - setupStarted
            try node.playAudio()
            setupDuration = prePlayDuration
            warmedFor = nil
            pendingEffectsFrom = nil
            hadHeadphones = currentHeadphones
            fill()
        } catch {
            startFailed = true
            halt()
        }
    }

    private func isCurrentPreparation(_ id: Int) -> Bool {
        input.withLock { $0.warmUpID == id }
    }

    private func ensureEngineRunning() -> Bool {
        let session = AVAudioSession.sharedInstance()
        if hadHeadphones, !Self.hasHeadphones(session.currentRoute) {
            disconnectHeadphones(at: now)
            return false
        }
        guard configureSession(session) else {
            startFailed = true
            halt()
            return false
        }
        Self.sessionUsers[ObjectIdentifier(self)] = self
        configureEngine(session: session)
        guard let engine else {
            halt()
            return false
        }
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                startFailed = true
                halt()
                return false
            }
        }
        return true
    }

    private func configureSession(_ session: AVAudioSession) -> Bool {
        Self.checkSessionOwnership(session)
        guard !acceptsSession(session) else { return true }
        guard managesSession, session.mode == .default, session.routeSharingPolicy == .default else { return false }
        // The API cannot distinguish the system default from a host explicitly choosing it.
        let defaultSolo = session.category == .soloAmbient && session.categoryOptions.isEmpty
        let defaultAmbient = session.category == .ambient
            && (session.categoryOptions.isEmpty || session.categoryOptions == .mixWithOthers)
        do {
            if manualPlayback, defaultSolo || defaultAmbient {
                // An existing ambient engine must not continue under the silent-switch override.
                for output in Array(Self.sessionUsers.values) where !output.manualPlayback {
                    output.invalidatePlayback(at: now)
                }
                try session.setCategory(.playback, options: .mixWithOthers)
                Self.ownsPlaybackCategory = true
            } else if !manualPlayback, defaultSolo {
                try session.setCategory(.ambient)
            }
        } catch {
            return false
        }
        return acceptsSession(session)
    }

    private func acceptsSession(_ session: AVAudioSession) -> Bool {
        manualPlayback ? Self.isMixingPlayback(session) : session.category == .ambient
    }

    private static func isMixingPlayback(_ session: AVAudioSession) -> Bool {
        session.category == .playback && session.mode == .default && session.routeSharingPolicy == .default
            && session.categoryOptions == .mixWithOthers
    }

    private static func checkSessionOwnership(_ session: AVAudioSession) {
        if ownsPlaybackCategory, !isMixingPlayback(session) {
            ownsPlaybackCategory = false
        }
    }

    private func leaveSession() {
        Self.sessionUsers.removeValue(forKey: ObjectIdentifier(self))
        guard Self.ownsPlaybackCategory else { return }
        let session = AVAudioSession.sharedInstance()
        Self.checkSessionOwnership(session)
        guard Self.ownsPlaybackCategory, !Self.sessionUsers.values.contains(where: \.manualPlayback) else { return }
        Self.ownsPlaybackCategory = false
        // Keep the original managed promotion from default soloAmbient to ambient:
        // restoring a nonmixable category on an active session could interrupt other audio.
        try? session.setCategory(.ambient)
    }

    private func configureEngine(session: AVAudioSession) {
        guard engine == nil else { return }
        // Do not explicitly activate/deactivate the shared session; the engine starts only for playback.
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2)
        engine.attach(node)
        do {
            try engine.connectNode(node, to: engine.mainMixerNode, format: format)
        } catch {
            startFailed = true
            return
        }
        self.engine = engine
        self.node = node
        observe(session: session, engine: engine)
    }

    private func fill(upTo pendingLimit: Int = AudioOutput.lookaheadChunks) {
        guard let mixer, let node, var run else { return }
        let generation = generation
        while run.pending < pendingLimit, run.nextFrame < run.limit {
            let count = min(Self.chunkFrames, run.limit - run.nextFrame)
            let buffer = mixer.render(startFrame: run.nextFrame, count: count, ignoreEffectsBefore: effectsFloor)
            let time = AVAudioTime(sampleTime: AVAudioFramePosition(run.nextFrame - run.startFrame),
                                   atRate: Self.sampleRate)
            let end = run.nextFrame + count
            let terminal = end == run.limit
            // Refill on render so Bluetooth output latency doesn't exhaust the lookahead.
            // The terminal buffer waits for device playback before stopping the engine.
            node.scheduleBuffer(buffer, at: time, options: [],
                                completionCallbackType: terminal ? .dataPlayedBack : .dataRendered)
            { [weak self] _ in
                self?.enqueue { $0.completedBuffer(generation: generation, terminalEnd: terminal ? end : nil) }
            }
            run.nextFrame += count
            run.pending += 1
        }
        self.run = run
    }

    private func completedBuffer(generation: Int, terminalEnd: Int?) {
        guard generation == self.generation, let run else { return }
        self.run?.pending -= 1
        if terminalEnd == run.limit {
            completedFrame = run.limit
            halt()
            finishAudition()
        } else if !auditioning, run.nextFrame < run.limit, now - lastSync > Self.staleInterval {
            effectsFloor = max(effectsFloor, playerTime(in: run) ?? 0)
            halt()
        } else {
            fill()
            if auditioning, let time = playerTime(in: run), let mixer {
                updateVoices(mixer.activeVoices(at: time, ignoreEffectsBefore: effectsFloor))
            }
        }
    }

    private func halt(keepEngine: Bool = false) {
        if run != nil {
            // Invalidate before stop, which may itself deliver outstanding buffer completions.
            generation += 1
            run = nil
            node?.stop()
        }
        if !keepEngine {
            warmedFor = nil
            if let engine, engine.isRunning {
                engine.stop()
            }
            leaveSession()
            updateVoices(0)
        }
    }

    private func updateVoices(_ count: Int) {
        guard voiceCount != count else { return }
        voiceCount = count
        reportVoices?(revision, count)
    }

    private func observe(session: AVAudioSession, engine: AVAudioEngine) {
        let center = NotificationCenter.default
        let observationID = observationID
        observers.append(center.addObserver(
            forName: AVAudioSession.didBecomeInactiveNotification, object: session, queue: nil
        ) { [weak self] notification in
            guard let context = notification.userInfo?[AVAudioSession.deactivationContextKey]
                as? AVAudioSession.DeactivationContext, context.source == .system else { return }
            let uptime = ProcessInfo.processInfo.systemUptime
            let interrupted = context.interruptionContext != nil
            self?.enqueue {
                guard $0.observationID == observationID else { return }
                if interrupted {
                    $0.interruptedAt = uptime
                }
                $0.invalidatePlayback(at: uptime)
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.resumptionRecommendationNotification, object: session, queue: nil
        ) { [weak self] notification in
            guard let context = notification.userInfo?[AVAudioSession.resumptionContextKey]
                as? AVAudioSession.ResumptionContext else { return }
            let shouldResume = context.recommendation == .shouldResume
            let uptime = ProcessInfo.processInfo.systemUptime
            self?.enqueue {
                guard $0.observationID == observationID, let interruptedAt = $0.interruptedAt,
                      uptime >= interruptedAt else { return }
                $0.interruptedAt = nil
                $0.resumeBlocked = !shouldResume
                $0.invalidatePlayback(at: uptime)
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: session, queue: nil
        ) { [weak self] notification in
            guard let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else { return }
            let uptime = ProcessInfo.processInfo.systemUptime
            if reason == .categoryChange {
                self?.enqueue {
                    guard $0.observationID == observationID else { return }
                    let session = AVAudioSession.sharedInstance()
                    Self.checkSessionOwnership(session)
                    if !$0.acceptsSession(session) {
                        $0.invalidatePlayback(at: uptime)
                        $0.startFailed = true
                    } else {
                        $0.startFailed = false
                    }
                }
                return
            }
            guard reason == .oldDeviceUnavailable,
                  let route = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
                  as? AVAudioSessionRouteDescription,
                  Self.hasHeadphones(route) else { return }
            self?.enqueue {
                guard $0.observationID == observationID else { return }
                $0.disconnectHeadphones(at: uptime)
            }
        })
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            let uptime = ProcessInfo.processInfo.systemUptime
            self?.enqueue {
                guard $0.observationID == observationID, let run = $0.run, run.startedAt <= uptime else { return }
                $0.invalidatePlayback(at: uptime)
            }
        })
    }

    private static func hasHeadphones(_ route: AVAudioSessionRouteDescription) -> Bool {
        route.outputs.contains {
            [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType)
        }
    }

    private func disconnectHeadphones(at uptime: Double) {
        guard !routeBlocked else { return }
        routeBlocked = true
        invalidatePlayback(at: uptime)
        headphonesDisconnected?()
    }

    private func invalidatePlayback(at uptime: Double) {
        acceptSyncAfter = max(acceptSyncAfter, uptime)
        if let run {
            effectsFloor = max(effectsFloor, playerTime(in: run) ?? 0)
        }
        halt()
        finishAudition()
    }

    private func finishAudition() {
        guard let auditionFinished else { return }
        self.auditionFinished = nil
        mixer = nil
        auditionFinished()
    }
}
