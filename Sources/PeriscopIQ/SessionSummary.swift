import Foundation

/// Volatile state for the session wire shape. It has no identifiers.
struct SessionSummary: Sendable {
    /// Session start, stamped on the monotonic clock so wall-clock adjustments
    /// never change the duration bucket.
    let start: ContinuousClock.Instant
    private var views = 0
    private var features: [String] = []

    init(start: ContinuousClock.Instant) { self.start = start }

    mutating func record(_ event: WireEvent) {
        if event.type == "view", views < 21 { views += 1 }
        if event.type == "feature", let name = event.name, features.count < 20, !features.contains(name) {
            features.append(name)
        }
    }

    /// Builds the session event. `ts` is the wall-clock ingress time stamped on the wire
    /// event; `end` is the monotonic end instant — the duration bucket follows the monotonic
    /// elapsed time, not the wall clock.
    func event(endingAt end: ContinuousClock.Instant, ts wallClock: Date) -> WireEvent? {
        guard let timestamp = BatchValidator.timestamp(wallClock) else { return nil }
        let duration = start.duration(to: end)
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        let durationBucket = switch seconds {
        case ..<10: "lt10s"
        case ..<30: "10-30s"
        case ..<60: "30s-1m"
        case ..<180: "1-3m"
        case ..<600: "3-10m"
        case ..<1_800: "10-30m"
        default: "30m+"
        }
        let viewsBucket = switch views {
        case 0: "0"
        case 1: "1"
        case 2...3: "2-3"
        case 4...6: "4-6"
        case 7...10: "7-10"
        case 11...20: "11-20"
        default: "21+"
        }
        return WireEvent(
            type: "session", ts: timestamp, durationBucket: durationBucket,
            viewsBucket: viewsBucket, features: features.isEmpty ? nil : features
        )
    }
}
