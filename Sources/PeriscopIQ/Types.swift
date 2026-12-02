import Foundation

// MARK: - Public option types

/// Privacy mode for an app. The wire value is `zero_id` (Zero-ID) or `cohort`.
///
/// Cohort mode is server-approved per app (privacy spec §1); the SDK never
/// switches an app into Cohort mode on its own.
public enum PrivacyMode: Sendable, Equatable {
    /// Default. No identifiers are stored, derived or transmitted.
    case zeroId
    /// Server-approved Cohort mode. The SDK resolves the platform identifier
    /// source (see `CohortIdentifier`) and derives the `cohortHash` from it.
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
    /// Development traffic, tagged separately from production.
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

/// Per-app configuration for the automatic lifecycle events (spec §4).
///
/// A partial map: each flag defaults as documented in the spec's table —
/// `launch` and `foreground` default to `true` (on), `firstLaunchOfVersion` and
/// `update` default to `false` (off). An event that is disabled — or that the
/// SDK cannot detect (Zero-ID without a host version store) — is never sent.
public struct AutomaticEvents: Sendable, Equatable {
    /// `app.launch` (cold) once per process start. Default `true`.
    public var launch: Bool = true
    /// `app.foreground` at each foreground transition. Default `true`.
    public var foreground: Bool = true
    /// `app.firstLaunchOfVersion` — the first launch of the current app version.
    /// Default `false`. Requires Cohort mode or a host version store.
    public var firstLaunchOfVersion: Bool = false
    /// `app.update` — each launch whose version differs from the last-seen version.
    /// Default `false`. Requires Cohort mode or a host version store.
    public var update: Bool = false

    /// Creates with the documented defaults.
    public init(launch: Bool = true, foreground: Bool = true, firstLaunchOfVersion: Bool = false, update: Bool = false) {
        self.launch = launch
        self.foreground = foreground
        self.firstLaunchOfVersion = firstLaunchOfVersion
        self.update = update
    }
}

/// The value carried by an `info` event (spec §3 — a configuration-state count).
///
/// The wire format is a boolean or a short enum token matching
/// `^[a-z0-9][a-z0-9_.-]{0,31}$` (max 32 characters). Anything else is rejected
/// with `E_INFO_VALUE`.
public enum InfoValue: Sendable, Equatable {
    /// A boolean flag.
    case boolean(Bool)
    /// A short enum token (max 32 characters).
    case token(String)

    /// Creates a boolean info value.
    public init(_ bool: Bool) { self = .boolean(bool) }
    /// Creates a token info value.
    public init(_ token: String) { self = .token(token) }
}

extension InfoValue: Encodable {
    /// Encodes the underlying Boolean or short enum token.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .boolean(let bool): try container.encode(bool)
        case .token(let token): try container.encode(token)
        }
    }
}

/// Read-only host-owned input for the app's last seen version (for example, `"2.3.1"`).
///
/// The SDK never writes through the store — the host owns persistence. Version
/// events (`app.firstLaunchOfVersion` and `app.update`) are emitted in both
/// Cohort and Zero-ID modes when the host explicitly opts in via
/// ``AutomaticEvents`` and supplies a `VersionStore`. The SDK itself never
/// persists anything and sends no identifiers in Zero-ID mode; it compares the
/// full local versions and sends only the previous `major.minor` bucket as the
/// update parameter.
public protocol VersionStore: Sendable {
    /// Returns the last seen semantic version, or `nil` for a fresh store.
    func lastSeenVersion() -> String?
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
    /// report `.debug`; other builds read the coarse StoreKit App Store
    /// environment (`.production` → `.production`, `.sandbox` → `.testflight`,
    /// `.xcode` → `.debug`) and fall back to `.production` when it cannot be
    /// read.
    public var environment: Environment? = nil
    /// Maximum number of events per batch (1–100). Defaults to 25.
    public var batchSize: Int = 25
    /// Flush interval in seconds (1–600). Defaults to 30.
    public var flushIntervalSeconds: Int = 30
    /// When `true`, events are captured in memory and surfaced via debug
    /// logging only — no network call is ever made. Defaults to `false`.
    public var debug: Bool = false
    /// Marks batches as test traffic without changing the selected environment.
    ///
    /// `nil` (the default) resolves to `true` in DEBUG builds and `false`
    /// otherwise. Set explicitly to override that build-based default.
    /// Release and TestFlight builds, including simulator runs, are not marked
    /// as test unless this option is `true`.
    public var testMode: Bool? = nil
    /// Explicit debug-logging switch for fixed diagnostic lines.
    /// `nil` (the default) means logging is on in DEBUG builds and off in
    /// release builds. Diagnostics never include the ingest key, request
    /// bodies, payloads or parameter values.
    public var debugLogging: Bool? = nil
    /// When `true` (the default), the SDK emits `session` events at the end
    /// of each volatile in-memory session. Set `false` to disable summaries.
    /// Info deduplication still follows session boundaries.
    public var sessionsEnabled: Bool = true
    /// Host-owned persistence for the opt-out preference (see ``OptOutStore``).
    /// The durable preference is supplied by the host at configuration time via
    /// ``optOutPreference``; the store is invoked after `optOut()`/`optIn()`
    /// transitions complete. When `nil`, opt-out applies to the current process.
    public var optOutStore: (any OptOutStore)? = nil
    /// The automatic lifecycle events (spec §4). Defaults: `launch` and
    /// `foreground` on, `firstLaunchOfVersion` and `update` off.
    public var automaticEvents: AutomaticEvents = AutomaticEvents()
    /// Individually opt-in diagnostics. Every diagnostic is disabled by default.
    public var diagnostics: DiagnosticsOptions = DiagnosticsOptions()
    /// Optional client-side salt mixed into the cohort hash (Cohort mode):
    /// `cohortHash = SHA256(identifier + clientSalt)`. `≤ 64` characters; empty by
    /// default. The salt never leaves the device — only the hash is sent.
    public var clientSalt: String = ""
    /// The kill switch for collection (see ``PreConsentCollection``). Default is
    /// `.anonymous` — normal sending in both modes.
    public var preConsentCollection: PreConsentCollection = .anonymous
    /// Host-owned read-only store for the last seen app version. Consulted in
    /// both Cohort and Zero-ID modes when `firstLaunchOfVersion` or `update` is
    /// enabled; the SDK never writes through it and sends no identifiers in
    /// Zero-ID mode. See ``VersionStore``.
    public var versionStore: (any VersionStore)? = nil
    /// Durable opt-out preference, loaded by the host before configuration
    /// (e.g. from the app's own preferences). Applied before any event or send.
    /// The SDK never reads or writes a durable preference itself.
    public var optOutPreference: Bool = false
    /// Creates options with the documented defaults.
    public init() {}
}

/// Individually enabled performance and error diagnostics.
///
/// Diagnostics are never collected by default. The server also requires the
/// app's `diagnostics_enabled` setting to be enabled before accepting them.
public struct DiagnosticsOptions: Sendable, Equatable {
    /// Report time from process start until the first foreground activation of a user-visible launch.
    public var launchTime = false
    /// Detect and report main-thread stalls on Apple platforms. Takes precedence over `metricKit` hang reports.
    public var mainThreadHangs = false
    /// Receive MetricKit hang diagnostics where MetricKit is available.
    public var metricKit = false
    /// Enable `PeriscopIQ.measure(operation:_:)` duration histograms.
    public var durations = false
    /// Enable `PeriscopIQ.error(_:)` redacted error events.
    public var errors = false

    /// Creates diagnostics with every collector disabled.
    public init(
        launchTime: Bool = false,
        mainThreadHangs: Bool = false,
        metricKit: Bool = false,
        durations: Bool = false,
        errors: Bool = false
    ) {
        self.launchTime = launchTime
        self.mainThreadHangs = mainThreadHangs
        self.metricKit = metricKit
        self.durations = durations
        self.errors = errors
    }
}

extension Options {
    func resolvedTestMode(isDebugBuild: Bool) -> Bool {
        testMode ?? isDebugBuild
    }
}

/// The collection kill switch (sdk-spec §8).
///
/// `.anonymous` (the default): normal sending in both modes.
/// `.none`: the SDK sends nothing — the strict "send nothing" mode for strict
/// jurisdictions. The switch is host-owned: the app persists it and passes it
/// back at the next configuration; the SDK enables sending again only via
/// ``PeriscopIQ/enableCollection()``. `.none` is not a consent mechanism —
/// it is a kill switch.
public enum PreConsentCollection: Sendable, Equatable {
    /// Normal sending (the default).
    case anonymous
    /// Send nothing until the app explicitly enables collection.
    case none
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

/// Options for an `info` event.
public struct InfoOptions: Sendable {
    /// Unix-second timestamp, using the same rules as ``EventOptions/ts``.
    public var ts: Int64?

    /// Creates options with the documented defaults.
    public init(ts: Int64? = nil) { self.ts = ts }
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

/// Options for a `transition` event (aggregate stage→stage edge).
public struct TransitionOptions: Sendable {
    /// Unix-second timestamp, using the same rules as ``EventOptions/ts``.
    public var ts: Int64? = nil
    /// Position in the flow, 1–20.
    public var stepIndex: Int? = nil
    /// At most 2 params; keys match `^[A-Za-z][A-Za-z0-9_.-]{0,31}$` (trimmed);
    /// string values at most 100 UTF-16 code units, numbers follow the ingest
    /// number policy (integers < 2^24, non-integer floats |v| ≤ 1e12), booleans allowed.
    public var params: [String: ParamValue]? = nil

    /// Creates options with the documented defaults.
    public init(ts: Int64? = nil, stepIndex: Int? = nil, params: [String: ParamValue]? = nil) {
        self.ts = ts
        self.stepIndex = stepIndex
        self.params = params
    }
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

    /// Everything `init?` validates except the environment, which is resolved in the
    /// pipeline (the StoreKit reading for a nil environment is async).
    static func shapeValid(appID: String, ingestKey: String, options: Options) -> Bool {
        guard BatchValidator.matches(BatchValidator.appIDRegex, appID),
              (1...100).contains(options.batchSize),
              (1...600).contains(options.flushIntervalSeconds),
              options.clientSalt.count <= 64,
              !ingestKey.isEmpty,
              ingestKey.utf8.allSatisfy({ (0x21...0x7E).contains($0) })
        else { return false }
        let origin = "https://ingest.periscopiq.com"
        let endpoint = options.endpoint ?? URL(string: origin + "/v1/ingest")!
        return endpoint.scheme?.lowercased() == "https"
            && endpoint.host != nil && !(endpoint.host ?? "").isEmpty
            && endpoint.user == nil && endpoint.password == nil
            && endpoint.query == nil && endpoint.fragment == nil
            && endpoint.path == "/v1/ingest"
    }

    init?(appID: String, ingestKey: String, options: Options) {
        guard Self.shapeValid(appID: appID, ingestKey: ingestKey, options: options),
              options.environment != nil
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
