import StoreKit
import SwiftUI

@MainActor
struct AppReviewDebugView: View {
    let store: AppStore
    @Environment(\.requestReview) private var requestReview

    private var environmentBinding: Binding<AppReviewEnvironment> {
        Binding(
            get: { store.appReview.environment },
            set: { store.appReview.setDebugEnvironment($0) }
        )
    }

    private var blockReasons: [AppReviewBlockReason] {
        store.appReview.blockReasons(
            now: Date(),
            isAppActive: store.appReview.isAppActive,
            hasActiveTimers: !store.activeEvents.isEmpty,
            hasSystemPresentation: AppReviewPresentation.hasOpenSystemPresentation()
        )
    }

    var body: some View {
        Form {
            Section {
                Picker("Среда", selection: environmentBinding) {
                    Text("Debug").tag(AppReviewEnvironment.debug)
                    Text("App Store").tag(AppReviewEnvironment.appStore)
                    Text("TestFlight").tag(AppReviewEnvironment.testFlight)
                }
                .accessibilityIdentifier("review.debug.environment")
            } header: {
                Text("Среда")
            } footer: {
                Text(environmentDescription)
                if store.appReview.isTestFlightDistribution {
                    Text(
                        """
                        Это TestFlight-сборка: системное окно оценки Apple здесь не показывает. Переключите среду на App \
                        Store, чтобы проверить логику и интерфейс.
                        """
                    )
                }
            }

            Section("Локальное состояние") {
                LabeledContent("Первый запуск", value: dateLabel(store.appReview.firstLaunchDate))
                LabeledContent(
                    "Создано записей",
                    value: String(
                        localized: "\(store.appReview.createdEntryCount) из \(AppReview.minimumCreatedEntries)"
                    )
                )
                LabeledContent("Последняя попытка", value: dateLabel(store.appReview.lastAttemptDate))
                LabeledContent("Версия последней попытки", value: store.appReview.lastAttemptVersion ?? "—")
                LabeledContent(
                    "Текущая маркетинговая версия",
                    value: store.appReview.currentMarketingVersion ?? "—"
                )
            }

            Section("Автоматический запрос") {
                if blockReasons.isEmpty {
                    Label("Условия выполнены", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("review.debug.eligible")
                } else {
                    ForEach(blockReasons, id: \.self) { reason in
                        Label(reason.message, systemImage: "xmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }
                if store.appReview.scheduledRequestID != nil {
                    Text("Запрос запланирован и будет проверен через 2–3 секунды.")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button {
                    if store.appReview.recordForcedAttempt(at: Date()) {
                        requestReview()
                    }
                } label: {
                    Label("Вызвать системное окно оценки", systemImage: "star.bubble")
                }
                .disabled(store.appReview.environment == .testFlight)
                .accessibilityIdentifier("review.debug.force")
                Button(role: .destructive) {
                    store.appReview.resetForDebug()
                } label: {
                    Label("Сбросить локальное состояние", systemImage: "arrow.counterclockwise")
                }
                .disabled(store.appReview.environment == .testFlight)
                .accessibilityIdentifier("review.debug.reset")
            } footer: {
                Text(
                    """
                    Принудительный вызов записывает попытку текущей версии. После сброса первый запуск считается \
                    сегодняшним днём, а счётчик записей — нулевым.
                    """
                )
            }
        }
        .navigationTitle("Оценка приложения")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var environmentDescription: String {
        switch store.appReview.environment {
        case .debug:
            String(localized: "Debug: механизм работает как в App Store.")
        case .appStore:
            String(localized: "App Store: автоматический запрос и ручной пункт настроек включены.")
        case .testFlight:
            String(
                localized: "TestFlight: requestReview не вызывается, пункт «Оценить приложение» скрыт, состояние не изменяется."
            )
        }
    }

    private func dateLabel(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
