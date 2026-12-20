import SwiftUI

@MainActor struct MilestoneCollectionView: View {
    let store: AppStore
    let babyID: UUID
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
                .frame(maxWidth: .infinity)
            } else {
                ContentUnavailableView("Достижения недоступны", systemImage: "calendar")
            }
        }
        .navigationTitle("Достижения")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func progress(windows: [MilestoneWindow], received: Set<MilestoneID>) -> some View {
        let latest = windows.last { received.contains($0.id) }
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text("Первый год").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("Открыто \(received.count) из \(MilestoneKind.allCases.count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("milestone.collection.progress")
            HStack(spacing: AppDesign.Spacing.related) {
                ForEach(windows) { window in
                    let isOpen = received.contains(window.id)
                    VStack(spacing: AppDesign.Spacing.related) {
                        if !dynamicTypeSize.isAccessibilitySize {
                            Image(systemName: window.id.kind.milestoneSymbol)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(isOpen ? AppDesign.Palette.accent : AppDesign.Palette.secondaryText)
                        }
                        Capsule()
                            .fill(isOpen ? AppDesign.Palette.accent : Color.secondary.opacity(0.2))
                            .frame(height: 4)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
            if let latest {
                NavigationLink(value: ChildProfileView.Destination.milestone(latest.id)) {
                    Label("Последнее достижение", systemImage: "arrow.right.circle")
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppDesign.Spacing.contentInset)
        .background {
            MilestoneSurface(kind: latest?.id.kind ?? .week01)
        }
        .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
    }

    private var columns: [GridItem] {
        if dynamicTypeSize >= .xxLarge {
            [GridItem(.flexible(), alignment: .topLeading)]
        } else {
            [GridItem(.adaptive(minimum: 155, maximum: 320), spacing: AppDesign.Spacing.row, alignment: .topLeading)]
        }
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
                tile(window, status: future ? "Впереди" : "Нет итогов", received: false, upcoming: future)
            }
        }
        .accessibilityIdentifier("milestone.collection.\(window.id.kind.rawValue)")
    }

    private func tile(
        _ window: MilestoneWindow, status: LocalizedStringKey, received: Bool, upcoming: Bool = false
    ) -> some View {
        let kind = window.id.kind
        let layout = kind == .month12 && !dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(spacing: AppDesign.Spacing.row))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.group))
        return layout {
            tileCaption(window, upcoming: upcoming)
                .padding([.top, .horizontal], AppDesign.Spacing.actionInset)
            MilestoneBear(kind: kind, silhouette: !received)
                .frame(height: kind == .month12 ? 220 : 144)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(AppDesign.Palette.primaryText)
        .background { MilestoneSurface(kind: kind, subdued: !received) }
        .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
        .contentShape(.rect(cornerRadius: AppDesign.Radius.card))
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(status))
    }

    private func tileCaption(_ window: MilestoneWindow, upcoming: Bool) -> some View {
        let kind = window.id.kind
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            if let occasion = kind.occasion {
                Text(occasion)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(kind.ageTitle)
                .font(.system(kind == .month12 ? .largeTitle : .title2, design: .rounded, weight: .heavy))
            HStack(spacing: AppDesign.Spacing.related) {
                Text(window.displayDate(window.period.endExclusive))
                    .font(.caption)
                if upcoming {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    var occasion: String? {
        switch self {
        case .week01: "Первая веха"
        case .month06: "Полгода"
        case .month12: displayTitle
        default: nil
        }
    }

    var milestoneSymbol: String {
        switch self {
        case .week01: "moon.stars.fill"
        case .month06: "heart.fill"
        case .month12: "crown.fill"
        default: "star.fill"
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
