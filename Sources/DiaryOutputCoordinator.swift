import Foundation
import UserNotifications

@MainActor
final class DiaryOutputCoordinator {
    private var pending: Task<Void, Never>?
    private let healthReminders = HealthReminderService()
    private var pendingHealth: Task<Void, Never>?
    private var healthInput: HealthReminderInput?
    private var milestoneTask: Task<Void, Never>?
    private var milestoneInput: MilestoneNotificationInput?
    private var milestoneRevision = 0
    private var milestoneReset = false

    static func removeMilestoneNotifications() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier)
            .filter { $0.hasPrefix(MilestoneNotification.prefix) })
        let delivered = await center.deliveredNotifications()
        center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier)
            .filter { $0.hasPrefix(MilestoneNotification.prefix) })
    }

    func scheduleMilestoneReminders(_ input: MilestoneNotificationInput, reset: Bool,
                                    didAdd: @escaping (MilestoneID, MilestoneViewerID) -> Void)
    {
        milestoneRevision += 1
        milestoneInput = input
        milestoneReset = milestoneReset || reset
        guard milestoneTask == nil else { return }
        milestoneTask = Task { [weak self] in
            while !Task.isCancelled, let input = self?.milestoneInput,
                  let revision = self?.milestoneRevision, let reset = self?.milestoneReset
            {
                await MilestoneNotificationScheduler.reconcile(input, reset: reset, isCurrent: { [weak self] in
                    !Task.isCancelled && self?.milestoneRevision == revision
                }, didAdd: didAdd)
                if self?.milestoneRevision == revision {
                    self?.milestoneInput = nil
                    self?.milestoneReset = false
                }
            }
            self?.milestoneTask = nil
        }
    }

    func schedule(_ publish: @escaping @MainActor () -> Void) {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            pending = nil
            publish()
        }
    }

    func immediately(_ publish: () -> Void) {
        pending?.cancel()
        pending = nil
        publish()
    }

    func scheduleHealthReminders(_ input: HealthReminderInput) {
        healthInput = input
        guard pendingHealth == nil else { return }
        pendingHealth = Task { [weak self, healthReminders] in
            try? await Task.sleep(for: .milliseconds(150))
            while !Task.isCancelled, let input = self?.takeHealthInput() {
                await healthReminders.reconcile(input)
            }
            self?.pendingHealth = nil
        }
    }

    private func takeHealthInput() -> HealthReminderInput? {
        let input = healthInput
        healthInput = nil

        return input
    }

    #if DEBUG
        func flush() async {
            await pending?.value
        }
    #endif

    deinit {
        pending?.cancel()
        pendingHealth?.cancel()
        milestoneTask?.cancel()
    }
}
