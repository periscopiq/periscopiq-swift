import Foundation

/// Resolved environment and run context of the current process.
///
/// The SDK consults the probe at configure time and never infers the
/// environment from device or network signals. Tests inject their own probe
/// to control every branch without touching the host process.
internal protocol EnvironmentProbe: Sendable {
    /// The wire-schema environment the SDK should report when `environment`
    /// is not set explicitly.
    func environment() -> Environment

    /// Whether this run is inside an XCTest / Swift Testing harness.
    func testHarness() -> Bool

    /// Whether this run is inside a SwiftUI preview render.
    func isPreview() -> Bool
}

/// The default probe.
///
/// Environment: DEBUG builds report `.debug`; release builds on Apple platforms
/// check the App Store receipt for a TestFlight (`sandboxReceipt`) bundle; all
/// other builds report `.production`. A compile-time DEBUG build is the only
/// signal that is always certain; every other signal is a best-effort read of
/// the host bundle.
///
/// Preview: best-effort — the `XCODE_RUNNING_FOR_PREVIEWS` marker Xcode sets
/// in preview runtimes, with the older `XCODE_RUNNING_FROM_PREVIEW` marker
/// retained as a harmless fallback.
internal struct DefaultEnvironmentProbe: EnvironmentProbe {

    func environment() -> Environment {
        #if DEBUG
        return .debug
        #else
        #if canImport(UIKit) || canImport(AppKit) || canImport(WatchKit)
        if let receipt = Bundle.main.appStoreReceiptURL,
           receipt.lastPathComponent == "sandboxReceipt" {
            return .testflight
        }
        #endif
        return .production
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
