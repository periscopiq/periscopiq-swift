import Foundation

#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif
#if os(watchOS) && canImport(WatchKit)
import WatchKit
#endif

/// Privacy-first product analytics for Apple apps.
///
/// Tracking calls are safe from any thread. Calls made before
/// ``configure(appID:ingestKey:options:)`` are dropped with a diagnostic.
///
/// Zero-ID keeps events in volatile memory and persists nothing — the host
/// owns the durable opt-out preference and any durable Cohort state. In
/// Cohort mode the SDK resolves the platform identifier source (IDFV on
/// iOS/tvOS/visionOS/watchOS, a generated UUID in an app-scoped UserDefaults
/// suite on macOS) and derives a cohort hash from
/// it. The raw identifier never leaves the device. The SDK uses the five
/// coarse context fields defined by the ingest protocol.
public enum PeriscopIQ {

    // MARK: - Configuration

    /// Configures analytics for one app at startup.
    ///
    /// - Parameters:
    ///   - appID: The PeriscopIQ app ID beginning with `app_`.
    ///   - ingestKey: The write-only ingest key for the app and environment.
    ///   - options: Privacy, delivery, environment, and debug settings.
    ///
    /// By default, DEBUG builds use `.debug`. Other builds read the coarse
    /// StoreKit App Store environment: `.production` → `.production`,
    /// `.sandbox` (TestFlight) → `.testflight`, `.xcode` → `.debug`. When the
    /// environment cannot be read, the SDK reports `.production`.
    ///
    /// Invalid initial configuration leaves the SDK unconfigured and emits
    /// a fixed diagnostic. The first successful configuration is used
    /// for the lifetime of the app process.
    public static func configure(
        appID: String,
        ingestKey: String,
        options: Options = Options()
    ) {
        if Engine.shared.configure(appID: appID, ingestKey: ingestKey, options: options) {
            DiagnosticsRuntime.install(options.diagnostics)
        }
        Lifecycle.install()
    }

    // MARK: - Events

    /// Records a named screen view for asynchronous delivery.
    public static func view(_ name: String, options: EventOptions? = nil) {
        Engine.shared.track(.view, name, ts: options?.ts, params: options?.params)
    }

    /// Records a named feature use for asynchronous delivery.
    public static func feature(_ name: String, options: EventOptions? = nil) {
        Engine.shared.track(.feature, name, ts: options?.ts, params: options?.params)
    }

    /// Records a named product event for asynchronous delivery.
    public static func event(_ name: String, options: EventOptions? = nil) {
        Engine.shared.track(.event, name, ts: options?.ts, params: options?.params)
    }

    /// Records a finite numeric measurement with an optional unit.
    public static func value(_ name: String, _ value: Double, options: ValueOptions? = nil) {
        Engine.shared.track(.value, name, ts: options?.ts, params: options?.params, value: value, unit: options?.unit)
    }

    /// Records an aggregate-only stage→stage edge inside one named flow.
    ///
    /// - `flow`: the flow namespace — 1–48 chars matching `^[a-z][a-z0-9_-]{0,47}$`.
    /// - `from` / `to`: the stage names — 1–64 chars matching `^[a-z][a-z0-9_.]{0,63}$`.
    /// - `options`: optional `stepIndex` (1–20) and at most 2 low-cardinality `params`.
    ///
    /// A `transition` event is aggregate-only: it never carries a name, a session
    /// sequence number, or a cohort hash in Zero-ID mode. In Cohort mode the SDK
    /// carries the derived cohort hash it already derives for other events.
    /// Malformed input is dropped with a fixed diagnostic, never sent.
    public static func transition(flow: String, from: String, to: String, options: TransitionOptions? = nil) {
        Engine.shared.transition(flow: flow, from: from, to: to, ts: options?.ts, stepIndex: options?.stepIndex, params: options?.params)
    }

    /// Measures a synchronous operation and records only its fixed duration bucket.
    ///
    /// Collection is a no-op unless `options.diagnostics.durations` is enabled.
    /// Operation names must be bounded event-name tokens and should not contain
    /// user data. The closure's result and thrown errors are preserved.
    public static func measure<T>(operation: String, _ body: () throws -> T) rethrows -> T {
        try Engine.shared.measure(operation: operation, body)
    }

    /// Measures an asynchronous operation and records only its fixed duration bucket.
    ///
    /// Collection is a no-op unless `options.diagnostics.durations` is enabled.
    /// Operation names must be bounded event-name tokens and should not contain
    /// user data. The closure's result and thrown errors are preserved.
    public static func measure<T>(
        operation: String,
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        try await Engine.shared.measure(operation: operation, isolation: isolation, body)
    }

    /// Reports an error using only its bounded domain, type name, and numeric code.
    ///
    /// The localized description, user info, stack trace, and file paths are
    /// never read into an event. Collection is a no-op unless
    /// `options.diagnostics.errors` is enabled.
    public static func error(_ error: any Error) {
        Engine.shared.recordError(error)
    }

    /// Records a configuration-state count for a Boolean flag.
    public static func info(_ name: String, _ value: Bool, options: InfoOptions? = nil) {
        info(name, .boolean(value), options: options)
    }

    /// Records a configuration-state count for a predefined enum token.
    public static func info(_ name: String, _ value: String, options: InfoOptions? = nil) {
        info(name, .token(value), options: options)
    }

    /// Records a configuration-state count once per session for this name.
    ///
    /// The first valid value wins. Values must be Boolean flags or predefined tokens
    /// matching `^[a-z0-9][a-z0-9_.-]{0,31}$`. Invalid values are dropped with a fixed
    /// diagnostic when debug logging is enabled. Deduplication takes place in memory.
    ///
    /// At most 100 distinct info names are admitted per session; further distinct names
    /// are dropped with a fixed diagnostic (see `SessionSummary` and the README).
    public static func info(_ name: String, _ value: InfoValue, options: InfoOptions? = nil) {
        Engine.shared.info(name, value, ts: options?.ts)
    }

    // MARK: - Flush & opt-out

    /// Starts an immediate flush and waits until the events already buffered
    /// have been acknowledged or dropped. Repeated calls are safe.
    public static func flush() async {
        await Engine.shared.flush()
    }

    /// Stops sending and discards buffered events.
    ///
    /// Resolves after the host opt-out store callback — if any — has finished,
    /// so the durable preference is durable when this call returns. The durable
    /// preference is host-owned: the host passes the loaded value at
    /// configuration time via ``Options/optOutPreference``. The Zero-ID SDK
    /// writes nothing itself.
    public static func optOut() async {
        await Engine.shared.optOut()
    }

    /// Resumes tracking after an opt-out.
    ///
    /// Resolves after the host opt-out store callback — if any — has finished.
    public static func optIn() async {
        await Engine.shared.optIn()
    }

    // MARK: - Cohort mode (#117)

    /// Sets a cross-device identifier for the cohort hash (Cohort mode only).
    ///
    /// The raw identifier is never transmitted — only the hash of it (with the
    /// app-supplied `clientSalt`) is sent. Pass `nil` to revert to the platform
    /// default (IDFV on Apple platforms, a generated UUID in an app-scoped
    /// UserDefaults suite on macOS). When no source is available, Cohort
    /// measurement waits for an approved source. In Zero-ID mode
    /// the call is ignored and the identifier source is never read or created.
    /// The identifier is resolved once per process (lazily, at first delivery)
    /// and cached.
    public static func setUserIdentifier(_ identifier: String?) {
        Engine.shared.setUserIdentifier(identifier)
    }

    /// Enables normal collection after a `preConsentCollection: .none` configuration.
    ///
    /// The durable switch is host-owned — the app persists it and passes it back
    /// at the next configuration. Resolves after the in-process transition.
    public static func enableCollection() async {
        await Engine.shared.enableCollection()
    }

}

extension Engine {
    static let shared = Engine()
}

enum PlatformContext {
    static var isTestHarness: Bool {
        let process = ProcessInfo.processInfo
        return process.environment["XCTestConfigurationFilePath"] != nil
            || process.environment["XCTestBundlePath"] != nil
            || process.processName.hasSuffix("PackageTests")
            || process.arguments.contains { $0.contains(".xctest") || $0 == "swift-testing" }
    }

    /// The statically-known OS family mapping, used on Apple platforms other than iOS.
    /// iOS is deliberately absent — its device class depends on the runtime idiom.
    enum StaticPlatformOS: Sendable {
        case watchOS, tvOS, visionOS, macOS
    }

    /// The platform/device class mapping for a static OS family. Returns the
    /// wire platform value (e.g. `"tvos"` — a first-class value, unlike watchOS
    /// and visionOS which remain `"other"`) and the coarse device class.
    static func mapping(for os: StaticPlatformOS) -> (platform: String, device: String) {
        switch os {
        case .watchOS: ("other", "watch")
        case .tvOS: ("tvos", "tv")
        case .visionOS: ("other", "headset")
        case .macOS: ("macos", "desktop")
        }
    }

    static func collect() async -> ContextInfo? {
        #if os(macOS) || os(iOS) || os(watchOS) || os(tvOS) || os(visionOS)
        let platform: String
        let device: String
        #if os(watchOS)
        (platform, device) = Self.mapping(for: .watchOS)
        #elseif os(tvOS)
        (platform, device) = Self.mapping(for: .tvOS)
        #elseif os(visionOS)
        (platform, device) = Self.mapping(for: .visionOS)
        #elseif os(macOS)
        (platform, device) = Self.mapping(for: .macOS)
        #else
        platform = "ios"
        guard let idiom = await appleDeviceClass() else { return nil }
        device = idiom
        #endif

        let locale = Locale.current
        guard let language = locale.language.languageCode?.identifier.lowercased(),
              let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              BatchValidator.matches(BatchValidator.semverRegex, appVersion)
        else { return nil }
        guard let tag = LocaleTag.normalize(
            language: language,
            script: locale.language.script?.identifier,
            region: locale.region?.identifier
        ) else { return nil }
        let osMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        guard (0...BatchValidator.maxSafeInteger).contains(Int64(osMajor)) else { return nil }

        return ContextInfo(platform: platform, osMajor: osMajor, deviceClass: device, appVersion: appVersion, locale: tag)
        #else
        // The core builds on Linux without guessing a host device class.
        return nil
        #endif
    }

    #if os(iOS) && canImport(UIKit)
    @MainActor
    private static func appleDeviceClass() -> String? {
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: "phone"
        case .pad: "tablet"
        case .mac: "desktop"
        default: nil
        }
    }
    #endif
}

enum Lifecycle {
    /// The notifications whose appearance means the app left the foreground.
    static var backgroundNotifications: [Notification.Name] {
        #if os(watchOS) && canImport(WatchKit)
        return [WKApplication.didEnterBackgroundNotification]
        #elseif canImport(UIKit)
        return [UIApplication.didEnterBackgroundNotification]
        #elseif canImport(AppKit)
        // Hide and occlusion drive session boundaries on macOS — never focus loss.
        return [NSApplication.didHideNotification, NSApplication.didChangeOcclusionStateNotification]
        #else
        return []
        #endif
    }

    /// The notifications whose appearance means the app reached the foreground.
    static var foregroundNotifications: [Notification.Name] {
        #if os(watchOS) && canImport(WatchKit)
        return [WKApplication.didBecomeActiveNotification]
        #elseif canImport(UIKit)
        return [UIApplication.didBecomeActiveNotification]
        #elseif canImport(AppKit)
        return [NSApplication.didUnhideNotification, NSApplication.didChangeOcclusionStateNotification]
        #else
        return []
        #endif
    }

    /// Whether the app is currently in the foreground. macOS reads the visibility
    /// state (hide/occlusion), not focus loss: an app that loses focus but stays
    /// visible keeps its session.
    @MainActor
    static func isActive() -> Bool {
        #if os(watchOS) && canImport(WatchKit)
        return WKApplication.shared().applicationState == .active
        #elseif canImport(UIKit)
        return UIApplication.shared.applicationState == .active
        #elseif canImport(AppKit)
        return (NSApp?.isHidden == false) && (NSApp?.occlusionState.contains(.visible) == true)
        #else
        return false
        #endif
    }

    static func install() {
        _ = observers
        #if (os(watchOS) && canImport(WatchKit)) || canImport(UIKit) || canImport(AppKit)
        Task { @MainActor in
            // Decided once, before the first activation can record a launch time.
            Engine.shared.noteLaunchContext(
                activeAtConfigure: isActive(), backgroundLaunch: isBackgrounded(), prewarmed: LaunchPolicy.isPrewarmed
            )
            // Hosts can configure after the initial activation notification.
            if isActive() {
                Engine.shared.recordLaunchTimeIfEnabled()
                Engine.shared.foreground()
            }
        }
        #endif
    }

    @MainActor
    static func isBackgrounded() -> Bool {
        #if os(watchOS) && canImport(WatchKit)
        return WKApplication.shared().applicationState == .background
        #elseif canImport(UIKit)
        return UIApplication.shared.applicationState == .background
        #else
        return false
        #endif
    }

    // Observer tokens are kept alive for the process and never accessed after install.
    nonisolated(unsafe) private static let observers: [any NSObjectProtocol] = {
        let center = NotificationCenter.default
        // A hide/occlusion event is handled through the computed state, not the
        // notification's own role — the notification alone tells us nothing about
        // the resulting visibility.
        let names = Array(Set(backgroundNotifications + foregroundNotifications))
        return names.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { _ in
                handleVisibilityChange()
            }
        }
    }()

    /// Visibility changed: hop to the main actor, then apply the transition.
    private static func handleVisibilityChange() {
        Task { @MainActor in
            if isActive() {
                Engine.shared.recordLaunchTimeIfEnabled()
                Engine.shared.foreground()
            } else {
                // Session end + flush must start after the assertion is held (UIKit).
                #if canImport(UIKit) && !os(watchOS)
                await flushWithAssertion()
                #else
                await Engine.shared.backgroundAndFlush()
                #endif
            }
        }
    }

    #if canImport(UIKit) && !os(watchOS)
    /// Acquire the background assertion BEFORE starting the ordered session-end +
    /// flush operation; then submit them as one atomic operation. If the system grants
    /// no execution time (`.invalid`) the operation is dropped entirely. If the
    /// assertion expires (the 10-second deadline) the work is cancelled.
    @MainActor
    private static func flushWithAssertion() async {
        let app = UIApplication.shared
        let state = BackgroundFlushState()
        let assertion = app.beginBackgroundTask(withName: "PeriscopIQ.flush") {
            state.fire()
        }
        guard assertion != .invalid else { return }
        defer { app.endBackgroundTask(assertion) }
        let task = Task { await Engine.shared.backgroundAndFlush() }
        state.attach(task)
        await task.value
    }

    /// Shared state between the begin-task expiration handler and the awaiting task.
    private final class BackgroundFlushState: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?
        private var fired = false

        func attach(_ task: Task<Void, Never>) {
            lock.withLock {
                if fired { task.cancel() } else { self.task = task }
            }
        }

        func fire() {
            lock.withLock {
                fired = true
                task?.cancel()
                task = nil
            }
        }
    }
    #endif
}
