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
    let ts: Int64
    var name: String? = nil
    var params: [String: ParamValue]? = nil
    var value: Double? = nil
    var unit: String? = nil
    var durationBucket: String? = nil
    var viewsBucket: String? = nil
    var features: [String]? = nil
    // Wire extension points for server-approved Cohort mode (#117).
    var cohortHash: String? = nil
    var sessionSeq: Int? = nil
}

struct BatchEncoder: Sendable {
    private struct Header: Encodable {
        let v = 1
        let appId: String
        let env: String
        let sdk: SDKInfo
        let privacyMode: String
        let context: ContextInfo
    }

    private let prefix: Data
    private static let suffix = Data("]}".utf8)

    init(
        appID: String, environment: Environment, privacyMode: PrivacyMode,
        context: ContextInfo, sdk: SDKInfo = .swift
    ) throws {
        let header = Header(
            appId: appID, env: environment.wireValue, sdk: sdk,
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
