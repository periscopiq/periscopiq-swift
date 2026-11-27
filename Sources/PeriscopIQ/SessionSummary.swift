import Foundation

/// Volatile state for the session wire shape. It has no identifiers.
struct SessionSummary: Sendable {
    let start: Date
    private var views = 0
    private var features: [String] = []

    mutating func record(_ event: WireEvent) {
        if event.type == "view", views < 21 { views += 1 }
        if event.type == "feature", let name = event.name, features.count < 20, !features.contains(name) {
            features.append(name)
        }
    }

    func event(endingAt end: Date) -> WireEvent? {
        guard let minute = Int64(exactly: (end.timeIntervalSince1970 / 60).rounded(.down)),
              (0...BatchValidator.maxSafeInteger / 60).contains(minute) else { return nil }
        let duration = end.timeIntervalSince(start)
        let durationBucket = switch duration {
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
            type: "session", ts: minute * 60, durationBucket: durationBucket,
            viewsBucket: viewsBucket, features: features.isEmpty ? nil : features
        )
    }
}
