import EventKit
import EventKitUI
import SwiftUI

struct HealthCalendarCopyEditor: UIViewControllerRepresentable {
    let start: Date
    let minutes: Int
    let completion: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(completion: completion)
    }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let editor = EKEventEditViewController()
        let event = EKEvent(eventStore: context.coordinator.store)
        event.title = "Встреча"
        event.startDate = start
        event.endDate = start.addingTimeInterval(TimeInterval(minutes) * 60)
        editor.eventStore = context.coordinator.store
        editor.event = event
        editor.editViewDelegate = context.coordinator

        return editor
    }

    func updateUIViewController(_: EKEventEditViewController, context _: Context) {}

    @MainActor
    final class Coordinator: NSObject, @MainActor EKEventEditViewDelegate {
        let store = EKEventStore()
        let completion: (Bool) -> Void

        init(completion: @escaping (Bool) -> Void) {
            self.completion = completion
        }

        func eventEditViewController(_: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            completion(action == .saved)
        }
    }
}
