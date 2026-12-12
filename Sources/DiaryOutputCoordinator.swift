import Foundation

@MainActor
final class DiaryOutputCoordinator {
    private var pending: Task<Void, Never>?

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

    #if DEBUG
        func flush() async {
            await pending?.value
        }
    #endif

    deinit {
        pending?.cancel()
    }
}
