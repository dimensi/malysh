import SwiftUI

struct ExperienceTrack: View {
    let days: Int
    let time: Double
    let seed: UInt64
    let quiet: Bool
    let effect: CelebrationEffect?
    let energy: ExperienceEnergy
    let images: [ExperienceItem: UIImage]
    let verticalOffset: CGFloat
    var barWidth: CGFloat?
    var keepsakeCenter: CGPoint?
    var keepsakeWidth: CGFloat?

    static func centerY(_ height: CGFloat, rowsHeight: CGFloat) -> CGFloat {
        max(height * 0.49, min(height * 0.62, height - rowsHeight - 27))
    }

    private let gold = Color(red: 1, green: 0.62, blue: 0.15)
    private let light = Color(red: 1, green: 0.91, blue: 0.63)
    private let bronze = Color(red: 0.55, green: 0.24, blue: 0.13)

    var body: some View {
        let bleed: CGFloat = quiet ? 0 : 88

        Canvas { context, canvasSize in
            let size = CGSize(width: canvasSize.width - 2 * bleed, height: canvasSize.height - 2 * bleed)
            // Keep the stage's coordinates while giving edge sparks room to render.
            var context = context
            context.translateBy(x: bleed, y: bleed)
            let charge = ExperienceProgress.days(at: time, total: days) / Double(max(days, 1))
            let y = Self.centerY(size.height, rowsHeight: effect == nil ? verticalOffset : 0)
            let width = barWidth ?? min(size.width * 0.88, 490)
            let center = CGPoint(x: size.width / 2, y: y)
            let track = Track(center: center, width: width, days: days, time: time, quiet: quiet)
            if effect == nil || effect == .bar, time < ExperienceProgress.burstEnd {
                drawBar(context, track: track, charge: charge)
            }
            if effect == nil, time >= 7.4 {
                let keepsake = Track(
                    center: keepsakeCenter ?? CGPoint(x: center.x, y: y - 9),
                    width: keepsakeWidth ?? width, days: days, time: time, quiet: true
                )
                drawBar(context, track: keepsake, charge: 1, keepsake: true)
            }
            if quiet {
                if let item = ExperienceItem(effect: effect) {
                    drawIcon(
                        item,
                        context: context,
                        at: CGPoint(x: size.width / 2, y: size.height / 2),
                        side: 72,
                        angle: 0
                    )
                }
            } else {
                drawFront(context, track: track, charge: charge)
                drawFloaters(context, size: size)
                for flight in energy.flights {
                    drawFlight(flight, context: context, track: track, size: size)
                }
                drawBurst(context, track: track, size: size)
            }
        }
        .padding(-bleed)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func drawBar(_ context: GraphicsContext, track: Track, charge: Double, keepsake: Bool = false) {
        let rect = track.rect
        let shell = Path(roundedRect: rect, cornerRadius: rect.height / 2)
        let shellAlpha = keepsake ? Motion.smooth(7.4, 8.0, time)
            : 1 - Motion.smooth(ExperienceProgress.burst, quiet ? 6.7 : 6.55, time)
        let pulse = quiet || keepsake || time < ExperienceProgress.full ? 0 : (1 + sin(time * 39)) / 2
        var context = context
        context.opacity = Motion.smooth(0.12, 0.76, time)
        let trough = rect.insetBy(dx: 3, dy: 3)
        let channel = Path(roundedRect: trough, cornerRadius: trough.height / 2)
        context.drawLayer { layer in
            layer.opacity = shellAlpha
            layer.fill(shell, with: gradient([light, gold, bronze, gold, light], in: rect))
            layer.fill(channel, with: gradient([bronze, Color(red: 0.25, green: 0.14, blue: 0.38), bronze], in: trough))
        }
        context.drawLayer { layer in
            layer.opacity = shellAlpha
            let aura = keepsake ? gold.opacity(0.32) : gold.opacity(0.42 + 0.45 * charge + 0.13 * pulse)
            layer.addFilter(.shadow(color: aura, radius: keepsake ? 5 : 9 + 12 * charge))
            layer.stroke(shell, with: .color(gold), lineWidth: 2)
        }

        var segments = context
        segments.clip(to: channel)
        for index in 0 ..< track.segments {
            var segments = segments
            let delay = quiet ? 0 : 0.16 * Double((index * 7) % track.segments) / Double(track.segments)
            let settle = 0.18 * Double(index) / Double(track.segments)
            segments.opacity *= keepsake ? Motion.smooth(7.4 + settle, 7.82 + settle, time)
                : quiet ? shellAlpha : 1 - Motion.smooth(6.3 + delay, 6.52 + delay, time)
            let cell = track.cell(index)
            let segment = Path(roundedRect: cell, cornerRadius: min(3.5, cell.width / 2))
            let amount = Motion.unit(charge * Double(track.segments) - Double(index))
            segments.fill(
                segment,
                with: gradient([gold.opacity(0.36), bronze.opacity(0.45), .black.opacity(0.18)], in: cell)
            )
            if amount > 0 {
                var lit = segments
                lit.clip(to: Path(CGRect(x: cell.minX, y: cell.minY, width: cell.width * amount, height: cell.height)))
                let backlight = 0.2 + 0.26 * pulse
                lit.fill(segment, with: gradient([.white, light, gold, gold, light], in: cell))
                lit.stroke(segment, with: .color(.white.opacity(backlight)), lineWidth: 1)
                let gloss = CGRect(
                    x: cell.minX + 1,
                    y: cell.minY + 1,
                    width: max(0, cell.width - 2),
                    height: cell.height * 0.24
                )
                lit.fill(Path(roundedRect: gloss, cornerRadius: 2), with: .color(.white.opacity(0.62)))
            }
        }
    }

    private func drawFront(_ context: GraphicsContext, track: Track, charge: Double) {
        guard energy.frontCount > 0 else { return }

        var random = SeededRandom(seed: seed &+ 19)
        let tip = CGPoint(x: track.rect.minX + track.rect.width * charge, y: track.rect.midY)
        let charged = time >= ExperienceProgress.full
        glow(context, at: tip, radius: charged ? 36 : 25, color: light.opacity(0.63))
        glow(context, at: tip, radius: 13, color: light)
        context.fill(ExperienceSpark.star(center: tip, radius: charged ? 21 : 15, points: 4), with: .color(.white))
        context.fill(ExperienceSpark.star(center: tip, radius: charged ? 13 : 9, points: 8), with: .color(light))
        let spread = charged ? 77.0 : 48.0
        let sideBias = 1 - 2 * charge
        for index in 0 ..< energy.frontCount {
            let phase = random.unit()
            let speed = 0.9 + random.unit() * 1.8
            let angle = (.pi * 2) * random.unit()
            let u = (time * speed + phase).truncatingRemainder(dividingBy: 1)
            let x = tip.x + (cos(angle) + 0.72 * sideBias) * spread * u
            let y = tip.y + sin(angle) * spread * u
            let point = CGPoint(x: x, y: y)
            let alpha = sin(.pi * u)
            let star = ExperienceSpark.star(center: point, radius: 1.5 + 5 * (1 - u), points: 4)
            context.fill(star, with: .color((index.isMultiple(of: 3) ? .white : light).opacity(alpha)))
        }
    }

    private func drawFloaters(_ context: GraphicsContext, size: CGSize) {
        let fade = Motion.smooth(0.08, 0.55, time) * (1 - Motion.smooth(5.05, 5.8, time))
        for (index, item) in energy.floaters.enumerated() {
            let phase = time * 1.7 + Double(index) * 1.9
            let point = CGPoint(
                x: size.width * [0.24, 0.49, 0.76][index] + 15 * sin(phase),
                y: size.height * [0.24, 0.13, 0.27][index] + 14 * cos(phase)
            )
            var floater = context
            floater.opacity = fade * 0.76
            glow(floater, at: point, radius: 41, color: gold.opacity(0.33))
            drawIcon(item, context: floater, at: point, side: 57, angle: 14 * sin(phase))
        }
    }

    private func drawFlight(_ flight: ExperienceFlight, context: GraphicsContext, track: Track, size: CGSize) {
        let destination = CGPoint(x: track.landing(flight.landing), y: track.rect.midY)
        if flight.age >= 0 {
            let p = flight.age / 0.24
            for index in 0 ..< 6 {
                let angle = Double(index) * .pi / 3 + flight.phase * 2
                let point = CGPoint(x: destination.x + cos(angle) * p * 33, y: destination.y + sin(angle) * p * 29)
                context.fill(
                    ExperienceSpark.star(center: point, radius: 6 * (1 - p), points: 4),
                    with: .color(light.opacity(1 - p))
                )
            }

            return
        }

        let edge = flight.side > 0 ? size.width - 27 : 27
        let start = CGPoint(x: edge - flight.side * 12, y: size.height * (0.07 + 0.20 * flight.phase))
        let c1 = CGPoint(x: size.width / 2 + flight.side * size.width * 0.49, y: size.height * 0.04)
        let c2 = CGPoint(x: edge + flight.side * 22, y: destination.y + 27)
        func point(_ t: Double) -> CGPoint {
            let v = 1 - t
            return CGPoint(
                x: v * v * v * start.x + 3 * v * v * t * c1.x + 3 * v * t * t * c2.x + t * t * t * destination.x,
                y: v * v * v * start.y + 3 * v * v * t * c1.y + 3 * v * t * t * c2.y + t * t * t * destination.y
            )
        }
        let t = Motion.unit(1 + flight.age / ExperienceFlight.travel)
        let visibility = Motion.smooth(0, 0.18, t) * (1 - Motion.smooth(0.87, 1, t))
        let depth = (0.84 + 0.16 * sin(.pi * t)) * (1 - 0.47 * Motion.smooth(0.65, 1, t))
        let labelY = track.rect.midY - max(45, size.height * 0.09)
        func clearance(_ point: CGPoint, radius: CGFloat) -> Double {
            guard effect == nil else { return 1 }

            let horizontal = Motion.smooth(0, 28, abs(point.x - size.width / 2) - track.rect.width * 0.33 - radius)
            let vertical = Motion.smooth(0, 25, abs(point.y - labelY) - 17 - radius)
            return 1 - 0.9 * (1 - horizontal) * (1 - vertical)
        }
        for index in (1 ... ExperienceFlight.trailCount).reversed() {
            let trail = point(Motion.unit(t - Double(index) * 0.039))
            let radius = 12 - Double(index) * 0.92
            let alpha = visibility * clearance(trail, radius: radius) * (0.54 - Double(index) * 0.048)
            glow(context, at: trail, radius: radius, color: light.opacity(alpha))
        }
        let position = point(t)
        let side = (61 + 23 * min(1, flight.weight / 2)) * depth
        var icon = context
        icon.opacity = visibility * clearance(position, radius: side * 0.36)
        drawIcon(flight.item, context: icon, at: position, side: side, angle: flight.side * (-37 + 95 * t))
    }

    private func drawBurst(_ context: GraphicsContext, track: Track, size: CGSize) {
        guard energy.wave || energy.confettiCount > 0 else { return }

        let elapsed = time - ExperienceProgress.burst
        let center = CGPoint(x: track.rect.midX, y: track.rect.midY)
        var random = SeededRandom(seed: seed &+ 907)
        if energy.wave {
            let p = Motion.unit(elapsed / (ExperienceProgress.burstEnd - ExperienceProgress.burst))
            let expansion = 1 - pow(1 - p, 3)
            let radiusX = track.rect.width * (0.28 + 0.37 * expansion)
            let radiusY = track.rect.height / 2 + 96 * expansion
            let ring = Path(ellipseIn: CGRect(
                x: center.x - radiusX, y: center.y - radiusY, width: 2 * radiusX, height: 2 * radiusY
            ))
            let alpha = 1 - Motion.smooth(0.20, 0.78, p)
            context.stroke(ring, with: .color(gold.opacity(0.75 * alpha)), lineWidth: 8)
            context.stroke(ring, with: .color(light.opacity(alpha)), lineWidth: 2.5)
        }
        for index in 0 ..< energy.fragmentCount {
            let origin = CGPoint(x: track.cell(index % track.segments).midX, y: center.y)
            let angle = 2 * Double.pi * random.unit()
            let distance = 75 + 153 * random.unit()
            let delay = 0.045 * random.unit()
            let age = elapsed - delay
            let p = Motion.unit(age / (ExperienceProgress.burstEnd - ExperienceProgress.burst - delay))
            let travel = 1 - pow(1 - p, 3)
            let dx = cos(angle) * distance * 0.62 + (origin.x - center.x) * 0.45
            let dy = sin(angle) * distance
            let point = CGPoint(
                x: origin.x + dx * travel,
                y: origin.y + dy * travel + 70 * p * p
            )
            let alpha = Motion.smooth(0, 0.035, age) * (1 - Motion.smooth(0.24, 0.86, p))
            let length = (12 + 24 * random.unit()) * (1 - 0.55 * p)
            var shard = context
            shard.opacity = alpha
            shard.translateBy(x: point.x, y: point.y)
            shard.rotate(by: .radians(atan2(dy, dx)))
            let facet = Path { path in
                path.move(to: CGPoint(x: length * 0.28, y: 0))
                path.addLine(to: CGPoint(x: 0, y: length * 0.12))
                path.addLine(to: CGPoint(x: -length * 0.72, y: 0))
                path.addLine(to: CGPoint(x: 0, y: -length * 0.12))
                path.closeSubpath()
            }
            shard.fill(facet, with: .linearGradient(
                Gradient(colors: [gold.opacity(0.15), gold, index.isMultiple(of: 3) ? .white : light]),
                startPoint: CGPoint(x: -length * 0.72, y: 0),
                endPoint: CGPoint(x: length * 0.28, y: 0)
            ))
        }

        random = SeededRandom(seed: seed &+ 443)
        for index in 0 ..< energy.confettiCount {
            let p = Motion.unit(elapsed / 2.35)
            let direction = (random.unit() - 0.5) * size.width * 1.3
            let rise = (0.43 + 0.61 * random.unit()) * size.height
            let phase = random.unit() * 6
            let point = CGPoint(
                x: center.x + direction * p + sin(phase + p * 6) * 19 * p,
                y: center.y - rise * p + rise * p * p * 1.36
            )
            var paper = context
            paper.translateBy(x: point.x, y: point.y)
            paper.rotate(by: .radians(phase + p * 8))
            let width = 3 + 5 * abs(cos(phase + p * 12))
            let rect = CGRect(x: -width / 2, y: -3, width: width, height: 6)
            let tint = [light, Color(red: 0.79, green: 0.66, blue: 1), gold][index % 3]
            paper.fill(
                Path(roundedRect: rect, cornerRadius: 1),
                with: .color(tint.opacity((1 - p) * Motion.smooth(0, 0.24, elapsed)))
            )
        }
    }

    private func drawIcon(
        _ item: ExperienceItem, context: GraphicsContext, at point: CGPoint, side: CGFloat, angle: Double
    ) {
        var icon = context
        icon.translateBy(x: point.x, y: point.y)
        icon.rotate(by: .degrees(angle))
        let rect = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
        if let image = images[item] {
            icon.draw(Image(uiImage: image), in: rect)
        } else {
            ExperienceIcon.draw(item, context: icon, origin: rect.origin, side: side)
        }
    }

    private func gradient(_ colors: [Color], in rect: CGRect) -> GraphicsContext.Shading {
        .linearGradient(
            Gradient(colors: colors), startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(
                x: rect.midX,
                y: rect.maxY
            )
        )
    }

    private func glow(_ context: GraphicsContext, at point: CGPoint, radius: CGFloat, color: Color) {
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .radialGradient(
            Gradient(colors: [color, color.opacity(0)]), center: point, startRadius: 0, endRadius: radius
        ))
    }

    private struct Track {
        let rect: CGRect
        let segments: Int

        init(center: CGPoint, width: CGFloat, days: Int, time: Double, quiet: Bool) {
            let shake = quiet || time < ExperienceProgress.full || time >= ExperienceProgress
                .burst ? 0 : sin(time * 103) * 1.6
            let height: CGFloat = 27
            rect = CGRect(x: center.x - width / 2 + shake, y: center.y - height / 2, width: width, height: height)
            segments = min(max(days, 1), 36)
        }

        func cell(_ index: Int) -> CGRect {
            let trough = rect.insetBy(dx: 3, dy: 3)
            let pitch = trough.width / Double(segments)
            return CGRect(x: trough.minX + pitch * Double(index) + 0.65, y: trough.minY,
                          width: max(0, pitch - 1.3), height: trough.height)
        }

        func landing(_ fraction: Double) -> CGFloat {
            let segment = max(0, Int(ceil(fraction * Double(segments))) - 1)
            return cell(segment).midX
        }
    }
}
