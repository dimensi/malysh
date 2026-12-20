import ImageIO
import SwiftUI

@MainActor struct MilestoneCollectionView: View {
    let store: AppStore
    let babyID: UUID
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var columnCount = 2

    var body: some View {
        DiaryRootScroll {
            if store.baby?.id == babyID, store.canOpenMilestones(for: babyID), !store.milestonesLoaded {
                ProgressView("Загружаем достижения")
            } else if let baby = store.baby, baby.id == babyID, baby.birthDateConfirmed,
                      store.canOpenMilestones(for: babyID)
            {
                let windows = MilestoneCalendar.windows(for: baby)
                let snapshots = store.milestones.filter { $0.id.babyID == babyID }
                let received = Set(snapshots.map(\.id))
                let today = CivilDay(date: .now)
                VStack(spacing: AppDesign.Spacing.section) {
                    progress(windows: windows, received: received)
                    LazyVGrid(columns: columns, spacing: AppDesign.Spacing.row) {
                        ForEach(windows.filter { $0.id.kind != .month12 }) { window in
                            entry(window, received: received.contains(window.id), today: today)
                        }
                    }
                    if let finale = windows.first(where: { $0.id.kind == .month12 }) {
                        entry(finale, received: received.contains(finale.id), today: today)
                    }
                }
                .frame(maxWidth: 800)
                .onGeometryChange(for: Int.self) { geometry in
                    switch geometry.size.width {
                    case 680...: 4
                    case 500...: 3
                    default: 2
                    }
                } action: {
                    columnCount = $0
                }
                .frame(maxWidth: .infinity)
            } else {
                ContentUnavailableView("Достижения недоступны", systemImage: "calendar")
            }
        }
        .navigationTitle("Достижения")
        .navigationBarTitleDisplayMode(.large)
    }

    private func progress(windows: [MilestoneWindow], received: Set<MilestoneID>) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    progressTitle
                    Spacer(minLength: AppDesign.Spacing.group)
                    progressCount(received.count, total: windows.count)
                }
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    progressTitle
                    progressCount(received.count, total: windows.count)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("milestone.collection.progress")
            HStack(spacing: AppDesign.Spacing.related) {
                ForEach(windows) { window in
                    Capsule()
                        .fill(AppDesign.Palette.accent.opacity(received.contains(window.id) ? 1 : 0.16))
                        .frame(height: 4)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private var progressTitle: some View {
        Text("Первый год")
            .font(AppDesign.Typography.itemTitle)
            .accessibilityAddTraits(.isHeader)
    }

    private func progressCount(_ count: Int, total: Int) -> some View {
        Text("\(count) из \(total)")
            .font(AppDesign.Typography.detail)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: AppDesign.Spacing.row, alignment: .topLeading),
            count: dynamicTypeSize.isAccessibilitySize ? 1 : columnCount
        )
    }

    private func entry(_ window: MilestoneWindow, received: Bool, today: CivilDay) -> some View {
        Group {
            if received {
                NavigationLink(value: ChildProfileView.Destination.milestone(window.id)) {
                    tile(window, status: "Получено", received: true)
                }
                .buttonStyle(.plain)
            } else {
                let end = window.period.endDayExclusive
                let future = (end.year, end.month, end.day) > (today.year, today.month, today.day)
                tile(window, status: future ? "Впереди" : "Нет итогов", received: false, future: future)
            }
        }
        .accessibilityIdentifier("milestone.collection.\(window.id.kind.rawValue)")
    }

    private func tile(
        _ window: MilestoneWindow, status: LocalizedStringKey, received: Bool, future: Bool = false
    ) -> some View {
        let kind = window.id.kind
        let peach = kind == .month01 && received
        let scrim: Color = peach ? .white : .black
        return ZStack(alignment: .bottomLeading) {
            Color.clear.aspectRatio(kind == .month12 ? 1.8 : 0.95, contentMode: .fit)
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(kind == .week01 ? kind.displayTitle : kind.ageTitle)
                    .font(kind == .month12 ? .title2.bold() : AppDesign.Typography.itemTitle)
                Text(window.displayDate(window.period.endExclusive))
                    .font(AppDesign.Typography.note)
                if !received, !future {
                    Text(status)
                        .font(AppDesign.Typography.note)
                        .foregroundStyle(.white.opacity(0.85))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(peach ? Color.black : Color.white)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppDesign.Spacing.row)
            .padding(.top, dynamicTypeSize.isAccessibilitySize ? 150 : 82)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            MilestonePosterArt(kind: kind, locked: !received, hero: false)
                .overlay {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0.52),
                        .init(color: scrim.opacity(peach ? 0.56 : 0.48), location: 0.78),
                        .init(color: scrim.opacity(peach ? 0.92 : 0.78), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
        }
        .overlay(alignment: .topTrailing) {
            if future {
                Image(systemName: "lock.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppDesign.Palette.primaryText)
                    .padding(AppDesign.Spacing.group)
                    .background(.thinMaterial, in: Circle())
                    .padding(AppDesign.Spacing.group)
                    .accessibilityHidden(true)
            }
        }
        .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
        .contentShape(.rect(cornerRadius: AppDesign.Radius.card))
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(status))
    }
}

struct MilestonePosterArt: View {
    let kind: MilestoneKind
    let locked: Bool
    let hero: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var layers: Layers?

    var body: some View {
        GeometryReader { geometry in
            scene(in: geometry.size)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: kind) {
            let decoded = await Layers.load(kind, hero: hero)
            guard !Task.isCancelled else { return }
            layers = decoded
        }
    }

    private func scene(in size: CGSize) -> some View {
        let edge = min(size.width, size.height)
        let flying = kind == .month01
        let bearFrame = CGSize(width: size.width * (flying ? 0.90 : 0.87), height: size.height * (hero ? 0.80 : 0.68))
        return ZStack {
            MilestoneSurface(kind: kind, subdued: locked)
            if let sky = layers?.sky {
                raster(sky)
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .saturation(locked ? 0.52 : 1)
            }
            if let clouds = layers?.clouds {
                raster(clouds)
                    .scaledToFit()
                    .frame(width: size.width)
                    .frame(height: size.height, alignment: .bottom)
            }
            if let cloud = layers?.flankCloud {
                raster(cloud)
                    .scaledToFit()
                    .frame(width: edge * 0.52)
                    .opacity(0.84)
                    .position(x: size.width * 0.08, y: size.height * 0.70)
                raster(cloud)
                    .scaledToFit()
                    .frame(width: edge * 0.47)
                    .scaleEffect(x: -1, y: 1)
                    .opacity(0.75)
                    .position(x: size.width * 0.91, y: size.height * 0.65)
            }
            if let moon = layers?.moon {
                raster(moon)
                    .scaledToFit()
                    .frame(width: edge * 0.17, height: edge * 0.17)
                    .position(x: size.width * 0.17, y: size.height * (hero ? 0.28 : 0.18))
            }
            if let decoration = layers?.decoration {
                let bunting = kind == .month12
                raster(decoration)
                    .scaledToFit()
                    .frame(width: edge * (bunting ? 0.40 : 0.12), height: edge * 0.16)
                    .rotationEffect(.degrees(-9))
                    .position(x: size.width * (bunting ? 0.22 : 0.28), y: size.height * (bunting ? 0.08 : 0.12))
                raster(decoration)
                    .scaledToFit()
                    .frame(width: edge * (bunting ? 0.40 : 0.08), height: edge * 0.16)
                    .rotationEffect(.degrees(11))
                    .position(x: size.width * (bunting ? 0.78 : 0.86), y: size.height * (bunting ? 0.08 : 0.39))
                if hero, flying {
                    raster(decoration)
                        .scaledToFit()
                        .frame(width: edge * 0.055, height: edge * 0.055)
                        .position(x: size.width * 0.07, y: size.height * 0.39)
                }
            }
            Color.black.opacity(colorScheme == .dark ? 0.16 : 0)
            bear
                .frame(width: bearFrame.width, height: bearFrame.height)
                .position(x: size.width / 2, y: size.height * (hero ? 0.49 : 0.40))
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func raster(_ image: CGImage) -> Image {
        Image(decorative: image, scale: 1).resizable()
    }

    @ViewBuilder private var bear: some View {
        if let image = layers?.bear {
            if locked {
                AppDesign.Palette.accent.opacity(0.62)
                    .mask { raster(image).scaledToFit() }
            } else {
                raster(image).scaledToFit()
            }
        } else if layers != nil {
            MilestoneBear(kind: kind, silhouette: locked)
        }
    }

    private struct Layers: Sendable {
        let sky: CGImage?
        let clouds: CGImage?
        let bear: CGImage?
        let decoration: CGImage?
        let moon: CGImage?
        let flankCloud: CGImage?

        @concurrent
        static func load(_ kind: MilestoneKind, hero: Bool) async -> Self {
            let period = kind.rawValue
            let clouds = kind == .month03 || kind == .month04 ? "clouds-light" : "clouds"
            let decoration = switch kind {
            case .month02, .month05, .month09: "Shared/heart"
            case .month06: "Shared/balloon_lilac"
            case .month12: "month12/bunting"
            default: "Shared/star"
            }
            let peach = kind == .month01 && !hero
            let bearPath = kind == .month01 ? "Posters/month01-flight" : "Cards/Scenes/\(period)/postcard"
            let hasCloudFraming = kind == .week01 || kind == .month01
            return Self(
                sky: image("Posters/\(peach ? "month01-peach" : period)", maxPixelSize: 1200),
                clouds: image("Posters/\(clouds)", maxPixelSize: 960),
                bear: image(bearPath, maxPixelSize: 960),
                decoration: image("Cards/Scenes/\(decoration)", maxPixelSize: 384),
                moon: kind == .week01 || (kind == .month01 && hero)
                    ? image("Cards/Scenes/Shared/moon", maxPixelSize: 256) : nil,
                flankCloud: hasCloudFraming ? image("Cards/Scenes/Shared/cloud", maxPixelSize: 512) : nil
            )
        }

        private static func image(_ path: String, maxPixelSize: Int) -> CGImage? {
            guard !Task.isCancelled,
                  let url = Bundle.main.resourceURL?.appendingPathComponent("Milestones/\(path).webp"),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil)
            else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        }
    }
}

extension MilestoneKind {
    var ageTitle: String {
        switch self {
        case .week01: "1 неделя"
        case .month12: "1 год"
        default: displayTitle
        }
    }

    var displayTitle: String {
        switch self {
        case .week01: "Первая неделя"
        case .month01: "1 месяц"
        case .month02: "2 месяца"
        case .month03: "3 месяца"
        case .month04: "4 месяца"
        case .month05: "5 месяцев"
        case .month06: "6 месяцев"
        case .month07: "7 месяцев"
        case .month08: "8 месяцев"
        case .month09: "9 месяцев"
        case .month10: "10 месяцев"
        case .month11: "11 месяцев"
        case .month12: "Первый день рождения"
        }
    }
}

struct MilestoneSurface: View {
    let kind: MilestoneKind
    var subdued = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let night = colorScheme == .dark
        let strength = subdued ? 0.52 : 1.0
        ZStack {
            AppDesign.Palette.cardBackground
            LinearGradient(
                colors: [tint.opacity(strength * (night ? 0.22 : 1)), tint.opacity(strength * (night ? 0.06 : 0.38))],
                startPoint: .bottomTrailing, endPoint: .topLeading
            )
            RadialGradient(
                colors: [.white.opacity(strength * (night ? 0.10 : 0.65)), .clear],
                center: .init(x: 0.68, y: 0.34), startRadius: 0, endRadius: 175
            )
        }
        .accessibilityHidden(true)
    }

    private var tint: Color {
        // Milestones/Cards/themes.json: the printed postcard tints, blended into a semantic surface at night.
        let rgb: UInt32 = switch kind {
        case .week01: 0xEBE6FA
        case .month01: 0xFFEDE5
        case .month02: 0xFFDFE6
        case .month03: 0xFFF2D8
        case .month04: 0xFCE2D1
        case .month05: 0xE0F2ED
        case .month06: 0xFFDFEC
        case .month07: 0xD9F4EB
        case .month08: 0xE1E8FF
        case .month09: 0xFFDFF0
        case .month10: 0xFFE7D6
        case .month11: 0xE5F2D8
        case .month12: 0xFFE0EC
        }
        return Color(red: Double(rgb >> 16) / 255,
                     green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }
}

struct MilestoneBear: View {
    let kind: MilestoneKind
    var silhouette = false

    var body: some View {
        if silhouette {
            Color.secondary
                .mask { MilestoneArtView(kind: kind, role: .postcard) }
                .opacity(0.19)
                .accessibilityHidden(true)
        } else {
            MilestoneArtView(kind: kind, role: .postcard)
        }
    }
}

extension MilestoneWindow {
    func displayDate(_ date: Date) -> String {
        var format = Date.FormatStyle(date: .abbreviated, time: .omitted)
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .gmt

        return date.formatted(format)
    }
}
