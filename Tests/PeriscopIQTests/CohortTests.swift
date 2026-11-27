import Foundation
import Testing
@testable import PeriscopIQ

/// A recording-and-storing fake for the secured seam — tests assert both that a
/// seed is persisted and that its content is exactly what `cohortHash` derives from.
final class FakeSecuredSeam: SecuredSeam, @unchecked Sendable {
    private enum StorageError: Error { case deletionBlocked }

    private let lock = NSLock()
    private var stored: [String: Data] = [:]
    private var writes = 0
    private var reads = 0
    private var deletionBlocked = false
    var storeDataCalls: Int { lock.withLock { writes } }
    var readCalls: Int { lock.withLock { reads } }

    func storeData(_ data: Data, forKey key: String) throws {
        lock.withLock {
            stored[key] = data
            writes += 1
        }
    }

    func data(forKey key: String) -> Data? {
        lock.withLock { reads += 1; return stored[key] }
    }

    func deleteData(forKey key: String) throws {
        try lock.withLock {
            guard !deletionBlocked else { throw StorageError.deletionBlocked }
            stored[key] = nil
        }
    }

    func blockDeletion(_ blocked: Bool) {
        lock.withLock { deletionBlocked = blocked }
    }

    func value(forKey key: String) -> String? {
        lock.withLock { stored[key].flatMap { String(data: $0, encoding: .utf8) } }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct CohortTests {

    static let seedKey = Cohort.seedKey(appID: TestEngine.appID)

    // MARK: - Shared spec vectors (spec/sdk-spec.md §9)

    /// (installValue, appId, cohortHash) — the pinned cohortHash derivation vectors.
    static let vectors: [(installValue: String, appID: String, cohortHash: String)] = [
        ("000102030405060708090a0b0c0d0e0f", "app_test000000000000000000000000",
         "dc34740ee4583a37e598125639eb607413fe89ec85e123bb47e9d9f917450958"),
        ("f7c0a12345e8c8ba3dd786c074db5f2a", "app_web000000000000000000000001",
         "fd723947774d6bac33a2d50a88ded8433a6b02536088d6b2496070690f07e48b"),
        ("112233445566778899aabbccddee0011", "app_beta000000000000000000000002",
         "6512bc17e9dad557f4d555763e07650bb4eec399c705ce796de6f1541eb66f12"),
    ]

    @Test func sha256MatchesPinnedVectors() {
        for (installValue, appID, expected) in Self.vectors {
            let hash = Cohort.cohortHash(installValue: installValue, appID: appID)
            #expect(hash == expected, Comment(rawValue: "\(installValue) / \(appID)"))
        }
    }

    @Test func selfContainedSHA256MatchesCryptoKit() {
        // The self-contained implementation is the Linux path; the spec vectors must pass on
        // BOTH the CryptoKit and the self-contained paths on this platform.
        for (installValue, appID, expected) in Self.vectors {
            let message = Data((installValue + appID).utf8)
            let selfContained = SelfContainedSHA256.hash(message)
            #expect(selfContained.map { String(format: "%02x", $0) }.joined() == expected)
            #expect(SHA256.hash(message) == selfContained)
        }
    }

    @Test func selfContainedSHA256MatchesAnIndependentThreeBlockVector() {
        let message = Data(repeating: 0xab, count: 168)
        let digest = SelfContainedSHA256.hash(message).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "f9a5141a2340d81152732a88b0383f6836d65c66ad9cc61267033c1303694a78")
    }

    @Test func installValueEncodingIsPinned() {
        for _ in 0..<100 {
            let value = Cohort.generateInstallValue()
            #expect(value.count == 32)
            #expect(value.allSatisfy { "0123456789abcdef".contains($0) })
        }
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

    // MARK: - Cohort mode end to end

    @Test func cohortModeDerivesAndStampsTheSharedHash() async throws {
        let seam = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false // owner's legal decision — gating off
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: seam))

        test.track("checkout", params: ["source": .string("email")])
        await test.engine.flush()
        let requests = await test.transport.requests
        try #require(requests.count == 1)

        // The seed was persisted through the secured seam and is a 32-hex install value.
        let stored = try #require(seam.value(forKey: Self.seedKey))
        #expect(stored.count == 32)
        #expect(stored.allSatisfy { "0123456789abcdef".contains($0) })

        // The event carries the derived hash (not the seed) and a sequence number.
        let events = try events(in: requests)
        #expect(events.count == 1)
        let hash = events[0]["cohortHash"]
        #expect(hash == .string(Cohort.cohortHash(installValue: stored, appID: TestEngine.appID)))
        #expect(events[0]["cohortHash"] != nil)
        #expect(events[0]["sessionSeq"] == .integer(1))
        // The seed itself is never transmitted.
        #expect(!requests[0].utf8String.contains(stored))
    }

    @Test func gatedConsentCreatesNoSeedAndBehavesLikeZeroID() async throws {
        let seam = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        // cohortConsentGated defaults to true (the gating is ON — the legal default)
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: seam))

        test.track("checkout")
        await test.engine.flush()
        let requests = await test.transport.requests
        #expect(requests.isEmpty)
        #expect(seam.storeDataCalls == 0)
        #expect(seam.value(forKey: Self.seedKey) == nil)

        _ = await test.engine.cohortConsent(granted: true)
        test.track("after_grant")
        await test.engine.flush()
        let events = try events(in: await test.transport.requests)
        #expect(events.map { $0["name"] } == [.string("after_grant")])
        #expect(events.first?["cohortHash"] != nil)
        #expect(seam.storeDataCalls == 1)
    }

    @Test func consentRevocationDeletesTheSeedAndStopsCohortFields() async throws {
        let seam = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: seam))
        test.track("checkout")
        await test.engine.flush()
        #expect(seam.value(forKey: Self.seedKey) != nil)

        test.track("queued")
        _ = await test.engine.cohortConsent(granted: false)
        test.track("after_revocation")
        await test.engine.flush()
        #expect(seam.value(forKey: Self.seedKey) == nil)
        let events = try events(in: await test.transport.requests)
        #expect(events.map { $0["name"] } == [.string("checkout")])
    }

    @Test func withdrawingConsentCancelsAnInFlightRequest() async throws {
        let seam = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        let test = TestEngine(batchSize: 1, options: options, script: [.blocked], seams: PersistenceSeams(secured: seam))
        test.track("in_flight")
        try #require(await eventually { await test.transport.requests.count == 1 })

        test.track("queued")
        _ = await test.engine.cohortConsent(granted: false)
        await test.engine.flush()
        try #require(await eventually { await test.transport.cancellations == 1 })
        #expect(await test.transport.requests.count == 1)
        #expect(seam.value(forKey: Self.seedKey) == nil)
    }

    @Test func failedWithdrawalDeletionBlocksReuseUntilStorageRecovers() async throws {
        let seam = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: seam))
        test.track("before_withdrawal")
        await test.engine.flush()
        let original = try #require(seam.value(forKey: Self.seedKey))

        seam.blockDeletion(true)
        let revoke = await test.engine.cohortConsent(granted: false)
        #expect(revoke == .failed)
        // The re-grant is blocked until the deletion succeeds.
        let blockedGrant = await test.engine.cohortConsent(granted: true)
        #expect(blockedGrant == .failed)
        test.track("during_storage_failure")
        await test.engine.flush()
        #expect(seam.value(forKey: Self.seedKey) == original)
        #expect(await test.transport.requests.count == 1)

        // Storage recovers — the same grant performs the deletion, then re-grants.
        seam.blockDeletion(false)
        let grant = await test.engine.cohortConsent(granted: true)
        #expect(grant == .deleted)
        test.track("after_recovery")
        await test.engine.flush()
        let replacement = try #require(seam.value(forKey: Self.seedKey))
        #expect(replacement != original)
        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.map { $0["name"] } == [.string("before_withdrawal"), .string("after_recovery")])
        #expect(tracked.last?["cohortHash"] == .string(Cohort.cohortHash(installValue: replacement, appID: TestEngine.appID)))
    }

    /// Finding 2: a failed deletion is reported as a fixed failure, and the
    /// pending-deletion state — passed back at the next launch — keeps the
    /// re-grant blocked across engine instances. The old seed is never reused.
    @Test func failedDeletionAcrossRestartNeverReusesTheSeed() async throws {
        let seam = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        let seams = PersistenceSeams(secured: seam)
        let first = TestEngine(options: options, seams: seams)
        first.track("before_revoke")
        await first.engine.flush()
        let original = try #require(seam.value(forKey: Self.seedKey))

        seam.blockDeletion(true)
        let revoke = await first.engine.cohortConsent(granted: false)
        #expect(revoke == .failed)
        #expect(seam.value(forKey: Self.seedKey) == original)

        // The host persists the pending-deletion state from the returned status…
        var pendingOptions = Options()
        pendingOptions.privacyMode = .cohort
        pendingOptions.cohortConsentGated = false
        pendingOptions.pendingCohortDeletion = true
        let second = TestEngine(options: pendingOptions, seams: seams)
        let readsBefore = seam.readCalls

        // …and re-grant is blocked in the new process even with ungated configuration.
        let blockedGrant = await second.engine.cohortConsent(granted: true)
        #expect(blockedGrant == .failed)
        second.track("blocked_event")
        await second.engine.flush()
        #expect(await second.transport.requests.isEmpty)
        // The old seed is never read or reused — in-memory or through the store.
        #expect(seam.value(forKey: Self.seedKey) == original)
        #expect(seam.readCalls == readsBefore)

        // Storage recovers — the retry grants, deletes, and re-derives a fresh seed.
        seam.blockDeletion(false)
        let grant = await second.engine.cohortConsent(granted: true)
        #expect(grant == .deleted)
        second.track("after_recovery")
        await second.engine.flush()
        let replacement = try #require(seam.value(forKey: Self.seedKey))
        #expect(replacement != original)
        let events = try events(in: await second.transport.requests)
        #expect(events.map { $0["name"] } == [.string("after_recovery")])
        #expect(events.last?["cohortHash"] == .string(Cohort.cohortHash(installValue: replacement, appID: TestEngine.appID)))
    }

    /// Finding 3: a withdrawal recorded before configuration is applied before any
    /// launch event, seed read or send — the ungated and the gated configurations
    /// both behave as if the withdrawal came first.
    @Test(arguments: [true, false])
    func withdrawalBeforeConfigureIsAppliedBeforeEventsOrSeedReads(ungated: Bool) async throws {
        let seam = FakeSecuredSeam()
        try seam.storeData(Data(String(repeating: "ab", count: 16).utf8), forKey: Self.seedKey)
        let readsBefore = seam.readCalls
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = !ungated
        options.automaticEvents = AutomaticEvents(launch: true, foreground: false)
        let test = TestEngine(options: options, configure: false, seams: PersistenceSeams(secured: seam))
        let revoke = await test.engine.cohortConsent(granted: false)
        #expect(revoke == .notRequired)
        test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: options)
        // The retained withdrawal was applied at configure time.
        try #require(await eventually { seam.value(forKey: Self.seedKey) == nil })
        test.track("after_configure")
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(seam.readCalls == readsBefore)
    }

    @Test func resetProducesANewUnlinkableIdentifier() async throws {
        let seam = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: seam))

        test.track("checkout")
        await test.engine.flush()
        let original = try #require(seam.value(forKey: Self.seedKey))

        test.track("queued")
        _ = await test.engine.resetCohortIdentifier()
        try #require(await eventually {
            seam.value(forKey: Self.seedKey) != nil && seam.value(forKey: Self.seedKey) != original
        })
        let newSeed = try #require(seam.value(forKey: Self.seedKey))
        #expect(newSeed != original)
        #expect(newSeed.count == 32)

        // Subsequent events carry the new hash.
        test.track("after_reset")
        await test.engine.flush()
        let requests = await test.transport.requests
        let events = try events(in: requests)
        #expect(events.map { $0["name"] } == [.string("checkout"), .string("after_reset")])
        #expect(events.last?["cohortHash"] == .string(Cohort.cohortHash(installValue: newSeed, appID: TestEngine.appID)))
    }

    @Test func cohortHashIsReusedAndOnlyCustomEventsCarrySessionSequence() async throws {
        let seam = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: seam))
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

    @Test func persistedSeedIsReusedOnRelaunch() async throws {
        let seam = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        let seams = PersistenceSeams(secured: seam)
        let first = TestEngine(options: options, seams: seams)
        first.track("checkout")
        await first.engine.flush()
        let second = TestEngine(options: options, seams: seams)
        second.track("checkout")
        await second.engine.flush()
        let a = try #require(events(in: await first.transport.requests).first?["cohortHash"])
        let b = try #require(events(in: await second.transport.requests).first?["cohortHash"])
        #expect(a == b)
        #expect(seam.storeDataCalls == 1)
    }
}

extension TransportRequest {
    var utf8String: String { String(decoding: body, as: UTF8.self) }
}
