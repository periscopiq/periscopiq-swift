import Foundation

/// Host-owned persistence for the app-level opt-out preference.
///
/// The host supplies the durable preference at configuration time through
/// ``Options/optOutPreference`` — persisting it is the host's responsibility.
/// The store is invoked to persist the preference after an opt-out/opt-in
/// transition; ``PeriscopIQ/optOut()`` and ``PeriscopIQ/optIn()`` complete
/// after this callback finishes.
public protocol OptOutStore: Sendable {
    /// Persists the preference after an opt-out/opt-in transition.
    func save(_ optedOut: Bool) async
}

// MARK: - Internal persistence seams

/// Key/value preferences seam.
///
/// The Zero-ID path never writes through this seam. Cohort mode never writes
/// through this seam either — the cohort identifier lives in the platform
/// source (see ``CohortIdentifier``), never in a preferences domain of its own.
internal protocol DefaultsSeam: Sendable {
    func setValue(_ value: Bool, forKey key: String)
    func value(forKey key: String) -> Bool
}

/// File-system seam.
///
/// The Zero-ID path never writes through this seam. It is reserved for the
/// planned Cohort mode and for tests that inject recording fakes.
internal protocol FileSeam: Sendable {
    func writeData(_ data: Data, to destination: URL) throws
    func data(from source: URL) throws -> Data
}

/// Every internal persistence seam the SDK can take. Zero-ID invokes none of
/// them; tests inject recording fakes to prove that.
struct PersistenceSeams: Sendable {
    var defaults: (any DefaultsSeam)? = nil
    /// Legacy Keychain-seed cleanup (one-time deletion, Cohort mode only).
    var legacySeedCleanup: (any LegacySeedCleanup)? = nil
    var files: (any FileSeam)? = nil
}
