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
        var options = Options()
        options.versionStore = MemoryVersionStore("1.2.2")
        let automaticEvents = AutomaticEvents(
            launch: disabled != "app.launch",
            foreground: disabled != "app.foreground",
            firstLaunchOfVersion: disabled != "app.firstLaunchOfVersion",
            update: disabled != "app.update"
        )
        let test = TestEngine(options: options, sessionsEnabled: false, automaticEvents: automaticEvents)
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
    }

    @Test func firstLaunchAndPatchUpdateUseTheHostStoreAndCoarseWireVersion() async throws {
        let store = MemoryVersionStore()
        var options = Options()
        options.versionStore = store
        let flags = AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: true)
        let first = TestEngine(options: options, automaticEvents: flags)
        await first.engine.flush()
        let firstEvents = try events(in: await first.transport.requests)
        #expect(firstEvents.map { $0["name"] } == [.string("app.firstLaunchOfVersion")])
        #expect(store.lastSeenVersion() == "1.2.3")

        let same = TestEngine(options: options, automaticEvents: flags)
        await same.engine.flush()
        #expect(await same.transport.requests.isEmpty)

        let context = ContextInfo(platform: "ios", osMajor: 16, deviceClass: "phone", appVersion: "1.2.4", locale: "en")
        let updated = TestEngine(options: options, automaticEvents: flags, context: context)
        await updated.engine.flush()
        let updateEvents = try events(in: await updated.transport.requests)
        #expect(updateEvents.map { $0["name"] } == [.string("app.firstLaunchOfVersion"), .string("app.update")])
        #expect(updateEvents.last?["params"] == .object(["fromVersion": .string("1.2")]))
        #expect(store.lastSeenVersion() == "1.2.4")
    }

    @Test func consentEnablesCohortVersionDetectionAndWithdrawalClearsVersion() async throws {
        let storage = FakeSecuredSeam()
        let key = Cohort.versionKey(appID: TestEngine.appID)
        try storage.storeData(Data("1.1.9-beta.1".utf8), forKey: key)
        var options = Options()
        options.privacyMode = .cohort
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: storage),
                              automaticEvents: AutomaticEvents(firstLaunchOfVersion: true, update: true))
        test.engine.foreground()
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(storage.value(forKey: key) == "1.1.9-beta.1")

        test.engine.cohortConsent(granted: true)
        await test.engine.flush()
        let requests = await test.transport.requests
        let tracked = try events(in: requests)
        #expect(tracked.map { $0["name"] } == [.string("app.firstLaunchOfVersion"), .string("app.update")])
        #expect(tracked.last?["params"] == .object(["fromVersion": .string("1.1")]))
        #expect(tracked.allSatisfy { $0["cohortHash"] != nil })
        #expect(requests.allSatisfy { BatchValidator.validateBatch(rawJSON: $0.utf8String).isEmpty })
        #expect(storage.value(forKey: key) == "1.2.3")

        test.engine.cohortConsent(granted: false)
        await test.engine.flush()
        #expect(storage.value(forKey: key) == nil)
    }

    @Test func cohortUpdateBaselineDoesNotCreateAnInstallValue() async {
        let storage = FakeSecuredSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: storage),
                              automaticEvents: AutomaticEvents(launch: false, foreground: false, update: true))
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(storage.value(forKey: Cohort.seedKey(appID: TestEngine.appID)) == nil)
        #expect(storage.value(forKey: Cohort.versionKey(appID: TestEngine.appID)) == "1.2.3")
    }

    @Test func versionStoreIsUntouchedWhenBothVersionEventsAreDisabled() async {
        let recorder = RecordingSeam()
        var options = Options()
        options.privacyMode = .cohort
        options.cohortConsentGated = false
        let test = TestEngine(options: options, seams: PersistenceSeams(secured: recorder))
        await test.engine.flush()
        #expect(recorder.allCalls.isEmpty)
    }

    @Test(arguments: ["harness", "debug flag", "debug environment", "preview"])
    func debugAndTestRunsCaptureAutomaticEventsWithoutSendingOrSavingVersion(suppression: String) async {
        var options = Options()
        options.debug = suppression == "debug flag"
        if suppression == "debug environment" { options.environment = .debug }
        let store = MemoryVersionStore("1.1.5")
        options.versionStore = store
        let probe = TestProbe(isTestHarness: suppression == "harness", isPreview: suppression == "preview")
        let test = TestEngine(options: options, probe: probe,
                              automaticEvents: AutomaticEvents(firstLaunchOfVersion: true, update: true))
        test.engine.foreground()
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(store.lastSeenVersion() == "1.1.5")
        #expect(test.diagnostics.all == Array(repeating: "Event captured locally.", count: 4))
    }
}

private final class MemoryVersionStore: VersionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var version: String?

    init(_ version: String? = nil) { self.version = version }
    func lastSeenVersion() -> String? { lock.withLock { version } }
    func saveLastSeenVersion(_ version: String) { lock.withLock { self.version = version } }
}
