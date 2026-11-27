import Foundation

/// Cohort-mode hashing (privacy spec §3.2, sdk-spec §9).
///
/// `cohortHash = hex(SHA-256(utf8(identifier + clientSalt)))` — 64 lowercase
/// hex characters. The raw identifier is never transmitted; only the hash is sent.
enum Cohort {
    static func hash(identifier: String, clientSalt: String) -> String {
        let message = Data((identifier + clientSalt).utf8)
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
