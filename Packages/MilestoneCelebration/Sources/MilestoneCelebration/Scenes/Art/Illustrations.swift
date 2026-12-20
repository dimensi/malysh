import SwiftUI

func monthArtKey(_ month: Int) -> String {
    "month\(month < 10 ? "0" : "")\(month)"
}

struct HeroProp {
    let name: String
    let width: CGFloat
    let x: CGFloat
    let y: CGFloat
    let angle: Double
    let behind: Bool

    func key(in kind: String) -> String {
        name.contains("/") ? name : "\(kind)/\(name)"
    }

    init(_ name: String, _ width: CGFloat, _ x: CGFloat, _ y: CGFloat, _ angle: Double = 0, behind: Bool = false) {
        self.name = name
        self.width = width
        self.x = x
        self.y = y
        self.angle = angle
        self.behind = behind
    }
}

func heroProps(_ kind: String) -> [HeroProp] {
    switch kind {
    case "week01":
        [
            .init("moon_sleep", 86, 360, 87, 10, behind: true),
            .init("stars", 48, 75, 102), .init("star", 20, 271, 56),
            .init("cloud", 210, 174, 252, behind: true), .init("cloud", 180, 310, 266, behind: true),
            .init("cloud", 100, 220, 302),
        ]
    case "month01":
        [
            .init("wand", 80, 360, 92, 18, behind: true),
            .init("bottle", 90, 78, 115), .init("bottle", 76, 384, 272),
            .init("diaper", 82, 426, 177, -15), .init("moon", 74, 65, 238),
            .init("star", 18, 144, 79), .init("star", 16, 33, 162), .init("star", 22, 430, 239),
            .init("star", 15, 329, 323), .init("star", 14, 119, 278),
        ]
    case "month02":
        [
            .init("heart", 68, 82, 93, -20), .init("heart", 48, 371, 67, 15),
            .init("heart", 72, 403, 219, 20), .init("heart", 44, 97, 259, -10),
            .init("star", 19, 54, 178), .init("star", 17, 365, 304), .init("star", 16, 428, 122),
        ]
    case "month03":
        [
            .init("cloud", 198, 177, 290, behind: true), .init("cloud", 179, 303, 292, behind: true),
            .init("star", 66, 408, 76, 10), .init("stars", 47, 86, 108),
            .init("star", 20, 43, 216), .init("star", 16, 201, 55), .init("star", 24, 422, 236),
        ]
    case "month04":
        [
            .init("cloud", 242, 207, 305, behind: true), .init("rattle", 72, 374, 90, 26),
            .init("stars", 48, 56, 86), .init("star", 26, 50, 210),
            .init("star", 19, 423, 162), .init("heart", 49, 385, 246, 12),
        ]
    case "month05":
        [
            .init("mat", 391, 240, 254, behind: true), .init("heart", 49, 361, 71, 16),
            .init("stars", 56, 64, 151), .init("star", 26, 407, 186), .init("star", 18, 233, 53),
        ]
    case "month06":
        [
            .init("balloon_gold", 69, 57, 101, -16, behind: true),
            .init("balloon_lilac", 57, 103, 70, 9, behind: true),
            .init("balloon_lilac", 59, 427, 66, 15, behind: true),
            .init("ribbon_lilac", 24, 44, 232, 15), .init("ribbon_gold", 89, 397, 285, -30),
            .init("stars", 48, 342, 49), .init("star", 21, 78, 293), .init("star", 18, 441, 224),
            .init("cloud", 208, 231, 320, behind: true), .init("spoon", 111, 303, 158, 19),
            .init("grip", 40, 316, 159), .init("bowl", 99, 232, 309),
        ]
    case "month07":
        [
            .init("month05/mat", 353, 223, 298, behind: true),
            .init("block_mint", 76, 123, 279, behind: true),
            .init("block_lilac", 76, 123, 219, behind: true),
            .init("stars", 54, 89, 92), .init("star", 29, 391, 107), .init("heart", 38, 408, 212, 16),
        ]
    case "month08":
        [
            .init("month05/mat", 465, 240, 294, behind: true), .init("ball", 95, 388, 264),
            .init("stars", 52, 74, 86), .init("star", 26, 395, 119),
            .init("star", 18, 368, 144), .init("heart", 38, 158, 45, -11),
        ]
    case "month09":
        [
            .init("cloud", 270, 240, 296, behind: true),
            .init("stars", 50, 84, 106), .init("heart", 37, 393, 84, 14),
            .init("star", 24, 416, 217), .init("star", 19, 64, 201),
        ]
    case "month10":
        [
            .init("month05/mat", 364, 238, 315, behind: true),
            .init("moon", 68, 80, 98, -16), .init("stars", 42, 139, 48),
            .init("star", 20, 47, 167), .init("star", 25, 401, 157), .init("heart", 46, 393, 92, 16),
        ]
    case "month11":
        [
            .init("month05/mat", 390, 238, 305, behind: true),
            .init("star", 43, 358, 86, 12), .init("star", 24, 398, 54, 14), .init("star", 16, 423, 29),
            .init("heart", 37, 72, 194, -18), .init("stars", 38, 76, 66),
        ]
    case "month12":
        [
            .init("balloon_gold", 70, 53, 101, -14, behind: true),
            .init("balloon_lilac", 62, 98, 63, 9, behind: true),
            .init("balloon_lilac", 72, 428, 103, 14, behind: true),
            .init("balloon_gold", 48, 383, 57, -14, behind: true),
            .init("ribbon_lilac", 25, 46, 218, 14, behind: true),
            .init("ribbon_gold", 75, 436, 193, -57, behind: true),
            .init("stars", 42, 146, 35, behind: true), .init("star", 23, 335, 34, behind: true),
            .init("month05/mat", 413, 240, 319, behind: true),
            .init("crown", 91, 233, 45, -5), .init("gift", 74, 126, 294, -6),
            .init("gift", 51, 80, 321, 5), .init("cake", 101, 366, 286), .init("candle", 10, 366, 239),
        ]
    default:
        []
    }
}

struct HeroArt: View {
    let kind: String
    let assets: CelebrationAssets
    var peekabooProgress: Double?

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            if let hero {
                let scale = side / 460
                let box = heroBox
                ZStack(alignment: .topLeading) {
                    props(behind: true, scale: scale)
                    Image(uiImage: hero)
                        .resizable()
                        .scaledToFit()
                        .frame(width: box.width * scale, height: box.width * scale)
                        .position(x: (box.x - 10) * scale, y: (box.y + 24) * scale)
                    props(behind: false, scale: scale)
                    if kind == "month12", assets.image("month12/candle") != nil {
                        candleFlame(scale: scale)
                    }
                }
                .frame(width: side, height: side)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            } else {
                TeddyArt(kind: kind)
                    .frame(width: side * 0.73, height: side * 0.73)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
        }
        .accessibilityHidden(true)
    }

    private var hero: UIImage? {
        let revealed = assets.image("\(kind)/hero")
        guard kind == "month09", let hidden = assets.image("month09/hide") else { return revealed }

        // Swap complete poses instead of overlapping two faces during the reveal.
        return (peekabooProgress ?? 1) < 0.43 ? hidden : (revealed ?? hidden)
    }

    private var heroBox: (width: CGFloat, x: CGFloat, y: CGFloat) {
        switch kind {
        case "week01": (321, 238, 178)
        case "month01": (270, 230, 200)
        case "month02": (290, 234, 187)
        case "month03": (314, 228, 178)
        case "month04": (300, 207, 181)
        case "month05": (310, 240, 191)
        case "month06": (322, 229, 177)
        case "month07": (291, 242, 172)
        case "month08": (325, 198, 178)
        case "month09": (297, 240, 175)
        case "month10": (312, 240, 176)
        case "month11": (320, 231, 170)
        case "month12": (278, 240, 186)
        default: (404, 240, 206)
        }
    }

    private func candleFlame(scale: CGFloat) -> some View {
        Path { path in
            path.move(to: CGPoint(x: 5 * scale, y: 0))
            path.addCurve(
                to: CGPoint(x: 5 * scale, y: 15 * scale),
                control1: CGPoint(x: 5 * scale, y: 6 * scale), control2: CGPoint(x: 15 * scale, y: 14 * scale)
            )
            path.addQuadCurve(to: CGPoint(x: 5 * scale, y: 0), control: CGPoint(x: -4 * scale, y: 14 * scale))
        }
        .fill(LinearGradient(colors: [.orange, celebrationGold, .white], startPoint: .top, endPoint: .bottom))
        .frame(width: 10 * scale, height: 15 * scale)
        .shadow(color: .orange, radius: 5 * scale)
        .position(x: (366 - 10) * scale, y: (216 + 24 - 7.5) * scale)
    }

    private func props(behind: Bool, scale: CGFloat) -> some View {
        let all = heroProps(kind).filter { $0.behind == behind }
        return ForEach(all.indices, id: \.self) { index in
            let prop = all[index]
            if let image = assets.image(prop.key(in: kind)) {
                let width = prop.width * scale
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width, height: width * image.size.height / image.size.width)
                    .rotationEffect(.degrees(prop.angle))
                    .position(x: (prop.x - 10) * scale, y: (prop.y + 24) * scale)
            }
        }
    }
}

let celebrationGold = Color(red: 1, green: 0.81, blue: 0.44)

struct BalloonArt: View {
    let digits: String
    let shine: Double
    let assets: CelebrationAssets

    var body: some View {
        GeometryReader { geometry in
            let digitImages = digits.compactMap { digit -> (Character, UIImage?)? in
                guard digit.isNumber else { return nil }

                return (digit, assets.image("Shared/balloon_\(digit)"))
            }
            let ratios = digitImages.map { digit, image in
                image.map { $0.size.width / $0.size.height } ?? (digit == "1" ? 0.55 : 0.71)
            }
            let gap: CGFloat = 0.025
            let widthRatio = ratios.reduce(0, +) + CGFloat(max(0, ratios.count - 1)) * gap
            let height = min(geometry.size.height, geometry.size.width / max(widthRatio, 0.01))
            HStack(spacing: gap * height) {
                ForEach(digitImages.indices, id: \.self) { index in
                    let (digit, image) = digitImages[index]
                    let width = height * ratios[index]
                    digitFace(digit, image: image, height: height)
                        .frame(width: width, height: height)
                        .overlay {
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.29),
                                    .init(color: Color.white.opacity(0.45), location: 0.47),
                                    .init(color: .white.opacity(0.9), location: 0.52),
                                    .init(color: .clear, location: 0.73),
                                ],
                                startPoint: .leading, endPoint: .trailing
                            )
                            .rotationEffect(.degrees(26))
                            .offset(x: (shine * 2.8 - 1.4) * width)
                            .mask { digitFace(digit, image: image, height: height) }
                            .blendMode(.screen)
                        }
                }
            }
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func digitFace(_ digit: Character, image: UIImage?, height: CGFloat) -> some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFit()
        } else {
            let glyph = Text(String(digit)).font(.system(size: height * 0.99, weight: .black, design: .rounded))
                .fixedSize()
            let foil = LinearGradient(stops: [
                .init(color: Color(red: 0.67, green: 0.32, blue: 0.05), location: 0),
                .init(color: .yellow, location: 0.22),
                .init(color: Color(red: 1, green: 0.97, blue: 0.78), location: 0.36),
                .init(color: Color(red: 0.91, green: 0.59, blue: 0.19), location: 0.48),
                .init(color: Color(red: 0.67, green: 0.35, blue: 0.08), location: 0.69),
                .init(color: celebrationGold, location: 0.83),
                .init(color: Color(red: 0.56, green: 0.25, blue: 0.05), location: 1),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            glyph.foregroundStyle(foil)
                .shadow(color: Color(red: 1, green: 0.89, blue: 0.56), radius: height * 0.008, x: -1, y: -1)
                .shadow(color: Color(red: 0.48, green: 0.22, blue: 0.04), radius: height * 0.014, x: 1, y: 2)
        }
    }
}

struct TrumpetArt: View {
    let assets: CelebrationAssets

    var body: some View {
        Group {
            if let image = assets.image("Shared/trumpet") {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Canvas { context, size in
                    let side = min(size.width / 100, size.height / 135)
                    var context = context
                    context.translateBy(x: (size.width - side * 100) / 2, y: (size.height - side * 135) / 2)
                    context.scaleBy(x: side, y: side)
                    let horn = Path { path in
                        path.move(to: CGPoint(x: 15, y: 83))
                        path.addQuadCurve(to: CGPoint(x: 66, y: 14), control: CGPoint(x: 60, y: 39))
                        path.addLine(to: CGPoint(x: 93, y: 46))
                        path.addQuadCurve(to: CGPoint(x: 21, y: 89), control: CGPoint(x: 63, y: 49))
                        path.closeSubpath()
                    }
                    context.fill(horn, with: .linearGradient(
                        Gradient(colors: [.brown, .yellow, celebrationGold, .brown]),
                        startPoint: CGPoint(x: 34, y: 38), endPoint: CGPoint(x: 65, y: 75)
                    ))
                    var bell = context
                    bell.translateBy(x: 81, y: 29)
                    bell.rotate(by: .degrees(-38))
                    let rim = Path(ellipseIn: CGRect(x: -11, y: -23, width: 22, height: 46))
                    bell.fill(rim, with: .linearGradient(
                        Gradient(colors: [celebrationGold, .brown, .orange]),
                        startPoint: CGPoint(x: -10, y: -18), endPoint: CGPoint(x: 10, y: 16)
                    ))
                    bell.stroke(rim, with: .color(celebrationGold), lineWidth: 2.5)
                    context.fill(
                        Path(ellipseIn: CGRect(x: 10, y: 78, width: 15, height: 15)),
                        with: .color(celebrationGold)
                    )
                    for direction in [-1.0, 1.0] {
                        var ribbon = context
                        ribbon.translateBy(x: 42, y: 64)
                        ribbon.scaleBy(x: direction, y: 1)
                        let tail = Path { path in
                            path.move(to: .zero)
                            path.addCurve(
                                to: CGPoint(x: 13, y: 63),
                                control1: CGPoint(x: 48, y: 18),
                                control2: CGPoint(x: -2, y: 38)
                            )
                            path.addCurve(to: .zero, control1: CGPoint(x: -17, y: 44), control2: CGPoint(x: 24, y: 23))
                        }
                        ribbon.fill(tail, with: .linearGradient(
                            Gradient(colors: [.purple, .purple.opacity(0.4), .white]),
                            startPoint: .zero, endPoint: CGPoint(x: 16, y: 64)
                        ))
                    }
                    context.fill(Path(ellipseIn: CGRect(x: 35, y: 58, width: 15, height: 14)), with: .color(.purple))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
