import Foundation

#if canImport(MetricKit)
import MetricKit
#endif

enum DurationHistogram {
    private static let upperEdgesMilliseconds: [Double] = [
        1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1_024, 2_048, 4_096, 8_192, 16_384, 32_768
    ]

    static func bucket(milliseconds: Double) -> String? {
        guard milliseconds.isFinite, milliseconds >= 0 else { return nil }
        let names = [
            "lt_1ms", "1_2ms", "2_4ms", "4_8ms", "8_16ms", "16_32ms",
            "32_64ms", "64_128ms", "128_256ms", "256_512ms", "512_1024ms",
            "1024_2048ms", "2048_4096ms", "4096_8192ms", "8192_16384ms",
            "16384_32768ms"
        ]
        for (index, edge) in upperEdgesMilliseconds.enumerated() where milliseconds < edge {
            return names[index]
        }
        return "32768ms_plus"
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
    }
}

final class DiagnosticsState: @unchecked Sendable {
    private let lock = NSLock()
    private var options = DiagnosticsOptions()
    private var launchStartedAt = ContinuousClock.now
    private var launchTimeRecorded = false
    private var configured = false

    func configure(_ options: DiagnosticsOptions) -> Bool {
        lock.withLock {
            guard !configured else { return false }
            self.options = options
            launchStartedAt = ContinuousClock.now
            launchTimeRecorded = false
            configured = true
            return true
        }
    }

    func isEnabled(_ keyPath: KeyPath<DiagnosticsOptions, Bool>) -> Bool {
        lock.withLock { options[keyPath: keyPath] }
    }

    func takeLaunchDuration() -> Duration? {
        lock.withLock {
            guard options.launchTime, !launchTimeRecorded else { return nil }
            launchTimeRecorded = true
            return launchStartedAt.duration(to: .now)
        }
    }
}

struct RedactedError: Equatable, Sendable {
    let domain: String
    let name: String
    let code: String

    static func make(from error: any Error) -> Self? {
        let bridged = error as NSError
        let domain = bridged.domain.lowercased()
        let name = String(describing: type(of: error)).lowercased()
        let code = "n\(bridged.code)"
        guard matches(#"^[a-z][a-z0-9_.-]{0,31}$"#, domain),
              matches(#"^[a-z][a-z0-9_.-]{0,63}$"#, name),
              matches(#"^[a-z][a-z0-9_.-]{0,31}$"#, code)
        else { return nil }
        return Self(domain: domain, name: name, code: code)
    }

    private static func matches(_ pattern: String, _ value: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex
    }
}

#if canImport(UIKit) || canImport(AppKit) || canImport(WatchKit)
@MainActor
enum MainThreadHangMonitor {
    @MainActor
    private final class Heartbeat {
        private var lastTick = ContinuousClock.now

        func tick() {
            let now = ContinuousClock.now
            let duration = lastTick.duration(to: now)
            lastTick = now
            let milliseconds = DurationHistogram.milliseconds(duration)
            guard milliseconds >= 1_000 else { return }
            Engine.shared.recordHang(milliseconds: milliseconds)
        }
    }

    private static var timer: Timer?

    static func start() {
        guard timer == nil else { return }
        let heartbeat = Heartbeat()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in heartbeat.tick() }
        }
    }
}
#endif

#if canImport(MetricKit) && !os(tvOS) && !os(watchOS)
final class MetricKitDiagnosticSubscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = MetricKitDiagnosticSubscriber()
    private let lock = NSLock()
    private var isRegistered = false

    func start() {
        let shouldRegister = lock.withLock {
            guard !isRegistered else { return false }
            isRegistered = true
            return true
        }
        guard shouldRegister else { return }
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for diagnostic in payload.hangDiagnostics ?? [] {
                let milliseconds = diagnostic.hangDuration.converted(to: .milliseconds).value
                Engine.shared.recordHang(milliseconds: milliseconds)
            }
        }
    }
}
#endif

enum DiagnosticsRuntime {
    static func install(_ options: DiagnosticsOptions) {
        #if canImport(UIKit) || canImport(AppKit) || canImport(WatchKit)
        if options.mainThreadHangs {
            Task { @MainActor in MainThreadHangMonitor.start() }
        }
        #endif
        #if canImport(MetricKit) && !os(tvOS) && !os(watchOS)
        if options.metricKit {
            MetricKitDiagnosticSubscriber.shared.start()
        }
        #endif
    }
}
