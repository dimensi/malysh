import Foundation
import UserNotifications

final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: (() -> Void)?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void)
    {
        guard let payload = PartnerPushDelivery.payload(request.content.userInfo) else {
            contentHandler(request.content)
            return
        }
        let acknowledgement = payload.acknowledgement(.nse)
        let scope = acknowledgement.flatMap { _ in PartnerPushAckQueue.shared.scope() }
        // The event may still be unimported: cache the pushed state in the app group
        // so the app can show it before CloudKit writes the row.
        var pendingAccepted = false
        if let pending = PartnerPendingEvent.fromPush(request.content.userInfo) {
            if pending.deleted == true {
                // A confirmed deletion tombstones the id so a replayed push
                // cannot resurrect the cached row.
                PartnerPendingEventStore.confirmDeleted(eventID: pending.eventID)
            } else {
                pendingAccepted = PartnerPendingEventStore.upsert(pending)
            }
        }
        // The partner timer may still be unimported: the marker blocks a duplicate local
        // start, and the ended push removes it. A created push the cache rejected as
        // stale or terminal must not recreate the marker after an end.
        if payload.transition == "ended" {
            PartnerPushDelivery.forgetPartnerTimer(eventID: payload.eventID)
        } else if pendingAccepted, let kind = payload.kind, kind == "sleep" || kind == "breast" {
            PartnerPushDelivery.rememberPartnerTimer(diaryID: payload.diaryID, eventID: payload.eventID, kind: kind)
        }
        let content = redactedContent(request.content)
        lock.withLock { pending = { contentHandler(content) } }
        if let acknowledgement, let scope {
            PartnerPushAckQueue.shared.enqueue(acknowledgement, in: scope)
        }
        PartnerPushDelivery.record(PartnerPushDelivery.identifier(eventID: payload.eventID,
                                                                  transition: payload.transition))
        { [self] in
            finish()
        }
    }

    override func serviceExtensionTimeWillExpire() {
        finish()
    }

    private func finish() {
        let complete = lock.withLock {
            let complete = pending
            pending = nil
            return complete
        }
        complete?()
    }

    private func redactedContent(_ content: UNNotificationContent) -> UNNotificationContent {
        guard !PartnerPushDelivery.showDetails,
              let redacted = content.mutableCopy() as? UNMutableNotificationContent else { return content }
        redacted.title = "Общий дневник"
        redacted.body = "Новая запись в общем дневнике"
        return redacted
    }
}
