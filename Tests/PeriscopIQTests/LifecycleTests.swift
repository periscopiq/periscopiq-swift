import Foundation
import Testing
#if canImport(AppKit)
import AppKit
#endif
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct LifecycleTests {
    @Test func appLaunchIsEmittedOncePerProcessAtConfigure() async throws {
        // Launch once; each foreground transition emits app.foreground; a background
        // ends the session but never re-emits app.launch.
        let test = TestEngine(sessionsEnabled: false, automaticEvents: AutomaticEvents())
        test.engine.foreground()
        test.engine.background()
        test.engine.foreground()
        await test.engine.flush()
        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.map { $0["name"] } == [.string("app.launch"), .string("app.foreground"), .string("app.foreground")])
        #expect(tracked.first?["params"] == .object(["launch": .string("cold")]))
    }

    @Test func foregroundStartsSessionHideEndsItAndForegroundReturnStartsAgain() async throws {
        // Activation starts a session, hide ends it, foreground return starts a new one.
        let test = TestEngine(sessionsEnabled: true, automaticEvents: AutomaticEvents())
        test.engine.foreground()
        test.track("activation_event")
        await test.engine.flush()
        test.engine.background()
        await test.engine.flush(background: true)
        test.engine.foreground()
        test.track("return_event")
        await test.engine.flush()
        let requests = await test.transport.requests
        let events = try events(in: requests)
        let names = events.map { $0["name"] }
        #expect(names == [
            .string("app.launch"), .string("app.foreground"), .string("activation_event"),
            nil, .string("app.foreground"), .string("return_event")
        ])
        let sessionTypes = events.map { $0["type"] }
        #expect(sessionTypes.filter { $0 == .string("session") }.count == 1)
    }

    #if canImport(AppKit)
    @Test func macOSLifecycleUsesHideAndOcclusionNotFocusLoss() {
        // Session boundaries follow hide/occlusion, not focus loss.
        #expect(!Lifecycle.backgroundNotifications.contains(NSApplication.didResignActiveNotification))
        #expect(!Lifecycle.foregroundNotifications.contains(NSApplication.didResignActiveNotification))
        #expect(!Lifecycle.foregroundNotifications.contains(NSApplication.didBecomeActiveNotification))
        #expect(Lifecycle.backgroundNotifications.contains(NSApplication.didHideNotification))
        #expect(Lifecycle.backgroundNotifications.contains(NSApplication.didChangeOcclusionStateNotification))
        #expect(Lifecycle.foregroundNotifications.contains(NSApplication.didUnhideNotification))
        #expect(Lifecycle.foregroundNotifications.contains(NSApplication.didChangeOcclusionStateNotification))
    }
    #endif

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
        options.versionStore = store
        let automaticEvents = AutomaticEvents(
            launch: disabled != "app.launch",
            foreground: disabled != "app.foreground",
            firstLaunchOfVersion: disabled != "app.firstLaunchOfVersion",
            update: disabled != "app.update"
        )
        let test = TestEngine(options: options, sessionsEnabled: false,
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
        // app.launch is emitted once per process start (at configure) — never per foreground.
        #expect(counts["app.launch"] ?? 0 == (automaticEvents.launch ? 1 : 0))
        #expect(counts["app.foreground"] ?? 0 == (automaticEvents.foreground ? 2 : 0))
        // The host store is read-only; it is never written through any path.
        #expect(store.lastSeenVersion() == "1.2.1")
    }

    @Test func versionEventsComeFromTheReadOnlyHostStoreInCohort() async throws {
        let store = MemoryVersionStore("1.2.1")
        var options = Options()
        options.privacyMode = .cohort
        options.versionStore = store
        let flags = AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: true)
        let test = TestEngine(options: options, automaticEvents: flags)
        await test.engine.flush()
        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.map { $0["name"] } == [.string("app.firstLaunchOfVersion"), .string("app.update")])
        #expect(tracked.last?["params"] == .object(["fromVersion": .string("1.2")]))
        // Cohort-gated delivery: the events carry a hash derived from a seed.
        #expect(tracked.allSatisfy { $0["cohortHash"] != nil })
        // The host store is never written; full versions never leave the host.
        #expect(store.lastSeenVersion() == "1.2.1")
    }

    @Test func versionEventsNeverEmitInZeroIDWithoutAHostStore() async throws {
        var options = Options()
        options.versionStore = nil
        let flags = AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: true)
        let test = TestEngine(options: options, automaticEvents: flags)
        await test.engine.flush()
        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.isEmpty)
    }

    @Test func versionEventsEmitInZeroIDWithFreshHostStore() async throws {
        let store = MemoryVersionStore(nil)
        var options = Options()
        options.versionStore = store
        let flags = AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: true)
        let test = TestEngine(options: options, automaticEvents: flags)
        await test.engine.flush()
        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.map { $0["name"] } == [.string("app.firstLaunchOfVersion")])
        #expect(tracked.allSatisfy { $0["cohortHash"] == nil && $0["sessionSeq"] == nil })
        #expect(store.lastSeenVersion() == nil)
    }

    @Test func versionEventsEmitInZeroIDWithPriorHostVersion() async throws {
        let store = MemoryVersionStore("1.0.0")
        var options = Options()
        options.versionStore = store
        let flags = AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: true)
        let test = TestEngine(options: options, automaticEvents: flags)
        await test.engine.flush()
        let requests = await test.transport.requests
        let tracked = try events(in: requests)
        #expect(tracked.map { $0["name"] } == [.string("app.firstLaunchOfVersion"), .string("app.update")])
        #expect(tracked.last?["params"] == .object(["fromVersion": .string("1.0")]))
        #expect(tracked.allSatisfy { $0["cohortHash"] == nil && $0["sessionSeq"] == nil })
        #expect(requests.allSatisfy { BatchValidator.validateBatch(rawJSON: $0.utf8String).isEmpty })
        #expect(store.lastSeenVersion() == "1.0.0")
    }

    @Test func cohortVersionEventsEmitAtLaunchWithoutAnyConsentGate() async throws {
        let store = MemoryVersionStore("1.1.9-beta.1")
        var options = Options()
        options.privacyMode = .cohort
        options.versionStore = store
        let test = TestEngine(options: options,
                              automaticEvents: AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: true))
        test.engine.foreground()
        await test.engine.flush()
        let requests = await test.transport.requests
        let tracked = try events(in: requests)
        #expect(tracked.map { $0["name"] } == [.string("app.firstLaunchOfVersion"), .string("app.update")])
        #expect(tracked.last?["params"] == .object(["fromVersion": .string("1.1")]))
        #expect(tracked.allSatisfy { $0["cohortHash"] != nil })
        #expect(requests.allSatisfy { BatchValidator.validateBatch(rawJSON: $0.utf8String).isEmpty })
        // The host store is read-only; the SDK never writes it.
        #expect(store.lastSeenVersion() == "1.1.9-beta.1")
    }

    @Test func cohortUpdateBaselineDoesNotCreateAnIdentifier() async {
        let stub = StubCohortIdentifierSource(raw: "test-identifier")
        let store = MemoryVersionStore(nil)
        var options = Options()
        options.privacyMode = .cohort
        options.versionStore = store
        let test = TestEngine(options: options, identifierSource: stub,
                              automaticEvents: AutomaticEvents(launch: false, foreground: false, update: true))
        await test.engine.flush()
        // With no previous version, no update event is emitted or sent — and the
        // identifier source is never resolved for it.
        #expect(await test.transport.requests.isEmpty)
        #expect(stub.calls == 0)
        #expect(store.lastSeenVersion() == nil)
    }

    @Test func versionStoreIsUntouchedWhenBothVersionEventsAreDisabled() async {
        let recorder = RecordingSeam()
        let store = MemoryVersionStore("1.2.1")
        var options = Options()
        options.privacyMode = .cohort
        options.versionStore = store
        let test = TestEngine(options: options, seams: PersistenceSeams(defaults: recorder, legacySeedCleanup: recorder, files: recorder))
        await test.engine.flush()
        #expect(recorder.allCalls == ["legacySeedCleanup.deleteLegacySeed"])
        #expect(store.lastSeenVersion() == "1.2.1")
    }

    @Test(arguments: ["harness", "debug flag", "preview"])
    func captureOnlyRunsSuppressAutomaticEventsWithoutSavingVersion(suppression: String) async {
        var options = Options()
        options.privacyMode = .cohort
        options.debug = suppression == "debug flag"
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

final class MemoryVersionStore: VersionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var version: String?

    init(_ version: String? = nil) { self.version = version }
    func lastSeenVersion() -> String? { lock.withLock { version } }
}
