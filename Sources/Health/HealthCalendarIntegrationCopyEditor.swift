import EventKit
import EventKitUI
import SwiftUI

struct HealthCalendarCopyEditor: UIViewControllerRepresentable {
    let visit: HealthCalendarIntegrationStore.Visit
    let url: URL
    let completion: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(completion: completion)
    }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        // EventKitUI can save via the system editor without granting this app calendar access.
        let editor = EKEventEditViewController()
        let store = EKEventStore()
        editor.eventStore = store
        let event = EKEvent(eventStore: store)
        event.title = visit.displayTitle
        event.startDate = visit.start
        event.endDate = visit.end
        event.timeZone = visit.timeZone
        event.url = url
        editor.event = event
        editor.editViewDelegate = context.coordinator

        return editor
    }

    func updateUIViewController(_: EKEventEditViewController, context _: Context) {}

    static func dismantleUIViewController(_ editor: EKEventEditViewController, coordinator: Coordinator) {
        editor.editViewDelegate = nil
        if coordinator.completion != nil {
            editor.cancelEditing()
        }
    }

    @MainActor
    final class Coordinator: NSObject, @MainActor EKEventEditViewDelegate {
        private(set) var completion: ((Bool) -> Void)?

        init(completion: @escaping (Bool) -> Void) {
            self.completion = completion
        }

        func eventEditViewController(
            _: EKEventEditViewController,
            didCompleteWith action: EKEventEditViewAction
        ) {
            let completion = completion
            self.completion = nil
            completion?(action == .saved)
        }
    }
}
