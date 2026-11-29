import Foundation
@testable import PeriscopIQ

/// Minimal transcription of the ingest server's event rules for diagnostics.
///
/// Source (read-only monorepo, `periscopiq.com`):
/// - `packages/schemas/src/index.ts`: `NAME_REGEX`, `APP_EVENT_NAMES`, `validateAppEventNamespace`,
///   `DURATION_HISTOGRAM_BUCKETS`, `eventSchema` (value and error variants),
///   `validateModeSemantics`.
/// - `packages/privacy/src/fields.ts`: `DIAGNOSTIC_DOMAIN_GRAMMAR`, `DIAGNOSTIC_NAME_GRAMMAR`,
///   `DIAGNOSTIC_CODE_GRAMMAR`.
/// Re-transcribe when those files change; the server is authoritative.
enum ServerSchemaFixture {
    static let nameRegex = #"^[a-z][a-z0-9_.]{0,63}$"#
    static let appEventNames: Set<String> = [
        "app.launch", "app.foreground", "app.firstLaunchOfVersion", "app.update"
    ]
    static let histogramBuckets: Set<String> = [
        "lt_1ms", "1_2ms", "2_4ms", "4_8ms", "8_16ms", "16_32ms", "32_64ms", "64_128ms",
        "128_256ms", "256_512ms", "512_1024ms", "1024_2048ms", "2048_4096ms", "4096_8192ms",
        "8192_16384ms", "16384_32768ms", "32768ms_plus"
    ]
    static let valueKeys: Set<String> = ["type", "name", "ts", "params", "value", "unit", "durationBucket", "cohortHash", "sessionSeq"]
    static let errorKeys: Set<String> = ["type", "domain", "name", "code", "ts"]
    static let errorDomainRegex = #"^[a-z][a-z0-9_.-]{0,31}$"#
    static let errorNameRegex = #"^[a-z][a-z0-9_.-]{0,63}$"#
    static let errorCodeRegex = #"^[A-Za-z][A-Za-z0-9_.-]{0,31}$"#

    private static func matches(_ pattern: String, _ value: JSONValue?) -> Bool {
        guard case .string(let string)? = value else { return false }
        return string.range(of: pattern, options: .regularExpression) == string.startIndex..<string.endIndex
    }

    /// Reasons the server would reject a zero-ID diagnostic event; empty when accepted.
    static func violations(_ event: [String: JSONValue]) -> [String] {
        var problems: [String] = []
        guard case .string(let type)? = event["type"] else { return ["type"] }
        if case .integer(let ts)? = event["ts"], ts >= 0, ts % 60 == 0 {} else { problems.append("ts") }
        if case .string(let name)? = event["name"], name.hasPrefix("app."),
           !(appEventNames.contains(name) && type == "event") {
            problems.append("E_RESERVED_NAME")
        }
        switch type {
        case "value":
            if !Set(event.keys).isSubset(of: valueKeys) { problems.append("E_UNKNOWN_FIELD") }
            if !matches(nameRegex, event["name"]) { problems.append("E_NAME_GRAMMAR") }
            if let bucket = event["durationBucket"] {
                guard case .string(let value) = bucket, histogramBuckets.contains(value) else {
                    problems.append("durationBucket")
                    break
                }
                if event["value"] != nil || event["unit"] != nil { problems.append("E_DURATION_VALUE") }
            } else if event["value"] == nil {
                problems.append("E_VALUE_REQUIRED")
            }
        case "error":
            if !Set(event.keys).isSubset(of: errorKeys) { problems.append("E_UNKNOWN_FIELD") }
            if !matches(errorDomainRegex, event["domain"]) { problems.append("domain") }
            if !matches(errorNameRegex, event["name"]) { problems.append("name") }
            if !matches(errorCodeRegex, event["code"]) { problems.append("code") }
        default:
            problems.append("not a diagnostic type")
        }
        return problems
    }
}
