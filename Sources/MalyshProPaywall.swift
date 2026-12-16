import StoreKit
import SwiftUI

@MainActor
struct MalyshProPaywall: View {
    let pro: MalyshPro
    var isPresentedModally = false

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
        ScrollView {
            VStack(spacing: AppDesign.Spacing.section) {
                VStack(spacing: AppDesign.Spacing.row) {
                    Image("ProDiary")
                        .resizable()
                        .aspectRatio(3.0 / 2.0, contentMode: .fit)
                        .frame(maxWidth: 360)
                        .accessibilityHidden(true)

                    Text("Малыш Про")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                }

                VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                    Label("Отчёт за нужный период", systemImage: "calendar")
                    Label("Отправка на свой HTTPS-сервер через «Команды»", systemImage: "clock")
                    Label("Действия ухода и сводки через Siri и «Команды»", systemImage: "waveform")
                    Label("Здоровье: прививки, осмотры и визиты", systemImage: "heart.text.square")
                }
                .font(AppDesign.Typography.itemTitle)
                .multilineTextAlignment(.leading)

                if pro.access == .checking {
                    ProgressView("Проверяем доступ…")
                } else if pro.isSimulatingLocked {
                    #if DEBUG
                        if MalyshPro.showsDebugPicker {
                            VStack(spacing: AppDesign.Spacing.group) {
                                primaryButton("Открыть для теста") {
                                    pro.setDebugMode(.unlocked)
                                }

                                Text("Тестовый режим. Деньги не спишутся.")
                                Text("Чтобы вернуть блокировку: «Настройки» → «Тестирование» → «Без покупки».")
                            }
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                        }
                    #endif
                } else if !pro.access.allowsAutomation {
                    purchaseOptions
                }

                Text("Полный экспорт дневника, импорт и PDF остаются бесплатными.")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)
            .padding(AppDesign.Spacing.contentInset)
            .frame(maxWidth: .infinity)
        }
        .background(AppDesign.Palette.groupedBackground)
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

    private func primaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
        }
        .buttonStyle(.borderedProminent)
        .tint(AppDesign.Palette.accent)
        .foregroundStyle(AppDesign.Palette.onAccent)
        .disabled(busy)
    }

    private var purchaseOptions: some View {
        VStack(spacing: AppDesign.Spacing.row) {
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
                primaryButton(purchaseTitle) {
                    action = .purchase(storefrontID: storefrontID)
                }
                .accessibilityIdentifier("diary.pro.buy")
            } else if pro.productState == .unavailable {
                Text("Не удалось загрузить покупку из App Store.")
                    .foregroundStyle(.secondary)
                primaryButton("Попробовать снова") { action = .reload }
            } else {
                ProgressView("Загружаем цену…")
            }
            Text("Разовая покупка, без подписки.")
                .font(AppDesign.Typography.detail)
                .foregroundStyle(.secondary)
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
                    Image("ProSchedule")
                        .resizable()
                        .aspectRatio(3.0 / 2.0, contentMode: .fit)
                        .frame(maxWidth: 300)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)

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
                            instructions: [
                                "В «Малыше» откройте **Настройки → Расширенный экспорт**.",
                                "Укажите адрес своего **HTTPS-сервера**. Настройки сохраняются автоматически.",
                                "Нажмите **«Проверить соединение»**.",
                                "Включите **«Автоэкспорт»**.",
                            ]
                        )
                        step(
                            "2. Создайте команду", symbol: "square.stack",
                            instructions: [
                                "В приложении «Команды» создайте команду и добавьте **«Отправить дневник на сервер»**.",
                                "При настройке команды выберите **«Дневник»** из списка. Переменная не нужна.",
                                "Обязательно укажите **«Период»** заранее: например, **«Вчера»**.",
                                "Чтобы отправить все записи, выберите **«Весь дневник»**.",
                            ]
                        )
                        step(
                            "3. Задайте расписание", symbol: "clock",
                            instructions: [
                                "В «Командах» создайте автоматизацию **«Время суток»** и укажите время.",
                                "Выберите **«Запускать немедленно»** и укажите созданную команду.",
                                "Если нужно отправлять дневник несколько раз в день, добавьте отдельные автоматизации.",
                            ]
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

    private func step(_ title: LocalizedStringKey, symbol: String, instructions: [LocalizedStringKey]) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.group))
            : AnyLayout(HStackLayout(alignment: .top, spacing: AppDesign.Spacing.row))

        return layout {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(AppDesign.Palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                Text(title)
                    .font(AppDesign.Typography.itemTitle)
                    .accessibilityAddTraits(.isHeader)
                ForEach(instructions.indices, id: \.self) { index in
                    Text(instructions[index])
                        .font(AppDesign.Typography.detail)
                }
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }
}
