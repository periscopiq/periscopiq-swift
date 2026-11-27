import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct LifecycleTests {
    @Test func freshIntegrationDeliversColdLaunchAndForegroundWithoutCustomEvents() async throws {
        let test = TestEngine(automaticEvents: AutomaticEvents())
        test.engine.foreground()
        test.engine.foreground()
        await test.engine.flush()

        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.map { $0["name"] } == [.string("app.launch"), .string("app.foreground")])
        #expect(tracked.first?["params"] == .object(["launch": .string("cold")]))
        #expect(tracked.last?["params"] == nil)
    }

    @Test(arguments: ["app.launch", "app.foreground", "app.firstLaunchOfVersion", "app.update"])
    func individuallyDisabledEventsAreNeverEmitted(disabled: String) async throws {
        let store = MemoryVersionStore("1.2.1")
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        options.versionStore = store
        let automaticEvents = AutomaticEvents(
            launch: disabled != "app.launch",
            foreground: disabled != "app.foreground",
            firstLaunchOfVersion: disabled != "app.firstLaunchOfVersion",
            update: disabled != "app.update"
        )
        let test = TestEngine(options: options, sessionsEnabled: false, seams: PersistenceSeams(secured: FakeSecuredSeam()),
                              automaticEvents: automaticEvents)
        test.engine.foreground()
        test.engine.background()
        test.engine.foreground()
        await test.engine.flush()
        let tracked = try events(in: await test.transport.requests)
        let counts = Dictionary(grouping: tracked.compactMap { $0["name"].flatMap { value -> String? in
            if case .string(let name) = value { return name }
            return nil
        } }, by: { $0 }).mapValues(\.count)
        #expect(counts[disabled] == nil)
        #expect(counts.count == 3)
        #expect(counts["app.launch"] ?? 0 == (automaticEvents.launch ? 2 : 0))
        #expect(counts["app.foreground"] ?? 0 == (automaticEvents.foreground ? 2 : 0))
        // The host store is read-only; it is never written through any path.
        #expect(store.lastSeenVersion() == "1.2.1")
    }

    @Test func versionEventsComeFromTheReadOnlyHostStoreInCohort() async throws {
        let store = MemoryVersionStore("1.2.1")
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        options.versionStore = store
        let flags = AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: true)
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: FakeSecuredSeam()),
                              automaticEvents: flags)
        await test.engine.flush()
        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.map { $0["name"] } == [.string("app.firstLaunchOfVersion"), .string("app.update")])
        #expect(tracked.last?["params"] == .object(["fromVersion": .string("1.2")]))
        // Cohort-gated delivery: the events carry a hash derived from a seed.
        #expect(tracked.allSatisfy { $0["cohortHash"] != nil })
        // The host store is never written; full versions never leave the host.
        #expect(store.lastSeenVersion() == "1.2.1")
    }

    @Test func versionEventsNeverEmitInZeroIDEvenWithAHostStore() async throws {
        let store = MemoryVersionStore("1.2.1")
        var options = Options()
        options.versionStore = store
        let flags = AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: true)
        let test = TestEngine(options: options, automaticEvents: flags)
        await test.engine.flush()
        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.isEmpty)
        #expect(store.lastSeenVersion() == "1.2.1")
    }

    @Test func consentGatesCohortVersionEventsAtLaunchAndWithdrawalClearsVersion() async throws {
        let store = MemoryVersionStore("1.1.9-beta.1")
        let storage = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.versionStore = store
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: storage),
                              automaticEvents: AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: true))
        test.engine.foreground()
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(store.lastSeenVersion() == "1.1.9-beta.1")

        let grant = await test.engine.cohortConsent(granted: true)
        #expect(grant == .notRequired)
        await test.engine.flush()
        let requests = await test.transport.requests
        let tracked = try events(in: requests)
        #expect(tracked.map { $0["name"] } == [.string("app.firstLaunchOfVersion"), .string("app.update")])
        #expect(tracked.last?["params"] == .object(["fromVersion": .string("1.1")]))
        #expect(tracked.allSatisfy { $0["cohortHash"] != nil })
        #expect(requests.allSatisfy { BatchValidator.validateBatch(rawJSON: $0.utf8String).isEmpty })
        // The host store is read-only; the SDK never writes it.
        #expect(store.lastSeenVersion() == "1.1.9-beta.1")

        let revoke = await test.engine.cohortConsent(granted: false)
        #expect(revoke == .deleted)
        await test.engine.flush()
        #expect(storage.value(forKey: Cohort.seedKey(appID: TestEngine.appID)) == nil)
    }

    @Test func cohortUpdateBaselineDoesNotCreateAnInstallValue() async {
        let storage = FakeSecuredSeam()
        let store = MemoryVersionStore(nil)
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        options.versionStore = store
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: storage),
                              automaticEvents: AutomaticEvents(launch: false, foreground: false, update: true))
        await test.engine.flush()
        // With no previous version, no update event is emitted or sent — and no seed is created for it.
        #expect(await test.transport.requests.isEmpty)
        #expect(storage.value(forKey: Cohort.seedKey(appID: TestEngine.appID)) == nil)
        #expect(store.lastSeenVersion() == nil)
    }

    @Test func versionStoreIsUntouchedWhenBothVersionEventsAreDisabled() async {
        let recorder = RecordingSeam()
        let store = MemoryVersionStore("1.2.1")
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        options.versionStore = store
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: recorder))
        await test.engine.flush()
        #expect(recorder.allCalls.isEmpty)
        #expect(store.lastSeenVersion() == "1.2.1")
    }

    @Test(arguments: ["harness", "debug flag", "debug environment", "preview"])
    func debugAndTestRunsCaptureAutomaticEventsWithoutSendingOrSavingVersion(suppression: String) async {
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        options.debug = suppression == "debug flag"
        if suppression == "debug environment" { options.environment = .debug }
        let store = MemoryVersionStore("1.1.5")
        options.versionStore = store
        let probe = TestProbe(isTestHarness: suppression == "harness", isPreview: suppression == "preview")
        let test = TestEngine(options: options, probe: probe, seams: PersistenceSeams(secured: FakeSecuredSeam()),
                              automaticEvents: AutomaticEvents(firstLaunchOfVersion: true, update: true))
        test.engine.foreground()
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(store.lastSeenVersion() == "1.1.5")
        #expect(test.diagnostics.all == Array(repeating: "Event captured locally.", count: 4))
    }
}

final class MemoryVersionStore: VersionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var version: String?

    init(_ version: String? = nil) { self.version = version }
    func lastSeenVersion() -> String? { lock.withLock { version } }
}
