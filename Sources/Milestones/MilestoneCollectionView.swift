import SwiftUI

@MainActor struct MilestoneCollectionView: View {
    let store: AppStore
    let babyID: UUID
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        DiaryRootScroll {
            if let baby = store.baby, baby.id == babyID, baby.birthDateConfirmed, store.canOpenMilestones(for: babyID) {
                let windows = MilestoneCalendar.windows(for: baby)
                let snapshots = store.milestones.filter { $0.id.babyID == babyID }
                let today = CivilDay(date: .now)
                Text("Первый год · \(snapshots.count) из \(MilestoneKind.allCases.count)")
                    .font(.headline)
                    .accessibilityIdentifier("milestone.collection.progress")
                LazyVGrid(columns: columns, alignment: .leading, spacing: AppDesign.Spacing.row) {
                    ForEach(windows) { window in
                        let snapshot = snapshots.first { $0.id == window.id }
                        if snapshot != nil {
                            NavigationLink(value: ChildProfileView.Destination.milestone(window.id)) {
                                tile(window, status: "Получено", received: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("milestone.collection.\(window.id.kind.rawValue)")
                        } else {
                            let end = window.period.endDayExclusive
                            let future = (end.year, end.month, end.day) > (today.year, today.month, today.day)
                            tile(window, status: future ? "Впереди" : "Нет итогов", received: false)
                                .accessibilityIdentifier("milestone.collection.\(window.id.kind.rawValue)")
                        }
                    }
                }
            } else {
                ContentUnavailableView("Достижения недоступны", systemImage: "calendar")
            }
        }
        .navigationTitle("Достижения")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var columns: [GridItem] {
        if dynamicTypeSize >= .xxLarge {
            [GridItem(.flexible(), alignment: .topLeading)]
        } else {
            [GridItem(.adaptive(minimum: 155), spacing: AppDesign.Spacing.row, alignment: .topLeading)]
        }
    }

    private func tile(_ window: MilestoneWindow, status: LocalizedStringKey, received: Bool) -> some View {
        let kind = window.id.kind
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            MilestoneArtView(kind: kind, role: .thumbnail)
                .frame(width: 80, height: 80)
                .background(AppDesign.Palette.groupedBackground)
                .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
                .saturation(received ? 1 : 0.35)
                .opacity(received ? 1 : 0.55)
            Text(kind.displayTitle)
                .font(.headline)
                .foregroundStyle(AppDesign.Palette.primaryText)
            if kind == .month12 {
                Text("1 год")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(AppDesign.Palette.primaryText)
            }
            Text(window.displayDate(window.period.endExclusive))
                .font(AppDesign.Typography.detail)
                .foregroundStyle(AppDesign.Palette.primaryText)
            Text(status)
                .font(AppDesign.Typography.note)
                .foregroundStyle(AppDesign.Palette.primaryText)
        }
        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
        .diaryCard(color: kind == .month12 && received ? AppDesign.Palette.feeding : AppDesign.Palette
            .cardBackground)
        .contentShape(RoundedRectangle(cornerRadius: AppDesign.Radius.card))
        .accessibilityElement(children: .combine)
    }
}

extension MilestoneKind {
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

extension MilestoneWindow {
    func displayDate(_ date: Date) -> String {
        var format = Date.FormatStyle(date: .abbreviated, time: .omitted)
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .gmt

        return date.formatted(format)
    }
}
