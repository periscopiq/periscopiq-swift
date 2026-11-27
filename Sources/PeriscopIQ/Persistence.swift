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
/// The Zero-ID path never writes through this seam. Cohort mode (#117) will
/// use it for host-scoped state.
internal protocol DefaultsSeam: Sendable {
    func setValue(_ value: Bool, forKey key: String)
    func value(forKey key: String) -> Bool
}

/// Secure key-value storage seam.
///
/// The SDK uses this only for consented Cohort identity and opt-in version
/// detection, or to delete that data after withdrawal. Tests inject fakes.
internal protocol SecuredSeam: Sendable {
    func storeData(_ data: Data, forKey key: String) throws
    func data(forKey key: String) throws -> Data?
    /// Removes the stored value for a key. A missing value is not an error.
    func deleteData(forKey key: String) throws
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
    var secured: (any SecuredSeam)? = nil
    var files: (any FileSeam)? = nil
}

