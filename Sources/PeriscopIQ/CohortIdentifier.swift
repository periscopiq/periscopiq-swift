import Foundation
#if canImport(Security)
import Security
#endif
#if canImport(UIKit)
import UIKit
#endif
#if os(watchOS) && canImport(WatchKit)
import WatchKit
#endif

/// Cohort identifier source (privacy spec §3.1–3.2, sdk-spec §9).
///
/// Cohort mode only — Zero-ID never builds or reads any of this. The raw
/// identifier never leaves the device; only its SHA-256 hash (with the
/// app-supplied `clientSalt`) is ever sent.
internal protocol CohortIdentifierSource: Sendable {
    /// The raw identifier, or the documented fallback when the platform
    /// identifier is unavailable (e.g. IDFV before the first unlock).
    func identifier(appID: String, appVersion: String?) -> String
}

/// The one-time legacy cleanup hook: deletes any legacy PeriscopIQ Keychain
/// seed item in Cohort mode. Cohort mode only — Zero-ID never calls it.
internal protocol LegacySeedCleanup: Sendable {
    func deleteLegacySeed(appID: String)
}

enum CohortIdentifier {

    /// Fallback string for platforms with an IDFV-style source: a fixed,
    /// non-unique-per-user string derived from the platform and the app version.
    static func fallback(platform: String, appVersion: String?) -> String {
        "\(platform)-fallback-\(appVersion ?? "unknown")"
    }

    /// Static identifier for Linux/other: derived from the platform and the app
    /// version, and documented as NOT unique per user.
    static func linux(platform: String, appVersion: String?) -> String {
        "\(platform)-static-\(appVersion ?? "unknown")"
    }

    /// Builds the platform-appropriate identifier source. Called lazily on the
    /// first event that needs delivery in Cohort mode; the result is cached for
    /// the lifetime of the process.
    static func platformSource(appID: String) -> any CohortIdentifierSource {
        #if os(watchOS) && canImport(WatchKit)
        return IDFVCohortIdentifierSource(
            platform: "watch",
            readIDFV: { WKInterfaceDevice.current().identifierForVendor?.uuidString }
        )
        #elseif canImport(UIKit)
        #if os(visionOS)
        return IDFVCohortIdentifierSource(
            platform: "vision",
            readIDFV: { UIDevice.current.identifierForVendor?.uuidString }
        )
        #elseif os(tvOS)
        return IDFVCohortIdentifierSource(
            platform: "tv",
            readIDFV: { UIDevice.current.identifierForVendor?.uuidString }
        )
        #else
        return IDFVCohortIdentifierSource(
            platform: "ios",
            readIDFV: { UIDevice.current.identifierForVendor?.uuidString }
        )
        #endif
        #elseif os(macOS)
        return MacOSCohortIdentifierSource(defaults: UserDefaults(suiteName: suiteName(appID: appID))!)
        #else
        #if os(Linux)
        return StaticCohortIdentifierSource(platform: "linux")
        #else
        return StaticCohortIdentifierSource(platform: "other")
        #endif
        #endif
    }

    /// The `UserDefaults` suite name scoped to the app ID (macOS).
    static func suiteName(appID: String) -> String {
        "app.periscopiq.swift." + appID
    }

    #if canImport(Security)
    /// One-time deletion of any legacy PeriscopIQ Keychain seed item (the old
    /// SDK-managed random install value). Called once per process in Cohort
    /// mode; never read again.
    struct LegacyKeychainSeedCleanup: LegacySeedCleanup {
        func deleteLegacySeed(appID: String) {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "app.periscopiq.swift",
                kSecAttrAccount as String: "cohort.installValue." + appID,
            ]
            SecItemDelete(query as CFDictionary)
        }
    }
    #endif
}

/// The real Apple-platform source: `identifierForVendor`, with the fixed
/// platform+version fallback when it is not available yet (before the first
/// unlock).
struct IDFVCohortIdentifierSource: CohortIdentifierSource {
    let platform: String
    let readIDFV: @Sendable () -> String?

    func identifier(appID: String, appVersion: String?) -> String {
        readIDFV() ?? CohortIdentifier.fallback(platform: platform, appVersion: appVersion)
    }
}

/// macOS: a random UUID, generated once and persisted in a UserDefaults suite
/// scoped to the app ID (`app.periscopiq.swift.<appID>`).
/// `UserDefaults` is documented as thread-safe — the conformance is unchecked.
struct MacOSCohortIdentifierSource: CohortIdentifierSource, @unchecked Sendable {
    static let key = "identifier"
    let defaults: UserDefaults

    func identifier(appID: String, appVersion: String?) -> String {
        if let existing = defaults.string(forKey: Self.key), !existing.isEmpty { return existing }
        let uuid = UUID().uuidString
        defaults.set(uuid, forKey: Self.key)
        return uuid
    }
}

/// Linux/other: a static string derived from the platform and the app version,
/// documented as NOT unique per user.
struct StaticCohortIdentifierSource: CohortIdentifierSource {
    let platform: String

    func identifier(appID: String, appVersion: String?) -> String {
        CohortIdentifier.linux(platform: platform, appVersion: appVersion)
    }
}
