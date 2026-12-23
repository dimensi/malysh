import SwiftUI

struct HealthOnboardingView: View {
    let unlocked: Bool
    let onFinish: () -> Void
    let onClose: () -> Void

    private let contentMaxWidth: CGFloat = 520

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var page = 0
    @State private var ageExpanded = true
    @State private var pediatricianCompleted = false
    @State private var surgeonCompleted = true
    @State private var ultrasoundCompleted = false
    @State private var reminderEnabled = true
    @State private var resultExpanded = false

    private var animation: Animation? {
        reduceMotion ? nil : AppDesign.Motion.state
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header
                    .padding(.top, max(AppDesign.Spacing.group, 24 - geometry.safeAreaInsets.top))

                TabView(selection: $page) {
                    previewPage(
                        String(localized: "Всё по возрасту"),
                        description: String(
                            localized: "Смотрите, какие осмотры, обследования и прививки предстоят, и отмечайте выполненные."
                        )
                    ) {
                        checklist
                    }
                    .tag(0)

                    previewPage(
                        String(localized: "Визиты и напоминания"),
                        description: String(
                            localized: "Записывайте время приёма и ставьте напоминание, чтобы не забыть о визите."
                        )
                    ) {
                        visit
                    }
                    .tag(1)

                    previewPage(
                        String(localized: "История под рукой"),
                        description: String(
                            localized: "Храните результаты осмотров, обследований и прививок в одном месте."
                        )
                    ) {
                        history
                    }
                    .tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                pageIndicator
                footer
                    .padding(.bottom, max(AppDesign.Spacing.group, 20 - geometry.safeAreaInsets.bottom))
            }
        }
        .background(AppDesign.Palette.groupedBackground.ignoresSafeArea())
    }

    private var header: some View {
        HStack {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: AppDesign.Metrics.minimumTouch, height: AppDesign.Metrics.minimumTouch)
                    .background(AppDesign.Palette.cardBackground, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Закрыть")
            .accessibilityIdentifier("health.intro.close")

            Spacer(minLength: AppDesign.Spacing.group)

            Button(action: onFinish) {
                Text("Пропустить")
                    .foregroundStyle(AppDesign.Palette.accent)
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
            }
            .accessibilityIdentifier("health.intro.skip")
            .opacity(page == 2 ? 0 : 1)
            .disabled(page == 2)
            .accessibilityHidden(page == 2)
        }
        .padding(.horizontal, AppDesign.Spacing.contentInset)
        .frame(maxWidth: contentMaxWidth)
    }

    private var pageIndicator: some View {
        HStack(spacing: AppDesign.Spacing.group) {
            ForEach(0 ..< 3) { index in
                Circle()
                    .fill(index == page ? AppDesign.Palette.accent : AppDesign.Palette.secondaryText.opacity(0.4))
                    .frame(width: 8, height: 8)
            }
        }
        .padding(.vertical, AppDesign.Spacing.row)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Страница")
        .accessibilityValue(String(localized: "\(page + 1) из 3"))
        .accessibilityAdjustableAction { direction in
            withAnimation(animation) {
                switch direction {
                case .increment: page = min(page + 1, 2)
                case .decrement: page = max(page - 1, 0)
                @unknown default: break
                }
            }
        }
    }

    private var footer: some View {
        Button {
            if page == 2 {
                onFinish()
            } else {
                withAnimation(animation) { page += 1 }
            }
        } label: {
            Text(footerTitle)
                .font(AppDesign.Typography.itemTitle)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
        }
        .buttonStyle(.borderedProminent)
        .tint(AppDesign.Palette.accent)
        .foregroundStyle(AppDesign.Palette.onAccent)
        .accessibilityIdentifier(page == 2 ? "health.intro.finish" : "health.intro.next")
        .padding(.horizontal, AppDesign.Spacing.contentInset)
        .padding(.top, AppDesign.Spacing.group)
        .frame(maxWidth: contentMaxWidth)
    }

    private var footerTitle: LocalizedStringKey {
        guard page == 2 else { return "Продолжить" }

        return unlocked ? "Открыть Здоровье" : "Открыть с Малыш Про"
    }

    private func previewPage(_ title: String, description: String, @ViewBuilder preview: () -> some View) -> some View {
        ScrollView {
            let cardInset = dynamicTypeSize.isAccessibilitySize ? AppDesign.Spacing.row : AppDesign.Spacing.contentInset

            VStack(spacing: AppDesign.Spacing.section) {
                VStack(spacing: AppDesign.Spacing.group) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(description)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)

                preview()
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .diaryCard(color: AppDesign.Palette.cardBackground, inset: cardInset)
            }
            .padding(.horizontal, AppDesign.Spacing.contentInset)
            .frame(maxWidth: contentMaxWidth)
            .padding(.top, dynamicTypeSize.isAccessibilitySize ? AppDesign.Spacing.group : AppDesign.Spacing.section)
            .padding(.bottom, AppDesign.Spacing.group)
            .frame(maxWidth: .infinity)
        }
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Button {
                withAnimation(animation) { ageExpanded.toggle() }
            } label: {
                disclosureRow(expanded: ageExpanded) {
                    Label("1 месяц", systemImage: "calendar")
                        .font(AppDesign.Typography.itemTitle)
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(ageExpanded ? "Развёрнуто" : "Свёрнуто")
            .accessibilityIdentifier("health.intro.age")

            if ageExpanded {
                Divider()

                checklistRow("Педиатр", completed: $pediatricianCompleted)
                    .accessibilityIdentifier("health.intro.mark")

                Divider()

                checklistRow("Детский хирург", completed: $surgeonCompleted)

                Divider()

                checklistRow("УЗИ тазобедренных суставов", completed: $ultrasoundCompleted)
            }
        }
    }

    private func checklistRow(_ title: LocalizedStringKey, completed: Binding<Bool>) -> some View {
        let isCompleted = completed.wrappedValue

        return Button {
            completed.wrappedValue.toggle()
        } label: {
            HStack(spacing: AppDesign.Spacing.row) {
                Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isCompleted ? AppDesign.Palette.diaperInk : AppDesign.Palette.secondaryText)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .animation(animation, value: isCompleted)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.body)
            }
            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isCompleted ? "Выполнено" : "Не выполнено")
    }

    private var visit: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            HealthHomeRow(
                title: String(localized: "Приём у педиатра"),
                detail: String(localized: "15 мая, 10:30"),
                icon: .visit
            )

            Divider()

            Toggle("Напомнить за час", isOn: $reminderEnabled)
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .accessibilityIdentifier("health.intro.reminder")

            if reminderEnabled {
                NotificationPreview(
                    title: String(localized: "Напоминание"),
                    message: String(localized: "Откройте приложение, чтобы посмотреть подробности."),
                    time: String(localized: "9:30")
                )
                .transition(.opacity)
            }
        }
        .animation(animation, value: reminderEnabled)
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Button {
                withAnimation(animation) { resultExpanded.toggle() }
            } label: {
                disclosureRow(expanded: resultExpanded) {
                    HealthHomeRow(
                        title: String(localized: "Осмотр педиатра"),
                        detail: String(localized: "15 мая · Осмотр пройден"),
                        icon: .kind(.doctor)
                    )
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(resultExpanded ? "Развёрнуто" : "Свёрнуто")
            .accessibilityIdentifier("health.intro.result")

            if resultExpanded {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text("Итог осмотра")
                        .font(AppDesign.Typography.itemTitle)
                    Text("Измерили рост и вес. Следующий осмотр — в 2 месяца.")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .diaryCard(color: AppDesign.Palette.groupedBackground, inset: AppDesign.Spacing.row)
            }

            Divider()

            HealthHomeRow(
                title: String(localized: "УЗИ тазобедренных суставов"),
                detail: String(localized: "17 мая · Заключение"),
                icon: .kind(.exam)
            )

            Divider()

            HealthHomeRow(
                title: String(localized: "Вакцинация против гепатита B"),
                detail: String(localized: "20 мая · 2-я доза"),
                icon: .kind(.vaccine)
            )
        }
    }

    private func disclosureRow(expanded: Bool, @ViewBuilder label: () -> some View) -> some View {
        HStack(spacing: AppDesign.Spacing.group) {
            label()
            Spacer(minLength: 0)
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: AppDesign.Metrics.minimumTouch)
        .contentShape(Rectangle())
    }
}
