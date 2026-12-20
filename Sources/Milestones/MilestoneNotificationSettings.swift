import SwiftUI
import UserNotifications

@MainActor
struct MilestoneNotificationSettings: View {
    let store: AppStore
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorization: UNAuthorizationStatus?
    @State private var requestingAuthorization = false

    var body: some View {
        Toggle("Напоминать о достижениях", isOn: Binding(
            get: { store.milestoneNotificationsEnabled },
            set: store.setMilestoneNotificationsEnabled
        ))
        .accessibilityIdentifier("settings.milestones.notifications")
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await updateAuthorization()
        }
        .task(id: requestingAuthorization) {
            guard requestingAuthorization else { return }
            defer { requestingAuthorization = false }
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            await updateAuthorization()
        }

        if store.milestoneNotificationsEnabled {
            switch authorization {
            case .notDetermined:
                Button("Разрешить уведомления") {
                    requestingAuthorization = true
                }
                .disabled(requestingAuthorization)
            case .denied:
                Text("Уведомления запрещены в настройках iOS.")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
                Button("Открыть настройки уведомлений") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        openURL(url)
                    }
                }
            default:
                EmptyView()
            }
        }
    }

    private func updateAuthorization() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        guard !Task.isCancelled else { return }
        let previous = authorization
        authorization = status
        if previous != nil, previous != status {
            store.scheduleMilestoneRefresh(.foreground)
        }
    }
}
