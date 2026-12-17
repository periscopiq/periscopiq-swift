import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct CohortTests {

    // MARK: - Shared spec vectors (spec/sdk-spec.md §9)

    /// (identifier, clientSalt, appId, cohortHash) — the pinned vectors.
    static let vectors: [(identifier: String, clientSalt: String, appID: String, cohortHash: String)] = [
        ("000102030405060708090a0b0c0d0e0f", "", "app_test000000000000000000000000",
         "d65df89f702eec58ca3c7bf2001c9ffc7cd80553ae01d42a799ba26756142d96"),
        ("f7c0a12345e8c8ba3dd786c074db5f2a", "", "app_web000000000000000000000001",
         "c7e7c55ab3b94e2ba2a234c9439f9d21377aec16d1f404d07ad78174b643f755"),
        ("112233445566778899aabbccddee0011", "", "app_beta000000000000000000000002",
         "200a8831031f20d52268aa4149b845c2036b23475eb709ea6abd2c332924ea05"),
        ("5f3c2a1b4d8e0f6a9c2b5d7e8f0a1b2c3", "e2c9f1a9", "app_web000000000000000000000001",
         "d51d5c53540c1bcfabc1d87cac6ab400e897823027fc7a9e1c4fa74755e78207"),
    ]

    @Test func cohortHashMatchesThePinnedVectors() {
        for vector in Self.vectors {
            #expect(Cohort.hash(identifier: vector.identifier, clientSalt: vector.clientSalt) == vector.cohortHash,
                    Comment(rawValue: "\(vector.identifier) / \(vector.clientSalt)"))
        }
    }

    @Test func selfContainedSHA256MatchesCryptoKit() {
        // The self-contained implementation is the Linux path; the spec vectors must pass on
        // BOTH the CryptoKit and the self-contained paths on this platform.
        for vector in Self.vectors {
            let message = Data((vector.identifier + vector.clientSalt).utf8)
            let selfContained = SelfContainedSHA256.hash(message)
            #expect(selfContained.map { String(format: "%02x", $0) }.joined() == vector.cohortHash)
            #if canImport(CryptoKit)
            // The Apple-platform entry point must equal the self-contained one.
            #expect(SHA256.hash(message) == selfContained)
            #endif
        }
    }

    #if canImport(CryptoKit)
    @Test func applePlatformEntryPointIsCryptoKitBacked() {
        // Regression: on Apple platforms the public entry point is the CryptoKit one —
        // not the self-contained fallback.
        let message = Data((Self.vectors[0].identifier + Self.vectors[0].clientSalt).utf8)
        #expect(SHA256.hash(message) == Data(CryptoKit.SHA256.hash(data: message)))
    }
    #endif

    @Test func selfContainedSHA256MatchesAnIndependentThreeBlockVector() {
        let message = Data(repeating: 0xab, count: 168)
        let digest = SelfContainedSHA256.hash(message).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "f9a5141a2340d81152732a88b0383f6836d65c66ad9cc61267033c1303694a78")
    }

    @Test func majorMinorBucketsSemver() {
        #expect(Cohort.majorMinor("2.3.1") == "2.3")
        #expect(Cohort.majorMinor("2.3.1-rc.1") == "2.3")
        #expect(Cohort.majorMinor("2.3.1+build.meta") == "2.3")
        #expect(Cohort.majorMinor("10.20.3") == "10.20")
        #expect(Cohort.majorMinor("bogus") == nil)
        #expect(Cohort.majorMinor("1") == nil)
        #expect(Cohort.majorMinor("a.b.c") == nil)
    }

    // MARK: - Platform identifier sources

    @Test func idfvSourceWithholdsWhenIDFVIsUnavailable() {
        let source = IDFVCohortIdentifierSource(platform: "ios", readIDFV: { nil })
        #expect(source.identifier(appID: TestEngine.appID, appVersion: "1.2.3") == nil)
    }

    @Test func idfvSourceUsesIDFVWhenAvailable() {
        let source = IDFVCohortIdentifierSource(platform: "ios", readIDFV: { "idfv-abc" })
        #expect(source.identifier(appID: TestEngine.appID, appVersion: "1.2.3") == "idfv-abc")
    }

    @Test func idfvUnavailableWithoutVersion() {
        let source = IDFVCohortIdentifierSource(platform: "watch", readIDFV: { nil })
        #expect(source.identifier(appID: TestEngine.appID, appVersion: nil) == nil)
    }

    @Test func missingSourceNeverJoinsInstallationsOrReplaysEarlyEvents() async throws {
        for name in ["checkout", "purchase"] {
            var options = Options()
            options.privacyMode = .cohort
            let test = TestEngine(options: options, identifierSource: UnavailableCohortIdentifierSource(),
                                  automaticEvents: AutomaticEvents())
            test.track(name)
            await test.engine.flush()
            #expect(await test.transport.requests.isEmpty)
            test.engine.setUserIdentifier("first-source")
            test.track("discarded")
            test.engine.setUserIdentifier("approved-source")
            test.track("accepted")
            await test.engine.flush()
            let requests = await test.transport.requests
            let records = try events(in: requests)
            try #require(records.count == 1)
            #expect(records.first?["name"] == .string("accepted"))
            #expect(records.first?["sessionSeq"] == .integer(1))
            #expect(!requests[0].utf8String.contains("approved-source"))
            test.engine.setUserIdentifier(nil)
            test.track("after_logout")
            await test.engine.flush()
            #expect(await test.transport.requests.count == 1)
        }
    }

    @Test func macOSSourcePersistsAndReusesTheGeneratedUUID() throws {
        let suiteName = "test.periscopiq.cohort.\(UUID().uuidString)"
        let suite = try #require(UserDefaults(suiteName: suiteName))
        let source = MacOSCohortIdentifierSource(defaults: suite)
        let first = source.identifier(appID: TestEngine.appID, appVersion: "1.2.3")
        let second = source.identifier(appID: TestEngine.appID, appVersion: "1.2.3")
        #expect(second == first)
        #expect(UUID(uuidString: first ?? "") != nil)
        // Persisted exactly once through the app-scoped suite.
        #expect(suite.string(forKey: MacOSCohortIdentifierSource.key) == first)
    }

    @Test func macOSSourceSuiteIsScopedToTheAppID() {
        #expect(CohortIdentifier.suiteName(appID: "app_test000000000000000000000000")
            == "app.periscopiq.swift.app_test000000000000000000000000")
    }

    // MARK: - Cohort mode end to end

    @Test func cohortModeDerivesAndStampsTheHashFromTheIdentifierSource() async throws {
        let stub = StubCohortIdentifierSource(raw: "test-identifier")
        var options = Options()
        options.privacyMode = .cohort
        options.clientSalt = "s1"
        let test = TestEngine(options: options, identifierSource: stub)

        test.track("checkout", params: ["source": .string("email")])
        await test.engine.flush()
        let requests = await test.transport.requests
        try #require(requests.count == 1)

        // The raw identifier never leaves the device; only its hash is sent.
        let events = try events(in: requests)
        #expect(events.count == 1)
        #expect(events[0]["cohortHash"] == .string(Cohort.hash(identifier: "test-identifier", clientSalt: "s1")))
        #expect(events[0]["sessionSeq"] == .integer(1))
        #expect(!requests[0].utf8String.contains("test-identifier"))
        #expect(!requests[0].utf8String.contains("s1"))
        #expect(stub.calls == 1)
    }

    @Test func setUserIdentifierOverridesThePlatformDefaultAndNilReverts() async throws {
        let stub = StubCohortIdentifierSource(raw: "platform-id")
        var options = Options()
        options.privacyMode = .cohort
        options.clientSalt = "salt"
        let test = TestEngine(options: options, identifierSource: stub)

        test.track("after_set")
        await test.engine.flush()
        let hash = try #require(try events(in: await test.transport.requests).first?["cohortHash"])
        #expect(hash == .string(Cohort.hash(identifier: "platform-id", clientSalt: "salt")))

        test.engine.setUserIdentifier("user-id")
        test.track("override")
        await test.engine.flush()
        let overridden = try events(in: await test.transport.requests)
        #expect(overridden.last?["cohortHash"] == .string(Cohort.hash(identifier: "user-id", clientSalt: "salt")))

        test.engine.setUserIdentifier(nil)
        test.track("reverted")
        await test.engine.flush()
        let reverted = try events(in: await test.transport.requests)
        #expect(reverted.last?["cohortHash"] == .string(Cohort.hash(identifier: "platform-id", clientSalt: "salt")))
    }

    @Test func setUserIdentifierInZeroIDIsIgnored() async throws {
        let stub = StubCohortIdentifierSource(raw: "test-identifier")
        let test = TestEngine(identifierSource: stub)
        test.engine.setUserIdentifier("user-id")
        test.track("checkout")
        await test.engine.flush()
        try #require(await eventually { await test.transport.requests.count == 1 })
        let events = try events(in: await test.transport.requests)
        #expect(events.first?["cohortHash"] == nil)
        #expect(events.first?["sessionSeq"] == nil)
        #expect(stub.calls == 0)
    }

    @Test func legacySeedDeletionRunsOnceAtConfigureInCohortMode() async throws {
        let recorder = RecordingLegacySeedCleanup()
        var options = Options()
        options.privacyMode = .cohort
        let test = TestEngine(options: options, seams: PersistenceSeams(legacySeedCleanup: recorder))
        await test.engine.flush()
        #expect(recorder.calls == 1)
    }

    @Test func legacySeedDeletionNeverRunsInZeroID() async throws {
        let recorder = RecordingLegacySeedCleanup()
        let test = TestEngine(seams: PersistenceSeams(legacySeedCleanup: recorder))
        await test.engine.flush()
        #expect(recorder.calls == 0)
    }

    @Test func cohortModeResolvesTheIdentifierLazilyOnFirstDelivery() async throws {
        let stub = StubCohortIdentifierSource(raw: "test-identifier")
        var options = Options()
        options.privacyMode = .cohort
        let test = TestEngine(options: options, identifierSource: stub)

        await test.engine.flush()
        #expect(stub.calls == 0)
        test.track("checkout")
        await test.engine.flush()
        #expect(stub.calls == 1)
        test.track("checkout_again")
        await test.engine.flush()
        #expect(stub.calls == 1)
    }

    @Test func overLongClientSaltRejectsConfiguration() async throws {
        var options = Options()
        options.privacyMode = .cohort
        options.clientSalt = String(repeating: "a", count: 65)
        let test = TestEngine(options: options, identifierSource: StubCohortIdentifierSource(raw: "x"))
        test.track("checkout")
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
    }

    @Test func noneModeDropsEverythingUntilCollectionIsEnabled() async throws {
        var options = Options()
        options.privacyMode = .cohort
        options.preConsentCollection = .none
        let stub = StubCohortIdentifierSource(raw: "test-identifier")
        let test = TestEngine(options: options, identifierSource: stub)

        test.track("before_enable")
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(stub.calls == 0)

        await test.engine.enableCollection()
        test.track("after_enable")
        await test.engine.flush()
        let requests = await test.transport.requests
        try #require(requests.count == 1)
        let events = try events(in: requests)
        #expect(events.map { $0["name"] } == [.string("after_enable")])
        #expect(events.first?["cohortHash"] == .string(Cohort.hash(identifier: "test-identifier", clientSalt: "")))
    }

    @Test func cohortModeHashIsReusedAcrossSessionsAndOnlyCustomEventsCarrySequence() async throws {
        let stub = StubCohortIdentifierSource(raw: "test-identifier")
        var options = Options()
        options.privacyMode = .cohort
        let test = TestEngine(options: options, identifierSource: stub)
        test.engine.foreground()
        test.track("checkout")
        test.track("confirmation")
        test.engine.info("theme", .token("light"), ts: nil)
        test.engine.background()
        test.engine.foreground()
        test.track("checkout")
        await test.engine.flush()

        let requests = await test.transport.requests
        let events = try events(in: requests)
        #expect(events.compactMap { $0["type"] } == [
            .string("event"), .string("event"), .string("info"), .string("session"), .string("event")
        ])
        let hash = try #require(events.first?["cohortHash"])
        #expect(events.allSatisfy { $0["cohortHash"] == hash })
        #expect(events.map { $0["sessionSeq"] } == [.integer(1), .integer(2), nil, nil, .integer(1)])
        #expect(events.allSatisfy { $0["ts"] == .integer(1_764_145_273) })
        #expect(requests.allSatisfy { BatchValidator.validateBatch(rawJSON: $0.utf8String).isEmpty })
    }

    @Test func sameIdentifierSourceProducesTheSameHashAcrossLaunches() async throws {
        let stub = StubCohortIdentifierSource(raw: "test-identifier")
        var options = Options()
        options.privacyMode = .cohort
        let first = TestEngine(options: options, identifierSource: stub)
        first.track("checkout")
        await first.engine.flush()
        let second = TestEngine(options: options, identifierSource: stub)
        second.track("checkout")
        await second.engine.flush()
        let a = try #require(events(in: await first.transport.requests).first?["cohortHash"])
        let b = try #require(events(in: await second.transport.requests).first?["cohortHash"])
        #expect(a == b)
    }
}
