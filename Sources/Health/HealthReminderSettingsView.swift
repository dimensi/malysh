import SwiftUI
import UserNotifications

struct HealthReminderPreferences: Equatable, Sendable {
    let enabled: Bool
    let booking: Bool
    let bookingDays: Int
    let deadline: Bool
    let dayBefore: Bool
    let hourBefore: Bool
    let afterVisit: Bool
}

struct HealthReminderSettings: DynamicProperty {
    @AppStorage("health.reminders.enabled") var enabled = false
    @AppStorage("health.reminders.booking") var booking = true
    @AppStorage("health.reminders.bookingDays") var bookingDays = 7
    @AppStorage("health.reminders.deadline") var deadline = true
    @AppStorage("health.reminders.dayBefore") var dayBefore = true
    @AppStorage("health.reminders.hourBefore") var hourBefore = true
    @AppStorage("health.reminders.afterVisit") var afterVisit = true

    var preferences: HealthReminderPreferences {
        HealthReminderPreferences(
            enabled: enabled, booking: booking, bookingDays: bookingDays, deadline: deadline,
            dayBefore: dayBefore, hourBefore: hourBefore, afterVisit: afterVisit
        )
    }
}

struct HealthReminderSettingsView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorization: UNAuthorizationStatus?
    private var settings = HealthReminderSettings()

    var body: some View {
        Section {
            Toggle(isOn: settings.$enabled) {
                Label {
                    Text(dynamicTypeSize.isAccessibilitySize ? "На этом iPhone" : "Напоминания на этом iPhone")
                } icon: {
                    SettingsIcon(symbol: "bell.fill", color: .orange)
                }
            }
            .accessibilityLabel("Напоминания на этом iPhone")
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            }
            .onChange(of: settings.enabled) { _, enabled in
                guard enabled else { return }
                Task { await requestAuthorization() }
            }

            if settings.enabled {
                Toggle("Напомнить записаться", isOn: settings.$booking)
                if settings.booking {
                    Stepper(value: settings.$bookingDays, in: 1 ... 30) {
                        let lead = DateComponentsFormatter.localizedString(
                            from: DateComponents(day: settings.bookingDays), unitsStyle: .full
                        )
                        Text("Заранее: \(lead ?? settings.bookingDays.formatted())")
                    }
                }
                Toggle("В последний день срока", isOn: settings.$deadline)
                Toggle("За 24 часа до визита", isOn: settings.$dayBefore)
                Toggle("За час до визита", isOn: settings.$hourBefore)
                Toggle("После визита", isOn: settings.$afterVisit)
            }
        } header: {
            Text("Напоминания")
        } footer: {
            if settings.enabled, authorization == .denied {
                Text("Разрешите уведомления для приложения в настройках iPhone.")
            } else {
                Text("Уведомления не содержат личных и медицинских данных.")
            }
        }
    }

    private func requestAuthorization() async {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        authorization = await center.notificationSettings().authorizationStatus
        NotificationCenter.default.post(name: HealthReminderNotification.authorizationChanged, object: nil)
    }
}
