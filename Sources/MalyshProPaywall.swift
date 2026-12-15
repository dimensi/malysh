import StoreKit
import SwiftUI

@MainActor
struct MalyshProPaywall: View {
    let pro: MalyshPro
    var isPresentedModally = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var action: Action?

    private enum Action: Equatable {
        case purchase(storefrontID: String)
        case restore, reload
    }

    private var busy: Bool {
        action != nil || pro.purchaseState == .purchasing || pro.purchaseState == .restoring
    }

    var body: some View {
        let action = action
        ScrollView {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                    Group {
                        if dynamicTypeSize.isAccessibilitySize {
                            Text("Расширенный экспорт")
                        } else {
                            Label("Расширенный экспорт", systemImage: "arrow.up.circle")
                        }
                    }
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    Text("Сохраняйте отчёты за выбранный период и отправляйте их по расписанию через «Команды».")
                    Text("Свой HTTPS-сервер нужен только для отправки.")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
                .diaryCard(color: AppDesign.Palette.cardBackground)

                if pro.access == .checking {
                    ProgressView("Проверяем доступ…")
                } else if pro.isSimulatingLocked {
                    #if DEBUG
                        if MalyshPro.showsDebugPicker {
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                                Button {
                                    pro.setDebugMode(.unlocked)
                                } label: {
                                    Text("Открыть для теста")
                                        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AppDesign.Palette.accent)
                                .foregroundStyle(AppDesign.Palette.onAccent)

                                Text("Тестовый режим. Деньги не спишутся.")
                                Text("Чтобы вернуть блокировку: «Настройки» → «Тестирование» → «Без покупки».")
                                    .font(AppDesign.Typography.detail)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    #endif
                } else if !pro.access.allowsAutomation {
                    purchaseOptions
                }

                Text("Полный экспорт дневника, импорт и PDF остаются бесплатными.")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
            .padding(AppDesign.Spacing.contentInset)
        }
        .background(AppDesign.Palette.groupedBackground)
        .navigationTitle("Малыш Про")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isPresentedModally {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("diary.pro.dismiss")
                }
            }
        }
        .task(id: pro.isSimulatingLocked) {
            if !pro.isSimulatingLocked {
                await pro.loadProduct()
            }
        }
        .task(id: action) {
            guard let action else { return }
            defer { self.action = nil }
            switch action {
            case let .purchase(storefrontID): await pro.purchase(expectedStorefrontID: storefrontID)
            case .restore: await pro.restore()
            case .reload: await pro.loadProduct()
            }
        }
    }

    private var purchaseOptions: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            if pro.access == .revoked {
                Text("Доступ по прошлой покупке больше не действует.")
            }
            if let product = pro.product, let storefrontID = pro.productStorefrontID,
               pro.productState == .available
            {
                let purchaseTitle: LocalizedStringKey = if pro.purchaseState == .pending {
                    product.price == 0 ? "Отправить новый запрос" : "Отправить новый запрос за \(product.displayPrice)"
                } else if product.price == 0 {
                    "Получить бесплатно"
                } else {
                    "Купить за \(product.displayPrice)"
                }
                VStack(spacing: AppDesign.Spacing.group) {
                    Button {
                        action = .purchase(storefrontID: storefrontID)
                    } label: {
                        Text(purchaseTitle)
                            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppDesign.Palette.accent)
                    .foregroundStyle(AppDesign.Palette.onAccent)
                    .disabled(busy)
                    .accessibilityIdentifier("diary.pro.buy")

                    Text("Разовая покупка, без подписки.")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
            } else if pro.productState == .unavailable {
                Text("Не удалось загрузить покупку из App Store.")
                Button("Попробовать снова") { action = .reload }
                    .controlSize(.large)
                    .disabled(busy)
            } else {
                ProgressView("Загружаем цену…")
            }
            purchaseStatus
            Button {
                action = .restore
            } label: {
                Text("Восстановить покупку")
                    .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
            }
            .disabled(busy)
            .accessibilityIdentifier("diary.pro.restore")
            if let restoreError = pro.restoreError {
                Text(restoreError).foregroundStyle(AppDesign.Palette.error)
            }
        }
    }

    @ViewBuilder private var purchaseStatus: some View {
        switch pro.purchaseState {
        case .idle: EmptyView()
        case .purchasing: ProgressView("Подтверждаем покупку…")
        case .restoring: ProgressView("Восстанавливаем покупку…")
        case .pending: Text("Запрос на покупку отправлен. Доступ появится после подтверждения.")
        case .cancelled: Text("Операция отменена.")
        case .nothingToRestore: Text("Нет покупок для восстановления.")
        case let .failed(message): Text(message).foregroundStyle(AppDesign.Palette.error)
        }
    }
}

struct DiaryAutomationGuide: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                        Text("Отправка по расписанию")
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text("Настройте отправку дневника за три шага.")
                            .foregroundStyle(.secondary)
                    }
                    VStack(spacing: AppDesign.Spacing.row) {
                        step(
                            "1. Подключите свой сервер", symbol: "server.rack",
                            detail: """
                            Укажите адрес своего HTTPS-сервера, выполните тест отправки и подтвердите согласие на передачу данных.
                            """
                        )
                        step(
                            "2. Создайте команду", symbol: "square.stack",
                            detail: """
                            В приложении «Команды» создайте команду и добавьте действие «Отправить дневник на сервер». \
                            Выберите профиль и период «Вчера».
                            """
                        )
                        step(
                            "3. Задайте расписание", symbol: "clock",
                            detail: """
                            Создайте автоматизацию «Время суток» и задайте расписание, например ежедневно в 08:00. \
                            Выберите «Запускать немедленно» и укажите созданную команду. \
                            Расписание задаётся в iOS; без него отправка сама не запускается.
                            """
                        )
                    }
                }
                .padding(AppDesign.Spacing.contentInset)
            }
            .background(AppDesign.Palette.groupedBackground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }

    private func step(_ title: LocalizedStringKey, symbol: String, detail: LocalizedStringKey) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.group))
            : AnyLayout(HStackLayout(alignment: .top, spacing: AppDesign.Spacing.row))

        return layout {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(AppDesign.Palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(title)
                    .font(AppDesign.Typography.itemTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }
}
