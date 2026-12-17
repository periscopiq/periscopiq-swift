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
    /// The raw identifier, or nil when the platform
    /// identifier is unavailable (e.g. IDFV before the first unlock).
    func identifier(appID: String, appVersion: String?) -> String?
}

/// The one-time legacy cleanup hook: deletes any legacy PeriscopIQ Keychain
/// seed item in Cohort mode. Cohort mode only — Zero-ID never calls it.
internal protocol LegacySeedCleanup: Sendable {
    func deleteLegacySeed(appID: String)
}

enum CohortIdentifier {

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
        return UnavailableCohortIdentifierSource()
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

/// IDFV may be unavailable before first unlock. Retry on later activity.
struct IDFVCohortIdentifierSource: CohortIdentifierSource {
    let platform: String
    let readIDFV: @Sendable () -> String?

    func identifier(appID: String, appVersion: String?) -> String? {
        readIDFV()
    }
}

/// macOS: a random UUID, generated once and persisted in a UserDefaults suite
/// scoped to the app ID (`app.periscopiq.swift.<appID>`).
/// `UserDefaults` is documented as thread-safe — the conformance is unchecked.
struct MacOSCohortIdentifierSource: CohortIdentifierSource, @unchecked Sendable {
    static let key = "identifier"
    let defaults: UserDefaults

    func identifier(appID: String, appVersion: String?) -> String? {
        if let existing = defaults.string(forKey: Self.key), !existing.isEmpty { return existing }
        let uuid = UUID().uuidString
        defaults.set(uuid, forKey: Self.key)
        return uuid
    }
}

/// No supported platform source. A host may supply an approved source.
struct UnavailableCohortIdentifierSource: CohortIdentifierSource {
    func identifier(appID: String, appVersion: String?) -> String? { nil }
}
