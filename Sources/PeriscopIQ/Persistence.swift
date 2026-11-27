import Foundation

/// Host-owned persistence for the app-level opt-out preference.
///
/// The SDK itself never stores anything. This hook — configured on the
/// ``Options`` passed to ``PeriscopIQ/configure(appID:ingestKey:options:)`` — is
/// the only app-level persistence the SDK performs, and it is entirely the
/// host's own. In Zero-ID mode the host is responsible for whether (and how)
/// the preference is persisted; the SDK itself never writes to any store.
public protocol OptOutStore: Sendable {
    /// The persisted preference. Returns `true` when the app is opted out.
    func load() -> Bool

    /// Persists the preference. Called on opt-out/opt-in transitions.
    func save(_ optedOut: Bool)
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

/// Secure storage seam (key-value secure store, e.g. an app-secure store).
///
/// The Zero-ID path never writes through this seam. The planned Cohort-mode
/// install value (privacy spec §3.1) is the expected secured-store user.
internal protocol SecuredSeam: Sendable {
    func storeData(_ data: Data, forKey key: String) throws
    func data(forKey key: String) -> Data?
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

