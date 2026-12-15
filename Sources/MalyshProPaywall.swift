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
                            Text("Автоэкспорт дневника")
                        } else {
                            Label("Автоэкспорт дневника", systemImage: "arrow.up.circle")
                        }
                    }
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    Text("Отправляйте отчёты по расписанию на свой HTTPS-сервер.")
                }
                .diaryCard(color: AppDesign.Palette.cardBackground)

                if pro.access == .checking {
                    ProgressView("Проверяем доступ…")
                } else if pro.access == .regional {
                    Text("В вашем регионе автоэкспорт доступен без покупки.")
                } else if !pro.access.allowsAutomation {
                    purchaseOptions
                }

                VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                    Text("Ручной экспорт JSON и PDF бесплатен.")
                    Text("Расписание — в «Командах», повтор отправки — в журнале.")
                }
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
        .task { await pro.loadProduct() }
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
                let purchaseTitle: LocalizedStringKey = pro.purchaseState == .pending
                    ? "Отправить новый запрос за \(product.displayPrice)"
                    : "Купить за \(product.displayPrice)"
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
