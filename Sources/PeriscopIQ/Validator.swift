import Foundation

/// A small, strict, typed JSON DOM. Decoded via JSONDecoder so that
/// booleans, integers and decimals are distinguishable (JSONSerialization
/// `as? Bool` and `as? Int` semantics are not type-safe).
enum JSONValue: Decodable, Equatable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case null

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let i = try? c.decode(Int64.self) { self = .integer(i); return }
        if let d = try? c.decode(Double.self) { self = .number(d); return }
        if c.decodeNil() { self = .null; return }
        if let obj = try? c.decode([String: JSONValue].self) { self = .object(obj); return }
        if let arr = try? c.decode([JSONValue].self) { self = .array(arr); return }
        throw DecodingError.dataCorruptedError(
            in: c,
            debugDescription: "Unsupported JSON value"
        )
    }
}

struct BatchIssue: Equatable, Sendable {
    var code: String
    var path: String
}

/// Structural, per-batch validation that mirrors the server-side validator in
/// `packages/schemas` (the same stable codes and the same first-failure
/// ordering). The SDK never fabricates values — every rule enforced here is
/// a rule the server enforces.
enum BatchValidator {

    static let maxBatchBytes = 64 * 1024

    static let nameRegex = try! NSRegularExpression(
        pattern: #"^[a-z][a-z0-9_.]{0,63}$"#, options: []
    )
    static let appIDRegex = try! NSRegularExpression(
        pattern: #"^app_[A-Za-z0-9_-]{8,64}$"#, options: []
    )
    static let semverRegex = try! NSRegularExpression(
        pattern: #"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$"#,
        options: []
    )
    static let localeRegex = try! NSRegularExpression(
        pattern: #"^[a-z]{2,3}(?:-[A-Za-z]{2,4}){0,3}$"#, options: []
    )
    static let cohortHashRegex = try! NSRegularExpression(
        pattern: #"^[0-9a-f]{64}$"#, options: []
    )

    static let platformValues: Set<String> = ["ios", "android", "web", "macos", "windows", "linux", "other"]
    static let deviceClassValues: Set<String> = ["phone", "tablet", "desktop", "tv", "watch", "headset"]
    static let envValues: Set<String> = ["production", "testflight", "debug"]
    static let privacyModeValues: Set<String> = ["zero_id", "cohort"]
    static let eventTypeValues: Set<String> = ["view", "feature", "event", "value"]

    // ECMAScript String.trim() whitespace, including BOM and excluding U+0085.
    private static let jsWhitespace = CharacterSet(
        charactersIn: "\u{0009}\u{000A}\u{000B}\u{000C}\u{000D} \u{00A0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}"
    )

    static let maxSafeInteger: Int64 = 9_007_199_254_740_991

    /// Validates a raw JSON string of a batch envelope. Returns a list of
    /// stable-code issues (an empty list means the batch is valid).
    static func validateBatch(rawJSON: String) -> [BatchIssue] {
        // 1. Byte cap — BEFORE parsing.
        if rawJSON.utf8.count > maxBatchBytes {
            return [BatchIssue(code: "E_BATCH_TOO_LARGE", path: "")]
        }

        // 2. Parse.
        guard let data = rawJSON.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data)
        else {
            return [BatchIssue(code: "E_PARSE", path: "")]
        }

        // 3. Shape — the shared wire schema (strict).
        var errors: [BatchIssue] = []
        guard case let .object(top) = value else {
            return [BatchIssue(code: "E_PARSE", path: "")]
        }

        let allowed = Set(["v", "appId", "env", "sdk", "privacyMode", "context", "events"])
        if !Set(top.keys).isSubset(of: allowed) {
            errors.append(BatchIssue(code: "E_UNKNOWN_FIELD", path: ""))
        }

        // v — required, literal 1
        let versionOK: Bool = {
            if case .integer(let n) = top["v"] ?? .null { return n == 1 }
            return false
        }()
        if !versionOK {
            errors.append(BatchIssue(code: "E_VERSION", path: "v"))
        }

        // appId — required, pattern
        let appIDOK: Bool = {
            if case let .string(s) = top["appId"] ?? .null { return matches(appIDRegex, s) }
            return false
        }()
        if !appIDOK {
            errors.append(BatchIssue(code: "E_APP_ID", path: "appId"))
        }

        // env — required, known value
        let envOK: Bool = {
            if case let .string(s) = top["env"] ?? .null { return envValues.contains(s) }
            return false
        }()
        if !envOK {
            errors.append(BatchIssue(code: "E_ENV", path: "env"))
        }

        // privacyMode — required, known value
        let privacyModeOK: Bool = {
            if case let .string(s) = top["privacyMode"] ?? .null { return privacyModeValues.contains(s) }
            return false
        }()
        if !privacyModeOK {
            errors.append(BatchIssue(code: "E_PRIVACY_MODE", path: "privacyMode"))
        }

        // sdk
        validateSDK(top["sdk"], errors: &errors)

        // context
        validateContext(top["context"], errors: &errors)

        // events
        var events: [JSONValue] = []
        let privacyMode = (top["privacyMode"].flatMap { asStringAllowed($0) }) ?? "zero_id"
        validateEvents(top["events"], errors: &errors)
        if case let .array(rawEvents) = top["events"] ?? .null {
            events = rawEvents
        }

        // 4. Semantic per-mode rules.
        validateModeSemantics(events: events, privacyMode: privacyMode, errors: &errors)

        return errors
    }

    private static func asStringAllowed(_ value: JSONValue) -> String? {
        if case let .string(s) = value { return s }
        return nil
    }

    private static func validateSDK(_ value: JSONValue?, errors: inout [BatchIssue]) {
        guard let value else {
            errors.append(BatchIssue(code: "E_SDK", path: "sdk"))
            return
        }
        guard case let .object(obj) = value else {
            errors.append(BatchIssue(code: "E_SDK", path: "sdk"))
            return
        }
        if !Set(obj.keys).isSubset(of: ["name", "version"]) {
            errors.append(BatchIssue(code: "E_SDK", path: "sdk"))
        }
        switch obj["name"] {
        case .string(let s):
            if s.isEmpty || s.utf16.count > 64 {
                errors.append(BatchIssue(code: "E_SDK", path: "sdk.name"))
            }
        default:
            errors.append(BatchIssue(code: "E_SDK", path: "sdk.name"))
        }
        switch obj["version"] {
        case .string(let s):
            if !matches(semverRegex, s) {
                errors.append(BatchIssue(code: "E_SDK", path: "sdk.version"))
            }
        default:
            errors.append(BatchIssue(code: "E_SDK", path: "sdk.version"))
        }
    }

    private static func validateContext(_ value: JSONValue?, errors: inout [BatchIssue]) {
        guard let value else {
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context"))
            return
        }
        guard case let .object(obj) = value else {
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context"))
            return
        }
        if !Set(obj.keys).isSubset(of: ["platform", "osMajor", "deviceClass", "appVersion", "locale"]) {
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context"))
        }
        // platform — required
        switch obj["platform"] {
        case .string(let s) where platformValues.contains(s):
            break
        default:
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context.platform"))
        }
        // osMajor — required, integer >= 0
        switch jsonInt(obj["osMajor"]) {
        case .some(let n) where n >= 0:
            break
        default:
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context.osMajor"))
        }
        // deviceClass — required
        switch obj["deviceClass"] {
        case .string(let s) where deviceClassValues.contains(s):
            break
        default:
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context.deviceClass"))
        }
        // appVersion — required, semver
        switch obj["appVersion"] {
        case .string(let s) where matches(semverRegex, s):
            break
        default:
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context.appVersion"))
        }
        // locale — required, pattern
        switch obj["locale"] {
        case .string(let s) where matches(localeRegex, s):
            break
        default:
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context.locale"))
        }
    }

    private static func validateEvents(_ value: JSONValue?, errors: inout [BatchIssue]) {
        guard let value else {
            errors.append(BatchIssue(code: "E_EVENTS_TYPE", path: "events"))
            return
        }
        guard case let .array(events) = value else {
            errors.append(BatchIssue(code: "E_EVENTS_TYPE", path: "events"))
            return
        }
        if events.isEmpty {
            errors.append(BatchIssue(code: "E_NO_EVENTS", path: "events"))
            return
        }
        if events.count > 100 {
            errors.append(BatchIssue(code: "E_TOO_MANY_EVENTS", path: "events"))
            return
        }
        for (index, raw) in events.enumerated() {
            validateEvent(raw: raw, path: "events.\(index)", errors: &errors)
        }
    }

    private static func validateEvent(raw: JSONValue, path: String, errors: inout [BatchIssue]) {
        guard case let .object(obj) = raw else {
            errors.append(BatchIssue(code: "E_EVENT_TYPE", path: path))
            return
        }

        if obj["type"] == .string("session") {
            validateSession(obj, path: path, errors: &errors)
            return
        }

        var allowed: Set<String> = ["type", "name", "ts", "params", "cohortHash", "sessionSeq"]
        if obj["type"] == .string("value") { allowed.formUnion(["value", "unit"]) }
        if !Set(obj.keys).isSubset(of: allowed) {
            errors.append(BatchIssue(code: "E_UNKNOWN_FIELD", path: path))
        }

        guard case .string(let eventType) = obj["type"], eventTypeValues.contains(eventType) else {
            errors.append(BatchIssue(code: "E_EVENT_TYPE", path: "\(path).type"))
            return
        }

        // name — required, grammar
        switch obj["name"] {
        case .string(let s) where matches(nameRegex, s):
            break
        default:
            errors.append(BatchIssue(code: "E_NAME_GRAMMAR", path: "\(path).name"))
        }

        // ts — required, integer >= 0
        switch jsonInt(obj["ts"]) {
        case .some(let n) where n >= 0:
            break
        default:
            errors.append(BatchIssue(code: "E_TS_PRECISION", path: "\(path).ts"))
        }

        // params
        validateParams(obj["params"], path: path, errors: &errors)

        // value (required for value events)
        if eventType == "value" {
            switch obj["value"] {
            case .number(let d) where d.isFinite:
                break
            case .integer:
                break
            default:
                errors.append(BatchIssue(code: "E_VALUE_REQUIRED", path: "\(path).value"))
            }
        }

        // unit — optional, string <= 32 chars
        if let unit = obj["unit"] {
            switch unit {
            case .string(let s) where s.utf16.count <= 32:
                break
            default:
                errors.append(BatchIssue(code: "E_UNIT", path: "\(path).unit"))
            }
        }

        // cohortHash — optional, 64 lowercase hex
        if let cohortHash = obj["cohortHash"] {
            switch cohortHash {
            case .string(let s) where matches(cohortHashRegex, s):
                break
            default:
                errors.append(BatchIssue(code: "E_COHORT_FIELD_FORMAT", path: "\(path).cohortHash"))
            }
        }

        // sessionSeq — optional, integer >= 0
        if let sessionSeq = obj["sessionSeq"] {
            switch jsonInt(sessionSeq) {
            case .some(let n) where n >= 0:
                break
            default:
                errors.append(BatchIssue(code: "E_COHORT_FIELD_FORMAT", path: "\(path).sessionSeq"))
            }
        }
    }

    private static func validateSession(_ obj: [String: JSONValue], path: String, errors: inout [BatchIssue]) {
        let identifiers: Set<String> = ["sessionId", "session_id", "sessionID", "sid", "session_identifier"]
        if !identifiers.isDisjoint(with: obj.keys) {
            errors.append(BatchIssue(code: "E_SESSION_ID_FIELD", path: path))
        }
        if obj["sessionSeq"] != nil {
            errors.append(BatchIssue(code: "E_SESSION_SEQ", path: path))
        }
        let allowed: Set<String> = ["type", "ts", "durationBucket", "viewsBucket", "features", "cohortHash", "sessionSeq"]
        if !Set(obj.keys).subtracting(identifiers).isSubset(of: allowed) {
            errors.append(BatchIssue(code: "E_UNKNOWN_FIELD", path: path))
        }
        if jsonInt(obj["ts"]) == nil {
            errors.append(BatchIssue(code: "E_TS_PRECISION", path: path))
        }
        let durations: [JSONValue] = ["lt10s", "10-30s", "30s-1m", "1-3m", "3-10m", "10-30m", "30m+"].map(JSONValue.string)
        let views: [JSONValue] = ["0", "1", "2-3", "4-6", "7-10", "11-20", "21+"].map(JSONValue.string)
        if !durations.contains(obj["durationBucket"] ?? .null) || !views.contains(obj["viewsBucket"] ?? .null) {
            errors.append(BatchIssue(code: "E_SESSION_BUCKET", path: path))
        }
        if let features = obj["features"] {
            if case .array(let names) = features {
                if names.count > 20 {
                    errors.append(BatchIssue(code: "E_TOO_MANY_FEATURES", path: path))
                }
                if names.contains(where: { name in
                    guard case .string(let text) = name else { return true }
                    return !matches(nameRegex, text)
                }) {
                    errors.append(BatchIssue(code: "E_FEATURE_GRAMMAR", path: path))
                }
            } else {
                errors.append(BatchIssue(code: "E_FEATURE_GRAMMAR", path: path))
            }
        }
        if let hash = obj["cohortHash"], !matches(cohortHashRegex, asStringAllowed(hash) ?? "") {
            errors.append(BatchIssue(code: "E_COHORT_FIELD_FORMAT", path: path))
        }
    }

    private static func validateParams(_ value: JSONValue?, path: String, errors: inout [BatchIssue]) {
        guard let value else { return }
        guard case let .object(params) = value else {
            errors.append(BatchIssue(code: "E_PARAM_VALUE", path: "\(path).params"))
            return
        }
        if params.count > 10 {
            errors.append(BatchIssue(code: "E_TOO_MANY_PARAMS", path: "\(path).params"))
            return
        }
        for (key, value) in params {
            if key.isEmpty || key.utf16.count > 32 || key != key.trimmingCharacters(in: jsWhitespace) {
                errors.append(BatchIssue(code: "E_PARAM_KEY", path: "\(path).params"))
                continue
            }
            switch value {
            case .string(let s) where s.utf16.count <= 100:
                break
            case .string:
                errors.append(BatchIssue(code: "E_PARAM_VALUE", path: "\(path).params"))
            case .number(let d) where d.isFinite:
                break
            case .integer:
                break
            case .bool:
                break
            default:
                errors.append(BatchIssue(code: "E_PARAM_VALUE", path: "\(path).params"))
            }
        }
    }

    /// Semantic per-mode rules (privacy spec §4).
    private static func validateModeSemantics(events: [JSONValue], privacyMode: String, errors: inout [BatchIssue]) {
        for (index, raw) in events.enumerated() {
            guard case let .object(obj) = raw else { continue }
            let prefix = "events.\(index)"
            // ts quantization (zero_id)
            if privacyMode == "zero_id" {
                if let ts = jsonInt(obj["ts"]), ts % 60 != 0 {
                    errors.append(BatchIssue(code: "E_TS_PRECISION", path: "\(prefix).ts"))
                }
                if let cohortHash = obj["cohortHash"], cohortHash != .null {
                    errors.append(BatchIssue(code: "E_COHORT_FIELD_IN_ZERO_ID", path: "\(prefix).cohortHash"))
                }
                if let sessionSeq = obj["sessionSeq"], sessionSeq != .null {
                    errors.append(BatchIssue(code: "E_COHORT_FIELD_IN_ZERO_ID", path: "\(prefix).sessionSeq"))
                }
            } else if privacyMode == "cohort" {
                if obj["cohortHash"] == nil {
                    errors.append(BatchIssue(code: "E_COHORT_FIELD_FORMAT", path: "\(prefix).cohortHash"))
                }
            }
        }
    }

    // MARK: - Helpers

    private static func jsonInt(_ value: JSONValue?) -> Int64? {
        switch value {
        case .integer(let n) where (0...maxSafeInteger).contains(n): return n
        case .number(let d) where d.isFinite && d == d.rounded() && d >= 0 && d <= Double(maxSafeInteger):
            return Int64(d)
        default: return nil
        }
    }

    static func matches(_ regex: NSRegularExpression, _ s: String) -> Bool {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return regex.firstMatch(in: s, range: range)?.range == range
    }
}

extension BatchValidator {
    /// Validates a single, already-constructed event before it is buffered.
    /// Returns the stable error code of the first failure, or `nil`.
    static func eventValidationCode(
        type: EventType,
        name: String,
        ts: Int64,
        params: [String: ParamValue]?,
        value: Double?,
        unit: String?,
        privacyMode: PrivacyMode
    ) -> String? {
        guard matches(nameRegex, name) else { return "E_NAME_GRAMMAR" }
        guard (0...maxSafeInteger).contains(ts) else { return "E_TS_PRECISION" }
        if privacyMode == .zeroId && ts % 60 != 0 { return "E_TS_PRECISION" }

        if type == .value {
            guard let value = value, value.isFinite else { return "E_VALUE_REQUIRED" }
        }
        if type != .value && (value != nil || unit != nil) { return "E_UNKNOWN_FIELD" }
        if let unit, unit.utf16.count > 32 { return "E_UNIT" }

        if let params = params {
            if params.count > 10 { return "E_TOO_MANY_PARAMS" }
            for (key, value) in params {
                if key.isEmpty || key.utf16.count > 32
                    || key != key.trimmingCharacters(in: jsWhitespace)
                {
                    return "E_PARAM_KEY"
                }
                switch value {
                case .string(let s):
                    if s.utf16.count > 100 { return "E_PARAM_VALUE" }
                case .number(let d):
                    if !d.isFinite { return "E_PARAM_VALUE" }
                case .boolean:
                    break
                }
            }
        }
        return nil
    }
}
