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

    @Test func manifestExistsAndParsesAsZeroIdPlist() throws {
        let data = try Data(contentsOf: Self.manifestURL)
        var format: PropertyListSerialization.PropertyListFormat = .xml
        let value = try PropertyListSerialization.propertyList(
            from: data, options: .mutableContainers, format: &format
        )
        guard let dict = value as? [String: Any] else {
            Issue.record("Privacy manifest must parse as a plist dictionary")
            return
        }

        // Zero-ID: no tracking, no domains, no collected data types, no API usage.
        #expect(dict["NSPrivacyTracking"] as? Bool == false)
        for key in ["NSPrivacyTrackingDomains", "NSPrivacyCollectedDataTypes", "NSPrivacyAccessedAPITypes"] {
            guard let array = dict[key] as? [Any] else {
                Issue.record("\(key) must be present as an array")
                continue
            }
            #expect(array.isEmpty)
        }
    }

    @Test func bundleShipsTheManifestAsAResource() throws {
        // SwiftPM exposes the target resource bundle; the manifest must be
        // present in it exactly once, named exactly what the app expects.
        let bundle = Bundle.module
        #expect(bundle.path(forResource: "PrivacyInfo", ofType: "xcprivacy") != nil)
    }
}
