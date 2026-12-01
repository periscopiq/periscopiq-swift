import Foundation

#if canImport(StoreKit)
import StoreKit
#endif

/// Resolved environment and run context of the current process.
///
/// The SDK consults the probe at configure time and never infers the
/// environment from device or network signals. Tests inject their own probe
/// to control every branch without touching the host process.
internal protocol EnvironmentProbe: Sendable {
    /// The wire-schema environment the SDK should report when `environment`
    /// is not set explicitly. Async because the StoreKit reading is async.
    func environment() async -> Environment

    /// Whether this run is inside an XCTest / Swift Testing harness.
    func testHarness() -> Bool

    /// Whether this run is inside a SwiftUI preview render.
    func isPreview() -> Bool
}

/// The coarse Apple App Store environment, read from the cached/verified App
/// Store state. Never probed by launching a restore or an Apple ID prompt —
/// the live reading returns `nil` whenever the environment cannot be read
/// (unit-test runs, non-App-Store installs, platforms without StoreKit).
internal enum AppStoreEnvironment: Sendable {
    case production
    case sandbox
    case xcode
}

/// The default probe.
///
/// Environment: DEBUG builds report `.debug`; other builds read the coarse
/// StoreKit `AppStore.Environment` from `AppTransaction.shared` (cached/verified
/// only, never a restore or an Apple ID prompt) and map it:
/// `.production` → `.production`, `.sandbox` → `.testflight`, `.xcode` → `.debug`.
/// When the environment cannot be read the probe reports a safe default of
/// `.production`. A compile-time DEBUG build is the only signal that is always
/// certain; every other signal is a best-effort read.
///
/// Preview: best-effort — the `XCODE_RUNNING_FOR_PREVIEWS` marker Xcode sets
/// in preview runtimes, with the older `XCODE_RUNNING_FROM_PREVIEW` marker
/// retained as a harmless fallback.
internal struct DefaultEnvironmentProbe: EnvironmentProbe {
    /// Reads the coarse App Store environment. Nil means the read is unavailable.
    let appStoreEnvironment: @Sendable () async -> AppStoreEnvironment?

    init() {
        self.appStoreEnvironment = Self.liveStoreKitReading
    }

    init(appStoreEnvironment: @escaping @Sendable () async -> AppStoreEnvironment?) {
        self.appStoreEnvironment = appStoreEnvironment
    }

    /// Live StoreKit reading. Inspects the cached/verified transaction result
    /// only — it never launches a restore or an Apple ID prompt.
    static func liveStoreKitReading() async -> AppStoreEnvironment? {
        #if canImport(StoreKit)
        do {
            let result = try await AppTransaction.shared
            let payload = try result.payloadValue
            if payload.environment == .production { return .production }
            if payload.environment == .sandbox { return .sandbox }
            if payload.environment == .xcode { return .xcode }
            return .production
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    /// Reads the coarse environment, then maps it. Never fails.
    private func resolve() async -> Environment {
        Self.resolveEnvironment(
            debugBuild: Self.isDebugBuild,
            appStore: await appStoreEnvironment()
        )
    }

    /// Maps the coarse environment to the SDK environment tag, combining the
    /// compile-time DEBUG default with the StoreKit reading.
    static func resolveEnvironment(debugBuild: Bool, appStore: AppStoreEnvironment?) -> Environment {
        if debugBuild { return .debug }
        if let appStore { return environmentFor(appStore) }
        return .production
    }

    /// Maps the coarse StoreKit environment to the SDK environment tag.
    static func environmentFor(_ appStore: AppStoreEnvironment) -> Environment {
        switch appStore {
        case .production: return .production
        case .sandbox: return .testflight
        case .xcode: return .debug
        }
    }

    func environment() async -> Environment {
        await resolve()
    }

    /// Compile-time DEBUG flag, matching the build configuration.
    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    func testHarness() -> Bool {
        PlatformContext.isTestHarness
    }

    func isPreview() -> Bool {
        #if canImport(SwiftUI)
        let environment = ProcessInfo.processInfo.environment
        return environment["XCODE_RUNNING_FOR_PREVIEWS"] != nil
            || environment["XCODE_RUNNING_FROM_PREVIEW"] != nil
        #else
        return false
        #endif
    }
}
