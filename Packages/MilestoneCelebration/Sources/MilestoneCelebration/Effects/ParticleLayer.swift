import SwiftUI

enum ParticleMode {
    case greetingBack, greetingFront, stars, fireworks, confetti
}

struct ParticleLayer: View {
    let mode: ParticleMode
    let time: Double
    let seed: UInt64
    let intensity: Double
    let tint: Color

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height)
            guard scale > 0 else { return }

            if case .greetingBack = mode {
                Self.goldenHaze(time: time, intensity: intensity, size: size, scale: scale, in: context)
            }
            Self.forEachActive(mode: mode, time: time, seed: seed, intensity: intensity) { kind, age, life, key in
                Self.draw(kind, age: age, life: life, key: key, tint: tint, size: size, scale: scale, in: context)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A ray and its trail are one particle. The count includes active particles that drift off canvas.
    nonisolated static func count(mode: ParticleMode, time: Double, seed: UInt64, intensity: Double) -> Int {
        var count = 0
        forEachActive(mode: mode, time: time, seed: seed, intensity: intensity) { _, _, _, _ in count += 1 }

        return count
    }

    private enum Kind {
        case dust, halo, star, ray(Burst), foil(front: Bool, greeting: Bool)
    }

    private struct Burst {
        let x: Double
        let y: Double
        let direction: Double
        let reach: Double
        let start: Double
        let lilac: Bool

        var birthdayStart: Double {
            (start - 1) * 0.55
        }
    }

    nonisolated static let magicGatherStart = 0.25

    private nonisolated static let fan = [
        Burst(x: 0.49, y: 0.26, direction: -.pi / 2, reach: 0.25, start: 1.00, lilac: false),
        Burst(x: 0.23, y: 0.36, direction: -.pi * 0.57, reach: 0.24, start: 1.23, lilac: true),
        Burst(x: 0.77, y: 0.36, direction: -.pi * 0.43, reach: 0.25, start: 1.46, lilac: false),
        Burst(x: 0.26, y: 0.47, direction: -.pi * 0.63, reach: 0.19, start: 1.96, lilac: false),
        Burst(x: 0.75, y: 0.46, direction: -.pi * 0.37, reach: 0.22, start: 2.36, lilac: true),
    ]

    nonisolated static func fireworkEmitters(birthday: Bool) -> [(start: Double, duration: Double, x: Double)] {
        fan.map { (birthday ? $0.birthdayStart : $0.start, raySpread(birthday) + rayLife(birthday), $0.x) }
    }

    private nonisolated static func raySpread(_ birthday: Bool) -> Double {
        birthday ? 0.11 : 0.12
    }

    private nonisolated static func rayLife(_ birthday: Bool) -> Double {
        birthday ? 1.65 : 2.15
    }

    private nonisolated static func forEachActive(
        mode: ParticleMode, time: Double, seed: UInt64, intensity: Double,
        _ visit: (Kind, Double, Double, UInt64) -> Void
    ) {
        guard time.isFinite, time >= 0, intensity > 0 else { return }
        let density = Motion.unit(intensity)

        // Each emitter has a fixed budget and its own seed range. Density adds particles
        // without moving the ones already on screen.
        func emit(_ kind: Kind, budget: Int, salt: UInt64, start: Double, spread: Double, life: Double) {
            guard time >= start, time < start + spread + life else { return }
            for index in 0 ..< Int((Double(budget) * density).rounded(.up)) {
                let key = seed &+ salt &+ UInt64(index) &* 0x9E37_79B9_7F4A_7C15
                var random = SeededRandom(seed: key)
                let age = time - (start + random.unit() * spread)
                if age >= 0, age < life {
                    visit(kind, age, life, key)
                }
            }
        }

        switch mode {
        case .greetingBack:
            // 184 behind + 36 in front at most, even if all lifetimes overlap.
            emit(.dust, budget: 24, salt: 1, start: 0, spread: 0.12, life: 0.36)
            emit(.halo, budget: 32, salt: 2, start: magicGatherStart, spread: 0.20, life: 0.72)
            emit(.star, budget: 24, salt: 3, start: 0.62, spread: 0.55, life: 2.83)
            for (index, burst) in fan.enumerated() {
                emit(.ray(burst), budget: 18, salt: 10 + UInt64(index),
                     start: burst.start, spread: raySpread(false), life: rayLife(false))
            }
            emit(.foil(front: false, greeting: true), budget: 14, salt: 4, start: 1.18, spread: 0.82, life: 2.0)
        case .greetingFront:
            emit(.foil(front: true, greeting: true), budget: 36, salt: 5, start: 1.24, spread: 0.75, life: 2.0)
        case .stars:
            emit(.star, budget: 58, salt: 6, start: 0, spread: 0, life: .infinity)
        case .fireworks:
            for (index, burst) in fan.enumerated() {
                emit(
                    .ray(burst), budget: 24, salt: 20 + UInt64(index),
                    start: burst.birthdayStart, spread: raySpread(true), life: rayLife(true)
                )
            }
        case .confetti:
            emit(.foil(front: false, greeting: false), budget: 38, salt: 7, start: 0, spread: 0.54, life: 2.75)
            emit(.foil(front: true, greeting: false), budget: 58, salt: 8, start: 0.02, spread: 0.66, life: 2.85)
        }
    }

    private static let champagne = Color(red: 1, green: 0.79, blue: 0.42)
    private static let lilac = Color(red: 0.78, green: 0.57, blue: 1)
    private static let pearl = Color(red: 1, green: 0.95, blue: 0.81)

    private static func goldenHaze(
        time: Double, intensity: Double, size: CGSize, scale: Double, in context: GraphicsContext
    ) {
        guard intensity > 0 else { return }
        let alpha = Motion.unit(intensity) * Motion.smooth(0.25, 0.95, time) * (1 - Motion.smooth(3.1, 4, time))
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.34)
        let radius = scale * 0.48
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: pearl.opacity(alpha * 0.64), location: 0),
                    .init(color: champagne.opacity(alpha * 0.31), location: 0.43),
                    .init(color: champagne.opacity(0), location: 1),
                ]),
                center: center, startRadius: 0, endRadius: radius
            )
        )
    }

    private static func draw(
        _ kind: Kind, age: Double, life: Double, key: UInt64, tint: Color, size: CGSize,
        scale: Double, in context: GraphicsContext
    ) {
        var random = SeededRandom(seed: key ^ 0xD1B5_4A32_D192_ED03)
        let u = random.unit()
        let v = random.unit()
        let w = random.unit()
        let phase = 2 * .pi * w
        let progress = age / life
        switch kind {
        case .dust, .halo:
            let gathers = if case .halo = kind {
                true
            } else {
                false
            }
            let radius = gathers ? (0.44 - 0.18 * Motion.smooth(0, 0.62, age)) : (0.14 + 0.5 * u)
            let angle = phase + (gathers ? 0.52 * progress : 0.11 * progress)
            let x = 0.5 * size.width + cos(angle) * radius * scale
            let y = 0.37 * size.height + sin(angle) * radius * scale * (gathers ? 0.80 : 1)
            let alpha = Motion.smooth(0, 0.16, progress) * (1 - Motion.smooth(0.45, 1, progress))
            let center = CGPoint(x: x, y: y)
            let color = v < 0.72 ? champagne : tint
            mote(at: center, radius: scale * (0.0016 + u * 0.0021), color: color,
                 alpha: alpha * (gathers ? 0.87 : 0.58) * textClearance(center, size: size), flare: v > 0.86,
                 in: context)
        case .star:
            let x = 0.04 + 0.92 * u + 0.009 * sin(age * 0.53 + phase)
            let y = (life.isInfinite ? 0.05 + 0.85 * v : 0.16 + 0.65 * v) + 0.006 * cos(age * 0.39 + phase)
            let twinkle = 0.22 + 0.78 * pow(0.5 + 0.5 * sin(age * (1.5 + 2 * v) + phase), 3)
            let envelope = life.isInfinite ? 1 : Motion.smooth(0, 0.09, age) * (1 - Motion.smooth(0.65, 1, progress))
            let center = CGPoint(x: x * size.width, y: y * size.height)
            let clearance = life.isInfinite ? 1 : textClearance(center, size: size)
            mote(at: center, radius: scale * (0.0012 + 0.0034 * w), color: v < 0.83 ? champagne : tint,
                 alpha: twinkle * envelope * clearance, flare: w > 0.78, in: context)
        case let .ray(burst):
            ray(burst, age: age, progress: progress, u: u, v: v, phase: phase, size: size, scale: scale, in: context)
        case let .foil(front, greeting):
            foil(front: front, greeting: greeting, age: age, progress: progress, u: u, v: v, w: w,
                 tint: tint, size: size, scale: scale, in: context)
        }
    }

    private static func ray(
        _ burst: Burst, age: Double, progress: Double, u: Double, v: Double, phase: Double,
        size: CGSize, scale: Double, in context: GraphicsContext
    ) {
        let angle = burst.direction + (u - 0.5) * (v < 0.20 ? 4.6 : 3.32)
        let reach = burst.reach * scale * (0.48 + 0.59 * v)
        let dx = cos(angle) * reach
        let dy = sin(angle) * reach
        let x = burst.x * size.width
        let y = burst.y * size.height
        let curl = scale * (0.034 + 0.043 * (1 - v))
        func point(_ along: Double) -> CGPoint {
            CGPoint(x: x + dx * along, y: y + dy * along + curl * along * along)
        }

        // Retain the launch arc as the head slows; a time-lagged tail collapsed into a short falling scratch.
        let extent = 1 - exp(-4.3 * age)
        let start = extent * Motion.smooth(0.25, 1, progress) * 0.42
        let head = point(extent)
        let tail = point(start)
        let middle = point((start + extent) * 0.5)
        let control = CGPoint(x: middle.x * 2 - (tail.x + head.x) * 0.5, y: middle.y * 2 - (tail.y + head.y) * 0.5)
        let alpha = Motion.smooth(0, 0.08, age) * (1 - Motion.smooth(0.38, 1, progress))
        let color = burst.lilac == (v < 0.79) ? lilac : champagne
        let width = scale * (0.0025 + 0.0028 * v)
        let clearance = textClearance(head, size: size)
        var arc = Path()
        arc.move(to: tail)
        arc.addQuadCurve(to: head, control: control)
        context.stroke(arc, with: .linearGradient(
            Gradient(colors: [
                color.opacity(0),
                color.opacity(alpha * clearance * 0.29),
                color.opacity(alpha * clearance * 0.47),
            ]),
            startPoint: tail, endPoint: head
        ), style: StrokeStyle(lineWidth: width * 5.8, lineCap: .round))
        context.stroke(arc, with: .linearGradient(
            Gradient(colors: [
                color.opacity(0),
                color.opacity(alpha * clearance * 0.62),
                color.opacity(alpha * clearance * 0.83),
            ]),
            startPoint: tail, endPoint: head
        ), style: StrokeStyle(lineWidth: width * 2.7, lineCap: .round))

        let normalX = -sin(angle) * width * 0.62
        let normalY = cos(angle) * width * 0.62
        var taper = Path()
        taper.move(to: tail)
        taper.addQuadCurve(to: CGPoint(x: head.x + normalX, y: head.y + normalY), control: control)
        taper.addLine(to: CGPoint(x: head.x - normalX, y: head.y - normalY))
        taper.addQuadCurve(to: tail, control: control)
        taper.closeSubpath()
        context.fill(taper, with: .linearGradient(
            Gradient(colors: [
                color.opacity(0),
                pearl.opacity(alpha * clearance * 0.86),
                pearl.opacity(alpha * clearance),
            ]),
            startPoint: tail, endPoint: head
        ))

        for index in 1 ... 5 {
            let step = Double(index)
            let along = start + (extent - start) * (step + 0.38 * sin(phase + step)) / 6
            let base = point(along)
            let spread = sin(phase + step * 2.4) * scale * (0.006 + 0.012 * progress)
            let spark = CGPoint(x: base.x + spread, y: base.y + 0.65 * spread)
            let glitter = 0.68 + 0.32 * sin(phase + 20 * age + step * 2)
            mote(at: spark, radius: width * (0.28 + 0.19 * v), color: index.isMultiple(of: 2) ? pearl : color,
                 alpha: alpha * textClearance(spark, size: size) * glitter, flare: false, in: context)
        }
        let glow = width * (3.4 + v)
        context.fill(
            Path(ellipseIn: CGRect(x: head.x - glow, y: head.y - glow, width: 2 * glow, height: 2 * glow)),
            with: .radialGradient(
                Gradient(colors: [
                    pearl.opacity(alpha * clearance),
                    color.opacity(alpha * clearance * 0.54),
                    color.opacity(0),
                ]),
                center: head, startRadius: 0, endRadius: glow
            )
        )
        mote(at: head, radius: width * 0.95, color: pearl, alpha: alpha * clearance, flare: v > 0.78, in: context)
    }

    private static func foil(
        front: Bool, greeting: Bool, age: Double, progress: Double, u: Double, v: Double, w: Double,
        tint: Color, size: CGSize, scale: Double, in context: GraphicsContext
    ) {
        let side: Double = u < 0.5 ? -1 : 1
        let lane = 0.5 + side * (0.28 + abs(u - 0.5) * 0.20)
        let phase = w * 2 * .pi
        let sway = (front ? 0.035 : 0.020) * sin(age * (3.1 + 2.3 * v) + phase)
        let x = (greeting ? lane : 0.14 + 0.72 * u) + sway + side * (greeting ? 0.016 : 0.045) * progress
        let originY = greeting ? 0.14 + 0.35 * v : 0.10 + 0.39 * v
        let lift = (greeting ? 0.055 : 0.085) * (1 - exp(-8 * age))
        let y = originY - lift + age * (0.12 + 0.14 * w) + 0.042 * age * age
        let center = CGPoint(x: size.width * x, y: size.height * y)
        let clearance = greeting ? textClearance(center, size: size) : 1
        let length = scale * (front ? 0.066 : 0.037) * (0.56 + 0.72 * v)
        let edge = length * 0.75 / size.height
        let edgeFade = Motion.smooth(edge, edge * 2.1, y) * (1 - Motion.smooth(1 - edge * 2.1, 1 - edge, y))
        let alpha = (front ? 1.0 : 0.70) * clearance * edgeFade
            * Motion.smooth(0, 0.10, age) * (1 - Motion.smooth(0.68, 1, progress))
        guard alpha > 0 else { return }

        let flutter = cos(age * (6 + 8 * w) + phase)
        let width = length * (w > 0.83 ? 0.39 : 0.27) * (0.32 + 0.68 * abs(flutter))
        let bend = length * (w > 0.27 ? 0.70 : 0.21) * sin(age * 5 + phase)
        let angle = 0.92 * sin(age * (2.2 + w) + phase) + side * 0.33
        let sine = sin(angle)
        let cosine = cos(angle)
        func point(_ across: Double, _ down: Double) -> CGPoint {
            CGPoint(x: center.x + across * cosine - down * sine, y: center.y + across * sine + down * cosine)
        }

        let top = point(0, -length / 2)
        let bottom = point(0, length / 2)
        var ribbon = Path()
        ribbon.move(to: point(-width / 2, -length / 2))
        ribbon.addCurve(to: point(-width / 2, length / 2),
                        control1: point(bend - width / 2, -length / 3), control2: point(-bend - width / 2, length / 3))
        ribbon.addLine(to: point(width / 2, length / 2))
        ribbon.addCurve(to: point(width / 2, -length / 2),
                        control1: point(-bend + width / 2, length / 3), control2: point(bend + width / 2, -length / 3))
        ribbon.closeSubpath()
        let color = w < 0.58 ? champagne : (w < 0.89 ? lilac : tint)
        let dark = Color(red: 0.27, green: 0.13, blue: 0.38)
        let shine = pearl.opacity(alpha * (0.48 + 0.52 * abs(flutter)))
        let foilStops: [Color] = flutter > 0
            ? [color.opacity(alpha), shine, color.opacity(alpha), dark.opacity(alpha * 0.64), shine]
            : [dark.opacity(alpha * 0.69), color.opacity(alpha), shine, color.opacity(alpha)]
        context.fill(ribbon, with: .linearGradient(Gradient(colors: foilStops), startPoint: top, endPoint: bottom))
    }

    private static func textClearance(_ center: CGPoint, size: CGSize) -> Double {
        let x = center.x / size.width
        let y = center.y / size.height
        let centerWeight = 1 - Motion.smooth(0.29, 0.45, abs(x - 0.5))
        let band = Motion.smooth(0.47, 0.51, y) * (1 - Motion.smooth(0.65, 0.70, y))

        return 1 - 0.94 * centerWeight * band
    }

    private static func mote(
        at center: CGPoint, radius: Double, color: Color, alpha: Double, flare: Bool, in context: GraphicsContext
    ) {
        if flare {
            let x = center.x
            let y = center.y
            var glint = Path()
            glint.move(to: CGPoint(x: x, y: y - 3.9 * radius))
            glint.addQuadCurve(to: CGPoint(x: x + 2.5 * radius, y: y), control: center)
            glint.addQuadCurve(to: CGPoint(x: x, y: y + 3.9 * radius), control: center)
            glint.addQuadCurve(to: CGPoint(x: x - 2.5 * radius, y: y), control: center)
            glint.addQuadCurve(to: CGPoint(x: x, y: y - 3.9 * radius), control: center)
            glint.closeSubpath()
            context.fill(glint, with: .color(color.opacity(alpha * 0.53)))
        }
        let core = CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
        context.fill(Path(ellipseIn: core), with: .color(color.opacity(alpha)))
    }
}

#if DEBUG
    #Preview("Greeting particle scrubber") {
        @Previewable @State var time = 1.75

        GeometryReader { geometry in
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.22, green: 0.15, blue: 0.43), Color(red: 0.39, green: 0.27, blue: 0.64)],
                    startPoint: .top, endPoint: .bottom
                )
                ParticleLayer(mode: .greetingBack, time: time, seed: 42, intensity: 1, tint: .purple)
                Text("1")
                    .font(.system(size: 150, weight: .heavy, design: .rounded))
                    .foregroundStyle(.yellow)
                    .position(x: geometry.size.width * 0.5, y: geometry.size.height * 0.37)
                ParticleLayer(mode: .greetingFront, time: time, seed: 42, intensity: 1, tint: .purple)
                Text("First month")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.white)
                    .position(x: geometry.size.width * 0.5, y: geometry.size.height * 0.59)
            }
        }
        .safeAreaInset(edge: .bottom) {
            Slider(value: $time, in: 0 ... 4) { Text("Time") }
        }
    }
#endif
