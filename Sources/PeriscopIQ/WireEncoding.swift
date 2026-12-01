import Foundation

/// The five coarse context fields admitted by batch.v1.
struct ContextInfo: Codable, Sendable, Equatable {
    let platform: String
    let osMajor: Int
    let deviceClass: String
    let appVersion: String
    let locale: String
}

struct SDKInfo: Codable, Sendable, Equatable {
    let name: String
    let version: String

    static let swift = Self(name: "@periscopiq/swift", version: "0.1.0")
}

struct WireEvent: Encodable, Sendable {
    let type: String
    var ts: Int64
    var name: String? = nil
    var params: [String: ParamValue]? = nil
    /// `value` event — numeric payload.
    var value: Double? = nil
    var unit: String? = nil
    var durationBucket: String? = nil
    var viewsBucket: String? = nil
    var features: [String]? = nil
    var domain: String? = nil
    var code: String? = nil
    // Transition event — aggregate stage→stage edge inside one named flow.
    var flow: String? = nil
    var from: String? = nil
    var to: String? = nil
    var stepIndex: Int? = nil
    /// `info` event — boolean or short enum token payload (spec §3.1).
    var infoValue: InfoValue? = nil
    // Wire extension points for server-approved Cohort mode (#117).
    var cohortHash: String? = nil
    var sessionSeq: Int64? = nil
}

/// Custom encoding: a `value` event encodes a numeric `value`; an `info` event
/// encodes its boolean/token `value`. Everything else encodes the same as the
/// synthesized behavior (nil optionals omitted).
extension WireEvent {
    enum CodingKeys: String, CodingKey {
        case type, ts, name, params, value, unit, durationBucket, viewsBucket, features, domain, code, cohortHash, sessionSeq, flow, from, to, stepIndex
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(ts, forKey: .ts)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(params, forKey: .params)
        if let infoValue {
            try container.encode(infoValue, forKey: .value)
        } else {
            try container.encodeIfPresent(value, forKey: .value)
        }
        try container.encodeIfPresent(unit, forKey: .unit)
        try container.encodeIfPresent(durationBucket, forKey: .durationBucket)
        try container.encodeIfPresent(viewsBucket, forKey: .viewsBucket)
        try container.encodeIfPresent(features, forKey: .features)
        try container.encodeIfPresent(domain, forKey: .domain)
        try container.encodeIfPresent(code, forKey: .code)
        try container.encodeIfPresent(flow, forKey: .flow)
        try container.encodeIfPresent(from, forKey: .from)
        try container.encodeIfPresent(to, forKey: .to)
        try container.encodeIfPresent(stepIndex, forKey: .stepIndex)
        try container.encodeIfPresent(cohortHash, forKey: .cohortHash)
        try container.encodeIfPresent(sessionSeq, forKey: .sessionSeq)
    }
}

struct BatchEncoder: Sendable {
    private struct Header: Encodable {
        let v = 1
        let appId: String
        let env: String
        let test: Bool?
        let sdk: SDKInfo
        let privacyMode: String
        let context: ContextInfo
    }

    private let prefix: Data
    private static let suffix = Data("]}".utf8)

    init(
        appID: String, environment: Environment, privacyMode: PrivacyMode,
        context: ContextInfo, sdk: SDKInfo = .swift, testMode: Bool = false
    ) throws {
        let header = Header(
            appId: appID, env: environment.wireValue, test: testMode ? true : nil, sdk: sdk,
            privacyMode: privacyMode.wireValue, context: context
        )
        var prefix = try JSONEncoder().encode(header)
        prefix.removeLast()
        prefix.append(contentsOf: ",\"events\":[".utf8)
        self.prefix = prefix
    }

    var overhead: Int { prefix.count + Self.suffix.count }

    func encode(_ events: [Data]) -> Data {
        var data = prefix
        for (index, event) in events.enumerated() {
            if index > 0 { data.append(0x2C) } // comma
            data.append(event)
        }
        data.append(Self.suffix)
        return data
    }
}
