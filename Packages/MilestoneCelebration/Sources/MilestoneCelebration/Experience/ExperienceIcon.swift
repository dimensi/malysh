import SwiftUI

struct ExperienceIcon: View {
    let item: ExperienceItem
    let image: UIImage?

    var body: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
        } else {
            Canvas { context, size in
                Self.draw(item, context: context, origin: .zero, side: min(size.width, size.height))
            }
        }
    }

    static func draw(_ item: ExperienceItem, context: GraphicsContext, origin: CGPoint, side: CGFloat) {
        var context = context
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: side / 100, y: side / 100)
        let lilac = Color(red: 0.74, green: 0.63, blue: 0.98)
        let gold = Color(red: 1, green: 0.67, blue: 0.24)
        let cream = Color(red: 1, green: 0.94, blue: 0.76)
        let ink = Color(red: 0.47, green: 0.31, blue: 0.57)

        func fill(_ path: Path, _ top: Color, _ bottom: Color) {
            let box = path.boundingRect
            context.fill(path, with: .linearGradient(
                Gradient(colors: [top, bottom]), startPoint: CGPoint(x: box.midX, y: box.minY),
                endPoint: CGPoint(x: box.midX, y: box.maxY)
            ))
        }
        func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> Path {
            Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius)
        }
        func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h))
        }

        switch item {
        case .bottle:
            context.translateBy(x: 50, y: 50)
            context.rotate(by: .degrees(22))
            context.translateBy(x: -50, y: -50)
            fill(rounded(39, 5, 22, 34, 11), cream, gold)
            fill(rounded(28, 34, 44, 60, 13), .white, cream)
            fill(rounded(24, 28, 52, 19, 5), .white, lilac)
            fill(rounded(34, 49, 7, 32, 3), .white, .clear)
            for index in 0 ..< 3 {
                let y = 53 + CGFloat(index) * 10
                context.fill(rounded(53, y, index == 1 ? 8 : 12, 2, 1), with: .color(ink.opacity(0.65)))
            }
        case .moon:
            let crescent = Path { path in
                path.move(to: CGPoint(x: 58, y: 9))
                path.addCurve(
                    to: CGPoint(x: 79, y: 65),
                    control1: CGPoint(x: 37, y: 35),
                    control2: CGPoint(x: 49, y: 72)
                )
                path.addCurve(
                    to: CGPoint(x: 18, y: 60),
                    control1: CGPoint(x: 67, y: 100),
                    control2: CGPoint(x: 22, y: 91)
                )
                path.addQuadCurve(to: CGPoint(x: 58, y: 9), control: CGPoint(x: 12, y: 23))
                path.closeSubpath()
            }
            fill(crescent, cream, gold)
            let eye = Path { path in
                path.move(to: CGPoint(x: 33, y: 56))
                path.addQuadCurve(to: CGPoint(x: 44, y: 53), control: CGPoint(x: 39, y: 61))
            }
            context.stroke(eye, with: .color(ink), style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
            context.fill(oval(40, 62, 8, 4), with: .color(.pink.opacity(0.48)))
            fill(oval(25, 76, 48, 18), .white, lilac)
            fill(oval(51, 74, 34, 17), .white, lilac)
            fill(oval(37, 70, 25, 20), .white, lilac)
            fill(ExperienceSpark.star(center: CGPoint(x: 77, y: 29), radius: 9, points: 4), cream, gold)
        case .diaper:
            let shell = Path { path in
                path.move(to: CGPoint(x: 9, y: 29))
                path.addQuadCurve(to: CGPoint(x: 91, y: 29), control: CGPoint(x: 50, y: 14))
                path.addCurve(
                    to: CGPoint(x: 63, y: 80),
                    control1: CGPoint(x: 96, y: 68),
                    control2: CGPoint(x: 76, y: 57)
                )
                path.addQuadCurve(to: CGPoint(x: 37, y: 80), control: CGPoint(x: 50, y: 90))
                path.addCurve(to: CGPoint(x: 9, y: 29), control1: CGPoint(x: 24, y: 57), control2: CGPoint(x: 4, y: 68))
                path.closeSubpath()
            }
            fill(shell, .white, lilac)
            fill(rounded(9, 33, 22, 13, 4), .white, lilac)
            fill(rounded(69, 33, 22, 13, 4), .white, lilac)
            fill(oval(35, 43, 12, 12), cream, gold)
            fill(oval(53, 43, 12, 12), cream, gold)
            fill(oval(37, 48, 26, 22), cream, gold)
            for x in [44.0, 53, 48.5] {
                let y = x == 48.5 ? 61.0 : 55
                context.fill(oval(x, y, 3, 3), with: .color(ink))
            }
        }
    }
}

enum ExperienceSpark {
    static func star(center: CGPoint, radius: CGFloat, points: Int) -> Path {
        Path { path in
            for index in 0 ..< points * 2 {
                let angle = Double(index) * .pi / Double(points) - .pi / 2
                let r = radius * (index.isMultiple(of: 2) ? 1 : 0.27)
                let point = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
                if index == 0 {
                    path.move(to: point)
                } else {
                    path.addLine(to: point)
                }
            }
            path.closeSubpath()
        }
    }
}
