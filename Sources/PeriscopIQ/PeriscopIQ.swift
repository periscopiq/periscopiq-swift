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
/// owns the durable opt-out preference and any durable Cohort state. The SDK
/// uses the five coarse context fields defined by the ingest protocol.
public enum PeriscopIQ {

    // MARK: - Configuration

    /// Configures analytics for one app at startup.
    ///
    /// - Parameters:
    ///   - appID: The PeriscopIQ app ID beginning with `app_`.
    ///   - ingestKey: The write-only ingest key for the app and environment.
    ///   - options: Privacy, delivery, environment, and debug settings.
    ///
    /// By default, DEBUG builds use capture-only `.debug`. Apple release builds
    /// use `.testflight` for a sandbox App Store receipt and `.production` otherwise.
    /// Other release builds default to `.production`.
    ///
    /// Invalid initial configuration leaves the SDK unconfigured and emits
    /// a fixed diagnostic. The first successful configuration is used
    /// for the lifetime of the app process.
    public static func configure(
        appID: String,
        ingestKey: String,
        options: Options = Options()
    ) {
        Engine.shared.configure(appID: appID, ingestKey: ingestKey, options: options)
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

    /// Grants or withdraws permission to use an app-scoped Cohort identifier.
    ///
    /// Resolves after the operation — including any Cohort deletion — has
    /// finished. A grant re-creates the install value lazily on first delivery;
    /// a pending deletion is only resolved by a grant that completes the
    /// deletion first, otherwise the grant is blocked and the fixed status
    /// returned is `.failed`. A withdrawal stops Cohort delivery, clears
    /// buffered events, and deletes the SDK-managed install value. The host
    /// reapplies the user's consent choice at launch.
    ///
    /// On `.failed`, the host should persist the pending-deletion state
    /// (``Options/pendingCohortDeletion``) so re-grant stays blocked across
    /// restarts. The SDK never retains extra state itself.
    public static func setCohortConsent(granted: Bool) async -> CohortDeletionStatus {
        await Engine.shared.cohortConsent(granted: granted)
    }

    /// Discards queued Cohort events and replaces the locally stored install value.
    ///
    /// Resolves after the replacement — including the deletion — has finished.
    /// A capture-only run (test harness, preview, debug, or the debug
    /// environment) never touches the real store. On `.failed` the host should
    /// persist the pending-deletion state so the old value is never reused.
    /// The replacement produces a new, unlinkable Cohort hash.
    public static func resetCohortIdentifier() async -> CohortDeletionStatus {
        await Engine.shared.resetCohortIdentifier()
    }

}

/// Detects only platform metadata and test harness markers. The configured
/// environment is independent of these markers.
enum PlatformContext {
    static var isTestHarness: Bool {
        let process = ProcessInfo.processInfo
        return process.environment["XCTestConfigurationFilePath"] != nil
            || process.environment["XCTestBundlePath"] != nil
            || process.processName.hasSuffix("PackageTests")
            || process.arguments.contains { $0.contains(".xctest") || $0 == "swift-testing" }
    }

    static func collect() async -> ContextInfo? {
        #if os(macOS) || os(iOS) || os(watchOS) || os(tvOS) || os(visionOS)
        let platform: String
        let device: String
        #if os(watchOS)
        (platform, device) = ("other", "watch")
        #elseif os(tvOS)
        (platform, device) = ("other", "tv")
        #elseif os(visionOS)
        (platform, device) = ("other", "headset")
        #elseif os(macOS)
        (platform, device) = ("macos", "desktop")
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
        var tag = language
        if let region = locale.region?.identifier.uppercased() {
            tag += "-" + region
        }
        guard BatchValidator.matches(BatchValidator.localeRegex, tag) else { return nil }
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

private enum Lifecycle {
    static func install() {
        _ = observers
        #if (os(watchOS) && canImport(WatchKit)) || canImport(UIKit) || canImport(AppKit)
        Task { @MainActor in
            // Hosts can configure after the initial activation notification.
            #if os(watchOS) && canImport(WatchKit)
            let active = WKApplication.shared().applicationState == .active
            #elseif canImport(UIKit)
            let active = UIApplication.shared.applicationState == .active
            #elseif canImport(AppKit)
            let active = NSApp?.isActive == true
            #endif
            if active { Engine.shared.foreground() }
        }
        #endif
    }

    // Observer tokens are kept alive for the process and never accessed after install.
    nonisolated(unsafe) private static let observers: [any NSObjectProtocol] = {
        #if os(watchOS) && canImport(WatchKit)
        let background = WKApplication.didEnterBackgroundNotification
        let foreground = WKApplication.didBecomeActiveNotification
        #elseif canImport(UIKit)
        let background = UIApplication.didEnterBackgroundNotification
        let foreground = UIApplication.didBecomeActiveNotification
        #elseif canImport(AppKit)
        let background = NSApplication.didResignActiveNotification
        let foreground = NSApplication.didBecomeActiveNotification
        #else
        return []
        #endif

        #if canImport(UIKit) || canImport(AppKit) || canImport(WatchKit)
        let center = NotificationCenter.default
        return [
            center.addObserver(forName: background, object: nil, queue: nil) { _ in
                Engine.shared.background()
                #if canImport(UIKit) && !os(watchOS)
                Task { @MainActor in await flushWithAssertion() }
                #else
                Task { await Engine.shared.flush(background: true) }
                #endif
            },
            center.addObserver(forName: foreground, object: nil, queue: nil) { _ in
                Engine.shared.foreground()
            }
        ]
        #endif
    }()

    #if canImport(UIKit) && !os(watchOS)
    @MainActor
    private static func flushWithAssertion() async {
        let app = UIApplication.shared
        let flush = Task { await Engine.shared.flush(background: true) }
        var assertion = UIBackgroundTaskIdentifier.invalid
        func endAssertion() {
            if assertion != .invalid {
                app.endBackgroundTask(assertion)
                assertion = .invalid
            }
        }
        assertion = app.beginBackgroundTask(withName: "PeriscopIQ.flush") {
            flush.cancel()
            endAssertion()
        }
        await flush.value
        endAssertion()
    }
    #endif
}

extension Engine {
    static let shared = Engine()
}
