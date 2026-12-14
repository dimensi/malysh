import StoreKit
import SwiftUI

@MainActor
struct MalyshProPaywall: View {
    let pro: MalyshPro
    @Environment(\.dismiss) private var dismiss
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
        Form {
            Section {
                Label("Автоэкспорт дневника", systemImage: "arrow.up.circle")
                    .font(.headline)
                Text(
                    "Настройте отправку компактного JSON на свой HTTPS-сервер. Вы выбираете дневник, период и получателя."
                )
                Label("Журнал отправок с повтором за те же даты", systemImage: "clock.arrow.circlepath")
                Label("Запуск по расписанию через «Команды» iOS", systemImage: "shortcuts")
                Text("Разовая покупка. Без подписки.").font(.headline)
                Text("Ручной экспорт JSON и PDF остаётся бесплатным.")
                    .foregroundStyle(.secondary)
            }
            if pro.access == .checking {
                ProgressView("Проверяем доступ…")
            } else if pro.access == .regional {
                Text("В вашем регионе автовыгрузка доступна без покупки.")
            } else if !pro.access.allowsAutomation {
                Section {
                    if pro.access == .revoked {
                        Text("Доступ по прошлой покупке больше не действует.")
                    }
                    if let product = pro.product, let storefrontID = pro.productStorefrontID,
                       pro.productState == .available
                    {
                        Text(product.displayName)
                            .font(.headline)
                        Text(product.description)
                        if pro.purchaseState == .pending {
                            Button("Отправить новый запрос за \(product.displayPrice)") {
                                self.action = .purchase(storefrontID: storefrontID)
                            }
                            .buttonStyle(.bordered)
                            .disabled(busy)
                            .accessibilityIdentifier("diary.pro.buy")
                        } else {
                            Button("Купить за \(product.displayPrice)") {
                                self.action = .purchase(storefrontID: storefrontID)
                            }
                            .disabled(busy)
                            .accessibilityIdentifier("diary.pro.buy")
                        }
                    } else if pro.productState == .unavailable {
                        Text("Не удалось загрузить покупку из App Store.")
                        Button("Попробовать снова") { self.action = .reload }
                            .disabled(busy)
                    } else {
                        ProgressView("Загружаем цену…")
                    }
                    Button("Восстановить покупку") { self.action = .restore }
                        .disabled(busy)
                        .accessibilityIdentifier("diary.pro.restore")
                    purchaseStatus
                    if let restoreError = pro.restoreError {
                        Text(restoreError).foregroundStyle(AppDesign.Palette.error)
                    }
                }
            }
            Button("Продолжить бесплатно") { dismiss() }
                .accessibilityIdentifier("diary.pro.close")
        }
        .navigationTitle("Малыш Про")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Закрыть", systemImage: "xmark") { dismiss() }
                    .accessibilityIdentifier("diary.pro.dismiss")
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
