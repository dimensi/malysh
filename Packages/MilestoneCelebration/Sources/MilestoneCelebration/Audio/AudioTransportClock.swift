import Foundation

/// Converts the visual presentation timestamp into the timeline position expected at audio-queue time.
/// Using the display-link timestamp instead of the main-thread callback time keeps a late UI frame
/// from being mistaken for audio clock drift.
enum AudioTransportClock {
    static func expectedTimeline(time: Double, transportUptime: Double, queueUptime: Double) -> Double {
        time + (queueUptime - transportUptime)
    }

    static func exceedsDriftTolerance(_ delta: Double, tolerance: Double) -> Bool {
        abs(delta) > tolerance
    }
}
