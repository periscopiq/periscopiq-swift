import Foundation
#if canImport(Security)
import Security
#endif
#if canImport(UIKit)
import UIKit
#endif
import Testing
@testable import PeriscopIQ

/// Apple-platform-only checks for the production paths the Linux suite replaces with
/// seams: the real transport, the real identifier source and the real Keychain cleanup.
/// These run on the studio simulator and in the build Mac builds.
@Suite(.timeLimit(.minutes(1)))
struct ApplePlatformTests {

    /// The first-class platform mapping for the static OS families (#253):
    /// tvOS emits the `"tvos"` platform value with the `"tv"` device class —
    /// not `"other"` — while watchOS and visionOS remain `"other"`.
    @Test func staticPlatformMappingsAreFirstClass() {
        #expect(PlatformContext.mapping(for: .tvOS).platform == "tvos")
        #expect(PlatformContext.mapping(for: .tvOS).device == "tv")
        #expect(PlatformContext.mapping(for: .macOS).platform == "macos")
        #expect(PlatformContext.mapping(for: .watchOS).platform == "other")
        #expect(PlatformContext.mapping(for: .watchOS).device == "watch")
        #expect(PlatformContext.mapping(for: .visionOS).platform == "other")
        #expect(PlatformContext.mapping(for: .visionOS).device == "headset")
    }


    #if canImport(Security)
    /// Deletes the legacy seed item (no-op when absent). Safe and side-effect-free —
    /// exercises the real Keychain call, not a seam.
    @Test func legacySeedCleanupDeletesThroughTheRealKeychain() {
        CohortIdentifier.LegacyKeychainSeedCleanup().deleteLegacySeed(appID: TestEngine.appID)
    }
    #endif

    #if canImport(UIKit)
    /// The real iOS/tvOS/visionOS platform source returns a non-empty identifier
    /// (IDFV or the fixed fallback).
    @Test func idfvPlatformSourceIsRealOnThisPlatform() {
        let source = CohortIdentifier.platformSource(appID: TestEngine.appID)
        let identifier = source.identifier(appID: TestEngine.appID, appVersion: "1.2.3")
        #expect(!identifier.isEmpty)
    }
    #endif

    #if canImport(UIKit) || canImport(AppKit) || canImport(Security)
    /// A real URLSessionTransport attempt against a closed loopback port fails fast —
    /// the real send path is exercised, not a mock. No network service is contacted.
    @Test func realTransportSendsThroughTheRealURLSession() async throws {
        let transport = URLSessionTransport()
        let request = TransportRequest(
            url: URL(string: "http://127.0.0.1:1/v1/ingest")!,
            headers: ["Authorization": "Bearer test"],
            body: Data("{}".utf8)
        )
        do {
            _ = try await transport.send(request)
            Issue.record("a closed port must fail the request")
        } catch {
            // Expected — the real send plumbing was exercised.
        }
    }
    #endif
}
