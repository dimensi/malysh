import SwiftUI

struct HoldingGuideCatalogView: View {
    let baby: Baby
    private let state = HoldingGuideCatalogLoader.bundled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var gridFitsTwoColumns = true

    var body: some View {
        Group {
            switch state {
            case let .loaded(catalog):
                catalogBody(catalog)
            case let .unavailable(error):
                HoldingGuideUnavailableView(error: error)
            }
        }
        .navigationTitle("Справочник")
        .navigationBarTitleDisplayMode(.inline)
        .background(AppDesign.Palette.groupedBackground)
    }

    private func catalogBody(_ catalog: HoldingGuideCatalog) -> some View {
        let poses = HoldingGuidePresentation.availablePoses(
            in: catalog,
            isDebugBuild: HoldingGuideBuild.isDebugBuild
        )
        let sections = HoldingGuideGrouping.sections(poses: poses, baby: baby)
        return DiaryAdaptiveLayout(paneInset: AppDesign.Spacing.contentInset) { _ in
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    header(catalog)
                    generalSafetyLink
                    if sections.isEmpty {
                        Text("Материалы справочника пока недоступны.")
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                            .diaryCard(color: AppDesign.Palette.cardBackground)
                    } else {
                        ForEach(sections) { section in
                            poseSection(section)
                        }
                    }
                    footer(catalog)
                }
                .padding(AppDesign.Spacing.contentInset)
            }
            .onGeometryChange(for: Bool.self) { geometry in
                geometry.size.width - 2 * AppDesign.Spacing.contentInset
                    >= 2 * 150 + AppDesign.Spacing.group
            } action: { fits in
                gridFitsTwoColumns = fits
            }
        }
    }

    private func header(_ catalog: HoldingGuideCatalog) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            if catalog.review.publicationStatus == .expertReviewRequired {
                Text("Черновик")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, AppDesign.Spacing.cardContent)
                    .padding(.vertical, AppDesign.Spacing.related)
                    .background(AppDesign.Palette.sleep, in: Capsule())
                    .accessibilityIdentifier("holdingGuide.draft")
            }
            Text(catalog.title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(catalog.subtitle)
                .font(.title3)
                .foregroundStyle(AppDesign.Palette.secondaryText)
            Text(catalog.ageNotice)
                .font(AppDesign.Typography.detail)
                .foregroundStyle(AppDesign.Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var generalSafetyLink: some View {
        NavigationLink(value: ChildProfileView.Destination.holdingGuideSafety) {
            HStack(spacing: AppDesign.Spacing.row) {
                Image(systemName: "checkmark.shield")
                    .font(.title3)
                    .foregroundStyle(AppDesign.Palette.secondaryText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text("Общие правила безопасности")
                        .font(AppDesign.Typography.itemTitle)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Дыхание, сон и особая поддержка")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote)
                    .foregroundStyle(AppDesign.Palette.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .foregroundStyle(AppDesign.Palette.primaryText)
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.row)
            .contentShape(RoundedRectangle(cornerRadius: AppDesign.Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("holdingGuide.generalSafety")
    }

    private func poseSection(_ section: HoldingGuideSection) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text(section.kind.title)
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            if let explanation = section.kind.explanation {
                Text(explanation)
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(AppDesign.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: gridColumns, spacing: AppDesign.Spacing.group) {
                ForEach(section.poses) { pose in
                    poseCard(pose, showsAge: section.kind != .fromBirth)
                }
            }
        }
    }

    private var gridColumns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize || !gridFitsTwoColumns ? 1 : 2
        return Array(
            repeating: GridItem(.flexible(), spacing: AppDesign.Spacing.group, alignment: .top),
            count: count
        )
    }

    private func poseCard(_ pose: HoldingGuidePose, showsAge: Bool) -> some View {
        NavigationLink(value: ChildProfileView.Destination.holdingGuidePose(pose.id)) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                Image(pose.illustration.assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .background(
                        AppDesign.Palette.groupedBackground,
                        in: RoundedRectangle(cornerRadius: AppDesign.Metrics.brandMarkCornerRadius)
                    )
                    .accessibilityLabel(pose.illustration.altText)
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(pose.title)
                        .font(AppDesign.Typography.itemTitle)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(pose.subtitle)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if showsAge {
                        Text(pose.age.label)
                            .font(AppDesign.Typography.note)
                            .foregroundStyle(AppDesign.Palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .topLeading)
            .foregroundStyle(AppDesign.Palette.primaryText)
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.row)
            .contentShape(RoundedRectangle(cornerRadius: AppDesign.Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("holdingGuide.pose.\(pose.id)")
        .accessibilityElement(children: .combine)
        .accessibilityHint("Открывает подробности")
    }

    private func footer(_ catalog: HoldingGuideCatalog) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(catalog.scope)
            Text("Источники сверены \(HoldingGuideDateFormat.label(from: catalog.review.sourcesCheckedOn))")
            Text("Версия материалов \(catalog.contentVersion)")
            HoldingGuideDisclaimer()
        }
        .font(AppDesign.Typography.note)
        .foregroundStyle(AppDesign.Palette.secondaryText)
    }
}

struct HoldingGuideUnavailableView: View {
    let error: HoldingGuideCatalogError

    var body: some View {
        ContentUnavailableView(
            "Справочник недоступен",
            systemImage: "book.closed",
            description: Text(error.message)
        )
        .accessibilityIdentifier("holdingGuide.unavailable")
    }
}

struct HoldingGuideRouteUnavailableView: View {
    var body: some View {
        ContentUnavailableView(
            "Материал недоступен",
            systemImage: "lock",
            description: Text("Этот материал не входит в доступную версию справочника.")
        )
        .accessibilityIdentifier("holdingGuide.route.unavailable")
    }
}

struct HoldingGuideDetailView: View {
    let catalog: HoldingGuideCatalog
    let pose: HoldingGuidePose
    @ScaledMetric(relativeTo: .subheadline) private var stepMarkerSize = 28.0

    private var skills: [HoldingGuideSkill] {
        pose.age.skillIds.compactMap { catalog.skill(id: $0) }
    }

    private var generalRules: [HoldingGuideSafety] {
        [HoldingGuideGeneralSafetyID.airway, HoldingGuideGeneralSafetyID.sleep]
            .compactMap { catalog.generalSafetyRule(id: $0) }
    }

    var body: some View {
        DiaryAdaptiveLayout(paneInset: AppDesign.Spacing.contentInset) { isExpanded in
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    illustration
                    heading
                    if !skills.isEmpty {
                        skillsSection
                    }
                    whenToUseSection
                    stepsSection
                    safetySection
                    sourcesSection
                    HoldingGuideDisclaimer()
                }
                .frame(maxWidth: isExpanded ? 720 : .infinity, alignment: .leading)
                .padding(AppDesign.Spacing.contentInset)
            }
            .background(AppDesign.Palette.groupedBackground)
        }
        .navigationTitle(pose.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var illustration: some View {
        Image(pose.illustration.assetName)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity)
            .background(
                AppDesign.Palette.cardBackground,
                in: RoundedRectangle(cornerRadius: AppDesign.Radius.card)
            )
            .accessibilityLabel(pose.illustration.altText)
            .accessibilityIdentifier("holdingGuide.image")
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text(pose.title)
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text(pose.subtitle)
                .font(AppDesign.Typography.detail)
                .foregroundStyle(AppDesign.Palette.secondaryText)
            Label(pose.age.label, systemImage: "calendar")
                .font(AppDesign.Typography.detail)
                .foregroundStyle(AppDesign.Palette.secondaryText)
        }
    }

    private var skillsSection: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text("Навыки").font(.headline)
            Text("Поза подходит, когда ребёнок:")
                .font(AppDesign.Typography.detail)
                .foregroundStyle(AppDesign.Palette.secondaryText)
            ForEach(skills) { skill in
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(skill.title).font(AppDesign.Typography.itemTitle)
                    Text(skill.description)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    private var whenToUseSection: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text("Когда использовать").font(.headline)
            Text(pose.whenToUse)
                .font(AppDesign.Typography.detail)
                .fixedSize(horizontal: false, vertical: true)
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text("Шаги").font(.headline)
            ForEach(Array(pose.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: AppDesign.Spacing.row) {
                    Text("\(index + 1)")
                        .font(.subheadline.bold())
                        .monospacedDigit()
                        .frame(width: stepMarkerSize, height: stepMarkerSize)
                        .background(AppDesign.Palette.sleep, in: Circle())
                        .accessibilityHidden(true)
                    Text(step)
                        .font(AppDesign.Typography.detail)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Шаг \(index + 1). \(step)")
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    private var safetySection: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text("Безопасность").font(.headline)
            ForEach(Array(pose.safety.enumerated()), id: \.offset) { _, rule in
                safetyRow(rule)
            }
            if !generalRules.isEmpty {
                Divider()
                Text("Общие правила")
                    .font(AppDesign.Typography.itemTitle)
                ForEach(generalRules) { rule in
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text(rule.title).font(AppDesign.Typography.itemTitle)
                        Text(rule.text)
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(AppDesign.Palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    private func safetyRow(_ rule: String) -> some View {
        HStack(alignment: .top, spacing: AppDesign.Spacing.row) {
            Image(systemName: "exclamationmark.triangle")
                .font(AppDesign.Typography.detail)
                .foregroundStyle(AppDesign.Palette.secondaryText)
                .accessibilityHidden(true)
            Text(rule)
                .font(AppDesign.Typography.detail)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text("Источники").font(.headline)
            ForEach(Array(pose.sourceNotes.enumerated()), id: \.offset) { index, note in
                if let source = catalog.source(id: note.sourceId) {
                    HoldingGuideSourceLink(source: source, supports: note.supports)
                    if index < pose.sourceNotes.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.row)
    }
}

struct HoldingGuideDisclaimer: View {
    var body: some View {
        Text("Материалы носят справочный характер и не заменяют консультацию специалиста.")
            .font(.caption)
            .foregroundStyle(AppDesign.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("holdingGuide.disclaimer")
    }
}

struct HoldingGuideSourceLink: View {
    let source: HoldingGuideSource
    var supports: String?
    var showsURL = true

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(source.organization)
                .font(.caption)
                .foregroundStyle(AppDesign.Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let url = URL(string: source.url) {
                Link(destination: url) {
                    HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.related) {
                        Text(source.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppDesign.Palette.accent)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "arrow.up.right.square")
                            .font(.caption)
                            .foregroundStyle(AppDesign.Palette.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("holdingGuide.source.\(source.id)")
            } else {
                Text(source.title).font(.subheadline.weight(.semibold))
            }
            if showsURL {
                Text(source.url)
                    .font(.caption2)
                    .foregroundStyle(AppDesign.Palette.secondaryText)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Text("Сверено \(source.checkedOnLabel)")
                .font(.caption2)
                .foregroundStyle(AppDesign.Palette.secondaryText)
            if let supports {
                Text(supports)
                    .font(.caption)
                    .foregroundStyle(AppDesign.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct HoldingGuideSafetyView: View {
    let catalog: HoldingGuideCatalog

    var body: some View {
        DiaryAdaptiveLayout(paneInset: AppDesign.Spacing.contentInset) { isExpanded in
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    Text("Правила относятся ко всем позам справочника.")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                    ForEach(catalog.generalSafety) { rule in
                        safetyCard(rule)
                    }
                    HoldingGuideDisclaimer()
                }
                .frame(maxWidth: isExpanded ? 720 : .infinity, alignment: .leading)
                .padding(AppDesign.Spacing.contentInset)
            }
            .background(AppDesign.Palette.groupedBackground)
        }
        .navigationTitle("Безопасность")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func safetyCard(_ rule: HoldingGuideSafety) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text(rule.title).font(.headline)
            Text(rule.text)
                .font(AppDesign.Typography.detail)
                .fixedSize(horizontal: false, vertical: true)
            if !rule.sourceIds.isEmpty {
                Divider()
                Text("Источники")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppDesign.Palette.secondaryText)
                ForEach(Array(rule.sourceIds.enumerated()), id: \.offset) { index, sourceID in
                    if let source = catalog.source(id: sourceID) {
                        HoldingGuideSourceLink(source: source, showsURL: false)
                        if index < rule.sourceIds.count - 1 {
                            Divider()
                        }
                    }
                }
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
        .accessibilityElement(children: .contain)
    }
}
