import SwiftUI

struct BirthdayCakeArt: View {
    let time: Double
    let reduceMotion: Bool
    let assets: CelebrationAssets

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let width = min(size.width * 0.86, size.height * 0.70)
            let cakeHeight = width * 1126 / 1006
            let cakeY = size.height * 0.59
            let base = cakeY - cakeHeight * 0.20
            let center = size.width / 2
            let liftStart = BirthdayBeat.wishTime + 0.4
            let lift = reduceMotion ? 0 : Motion.smooth(liftStart, liftStart + 0.37, time)
            let height = width * (0.23 + 0.36 * lift)
            let flameHeight = width * (0.11 + 0.04 * lift)
            let wick = base - height

            ZStack {
                if let image = assets.image("Shared/cake") {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: width, height: cakeHeight)
                        .position(x: center, y: cakeY)
                } else {
                    fallbackCake
                        .frame(width: width, height: cakeHeight)
                        .position(x: center, y: cakeY)
                }

                if lift < 1 {
                    candle(height: width * 0.23)
                        .position(x: center, y: base - width * 0.115)
                        .opacity(1 - lift)
                }
                if lift > 0 {
                    numeral(height: height)
                        .position(x: center, y: base - height / 2)
                        .opacity(lift)
                }
                if time >= CelebrationCue.birthdayCandleIgniteTime, time < CelebrationCue.birthdayCandleOutTime {
                    flame
                        .frame(width: flameHeight * 0.61, height: flameHeight)
                        .scaleEffect(reduceMotion ? 1 : 0.95 + 0.055 * sin(time * 32), anchor: .bottom)
                        .rotationEffect(.degrees(reduceMotion ? 0 : sin(time * 20) * 8), anchor: .bottom)
                        .position(x: center, y: wick - flameHeight / 2)
                        .opacity(Motion.smooth(
                            CelebrationCue.birthdayCandleIgniteTime,
                            CelebrationCue.birthdayCandleIgniteTime + 0.18,
                            time
                        ) * (1 - Motion.smooth(
                            CelebrationCue.birthdayCandleOutTime - 0.06,
                            CelebrationCue.birthdayCandleOutTime,
                            time
                        )))
                } else if !reduceMotion, time >= CelebrationCue.birthdayCandleOutTime,
                          time < CelebrationCue.birthdayCandleOutTime + 1.7
                {
                    smoke(width: width)
                        .position(x: center, y: wick)
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .accessibilityHidden(true)
    }

    private func candle(height: CGFloat) -> some View {
        Group {
            if let image = assets.image("Shared/candle") {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                VStack(spacing: 0) {
                    Capsule().fill(.brown).frame(width: height * 0.025, height: height * 0.12)
                    RoundedRectangle(cornerRadius: height * 0.06)
                        .fill(LinearGradient(colors: [goldShadow, celebrationGold, .white, goldShadow],
                                             startPoint: .leading, endPoint: .trailing))
                }
            }
        }
        .frame(width: height * 0.22, height: height)
    }

    private var goldShadow: Color {
        Color(red: 0.58, green: 0.29, blue: 0.10)
    }

    private func numeral(height: CGFloat) -> some View {
        let shape = Path { path in
            path.move(to: CGPoint(x: 0.18, y: 0.23))
            path.addQuadCurve(to: CGPoint(x: 0.52, y: 0.08), control: CGPoint(x: 0.39, y: 0.18))
            path.addQuadCurve(to: CGPoint(x: 0.77, y: 0.12), control: CGPoint(x: 0.70, y: 0.03))
            path.addLine(to: CGPoint(x: 0.77, y: 0.82))
            path.addLine(to: CGPoint(x: 0.86, y: 0.82))
            path.addQuadCurve(to: CGPoint(x: 0.86, y: 0.98), control: CGPoint(x: 0.98, y: 0.91))
            path.addLine(to: CGPoint(x: 0.20, y: 0.98))
            path.addQuadCurve(to: CGPoint(x: 0.20, y: 0.82), control: CGPoint(x: 0.09, y: 0.91))
            path.addLine(to: CGPoint(x: 0.35, y: 0.82))
            path.addLine(to: CGPoint(x: 0.35, y: 0.39))
            path.addLine(to: CGPoint(x: 0.19, y: 0.43))
            path.addQuadCurve(to: CGPoint(x: 0.18, y: 0.23), control: CGPoint(x: 0.01, y: 0.34))
            path.closeSubpath()
        }
        .applying(CGAffineTransform(scaleX: height * 0.66, y: height))

        return ZStack(alignment: .topLeading) {
            shape.fill(LinearGradient(
                colors: [
                    goldShadow,
                    celebrationGold,
                    Color(red: 1, green: 0.95, blue: 0.7),
                    .orange,
                    goldShadow,
                    celebrationGold,
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            shape.stroke(celebrationGold.opacity(0.95), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            Capsule()
                .fill(.brown)
                .frame(width: height * 0.026, height: height * 0.095)
                .offset(x: height * 0.319)
        }
        .shadow(color: goldShadow.opacity(0.65), radius: 6, x: 0, y: 3)
        .frame(width: height * 0.66, height: height)
    }

    private var flame: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let glow = Path(ellipseIn: CGRect(x: -w, y: -h * 0.6, width: w * 3, height: h * 2.3))
            context.fill(glow, with: .radialGradient(
                Gradient(colors: [Color.orange.opacity(0.68), .clear]),
                center: CGPoint(x: w / 2, y: h * 0.55), startRadius: 0, endRadius: h
            ))
            let shape = Path { path in
                path.move(to: CGPoint(x: w * 0.50, y: 0))
                path.addCurve(to: CGPoint(x: w * 0.52, y: h),
                              control1: CGPoint(x: w * 0.42, y: h * 0.36),
                              control2: CGPoint(x: w * 1.49, y: h * 0.91))
                path.addCurve(to: CGPoint(x: w * 0.50, y: 0),
                              control1: CGPoint(x: -w * 0.31, y: h),
                              control2: CGPoint(x: w * 0.01, y: h * 0.55))
            }
            context.fill(shape, with: .linearGradient(
                Gradient(colors: [.orange, .yellow, .white, celebrationGold]),
                startPoint: .zero, endPoint: CGPoint(x: w * 0.5, y: h)
            ))
        }
    }

    private func smoke(width: CGFloat) -> some View {
        let age = time - CelebrationCue.birthdayCandleOutTime
        return ZStack {
            ForEach(0 ..< 5) { index in
                let rise = age * 0.75 - Double(index) * 0.09
                if rise > 0 {
                    Circle()
                        .fill(.radialGradient(colors: [.white.opacity(0.36), .clear], center: .center,
                                              startRadius: 0, endRadius: width * 0.11))
                        .frame(width: width * (0.07 + 0.18 * rise))
                        .blur(radius: width * 0.013)
                        .opacity((1 - Motion.unit(rise)) * Motion.smooth(0, 0.12, rise))
                        .offset(x: width * 0.19 * rise * sin(rise * 6), y: -width * 0.40 * rise)
                }
            }
        }
        .frame(width: width, height: width)
    }

    private var fallbackCake: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let plate = Path(ellipseIn: CGRect(x: w * 0.04, y: h * 0.74, width: w * 0.92, height: h * 0.15))
            context.fill(plate, with: .linearGradient(
                Gradient(colors: [celebrationGold, goldShadow, celebrationGold]),
                startPoint: CGPoint(x: 0, y: h * 0.74), endPoint: CGPoint(x: w, y: h * 0.89)
            ))
            let cake = Path(roundedRect: CGRect(x: w * 0.13, y: h * 0.36, width: w * 0.74, height: h * 0.44),
                            cornerRadius: w * 0.12)
            context.fill(cake, with: .linearGradient(
                Gradient(colors: [Color.purple, Color(red: 0.80, green: 0.64, blue: 0.95), Color.purple]),
                startPoint: CGPoint(x: w * 0.13, y: 0), endPoint: CGPoint(x: w * 0.87, y: 0)
            ))
            let frosting = Path(ellipseIn: CGRect(x: w * 0.13, y: h * 0.27, width: w * 0.74, height: h * 0.25))
            context.fill(frosting, with: .linearGradient(
                Gradient(colors: [.white, Color(red: 0.96, green: 0.76, blue: 0.86)]),
                startPoint: CGPoint(x: 0, y: h * 0.27), endPoint: CGPoint(x: w, y: h * 0.52)
            ))
            for index in 0 ..< 7 {
                let x = w * (0.20 + Double(index) * 0.10)
                let y = h * (0.47 + sin(Double(index) * .pi / 6) * 0.075)
                let pearl = Path(ellipseIn: CGRect(x: x - w * 0.017, y: y, width: w * 0.034, height: w * 0.034))
                context.fill(pearl, with: .color(celebrationGold))
            }
        }
    }
}
