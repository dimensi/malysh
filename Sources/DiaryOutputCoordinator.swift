import Foundation

@MainActor
final class DiaryOutputCoordinator {
    private var pending: Task<Void, Never>?
    private let healthReminders = HealthReminderService()
    private var pendingHealth: Task<Void, Never>?
    private var healthInput: HealthReminderInput?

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
    }
}
