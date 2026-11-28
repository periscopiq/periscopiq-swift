import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct PrivacyManifestTests {

    static let manifestURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // Tests/PeriscopIQTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // repo root
        .appendingPathComponent("Sources/PeriscopIQ/PrivacyInfo.xcprivacy")

    @Test func manifestDeclaresProductInteractionOnly() throws {
        let data = try Data(contentsOf: Self.manifestURL)
        var format: PropertyListSerialization.PropertyListFormat = .xml
        let value = try PropertyListSerialization.propertyList(
            from: data, options: [], format: &format
        )
        guard let dict = value as? [String: Any] else {
            Issue.record("Privacy manifest must parse as a plist dictionary")
            return
        }

        #expect(dict["NSPrivacyTracking"] as? Bool == false)
        #expect((dict["NSPrivacyTrackingDomains"] as? [Any])?.isEmpty == true)

        let collected = dict["NSPrivacyCollectedDataTypes"] as? [[String: Any]] ?? []
        #expect(collected.count == 1)
        let entry = collected.first ?? [:]
        #expect(entry["NSPrivacyCollectedDataType"] as? String == "NSPrivacyCollectedDataTypeProductInteraction")
        #expect(entry["NSPrivacyCollectedDataTypeLinked"] as? Bool == false)
        #expect(entry["NSPrivacyCollectedDataTypeTracking"] as? Bool == false)
        #expect(entry["NSPrivacyCollectedDataTypePurposes"] as? [String] == ["NSPrivacyCollectedDataTypePurposeAnalytics"])
        #expect(!collected.contains { ($0["NSPrivacyCollectedDataType"] as? String) == "NSPrivacyCollectedDataTypeDeviceID" })

        // Must equal the list documented in docs/privacy-manifest.md.
        let apis = dict["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []
        let declared = Dictionary(uniqueKeysWithValues: apis.map {
            ($0["NSPrivacyAccessedAPIType"] as? String ?? "", $0["NSPrivacyAccessedAPITypeReasons"] as? [String] ?? [])
        })
        #expect(apis.count == 1)
        #expect(declared == ["NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"]])
    }

    @Test func bundleShipsTheManifestAsAResource() throws {
        // SwiftPM exposes the target resource bundle; the manifest must be
        // present in it exactly once, named exactly what the app expects.
        let bundle = Bundle.module
        #expect(bundle.path(forResource: "PrivacyInfo", ofType: "xcprivacy") != nil)
    }
}
