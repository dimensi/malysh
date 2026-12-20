import SwiftUI

struct TeddyArt: View {
    let kind: String
    var medallion = false

    private let honey = Color(red: 0.97, green: 0.66, blue: 0.32)
    private let caramel = Color(red: 0.53, green: 0.24, blue: 0.12)
    private let cream = Color(red: 1, green: 0.85, blue: 0.64)
    private let cocoa = Color(red: 0.27, green: 0.12, blue: 0.08)
    private let lilac = Color(red: 0.75, green: 0.60, blue: 0.94)
    private let iris = Color(red: 0.34, green: 0.23, blue: 0.57)
    private let mint = Color(red: 0.52, green: 0.87, blue: 0.78)

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 320
            var context = context
            context.translateBy(x: (size.width - 320 * scale) / 2, y: (size.height - 320 * scale) / 2)
            context.scaleBy(x: scale, y: scale)

            if medallion {
                drawMedallion(context)
                return
            }

            let sleeping = kind == "week01"
            let crawling = kind == "month08" || sleeping
            let upright = kind == "month10" || kind == "month11"
            let birthday = kind == "month12" || kind == "year01"
            let ground = ellipse(34, 255, 252, 32)
            context.fill(ground, with: .radialGradient(
                Gradient(colors: [iris.opacity(0.65), .clear]), center: CGPoint(x: 160, y: 270),
                startRadius: 5, endRadius: 132
            ))
            for (x, y, radius) in [(47.0, 108.0, 6.0), (255, 74, 5), (278, 143, 8), (70, 55, 3), (236, 109, 3)] {
                sparkle(context, x, y, radius)
            }

            if kind == "month10" {
                support(context)
            }
            var bear = context
            if crawling {
                bear.translateBy(x: sleeping ? 48 : 32, y: 88)
                bear.scaleBy(x: 0.91, y: 0.80)
                bear.rotate(by: .degrees(sleeping ? -14 : -19))
            } else if upright {
                bear.translateBy(x: kind == "month10" ? -11 : 7, y: 1)
                bear.scaleBy(x: 1, y: 1.08)
            }

            oval(bear, 102, 132, 116, 132)
            oval(bear, 124, 167, 73, 74, highlight: cream, mid: honey.opacity(0.88))
            paw(bear, x: crawling ? 106 : 78, y: crawling ? 209 : 224, rotation: upright ? -5 : -23)
            paw(bear, x: crawling ? 199 : 185, y: upright ? 217 : 224, rotation: upright ? 29 : 19)
            limb(bear, x: upright ? 65 : 83, y: upright ? 140 : 149, angle: upright ? 51 : 30)
            limb(bear, x: upright ? 235 : 219, y: upright ? 143 : 151, angle: upright ? -58 : -36)
            face(bear, sleeping: sleeping)
            if !sleeping {
                bow(bear)
            }

            switch kind {
            case "week01":
                for (x, y, w, h) in [
                    (27.0, 247.0, 120.0, 36.0),
                    (57, 236, 80, 48),
                    (117, 249, 128, 36),
                    (197, 247, 87, 35),
                ] {
                    oval(context, x, y, w, h, highlight: .white, mid: lilac, shade: iris)
                }
            case "month07":
                cube(context, 30, 222, night: iris, light: lilac)
                cube(context, 246, 228, night: caramel, light: honey)
                cube(context, 248, 185, night: iris, light: mint)
            case "month08":
                pullToy(context)
            case "month09":
                blanket(context)
            case "month11":
                sparkle(context, 60, 240, 10)
                sparkle(context, 253, 226, 12)
                sparkle(context, 267, 250, 5)
            default:
                if birthday {
                    partyHat(context)
                    cube(context, 238, 229, night: iris, light: lilac)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func drawMedallion(_ context: GraphicsContext) {
        var detail = context
        detail.translateBy(x: 160, y: 160)
        switch kind {
        case "month07":
            detail.scaleBy(x: 2.4, y: 2.4)
            cube(detail, -44, -2, night: iris, light: lilac)
            cube(detail, 4, -1, night: caramel, light: honey)
            cube(detail, -18, -46, night: iris, light: mint)
        case "month08":
            detail.scaleBy(x: 2.6, y: 2.6)
            detail.translateBy(x: -258, y: -244)
            pullToy(detail)
        case "month09":
            detail.scaleBy(x: 1.24, y: 1.24)
            detail.translateBy(x: -160, y: -206)
            blanket(detail)
        case "month10":
            medallionFace(context, x: 135, y: 132)
            detail.translateBy(x: 58, y: 56)
            detail.scaleBy(x: 0.86, y: 0.86)
            detail.translateBy(x: -260, y: -203)
            support(detail)
        case "month11":
            medallionFace(context, x: 160, y: 130)
            paw(context, x: 84, y: 194, rotation: 22)
            paw(context, x: 159, y: 214, rotation: -20)
        default:
            medallionFace(context, x: 160, y: 180)
            detail.translateBy(x: 6, y: -77)
            detail.scaleBy(x: 1.45, y: 1.45)
            detail.translateBy(x: -172, y: -56)
            partyHat(detail)
        }
    }

    private func medallionFace(_ context: GraphicsContext, x: Double, y: Double) {
        var portrait = context
        portrait.translateBy(x: x, y: y)
        portrait.scaleBy(x: 1.34, y: 1.34)
        portrait.translateBy(x: -162, y: -116)
        face(portrait, sleeping: false)
    }

    private func face(_ context: GraphicsContext, sleeping: Bool) {
        for x in [93.0, 190] {
            oval(context, x, 51, 46, 48)
            oval(context, x + 9, 60, 29, 30, highlight: honey, mid: caramel, shade: cocoa)
        }
        oval(context, 91, 64, 143, 117)
        oval(context, 107, 104, 37, 35, highlight: honey, mid: Color.orange.opacity(0.5), shade: .clear)
        oval(context, 187, 104, 37, 35, highlight: honey, mid: Color.orange.opacity(0.5), shade: .clear)
        oval(context, 127, 117, 71, 49, highlight: cream, mid: Color(red: 0.97, green: 0.66, blue: 0.43))
        oval(context, 150, 121, 25, 15, highlight: caramel, mid: cocoa, shade: cocoa)
        context.fill(ellipse(155, 123, 9, 3), with: .color(cream.opacity(0.66)))
        for x in [128.0, 185] {
            let eye = Path { path in
                path.move(to: CGPoint(x: x - 8, y: 112))
                path.addQuadCurve(to: CGPoint(x: x + 8, y: 112), control: CGPoint(x: x, y: sleeping ? 122 : 97))
            }
            context.stroke(eye, with: .color(cocoa), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
        }
        let smile = Path { path in
            path.move(to: CGPoint(x: 162, y: 135))
            path.addLine(to: CGPoint(x: 162, y: 145))
            path.addQuadCurve(to: CGPoint(x: 149, y: 146), control: CGPoint(x: 153, y: 153))
            path.move(to: CGPoint(x: 162, y: 145))
            path.addQuadCurve(to: CGPoint(x: 175, y: 146), control: CGPoint(x: 170, y: 153))
        }
        context.stroke(smile, with: .color(cocoa.opacity(0.87)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }

    private func paw(_ context: GraphicsContext, x: Double, y: Double, rotation: Double) {
        var context = context
        context.translateBy(x: x + 30, y: y + 24)
        context.rotate(by: .degrees(rotation))
        oval(context, -31, -27, 62, 57)
        oval(context, -22, -20, 44, 42, highlight: cream, mid: honey)
        for toe in [-12.0, 0, 12] {
            oval(context, toe - 3.8, -11, 7.6, 9, highlight: honey, mid: caramel)
        }
        let pad = Path { path in
            path.move(to: CGPoint(x: 0, y: 15))
            path.addCurve(to: CGPoint(x: 0, y: 2), control1: CGPoint(x: -22, y: 5), control2: CGPoint(x: -9, y: -7))
            path.addCurve(to: CGPoint(x: 0, y: 15), control1: CGPoint(x: 9, y: -7), control2: CGPoint(x: 22, y: 5))
            path.closeSubpath()
        }
        context.fill(pad, with: .color(caramel.opacity(0.83)))
    }

    private func limb(_ context: GraphicsContext, x: Double, y: Double, angle: Double) {
        var context = context
        context.translateBy(x: x, y: y)
        context.rotate(by: .degrees(angle))
        oval(context, -23, -9, 46, 68)
    }

    private func bow(_ context: GraphicsContext) {
        for direction in [-1.0, 1.0] {
            var context = context
            context.translateBy(x: 162, y: 176)
            context.scaleBy(x: direction, y: 1)
            let loop = Path { path in
                path.move(to: .zero)
                path.addQuadCurve(to: CGPoint(x: 31, y: -9), control: CGPoint(x: 24, y: -26))
                path.addQuadCurve(to: CGPoint(x: 26, y: 15), control: CGPoint(x: 38, y: 16))
                path.addQuadCurve(to: .zero, control: CGPoint(x: 16, y: 13))
            }
            context.fill(loop, with: .linearGradient(
                Gradient(colors: [iris, lilac, .white.opacity(0.78)]),
                startPoint: .zero, endPoint: CGPoint(x: 35, y: -18)
            ))
        }
        oval(context, 154, 169, 16, 17, highlight: .white, mid: lilac, shade: iris)
    }

    private func cube(_ context: GraphicsContext, _ x: Double, _ y: Double, night: Color, light: Color) {
        let front = Path(roundedRect: CGRect(x: x, y: y, width: 39, height: 40), cornerRadius: 8)
        context.fill(front, with: .linearGradient(
            Gradient(colors: [light, night]), startPoint: CGPoint(x: x, y: y), endPoint: CGPoint(x: x + 45, y: y + 54)
        ))
        context.stroke(front, with: .color(.white.opacity(0.4)), lineWidth: 1.5)
        let inset = Path(roundedRect: CGRect(x: x + 5, y: y + 5, width: 29, height: 30), cornerRadius: 5)
        context.stroke(inset, with: .color(night.opacity(0.65)), lineWidth: 2)
        sparkle(context, x + 20, y + 20, 8)
    }

    private func pullToy(_ context: GraphicsContext) {
        let cord = Path { path in
            path.move(to: CGPoint(x: 204, y: 259))
            path.addQuadCurve(to: CGPoint(x: 242, y: 264), control: CGPoint(x: 219, y: 278))
        }
        context.stroke(cord, with: .color(cream), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        oval(context, 236, 233, 58, 31, highlight: cream, mid: honey)
        oval(context, 265, 213, 29, 33, highlight: cream, mid: honey)
        oval(context, 286, 230, 17, 8, highlight: honey, mid: caramel)
        oval(context, 246, 218, 28, 18, highlight: cream, mid: honey)
        context.fill(ellipse(282, 221, 4, 4), with: .color(cocoa))
        for x in [244.0, 275] {
            oval(context, x, 254, 17, 17, highlight: .white, mid: mint, shade: iris)
        }
    }

    private func blanket(_ context: GraphicsContext) {
        let cloth = Path { path in
            path.move(to: CGPoint(x: 88, y: 152))
            path.addQuadCurve(to: CGPoint(x: 230, y: 147), control: CGPoint(x: 161, y: 184))
            path.addQuadCurve(to: CGPoint(x: 252, y: 255), control: CGPoint(x: 231, y: 214))
            path.addQuadCurve(to: CGPoint(x: 65, y: 259), control: CGPoint(x: 166, y: 292))
            path.addQuadCurve(to: CGPoint(x: 88, y: 152), control: CGPoint(x: 87, y: 207))
        }
        context.fill(cloth, with: .linearGradient(
            Gradient(colors: [iris, lilac, iris, lilac]),
            startPoint: CGPoint(x: 76, y: 149), endPoint: CGPoint(x: 243, y: 276)
        ))
        context.stroke(cloth, with: .color(lilac), style: StrokeStyle(lineWidth: 2, dash: [3, 4]))
        sparkle(context, 160, 220, 16)
        oval(context, 77, 147, 34, 26)
        oval(context, 208, 146, 34, 26)
    }

    private func support(_ context: GraphicsContext) {
        for (x, y, w, h) in [(223.0, 150.0, 13.0, 114.0), (286, 140, 13, 114), (215, 143, 90, 16)] {
            let rail = Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: 6)
            context.fill(rail, with: .linearGradient(
                Gradient(colors: [cream, honey, caramel]),
                startPoint: CGPoint(x: x, y: y), endPoint: CGPoint(x: x + w, y: y + h / 2)
            ))
        }
    }

    private func partyHat(_ context: GraphicsContext) {
        let cone = Path { path in
            path.move(to: CGPoint(x: 173, y: 33))
            path.addQuadCurve(to: CGPoint(x: 198, y: 74), control: CGPoint(x: 190, y: 50))
            path.addQuadCurve(to: CGPoint(x: 147, y: 65), control: CGPoint(x: 176, y: 81))
            path.closeSubpath()
        }
        context.fill(cone, with: .linearGradient(
            Gradient(colors: [cream, lilac, iris]), startPoint: CGPoint(x: 155, y: 42), endPoint: CGPoint(x: 195, y: 75)
        ))
        sparkle(context, 172, 32, 9)
        sparkle(context, 174, 60, 5)
    }

    private func sparkle(_ context: GraphicsContext, _ x: Double, _ y: Double, _ radius: Double) {
        let shape = Path { path in
            for point in 0 ..< 8 {
                let angle = Double(point) * .pi / 4 - .pi / 2
                let length = point.isMultiple(of: 2) ? radius : radius * 0.26
                let end = CGPoint(x: x + cos(angle) * length, y: y + sin(angle) * length)
                if point == 0 {
                    path.move(to: end)
                } else {
                    path.addLine(to: end)
                }
            }
            path.closeSubpath()
        }
        context.fill(shape, with: .color(cream))
    }

    private func ellipse(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> Path {
        Path(ellipseIn: CGRect(x: x, y: y, width: width, height: height))
    }

    private func oval(
        _ context: GraphicsContext, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
        highlight: Color? = nil, mid: Color? = nil, shade: Color? = nil
    ) {
        context.fill(ellipse(x, y, w, h), with: .radialGradient(
            Gradient(colors: [highlight ?? cream, mid ?? honey, shade ?? caramel]),
            center: CGPoint(x: x + w * 0.31, y: y + h * 0.29),
            startRadius: 0, endRadius: max(w, h) * 0.77
        ))
    }
}
