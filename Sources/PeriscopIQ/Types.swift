import Foundation

// MARK: - Public option types

/// Privacy mode for an app. The wire value is `zero_id` (Zero-ID) or `cohort`.
///
/// Cohort mode is server-approved per app (privacy spec §1); the SDK never
/// switches an app into Cohort mode on its own.
public enum PrivacyMode: Sendable, Equatable {
    /// Default. No identifiers are stored, derived or transmitted.
    case zeroId
    /// Server-approved Cohort mode. Configuration is rejected until issue #117.
    case cohort

    /// Wire-schema value.
    public var wireValue: String {
        switch self {
        case .zeroId: return "zero_id"
        case .cohort: return "cohort"
        }
    }
}

/// Environment tagging per the wire schema (privacy spec §4a).
public enum Environment: Sendable, Equatable, Hashable {
    /// Production traffic.
    case production
    /// TestFlight traffic, reported separately from production.
    case testflight
    /// Development traffic, captured locally or sent tagged as debug.
    case debug

    /// Wire-schema value.
    public var wireValue: String {
        switch self {
        case .production: return "production"
        case .testflight: return "testflight"
        case .debug: return "debug"
        }
    }
}

/// Options accepted by `PeriscopIQ.configure(appID:ingestKey:options:)`.
///
/// Every option is optional; only `appID` and `ingestKey` are required.
/// Unknown/unsupported keys do not exist — this struct is the closed set of
/// allowed configure fields (privacy spec §1.3).
public struct Options: Sendable {
    /// Privacy mode. Defaults to `.zeroId`.
    public var privacyMode: PrivacyMode = .zeroId
    /// Ingest endpoint override. Defaults to the environment-derived origin
    /// (`https://ingest.periscopiq.com/v1/ingest` for production,
    /// `https://ingest.staging.periscopiq.com/v1/ingest` for testflight/debug).
    /// Overrides must be HTTPS URLs ending at `/v1/ingest`.
    public var endpoint: URL? = nil
    /// Environment tag.
    ///
    /// When `nil` (the default), the environment is detected: DEBUG builds
    /// report `.debug`; release builds on Apple platforms read the App Store
    /// receipt and report `.testflight` for a `sandboxReceipt` bundle or
    /// `.production` otherwise; Linux builds report `.production`. The
    /// environment is never inferred from device or network signals.
    public var environment: Environment? = nil
    /// Maximum number of events per batch (1–100). Defaults to 25.
    public var batchSize: Int = 25
    /// Flush interval in seconds (1–600). Defaults to 30.
    public var flushIntervalSeconds: Int = 30
    /// When `true`, events are captured in memory and surfaced via debug
    /// logging only — no network call is ever made. Defaults to `false`.
    public var debug: Bool = false
    /// Explicit debug-logging switch for fixed diagnostic lines.
    /// `nil` (the default) means logging is on in DEBUG builds and off in
    /// release builds. Diagnostics never include the ingest key, request
    /// bodies, payloads or parameter values.
    public var debugLogging: Bool? = nil
    /// When `true` (the default), the SDK emits `session` events at the end
    /// of each volatile in-memory session. Disable with `false` to keep the
    /// SDK in pre-session-detection mode.
    public var sessionsEnabled: Bool = true
    /// Host-owned persistence for the opt-out preference (see ``OptOutStore``).
    /// The SDK itself never stores anything. When `nil`, opt-out is
    /// process-scoped only.
    public var optOutStore: (any OptOutStore)? = nil

    /// Creates options with the documented defaults.
    public init() {}
}

extension Options {
    /// Resolved debug-logging switch.
    var resolvedDebugLogging: Bool {
        if let value = debugLogging { return value }
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
}

/// Options for `view` / `feature` / `event` calls.
public struct EventOptions: Sendable {
    /// Unix-second timestamp. Defaults to the current time, quantized to a
    /// whole minute in Zero-ID mode. An explicit timestamp that would not be
    /// coarse enough in Zero-ID mode is rejected.
    public var ts: Int64? = nil
    /// Up to 10 params; keys at most 32 characters; string values at most
    /// 100 characters; numbers finite; booleans allowed.
    public var params: [String: ParamValue]? = nil

    /// Creates options with the documented defaults.
    public init() {}
}

/// Options for a `value` event.
public struct ValueOptions: Sendable {
    /// Unix-second timestamp (same semantics as `EventOptions.ts`).
    public var ts: Int64? = nil
    /// Up to 10 params (same rules as `EventOptions`).
    public var params: [String: ParamValue]? = nil
    /// Optional unit string, at most 32 characters.
    public var unit: String? = nil

    /// Creates options with the documented defaults.
    public init() {}
}

// MARK: - Event model

/// A numeric or textual event parameter value accepted by the tracking API.
///
/// `.number` accepts finite numbers only (`NaN` and infinities are rejected).
/// Integer values keep their integer representation in the wire payload.
public enum ParamValue: Sendable, Equatable {
    /// Text of at most 100 UTF-16 code units.
    case string(String)
    /// A finite numeric value.
    case number(Double)
    /// A Boolean flag.
    case boolean(Bool)
}

/// Event types carried in a batch envelope (wire values: `view`/`feature`/`event`/`value`).
enum EventType: Sendable, Equatable {
    case view
    case feature
    case event
    case value

    /// Wire-schema value.
    var wireValue: String {
        switch self {
        case .view: return "view"
        case .feature: return "feature"
        case .event: return "event"
        case .value: return "value"
        }
    }
}

/// Configuration used by the ordered in-memory pipeline.
///
/// `options.environment` is always resolved before `Config` is created —
/// `nil` only exists at the public API boundary.
struct Config: Sendable {
    let appID: String
    let ingestKey: String
    let endpoint: URL
    let options: Options

    init?(appID: String, ingestKey: String, options: Options) {
        guard BatchValidator.matches(BatchValidator.appIDRegex, appID),
              options.privacyMode == .zeroId,
              options.environment != nil,
              (1...100).contains(options.batchSize),
              (1...600).contains(options.flushIntervalSeconds),
              !ingestKey.isEmpty,
              ingestKey.utf8.allSatisfy({ (0x21...0x7E).contains($0) })
        else { return nil }

        let environment = options.environment!
        let origin = environment == .production
            ? "https://ingest.periscopiq.com" : "https://ingest.staging.periscopiq.com"
        let endpoint = options.endpoint ?? URL(string: origin + "/v1/ingest")!
        guard endpoint.scheme?.lowercased() == "https",
              let host = endpoint.host, !host.isEmpty,
              endpoint.user == nil, endpoint.password == nil, endpoint.query == nil,
              endpoint.fragment == nil, endpoint.path == "/v1/ingest"
        else { return nil }

        self.appID = appID
        self.ingestKey = ingestKey
        self.endpoint = endpoint
        self.options = options
    }
}

extension ParamValue: Encodable {
    /// Encodes the underlying JSON string, number or Boolean.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .boolean(let value): try container.encode(value)
        }
    }
}
