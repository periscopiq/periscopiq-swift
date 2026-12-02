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
    /// Shape-level grammar for the reserved `app.*` namespace — shape-valid only; the
    /// semantic gate rejects anything but the documented names (#177).
    static let appNameRegex = try! NSRegularExpression(
        pattern: #"^app\.[a-z][a-zA-Za-z0-9_.]{0,63}$"#, options: []
    )
    /// Info-event value grammar: boolean or short enum token (#176).
    static let infoValueRegex = try! NSRegularExpression(
        pattern: #"^[a-z0-9][a-z0-9_.-]{0,31}$"#, options: []
    )
    /// `app.update`'s `fromVersion` grammar — a coarse major.minor bucket (e.g. `2.3`).
    static let versionBucketRegex = try! NSRegularExpression(
        pattern: #"^[0-9]+\.[0-9]+$"#, options: []
    )
    /// Flow namespace grammar: lowercase letter then up to 47 chars of `[a-z0-9_-]` (1–48 chars).
    static let flowNameRegex = try! NSRegularExpression(
        pattern: #"^[a-z][a-z0-9_-]{0,47}$"#, options: []
    )
    /// Transition stage-name grammar — identical to the event-name grammar (1–64 chars).
    static let transitionStageRegex = nameRegex
    /// Transition param-key grammar: letter then up to 31 chars of `[A-Za-z0-9_.-]` (1–32 chars).
    static let transitionParamKeyRegex = try! NSRegularExpression(
        pattern: #"^[A-Za-z][A-Za-z0-9_.-]{0,31}$"#, options: []
    )

    /// Maximum params on a transition event — only low-cardinality segmentation keys.
    static let maxTransitionParams = 2
    /// Maximum step index on a transition event (1..20).
    static let maxTransitionStepIndex = 20

    /// Reserved `app.*` namespace prefix.
    static let appNamespacePrefix = "app."

    /// Value-event unit token grammar (privacy spec §2.3, sdk-spec §1.3):
    /// `^[a-z][a-z0-9_]{0,15}$` — at most 16 characters.
    static let unitRegex = try! NSRegularExpression(
        pattern: #"^[a-z][a-z0-9_]{0,15}$"#, options: []
    )
    static let errorDomainRegex = try! NSRegularExpression(
        pattern: #"^[a-z][a-z0-9_.-]{0,31}$"#, options: []
    )
    static let errorNameRegex = try! NSRegularExpression(
        pattern: #"^[a-z][a-z0-9_.-]{0,63}$"#, options: []
    )
    static let errorCodeRegex = try! NSRegularExpression(
        pattern: #"^[A-Za-z][A-Za-z0-9_.-]{0,31}$"#, options: []
    )

    /// Ingest number policy (sdk-spec §1.3): integers below 2^24 (identifier-like
    /// 10+ digit runs and 32-bit IPv4-as-integer shapes are rejected), non-integer
    /// floats with |v| ≤ 1e12.
    static func satisfiesNumberPolicy(_ value: Double) -> Bool {
        guard value.isFinite else { return false }
        if value == value.rounded() { return abs(value) < 16_777_216 }
        return abs(value) <= 1e12
    }

    /// Fields whose key looks like a session identifier — never accepted, in any mode.
    static let sessionIDFieldKeys: Set<String> = ["sessionid", "session_id", "sid", "session_identifier"]

    static let platformValues: Set<String> = ["ios", "android", "web", "macos", "windows", "linux", "tvos", "other"]
    static let deviceClassValues: Set<String> = ["phone", "tablet", "desktop", "tv", "watch", "headset"]
    static let envValues: Set<String> = ["production", "testflight", "debug"]
    static let privacyModeValues: Set<String> = ["zero_id", "cohort"]
    static let eventTypeValues: Set<String> = ["view", "feature", "event", "value", "error", "session", "info", "transition"]
    static let durationHistogramBuckets: Set<String> = [
        "lt_1ms", "1_2ms", "2_4ms", "4_8ms", "8_16ms", "16_32ms",
        "32_64ms", "64_128ms", "128_256ms", "256_512ms", "512_1024ms",
        "1024_2048ms", "2048_4096ms", "4096_8192ms", "8192_16384ms",
        "16384_32768ms", "32768ms_plus"
    ]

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

        let allowed = Set(["v", "appId", "env", "test", "sdk", "privacyMode", "context", "events"])
        if !Set(top.keys).isSubset(of: allowed) {
            errors.append(BatchIssue(code: "E_UNKNOWN_FIELD", path: ""))
        }
        if let test = top["test"], case .bool = test {
            // The test marker is optional and true-only when emitted by the SDK.
        } else if top["test"] != nil {
            errors.append(BatchIssue(code: "E_TEST", path: "test"))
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

        // 4. Semantic rules: the reserved `app.*` namespace, then the per-mode rules.
        if errors.isEmpty {
            validateAppEventNamespace(events: events, errors: &errors)
            validateModeSemantics(events: events, privacyMode: privacyMode, errors: &errors)
        }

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
                errors.append(BatchIssue(code: "E_SDK", path: "sdk"))
            }
        default:
            errors.append(BatchIssue(code: "E_SDK", path: "sdk"))
        }
        switch obj["version"] {
        case .string(let s):
            if !matches(semverRegex, s) {
                errors.append(BatchIssue(code: "E_SDK", path: "sdk"))
            }
        default:
            errors.append(BatchIssue(code: "E_SDK", path: "sdk"))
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
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context"))
        }
        // osMajor — required, integer >= 0
        switch jsonInt(obj["osMajor"]) {
        case .some(let n) where n >= 0:
            break
        default:
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context"))
        }
        // deviceClass — required
        switch obj["deviceClass"] {
        case .string(let s) where deviceClassValues.contains(s):
            break
        default:
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context"))
        }
        // appVersion — required, semver
        switch obj["appVersion"] {
        case .string(let s) where matches(semverRegex, s):
            break
        default:
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context"))
        }
        // locale — required, pattern
        switch obj["locale"] {
        case .string(let s) where matches(localeRegex, s):
            break
        default:
            errors.append(BatchIssue(code: "E_CONTEXT", path: "context"))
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

        // Session id-like field keys are rejected on ANY event, in any mode.
        if obj.keys.contains(where: { sessionIDFieldKeys.contains($0.lowercased()) }) {
            errors.append(BatchIssue(code: "E_SESSION_ID_FIELD", path: path))
            return
        }

        guard case .string(let eventType) = obj["type"] else {
            errors.append(BatchIssue(code: "E_EVENT_TYPE", path: "\(path).type"))
            return
        }

        if eventType == "session" {
            validateSession(obj, path: path, errors: &errors)
            return
        }
        if eventType == "info" {
            validateInfoEvent(obj, path: path, errors: &errors)
            return
        }
        if eventType == "error" {
            validateErrorEvent(obj, path: path, errors: &errors)
            return
        }
        if eventType == "transition" {
            validateTransitionEvent(obj, path: path, errors: &errors)
            return
        }

        var allowed: Set<String> = ["type", "name", "ts", "params", "cohortHash", "sessionSeq"]
        if eventType == "value" { allowed.formUnion(["value", "unit", "durationBucket"]) }
        if !Set(obj.keys).isSubset(of: allowed) {
            errors.append(BatchIssue(code: "E_UNKNOWN_FIELD", path: path))
        }

        guard eventTypeValues.contains(eventType) else {
            errors.append(BatchIssue(code: "E_EVENT_TYPE", path: "\(path).type"))
            return
        }

        // name — required, grammar (regular + reserved app.* shape)
        switch obj["name"] {
        case .string(let s) where matches(nameRegex, s) || matches(appNameRegex, s):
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

        // value (required for value events; same number policy)
        if eventType == "value" {
            if let bucket = obj["durationBucket"] {
                if case .string(let value) = bucket, durationHistogramBuckets.contains(value),
                   obj["value"] == nil, obj["unit"] == nil
                {
                    // Pre-bucketed diagnostics deliberately omit the raw sample.
                } else {
                    errors.append(BatchIssue(code: "E_VALUE_REQUIRED", path: "\(path).value"))
                }
            } else {
                switch obj["value"] {
                case .number(let d) where d.isFinite && satisfiesNumberPolicy(d):
                    break
                case .integer(let n) where n > -16_777_216 && n < 16_777_216:
                    break
                default:
                    errors.append(BatchIssue(code: "E_VALUE_REQUIRED", path: "\(path).value"))
                }
            }
        }

        // unit — optional, token grammar ^[a-z][a-z0-9_]{0,15}$
        if let unit = obj["unit"] {
            switch unit {
            case .string(let s) where matches(unitRegex, s):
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

    /// Transition events (#257): aggregate-only stage→stage edges. No `name`, no
    /// `sessionSeq`, no timestamps below minute grain in Zero-ID mode; `cohortHash`
    /// only in Cohort mode.
    private static func validateTransitionEvent(_ obj: [String: JSONValue], path: String, errors: inout [BatchIssue]) {
        if obj["sessionSeq"] != nil || obj["session_seq"] != nil {
            errors.append(BatchIssue(code: "E_SESSION_SEQ", path: path))
        }
        let allowed: Set<String> = ["type", "ts", "flow", "from", "to", "stepIndex", "params", "cohortHash", "sessionSeq", "session_seq"]
        if !Set(obj.keys).isSubset(of: allowed) {
            errors.append(BatchIssue(code: "E_UNKNOWN_FIELD", path: path))
        }

        // ts — required, integer >= 0
        switch jsonInt(obj["ts"]) {
        case .some(let n) where n >= 0:
            break
        default:
            errors.append(BatchIssue(code: "E_TS_PRECISION", path: "\(path).ts"))
        }

        // flow — required, bounded flow grammar, no identifier patterns
        switch obj["flow"] {
        case .string(let s) where !matches(flowNameRegex, s):
            errors.append(BatchIssue(code: "E_FLOW_GRAMMAR", path: "\(path).flow"))
        case .string(let s) where IdentifierHeuristics.looksIdentifierLike(s):
            errors.append(BatchIssue(code: "E_PII_REJECTED", path: "\(path).flow"))
        case .string:
            break
        default:
            errors.append(BatchIssue(code: "E_FLOW_GRAMMAR", path: "\(path).flow"))
        }

        // from / to — required, bounded stage grammar, no identifier patterns
        for key in ["from", "to"] {
            switch obj[key] {
            case .string(let s) where !matches(transitionStageRegex, s):
                errors.append(BatchIssue(code: "E_FLOW_GRAMMAR", path: "\(path).\(key)"))
            case .string(let s) where IdentifierHeuristics.looksIdentifierLike(s):
                errors.append(BatchIssue(code: "E_PII_REJECTED", path: "\(path).\(key)"))
            case .string:
                break
            default:
                errors.append(BatchIssue(code: "E_FLOW_GRAMMAR", path: "\(path).\(key)"))
            }
        }

        // stepIndex — optional, integer 1..20
        if let stepIndex = obj["stepIndex"] {
            switch jsonInt(stepIndex) {
            case .some(let n) where (1...Int64(maxTransitionStepIndex)).contains(n):
                break
            default:
                errors.append(BatchIssue(code: "E_STEP_INDEX", path: "\(path).stepIndex"))
            }
        }

        // params — at most 2 low-cardinality segmentation keys
        if let params = obj["params"] {
            validateTransitionParams(params, path: path, errors: &errors)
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
    }

    private static func validateTransitionParams(_ value: JSONValue, path: String, errors: inout [BatchIssue]) {
        guard case let .object(params) = value else {
            errors.append(BatchIssue(code: "E_PARAM_KEY", path: "\(path).params"))
            return
        }
        if params.count > maxTransitionParams {
            errors.append(BatchIssue(code: "E_TOO_MANY_PARAMS", path: "\(path).params"))
            return
        }
        for (key, value) in params {
            if key.isEmpty || key.utf16.count > 32
                || key != key.trimmingCharacters(in: jsWhitespace)
                || !matches(transitionParamKeyRegex, key) {
                errors.append(BatchIssue(code: "E_PARAM_KEY", path: "\(path).params"))
                continue
            }
            if IdentifierHeuristics.looksIdentifierLike(key) {
                errors.append(BatchIssue(code: "E_PII_REJECTED", path: "\(path).params"))
                continue
            }
            switch value {
            case .string(let s):
                if s.utf16.count > 100 {
                    errors.append(BatchIssue(code: "E_PARAM_VALUE", path: "\(path).params"))
                } else if IdentifierHeuristics.looksIdentifierLike(s) {
                    errors.append(BatchIssue(code: "E_PII_REJECTED", path: "\(path).params"))
                }
            case .number(let d):
                if !satisfiesNumberPolicy(d) {
                    errors.append(BatchIssue(code: "E_PARAM_VALUE", path: "\(path).params"))
                }
            case .integer(let n):
                if !(n > -16_777_216 && n < 16_777_216) {
                    errors.append(BatchIssue(code: "E_PARAM_VALUE", path: "\(path).params"))
                }
            case .bool:
                break
            default:
                errors.append(BatchIssue(code: "E_PARAM_VALUE", path: "\(path).params"))
            }
        }
    }

    private static func validateErrorEvent(_ obj: [String: JSONValue], path: String, errors: inout [BatchIssue]) {
        let allowed: Set<String> = ["type", "domain", "name", "code", "ts"]
        if !Set(obj.keys).isSubset(of: allowed) {
            errors.append(BatchIssue(code: "E_UNKNOWN_FIELD", path: path))
        }
        if case .string(let domain) = obj["domain"], matches(errorDomainRegex, domain) {
            // Valid bounded error domain.
        } else {
            errors.append(BatchIssue(code: "E_ERROR_DOMAIN", path: "\(path).domain"))
        }
        if case .string(let name) = obj["name"], matches(errorNameRegex, name) {
            // Valid bounded error type.
        } else {
            errors.append(BatchIssue(code: "E_ERROR_NAME", path: "\(path).name"))
        }
        if case .string(let code) = obj["code"], matches(errorCodeRegex, code) {
            // Valid bounded error code token.
        } else {
            errors.append(BatchIssue(code: "E_ERROR_CODE", path: "\(path).code"))
        }
        if case .integer(let timestamp) = obj["ts"], (0...maxSafeInteger).contains(timestamp) {
            // Zero-ID timestamp quantization is checked below.
        } else {
            errors.append(BatchIssue(code: "E_TS_PRECISION", path: "\(path).ts"))
        }
    }

    /// Info events (#176): a closed strict object — `type`, `name`, `value`, `ts`,
    /// `cohortHash` (no `params`/`sessionSeq`/`unit`/`durationBucket`/`viewsBucket`/`features`).
    private static func validateInfoEvent(_ obj: [String: JSONValue], path: String, errors: inout [BatchIssue]) {
        if obj["sessionSeq"] != nil || obj["session_seq"] != nil {
            errors.append(BatchIssue(code: "E_SESSION_SEQ", path: path))
        }
        let allowed: Set<String> = ["type", "name", "value", "ts", "cohortHash", "sessionSeq", "session_seq"]
        if !Set(obj.keys).isSubset(of: allowed) {
            errors.append(BatchIssue(code: "E_UNKNOWN_FIELD", path: path))
        }

        // name — required, grammar (regular + reserved app.* shape)
        switch obj["name"] {
        case .string(let s) where matches(nameRegex, s) || matches(appNameRegex, s):
            break
        default:
            errors.append(BatchIssue(code: "E_NAME_GRAMMAR", path: "\(path).name"))
        }

        // value — required: boolean or short enum token
        switch obj["value"] {
        case .bool:
            break
        case .string(let s) where matches(infoValueRegex, s):
            break
        default:
            errors.append(BatchIssue(code: "E_INFO_VALUE", path: "\(path).value"))
        }

        // ts — required, integer >= 0
        switch jsonInt(obj["ts"]) {
        case .some(let n) where n >= 0:
            break
        default:
            errors.append(BatchIssue(code: "E_TS_PRECISION", path: "\(path).ts"))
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
    }

    private static func validateSession(_ obj: [String: JSONValue], path: String, errors: inout [BatchIssue]) {
        if obj["sessionSeq"] != nil || obj["session_seq"] != nil {
            errors.append(BatchIssue(code: "E_SESSION_SEQ", path: path))
        }
        let allowed: Set<String> = ["type", "ts", "durationBucket", "viewsBucket", "features", "cohortHash", "sessionSeq", "session_seq"]
        if !Set(obj.keys).isSubset(of: allowed) {
            errors.append(BatchIssue(code: "E_UNKNOWN_FIELD", path: path))
        }
        if jsonInt(obj["ts"]) == nil {
            errors.append(BatchIssue(code: "E_TS_PRECISION", path: "\(path).ts"))
        }
        let durations: [JSONValue] = ["lt10s", "10-30s", "30s-1m", "1-3m", "3-10m", "10-30m", "30m+"].map(JSONValue.string)
        let views: [JSONValue] = ["0", "1", "2-3", "4-6", "7-10", "11-20", "21+"].map(JSONValue.string)
        if !durations.contains(obj["durationBucket"] ?? .null) {
            errors.append(BatchIssue(code: "E_SESSION_BUCKET", path: "\(path).durationBucket"))
        }
        if !views.contains(obj["viewsBucket"] ?? .null) {
            errors.append(BatchIssue(code: "E_SESSION_BUCKET", path: "\(path).viewsBucket"))
        }
        if let features = obj["features"] {
            if case .array(let names) = features {
                if names.count > 20 {
                    errors.append(BatchIssue(code: "E_TOO_MANY_FEATURES", path: "\(path).features"))
                }
                if names.contains(where: { name in
                    guard case .string(let text) = name else { return true }
                    return !matches(nameRegex, text)
                }) {
                    errors.append(BatchIssue(code: "E_FEATURE_GRAMMAR", path: "\(path).features"))
                }
            } else {
                errors.append(BatchIssue(code: "E_FEATURE_GRAMMAR", path: "\(path).features"))
            }
        }
        if let hash = obj["cohortHash"], !matches(cohortHashRegex, asStringAllowed(hash) ?? "") {
            errors.append(BatchIssue(code: "E_COHORT_FIELD_FORMAT", path: "\(path).cohortHash"))
        }
    }

    private static func validateParams(_ value: JSONValue?, path: String, errors: inout [BatchIssue]) {
        guard let value else { return }
        guard case let .object(params) = value else {
            errors.append(BatchIssue(code: "E_PARAM_KEY", path: "\(path).params"))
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
                if !satisfiesNumberPolicy(d) {
                    errors.append(BatchIssue(code: "E_PARAM_VALUE", path: "\(path).params"))
                }
            case .integer(let n) where n > -16_777_216 && n < 16_777_216:
                break
            case .integer:
                errors.append(BatchIssue(code: "E_PARAM_VALUE", path: "\(path).params"))
            case .bool:
                break
            default:
                errors.append(BatchIssue(code: "E_PARAM_VALUE", path: "\(path).params"))
            }
        }
    }

    /// The reserved `app.*` namespace (#177): only the four documented automatic lifecycle
    /// events on `type: "event"` are accepted; any other app.* name, any documented name on
    /// any other event type, and any documented name with extra/invalid params reject with
    /// `E_RESERVED_NAME`. One error per offending event.
    static func validateAppEventNamespace(events: [JSONValue], errors: inout [BatchIssue]) {
        for (index, raw) in events.enumerated() {
            guard case let .object(obj) = raw, case .string(let name) = obj["name"] else { continue }
            guard name.hasPrefix(appNamespacePrefix) else { continue }
            let prefix = "events.\(index)"
            guard let spec = appEventSpec(name) else {
                errors.append(BatchIssue(code: "E_RESERVED_NAME", path: "\(prefix).name"))
                continue
            }
            if let type = obj["type"], case .string(let typeText) = type, typeText != "event" {
                errors.append(BatchIssue(code: "E_RESERVED_NAME", path: "\(prefix).name"))
                continue
            }
            let params: [String: JSONValue]
            if case .object(let values) = obj["params"] { params = values } else { params = [:] }
            if let required = spec.requiredParam {
                if params.keys.contains(where: { $0 != required }) {
                    errors.append(BatchIssue(code: "E_RESERVED_NAME", path: "\(prefix).name"))
                    continue
                }
                if case .string(let value) = params[required], spec.isValidValue(value) {
                    continue
                }
                errors.append(BatchIssue(code: "E_RESERVED_NAME", path: "\(prefix).name"))
                continue
            }
            if !params.isEmpty {
                errors.append(BatchIssue(code: "E_RESERVED_NAME", path: "\(prefix).name"))
                continue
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
                if obj["cohortHash"] == nil, obj["type"] != .string("error") {
                    errors.append(BatchIssue(code: "E_COHORT_FIELD_FORMAT", path: "\(prefix).cohortHash"))
                }
            }
        }
    }

    private static func appEventSpec(_ name: String) -> (requiredParam: String?, isValidValue: (String) -> Bool)? {
        switch name {
        case "app.launch":
            return ("launch", { $0 == "cold" || $0 == "warm" })
        case "app.update":
            return ("fromVersion", { matches(versionBucketRegex, $0) })
        case "app.foreground", "app.firstLaunchOfVersion":
            return (nil, { _ in true })
        default:
            return nil
        }
    }

    static func timestamp(_ date: Date) -> Int64? {
        guard let seconds = Int64(exactly: date.timeIntervalSince1970.rounded(.down)),
              (0...maxSafeInteger).contains(seconds) else { return nil }
        return seconds
    }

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
    static func diagnosticDurationValidationCode(name: String, ts: Int64, bucket: String) -> String? {
        if name.hasPrefix(appNamespacePrefix) { return "E_RESERVED_NAME" }
        guard matches(nameRegex, name) else { return "E_NAME_GRAMMAR" }
        if IdentifierHeuristics.looksIdentifierLike(name) { return "E_PII_REJECTED" }
        guard (0...maxSafeInteger).contains(ts) else { return "E_TS_PRECISION" }
        guard durationHistogramBuckets.contains(bucket) else { return "E_VALUE_REQUIRED" }
        return nil
    }

    /// Validates a single, already-constructed custom event before it is buffered.
    /// Reserved `app.*` names are rejected here too — no custom event may use them (#177).
    /// Applies mode-independent rules. The pipeline checks timestamp precision
    /// once it has the ordered configuration.
    static func eventValidationCode(
        type: EventType,
        name: String,
        ts: Int64,
        params: [String: ParamValue]?,
        value: Double?,
        unit: String?
    ) -> String? {
        if name.hasPrefix(appNamespacePrefix) { return "E_RESERVED_NAME" }
        guard matches(nameRegex, name) else { return "E_NAME_GRAMMAR" }
        guard (0...maxSafeInteger).contains(ts) else { return "E_TS_PRECISION" }

        if type == .value {
            guard let value = value, value.isFinite, satisfiesNumberPolicy(value) else { return "E_VALUE_REQUIRED" }
        }
        if type != .value && (value != nil || unit != nil) { return "E_UNKNOWN_FIELD" }
        if let unit, !matches(unitRegex, unit) { return "E_UNIT" }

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
                    if !satisfiesNumberPolicy(d) { return "E_PARAM_VALUE" }
                case .boolean:
                    break
                }
            }
        }
        return nil
    }

    /// Validates a single, already-constructed `transition` event before it is buffered (#257).
    /// Returns the stable error code of the first failure, or `nil`.
    static func transitionValidationCode(
        flow: String, from: String, to: String, ts: Int64,
        stepIndex: Int?, params: [String: ParamValue]?
    ) -> String? {
        // `app.*` is reserved for the four documented lifecycle events (#177): keep the same
        // rejection on transition stage names. (The flow regex cannot contain a dot, so the
        // reserved prefix can never match a flow name.)
        if from.hasPrefix(appNamespacePrefix) || to.hasPrefix(appNamespacePrefix) { return "E_RESERVED_NAME" }
        guard matches(flowNameRegex, flow) else { return "E_FLOW_GRAMMAR" }
        guard matches(transitionStageRegex, from), matches(transitionStageRegex, to) else { return "E_FLOW_GRAMMAR" }
        guard (0...maxSafeInteger).contains(ts) else { return "E_TS_PRECISION" }
        if let stepIndex, !(1...maxTransitionStepIndex).contains(stepIndex) { return "E_STEP_INDEX" }
        if IdentifierHeuristics.looksIdentifierLike(flow) { return "E_PII_REJECTED" }
        if IdentifierHeuristics.looksIdentifierLike(from) || IdentifierHeuristics.looksIdentifierLike(to) { return "E_PII_REJECTED" }
        if let params {
            if params.count > maxTransitionParams { return "E_TOO_MANY_PARAMS" }
            for (key, value) in params {
                if key.isEmpty || key.utf16.count > 32
                    || key != key.trimmingCharacters(in: jsWhitespace)
                    || !matches(transitionParamKeyRegex, key) {
                    return "E_PARAM_KEY"
                }
                if IdentifierHeuristics.looksIdentifierLike(key) { return "E_PII_REJECTED" }
                switch value {
                case .string(let s):
                    if s.utf16.count > 100 { return "E_PARAM_VALUE" }
                    if IdentifierHeuristics.looksIdentifierLike(s) { return "E_PII_REJECTED" }
                case .number(let d):
                    if !satisfiesNumberPolicy(d) { return "E_PARAM_VALUE" }
                case .boolean:
                    break
                }
            }
        }
        return nil
    }

    /// Validates a single, already-constructed `info` event before it is buffered (#176).
    /// Returns the stable error code of the first failure, or `nil`.
    static func infoValidationCode(
        name: String,
        value: InfoValue,
        ts: Int64
    ) -> String? {
        if name.hasPrefix(appNamespacePrefix) { return "E_RESERVED_NAME" }
        guard matches(nameRegex, name) else { return "E_NAME_GRAMMAR" }
        guard (0...maxSafeInteger).contains(ts) else { return "E_TS_PRECISION" }
        switch value {
        case .boolean:
            return nil
        case .token(let token):
            if matches(infoValueRegex, token) { return nil }
            return "E_INFO_VALUE"
        }
    }
}
