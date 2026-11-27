import Foundation
/// Cohort-mode seed and hashing (privacy spec §3.1–3.2, spec/sdk-spec.md §9).
///
/// The install value is 16 random bytes rendered as 32 lowercase hex characters. It is never
/// transmitted — only the `cohortHash` (SHA-256 of utf8(installValue + appId), 64 lowercase hex)
/// is sent. The install value is the only client-side secret the SDK persists.
enum Cohort {
    static func seedKey(appID: String) -> String { "cohort.installValue." + appID }
    static func versionKey(appID: String) -> String { "cohort.lastVersion." + appID }

    static func isInstallValue(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Generates a fresh install value: 16 random bytes → 32 lowercase hex characters.
    ///
    /// Uses `SystemRandomNumberGenerator` (cryptographically secure) — never a weak seed.
    static func generateInstallValue() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The `cohortHash` for an install value and app id — the pinned §9 derivation.
    static func cohortHash(installValue: String, appID: String) -> String {
        let message = Data((installValue + appID).utf8)
        return SHA256.hash(message).map { String(format: "%02x", $0) }.joined()
    }

    /// The coarse `"major.minor"` bucket for a semver version string (e.g. `2.3.1-rc.1` → `2.3`).
    /// Returns `nil` for a string that has no numeric major.minor prefix.
    static func majorMinor(_ version: String) -> String? {
        guard BatchValidator.matches(BatchValidator.semverRegex, version) else { return nil }
        let bucket = version.split(separator: ".", maxSplits: 2).prefix(2).joined(separator: ".")
        return bucket.utf16.count <= 100 ? bucket : nil
    }
}
