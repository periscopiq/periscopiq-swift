import Foundation

#if canImport(MetricKit)
import MetricKit
#endif

/// Wire names for SDK-reported diagnostics. The server reserves `app.*` for the four
/// automatic lifecycle events, so diagnostics use the non-reserved `perf.*` namespace
/// as `value` events carrying only a `durationBucket`.
enum DiagnosticNames {
    static let launchTime = "perf.launch_time"
    static let hang = "perf.hang"
}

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

/// The single source of hang reports. When both collectors are enabled the live timer
/// monitor wins, so one stall is never counted twice.
enum HangSource: Equatable, Sendable {
    case timer
    case metricKit

    static var timerAvailable: Bool {
        #if canImport(UIKit) || canImport(AppKit) || canImport(WatchKit)
        return true
        #else
        return false
        #endif
    }

    static var metricKitAvailable: Bool {
        #if canImport(MetricKit) && !os(tvOS) && !os(watchOS)
        return true
        #else
        return false
        #endif
    }

    static func resolve(
        _ options: DiagnosticsOptions,
        timerAvailable: Bool = HangSource.timerAvailable,
        metricKitAvailable: Bool = HangSource.metricKitAvailable
    ) -> HangSource? {
        if options.mainThreadHangs, timerAvailable { return .timer }
        if options.metricKit, metricKitAvailable { return .metricKit }
        return nil
    }
}

/// Computes hang durations from the gaps between repeating timer ticks.
struct HangGapTracker: Sendable {
    static let intervalMilliseconds = 500.0
    static let thresholdMilliseconds = 250.0

    private var lastTick: Double?

    /// Restarts measurement, e.g. after a foreground transition.
    mutating func reset(at milliseconds: Double) { lastTick = milliseconds }

    /// Forgets the previous tick, e.g. while the app is in the background.
    mutating func pause() { lastTick = nil }

    /// Returns the stall length (the gap beyond the expected interval) when it is a hang.
    mutating func tick(at milliseconds: Double) -> Double? {
        defer { lastTick = milliseconds }
        guard let lastTick else { return nil }
        let stall = milliseconds - lastTick - Self.intervalMilliseconds
        return stall >= Self.thresholdMilliseconds ? stall : nil
    }
}

/// MetricKit delivers payloads late; only the running build's data is attributable
/// to the current `appVersion`.
enum MetricKitPayloadFilter {
    static func accepts(payloadBuild: String?, currentBuild: String?) -> Bool {
        guard let payloadBuild, let currentBuild else { return false }
        return payloadBuild == currentBuild
    }
}

enum LaunchPolicy {
    /// Launch time is only meaningful for a user-visible cold launch that the SDK saw
    /// before the first activation.
    static func shouldRecord(activeAtConfigure: Bool, backgroundLaunch: Bool, prewarmed: Bool) -> Bool {
        !activeAtConfigure && !backgroundLaunch && !prewarmed
    }

    /// Milliseconds from process start (or SDK configuration when the start time is
    /// unavailable or implausible) until `now`.
    static func milliseconds(processStart: Date?, configuredAt: Date, now: Date) -> Double {
        let start: Date
        if let processStart, processStart <= now { start = processStart } else { start = configuredAt }
        return max(0, now.timeIntervalSince(start) * 1_000)
    }

    static var isPrewarmed: Bool {
        ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"
    }
}

enum ProcessStart {
    static func date() -> Date? {
        #if canImport(Darwin)
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        let started = info.kp_proc.p_un.__p_starttime
        guard started.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(started.tv_sec) + TimeInterval(started.tv_usec) / 1e6)
        #else
        return nil
        #endif
    }
}

final class DiagnosticsState: @unchecked Sendable {
    private let lock = NSLock()
    private var options = DiagnosticsOptions()
    private var launchStart = Date()
    private var launchTimeRecorded = false
    private var launchContextEvaluated = false
    private var configured = false

    /// Returns `true` only for the first configuration.
    func configure(_ options: DiagnosticsOptions, launchStart: Date) -> Bool {
        lock.withLock {
            guard !configured else { return false }
            self.options = options
            self.launchStart = launchStart
            launchTimeRecorded = false
            configured = true
            return true
        }
    }

    var currentOptions: DiagnosticsOptions { lock.withLock { options } }

    func isEnabled(_ keyPath: KeyPath<DiagnosticsOptions, Bool>) -> Bool {
        lock.withLock { options[keyPath: keyPath] }
    }

    var hangSource: HangSource? { HangSource.resolve(currentOptions) }

    /// Records the launch circumstances once; later calls are ignored.
    func evaluateLaunchContext(activeAtConfigure: Bool, backgroundLaunch: Bool, prewarmed: Bool) {
        lock.withLock {
            guard !launchContextEvaluated else { return }
            launchContextEvaluated = true
            if !LaunchPolicy.shouldRecord(
                activeAtConfigure: activeAtConfigure, backgroundLaunch: backgroundLaunch, prewarmed: prewarmed
            ) {
                launchTimeRecorded = true
            }
        }
    }

    func takeLaunchMilliseconds(processStart: Date?, now: Date) -> Double? {
        lock.withLock {
            guard options.launchTime, !launchTimeRecorded else { return nil }
            launchTimeRecorded = true
            return LaunchPolicy.milliseconds(processStart: processStart, configuredAt: launchStart, now: now)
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
              matches(#"^[a-z][a-z0-9_.-]{0,31}$"#, code),
              ![domain, name, code].contains(where: IdentifierHeuristics.looksIdentifierLike)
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
    private static var timer: Timer?
    private static var tracker = HangGapTracker()
    private static var observers: [any NSObjectProtocol] = []
    private static var wanted = false
    private static let clock = SuspendingClock()
    private static let origin = SuspendingClock.now

    static func start() {
        wanted = true
        if observers.isEmpty {
            let names = Array(Set(Lifecycle.backgroundNotifications + Lifecycle.foregroundNotifications))
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { sync() }
                }
            }
        }
        sync()
    }

    static func stop() {
        wanted = false
        sync()
    }

    private static func sync() {
        if wanted, Lifecycle.isActive() {
            guard timer == nil else { return }
            tracker.reset(at: nowMilliseconds())
            let newTimer = Timer(timeInterval: HangGapTracker.intervalMilliseconds / 1_000, repeats: true) { _ in
                MainActor.assumeIsolated { tick() }
            }
            newTimer.tolerance = 0.1
            RunLoop.main.add(newTimer, forMode: .common)
            timer = newTimer
        } else {
            timer?.invalidate()
            timer = nil
            tracker.pause()
        }
    }

    private static func tick() {
        if let stall = tracker.tick(at: nowMilliseconds()) {
            Engine.shared.recordHang(milliseconds: stall, source: .timer)
        }
    }

    private static func nowMilliseconds() -> Double {
        DurationHistogram.milliseconds(origin.duration(to: clock.now))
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

    func stop() {
        let shouldRemove = lock.withLock {
            guard isRegistered else { return false }
            isRegistered = false
            return true
        }
        guard shouldRemove else { return }
        MXMetricManager.shared.remove(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let currentBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        for payload in payloads {
            for diagnostic in payload.hangDiagnostics ?? [] {
                guard MetricKitPayloadFilter.accepts(
                    payloadBuild: diagnostic.metaData.applicationBuildVersion, currentBuild: currentBuild
                ) else { continue }
                let milliseconds = diagnostic.hangDuration.converted(to: .milliseconds).value
                Engine.shared.recordHang(milliseconds: milliseconds, source: .metricKit)
            }
        }
    }
}
#endif

enum DiagnosticsRuntime {
    static func install(_ options: DiagnosticsOptions) {
        switch HangSource.resolve(options) {
        case .timer:
            #if canImport(UIKit) || canImport(AppKit) || canImport(WatchKit)
            Task { @MainActor in MainThreadHangMonitor.start() }
            #endif
        case .metricKit:
            #if canImport(MetricKit) && !os(tvOS) && !os(watchOS)
            MetricKitDiagnosticSubscriber.shared.start()
            #endif
        case nil:
            break
        }
    }

    static func stop() {
        #if canImport(UIKit) || canImport(AppKit) || canImport(WatchKit)
        Task { @MainActor in MainThreadHangMonitor.stop() }
        #endif
        #if canImport(MetricKit) && !os(tvOS) && !os(watchOS)
        MetricKitDiagnosticSubscriber.shared.stop()
        #endif
    }
}
