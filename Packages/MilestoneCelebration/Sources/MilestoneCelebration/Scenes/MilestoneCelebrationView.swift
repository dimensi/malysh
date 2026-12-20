import SwiftUI
import UIKit

@MainActor
public struct MilestoneCelebrationView: View {
    private let payload: MilestoneCelebrationPayload
    private let suppliedPlayer: CelebrationPlayer?
    private let suppliedAssets: CelebrationAssets?
    private let theme: CelebrationTheme
    private let onClose: @MainActor () -> Void
    private let onCreatePostcard: @MainActor () -> Void
    private let onReplay: @MainActor () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicType
    @ScaledMetric(relativeTo: .largeTitle) private var greetingUnitSize = 47.0
    @ScaledMetric(relativeTo: .title2) private var greetingSubtitleSize = 27.0
    @State private var defaultPlayer = CelebrationPlayer()
    @State private var defaultAssets = CelebrationAssets()
    @State private var clock = CelebrationDisplayLink()
    @State private var prepared: ArtRequest?
    @State private var preparingAssets: CelebrationAssets?
    private let greetingExitTime = 2.8

    public init(
        payload: MilestoneCelebrationPayload,
        player: CelebrationPlayer? = nil,
        assets: CelebrationAssets? = nil,
        onClose: @escaping @MainActor () -> Void,
        onCreatePostcard: @escaping @MainActor () -> Void,
        onReplay: @escaping @MainActor () -> Void
    ) {
        self.payload = payload
        suppliedPlayer = player
        suppliedAssets = assets
        theme = CelebrationTheme(kind: payload.kind, name: payload.babyName)
        self.onClose = onClose
        self.onCreatePostcard = onCreatePostcard
        self.onReplay = onReplay
    }

    public var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let width = min(size.width, 480)
            ZStack(alignment: .topTrailing) {
                Group {
                    if let effect = frame.effect {
                        gallery(effect)
                    } else {
                        switch frame.scene {
                        case .greeting:
                            greeting(time: frame.time, width: width, height: size.height)
                        case .experience, .summary:
                            results(width: width, height: size.height)
                        case .birthday:
                            birthday(cakeOnly: false)
                        }
                    }
                }
                .frame(width: size.width, height: size.height)
                .accessibilityElement(children: .contain)

                closeButton
                    .padding(.trailing, 16)
                    .padding(.top, 6)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { onClose() }
        .task(id: artRequest) {
            let request = artRequest
            let assets = assets
            if preparingAssets !== assets {
                preparingAssets?.release()
            }
            preparingAssets = assets
            await assets.prepare(kind: request.kind, birthday: request.birthday)
            if !Task.isCancelled {
                prepared = request
            }
        }
        .onChange(of: clockConfiguration, initial: true) {
            if player.systemReduceMotion != systemReduceMotion {
                player.systemReduceMotion = systemReduceMotion
            }
            clock.configure(player: player, running: running, days: payload.totalDays)
            updateParticleCount(frame)
        }
        .onChange(of: frame, initial: true) { _, frame in
            updateParticleCount(frame)
        }
        .onDisappear {
            clock.stop()
            prepared = nil
            preparingAssets?.release()
            preparingAssets = nil
        }
    }

    private var player: CelebrationPlayer {
        suppliedPlayer ?? defaultPlayer
    }

    private var assets: CelebrationAssets {
        suppliedAssets ?? defaultAssets
    }

    private var clockConfiguration: ClockConfiguration {
        ClockConfiguration(
            owner: ObjectIdentifier(player), running: running, days: payload.totalDays,
            systemReduceMotion: systemReduceMotion
        )
    }

    private var reduced: Bool {
        systemReduceMotion || player.reduceMotion
    }

    private var artRequest: ArtRequest {
        ArtRequest(
            source: ObjectIdentifier(assets),
            kind: payload.kind,
            birthday: player.effect == .cake || (player.effect == nil && player.scene == .birthday)
        )
    }

    private var running: Bool {
        scenePhase == .active && prepared == artRequest && player.isPlaying
    }

    private var frame: Frame {
        Frame(
            scene: player.scene, effect: player.effect, time: player.time, seed: player.seed,
            intensity: player.intensity * theme.intensity, reduced: reduced
        )
    }

    private func updateParticleCount(_ frame: Frame) {
        let count: Int = if frame.scene == .birthday, frame.effect == nil {
            birthdayParticleCount(at: frame.time, cakeOnly: false)
        } else if frame.reduced {
            0
        } else if let effect = frame.effect {
            switch effect {
            case .fireworks: particleCount(.fireworks, at: frame.time)
            case .confetti: particleCount(.confetti, at: frame.time)
            case .bar, .bottle, .moon, .diaper, .explosion:
                experienceParticleCount(at: frame.time, effect: effect)
            case .cake: birthdayParticleCount(at: cakeTime, cakeOnly: true)
            case .number, .trumpets, .hero: 0
            }
        } else {
            switch frame.scene {
            case .greeting: greetingParticleCount(at: frame.time)
            case .experience:
                particleCount(.stars, at: frame.time)
                    + experienceParticleCount(at: frame.time, effect: nil)
            case .summary:
                particleCount(.stars, at: absoluteExperienceTime)
                    + experienceParticleCount(at: absoluteExperienceTime, effect: nil)
            case .birthday: 0
            }
        }
        if player.activeParticles != count {
            player.activeParticles = count
        }
    }

    private func particleCount(_ mode: ParticleMode, at time: Double) -> Int {
        ParticleLayer.count(mode: mode, time: time, seed: frame.seed, intensity: frame.intensity)
    }

    private func greetingParticleCount(at time: Double) -> Int {
        particleCount(.greetingBack, at: time) + particleCount(.greetingFront, at: time)
    }

    private func experienceParticleCount(at time: Double, effect: CelebrationEffect?) -> Int {
        ExperienceStage<EmptyView>.particleCount(
            payload: payload, time: time, seed: frame.seed, intensity: frame.intensity, effect: effect
        )
    }

    private func birthdayParticleCount(at time: Double, cakeOnly: Bool) -> Int {
        let stars = cakeOnly ? 0 : ParticleLayer.count(
            mode: .stars, time: reduced ? 0 : time * 0.42, seed: frame.seed,
            intensity: frame.intensity * (reduced ? 0.20 : 0.68)
        )
        let fireworks = !reduced && (25.3 ..< 28).contains(time) ? particleCount(.fireworks, at: time - 25.3) : 0

        return stars + fireworks
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Label("Закрыть", systemImage: "xmark")
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(theme.sky.opacity(reduceTransparency ? 1 : 0.70), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.35)) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("celebration.close")
    }

    private func greeting(time: Double, width: CGFloat, height: CGFloat, showParticles: Bool = true) -> some View {
        ViewThatFits(in: .vertical) {
            greetingContent(time: time, width: width, height: height)
            scrollStage(width: width, height: height) {
                greetingContent(time: time, width: width, height: height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                greetingBackdrop(time: time)
                if showParticles {
                    particles(.greetingBack, at: time)
                }
            }
            .ignoresSafeArea()
        }
        .overlay {
            if showParticles {
                particles(.greetingFront, at: time)
            }
        }
    }

    private func greetingContent(time: Double, width: CGFloat, height: CGFloat) -> some View {
        let controls = reduced ? Motion.smooth(0.55, 0.9, time) : Motion.smooth(2.1, 2.8, time)
        return VStack(spacing: 0) {
            VStack(spacing: 6) {
                greetingArtwork(time: time)
                    .frame(height: min(height * 0.42, width))

                Text(theme.unit)
                    .font(.system(size: greetingUnitSize, weight: .black))
                    .opacity(reduced ? Motion.smooth(0.12, 0.43, time) : Motion.smooth(1.35, 1.75, time))
                    .accessibilityHidden(true)
                Text(theme.subtitle)
                    .font(.system(size: greetingSubtitleSize, weight: .bold))
                    .frame(maxWidth: 330)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .opacity(reduced ? Motion.smooth(0.18, 0.55, time) : Motion.smooth(1.58, 2.1, time))
                    .accessibilityHidden(time < (reduced ? 0.18 : 1.58))
            }
            .frame(maxHeight: .infinity)
            VStack(spacing: 0) {
                pill("Посмотреть итоги", id: "celebration.viewResults") {
                    player.start(.experience)
                }
                secondary("Позже", action: onClose)
            }
            .opacity(controls)
            .allowsHitTesting(controls > 0.5)
            .accessibilityHidden(controls <= 0.5)
        }
        .multilineTextAlignment(.center)
        .shadow(color: theme.sky.opacity(0.55), radius: 5, y: 2)
        .padding(.horizontal, 24)
        .frame(width: width)
    }

    private func greetingBackdrop(time: Double) -> some View {
        let alpha = Motion.smooth(0, 0.35, time)
        return ZStack {
            if !reduceTransparency, !reduced {
                Rectangle().fill(.ultraThinMaterial).opacity(0.25 * alpha)
            }
            if reduceTransparency {
                LinearGradient(colors: [theme.sky, theme.horizon], startPoint: .top, endPoint: .bottom)
            } else {
                LinearGradient(
                    colors: [theme.sky.opacity(0.58), theme.horizon.opacity(0.57), theme.sky.opacity(0.65)],
                    startPoint: .top, endPoint: .bottomTrailing
                )
                .opacity(alpha)
                GeometryReader { geometry in
                    let radius = max(geometry.size.width, geometry.size.height) * 0.53
                    RadialGradient(
                        stops: [
                            .init(color: Color(red: 0.78, green: 0.54, blue: 1).opacity(0.24), location: 0),
                            .init(color: .clear, location: 0.37),
                            .init(color: Color(red: 0.13, green: 0.06, blue: 0.27).opacity(0.55), location: 1),
                        ],
                        center: UnitPoint(x: 0.5, y: 0.39), startRadius: 0, endRadius: radius
                    )
                }
                .opacity(alpha)
            }
        }
        .ignoresSafeArea()
        .onTapGesture {}
        .accessibilityHidden(true)
    }

    private func greetingArtwork(time: Double) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                trumpets(time: time, size: size)
                balloon(time: time, size: size)
            }
        }
        .accessibilityHidden(true)
    }

    private func balloon(time: Double, size: CGSize) -> some View {
        let lift = Motion.unit((time - 0.75) / 0.70)
        let settle = sin(lift * .pi) * (1 - lift)
        let hover = sin(max(0, time - 1.45) * 2.5) * 3.5
        let scale = reduced ? 1 : 0.42 + 0.58 * Motion.smooth(0, 0.74, lift)
        let shine = time < 1.45 ? 0 : min(1, (time - 1.45).truncatingRemainder(dividingBy: 3.25) / 0.75)
        return BalloonArt(digits: theme.digits, shine: reduced ? 0 : shine, assets: assets)
            .frame(width: size.width * 0.68, height: size.height * 0.60)
            .scaleEffect(x: scale * (reduced ? 1 : 1 - settle * 0.13), y: scale * (reduced ? 1 : 1 + settle * 0.32))
            .rotationEffect(.degrees(reduced ? 0 : -10 * (1 - lift) + hover * 0.45))
            .position(x: size.width * 0.5, y: size.height * 0.63)
            .offset(y: reduced ? 0 : (1 - lift) * 44 - settle * 32 + hover)
            .opacity(reduced ? Motion.smooth(0.08, 0.45, time) : Motion.smooth(0.75, 0.98, time))
    }

    private func trumpets(time: Double, size: CGSize) -> some View {
        let fly = Motion.unit((time - 0.55) / 0.55)
        let travel = Motion.smooth(0, 1, fly)
        let overshoot = sin(fly * .pi * 1.6) * pow(fly, 2) * (1 - fly)
        let sway = sin(max(0, time - 1.1) * 3) * 1.5
        return ForEach([-1, 1], id: \.self) { side in
            let direction = CGFloat(side)
            let x = 0.5 + direction * (0.34 + (reduced ? 0 : 0.33 * (1 - travel) + overshoot * 0.32))
            TrumpetArt(assets: assets)
                .frame(width: size.width * 0.30, height: size.height * 0.58)
                .scaleEffect(x: side < 0 ? 1 : -1, y: 1)
                .rotationEffect(.degrees(reduced ? 0 : direction * (42 * (1 - travel) + 90 * overshoot + sway)))
                .position(x: size.width * x, y: size.height * 0.84 + (reduced ? 0 : 28 * (1 - travel)))
                .opacity(reduced ? Motion.smooth(0.25, 0.55, time) : Motion.smooth(0.55, 0.80, time))
        }
    }

    private var absoluteExperienceTime: Double {
        frame.scene == .summary ? CelebrationScene.experience.duration + frame.time : frame.time
    }

    private var dissolve: Double {
        frame.scene == .summary ? 1 : Motion.smooth(0, reduced ? 0.35 : 0.8, frame.time)
    }

    private func results(width: CGFloat, height: CGFloat) -> some View {
        let time = absoluteExperienceTime
        return ZStack {
            if dissolve < 1 {
                greeting(time: greetingExitTime, width: width, height: height, showParticles: false)
                    .opacity(1 - dissolve)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            ZStack {
                resultsBackdrop
                particles(.stars, at: time)
                ViewThatFits(in: .vertical) {
                    if !dynamicType.isAccessibilitySize {
                        resultsContent(time: time, width: width)
                    }
                    scrollStage(width: width, height: height) {
                        resultsContent(time: time, width: width)
                    }
                    .scrollClipDisabled()
                }
            }
            .opacity(dissolve)
            .allowsHitTesting(dissolve >= 0.5)
            .accessibilityHidden(dissolve < 0.5)
        }
    }

    private func resultsContent(time: Double, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            resultsHeader
            ExperienceStage(
                payload: payload, time: time, seed: frame.seed, intensity: frame.intensity,
                reduceMotion: reduced, effect: nil, assets: assets
            ) { heroHeight in
                hero(time: time, availableHeight: heroHeight)
            }
            .frame(minHeight: dynamicType.isAccessibilitySize ? 900 : 344)
            .frame(maxHeight: .infinity)
            resultsFooter
        }
        .padding(.horizontal, 18)
        .frame(width: width)
    }

    private var resultsHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(theme.title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(payload.period)
                .font(.headline.weight(.regular))
                .foregroundStyle(.white.opacity(0.88))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 46)
        .padding(.top, 6)
    }

    private var resultsFooter: some View {
        let summary = frame.scene == .summary
        let reveal = summary ? Motion.smooth(0, 0.50, frame.time) : 0
        return ZStack(alignment: .bottom) {
            if summary {
                summaryActions
                    .opacity(reveal)
                    .accessibilityHidden(reveal <= 0.5)
                    .allowsHitTesting(reveal > 0.5)
            } else {
                summaryActions.hidden()
            }

            if !summary, dissolve >= 0.5 {
                secondary("Пропустить") {
                    player.start(.summary)
                    player.seek(0.5)
                }
            }
        }
    }

    private var summaryActions: some View {
        VStack(spacing: 0) {
            pill("Открыть открытку", id: "celebration.postcard", action: onCreatePostcard)
            let layout = dynamicType.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 0))
                : AnyLayout(HStackLayout(spacing: 0))
            layout {
                if payload.kind == "month12" {
                    secondary("Праздник первого года") { player.start(.birthday) }
                }
                secondary("Повторить", action: onReplay)
            }
        }
    }

    private var resultsBackdrop: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                LinearGradient(
                    colors: [theme.sky, theme.horizon, theme.sky],
                    startPoint: .top,
                    endPoint: .bottomTrailing
                )
                if let background = assets.image("\(payload.kind)/background") {
                    Image(uiImage: background)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .opacity(0.70)
                }
                LinearGradient(
                    colors: [theme.sky.opacity(0.48), .clear, theme.sky.opacity(0.45)],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private func hero(time: Double, availableHeight: CGFloat? = nil) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            let isolated = availableHeight == nil
            let start = isolated ? 0.15 : 6.55
            let duration = isolated ? theme.ascent : min(theme.ascent, 8 - start)
            let travel = Motion.unit((time - start) / duration)
            let ascent = Motion.smooth(0, 0.84, travel)
            let bounce = sin(travel * .pi) * travel
            let restingY = (availableHeight ?? size.height) / 2
            let y = restingY + (reduced ? 0 : size.height * (0.36 * (1 - ascent) - 0.035 * bounce))
            // The square art includes transparent padding around the illustration.
            let side = min(size.width, availableHeight.map { $0 * 1.22 } ?? size.height * 0.8)
            let reveal = Motion.smooth(start, start + (reduced ? 0.45 : 0.32), time)
            let drift = reduced ? 0 : sin(time * 0.72) * 9
            ZStack {
                if !isolated {
                    let glowRadius = side * 0.63
                    RadialGradient(
                        colors: [Color(red: 1, green: 0.69, blue: 0.57).opacity(0.53), .clear],
                        center: .center, startRadius: 0, endRadius: glowRadius
                    )
                    .frame(width: 2 * glowRadius, height: 2 * glowRadius)
                    .position(x: size.width / 2, y: restingY)
                    .opacity(0.3 + 0.7 * reveal)
                    cloudBand(
                        assets.image("\(payload.kind)/cloud_back") ?? assets.image("Shared/cloud_back"),
                        size: size, drift: drift * 0.45, y: 0.43
                    )
                }
                HeroArt(kind: payload.kind, assets: assets)
                    .frame(width: side, height: side)
                    .rotationEffect(.degrees(reduced ? 0 : -13 * (1 - ascent)))
                    .scaleEffect(reduced ? 1 : 0.70 + 0.30 * ascent + 0.05 * bounce)
                    .position(x: size.width / 2, y: y)
                    .opacity(reveal)
                if !isolated {
                    ornaments(size: size)
                    cloudBand(assets.image("\(payload.kind)/foreground"), size: size, drift: -drift, y: 0.49)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func ornaments(size: CGSize) -> some View {
        if heroProps(payload.kind).isEmpty || assets.image("\(payload.kind)/hero") == nil {
            ForEach(theme.ornaments.indices, id: \.self) { index in
                let prop = theme.ornaments[index]
                let width = size.width * prop.width
                Group {
                    if let image = assets.image("Shared/\(prop.asset)") {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        Image(systemName: prop.symbol).resizable().scaledToFit()
                            .foregroundStyle(theme.tint.gradient)
                    }
                }
                .frame(width: width, height: width)
                .rotationEffect(.degrees(prop.angle))
                .position(x: size.width * prop.x, y: size.height * prop.y)
                .shadow(color: theme.tint.opacity(0.33), radius: 8)
            }
        }
    }

    @ViewBuilder
    private func cloudBand(_ image: UIImage?, size: CGSize, drift: Double, y: CGFloat) -> some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: size.width + 22, height: size.width * 0.39)
                .clipped()
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.48),
                            .init(color: .black.opacity(0.28), location: 0.74),
                            .init(color: .clear, location: 0.94),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                }
                .position(x: size.width / 2 + drift, y: size.height * y)
                .opacity(0.88)
        }
    }

    private func experience(at time: Double, effect: CelebrationEffect? = nil) -> some View {
        ExperienceStage(
            payload: payload, time: time, seed: frame.seed, intensity: frame.intensity,
            reduceMotion: reduced, effect: effect, assets: assets
        )
    }

    private var cakeTime: Double {
        22 + frame.time
    }

    private func birthday(cakeOnly: Bool) -> some View {
        let time = cakeOnly ? cakeTime : frame.time
        return BirthdayStage(
            payload: payload, time: time, seed: frame.seed, intensity: frame.intensity,
            reduceMotion: reduced, assets: assets, cakeOnly: cakeOnly
        )
        .safeAreaInset(edge: .bottom, spacing: 4) {
            if !cakeOnly {
                let showFinalActions = time >= 39
                ZStack(alignment: .bottom) {
                    VStack(spacing: 2) {
                        pill("Открыть открытку", id: "celebration.postcard", action: onCreatePostcard)
                        secondary("Повторить", action: onReplay)
                    }
                    .opacity(showFinalActions ? 1 : 0)
                    .allowsHitTesting(showFinalActions)
                    .accessibilityHidden(!showFinalActions)

                    if !showFinalActions {
                        secondary("Пропустить") { player.seek(CelebrationScene.birthday.duration) }
                    }
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 480)
            }
        }
        .background {
            RadialGradient(
                colors: [theme.horizon, theme.sky, Color(red: 0.10, green: 0.07, blue: 0.20)],
                center: .center, startRadius: 24, endRadius: 550
            )
            .ignoresSafeArea()
        }
    }

    private func gallery(_ effect: CelebrationEffect) -> some View {
        ZStack {
            if effect != .cake {
                resultsBackdrop
            }
            switch effect {
            case .fireworks: particles(.fireworks, at: frame.time)
            case .confetti: particles(.confetti, at: frame.time)
            case .number, .trumpets:
                GeometryReader { geometry in
                    let size = CGSize(width: min(geometry.size.width, 470), height: geometry.size.height * 0.72)
                    Group {
                        if effect == .number {
                            balloon(time: frame.time, size: size)
                        } else {
                            trumpets(time: frame.time, size: size)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .accessibilityHidden(true)
            case .bar, .bottle, .moon, .diaper, .explosion:
                experience(at: frame.time, effect: effect)
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 18)
            case .hero: hero(time: frame.time).frame(maxWidth: 480)
            case .cake: birthday(cakeOnly: true)
            }
        }
    }

    @ViewBuilder
    private func particles(_ mode: ParticleMode, at time: Double) -> some View {
        if !reduced {
            ParticleLayer(mode: mode, time: time, seed: frame.seed, intensity: frame.intensity, tint: theme.tint)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func scrollStage(
        width: CGFloat, height: CGFloat, @ViewBuilder content: () -> some View
    ) -> some View {
        ScrollView {
            content()
                .frame(width: width)
                .frame(minHeight: height)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func pill(
        _ title: LocalizedStringKey, id: String, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(theme.sky)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(.white, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func secondary(_ title: LocalizedStringKey, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private struct ArtRequest: Equatable {
        let source: ObjectIdentifier
        let kind: String
        let birthday: Bool
    }

    private struct ClockConfiguration: Equatable {
        let owner: ObjectIdentifier
        let running: Bool
        let days: Int
        let systemReduceMotion: Bool
    }

    private struct Frame: Equatable {
        let scene: CelebrationScene
        let effect: CelebrationEffect?
        let time: Double
        let seed: UInt64
        let intensity: Double
        let reduced: Bool
    }
}

#Preview("Первый месяц · приветствие") {
    celebrationPreview(.greeting, at: 2.45)
}

#Preview("Первый месяц · итоги") {
    celebrationPreview(.summary, at: 3)
}

#Preview("Первый день рождения") {
    celebrationPreview(.birthday, at: 24)
}

@MainActor
private func celebrationPreview(_ scene: CelebrationScene, at time: Double) -> some View {
    let player = CelebrationPlayer(scene: scene)
    player.pause()
    player.seek(time)
    let day = CelebrationMetrics(feedings: 9, sleepSeconds: 52800, diapers: 8)
    let payload = MilestoneCelebrationPayload(
        kind: scene == .birthday ? "month12" : "month01", babyName: "Андрей", period: "4 декабря — 4 января",
        totalDays: 31, livedDays: scene == .birthday ? 365 : 31, daily: Array(repeating: day, count: 31),
        totals: CelebrationMetrics(feedings: 284, sleepSeconds: 456 * 3600, diapers: 238)
    )

    return ZStack {
        Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
        VStack(alignment: .leading, spacing: 12) {
            Text("Сегодня").font(.largeTitle.bold())
            Text(payload.babyName).font(.headline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
        MilestoneCelebrationView(
            payload: payload, player: player, onClose: {}, onCreatePostcard: {}, onReplay: {}
        )
    }
    .environment(\.locale, Locale(identifier: "ru"))
}

@MainActor
private final class CelebrationDisplayLink: NSObject {
    private var link: CADisplayLink?
    private weak var player: CelebrationPlayer?
    private var days = 0

    func configure(player: CelebrationPlayer, running: Bool, days: Int) {
        if self.player !== player {
            stop()
        }
        self.player = player
        self.days = days
        player.setActive(running)
        guard running else {
            invalidate()

            return
        }

        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        invalidate()
        player?.setActive(false)
        player?.activeParticles = 0
        player = nil
    }

    private func invalidate() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        player?.tick(link.timestamp, days: days)
    }
}
