import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct EnvironmentTests {

    /// Table of environment mappings: probe tag, explicit override, expected wire tag.
    /// `nil` explicit means the probe decides.
    private static let envCases: [(probeEnv: Environment, explicit: Environment?, expected: String)] = [
        (.production, nil, "production"),
        (.testflight, nil, "testflight"),
        (.debug, nil, "debug"),
        (.production, .production, "production"),
        (.production, .testflight, "testflight"), // explicit overrides the probe
        (.debug, .testflight, "testflight"),      // explicit overrides the probe
        (.testflight, .production, "production"),  // explicit overrides the probe
        (.production, .debug, "debug")
    ]

    @Test(arguments: envCases)
    func explicitEnvironmentOptionWinsOverDetection(
        probeEnv: Environment, explicit: Environment?, expected: String
    ) async throws {
        let test = TestEngine(
            batchSize: 1,
            options: Self.options(environment: explicit),
            probe: TestProbe(tag: probeEnv)
        )
        test.track("environment_probe")
        await test.engine.flush()
        let requests = await test.transport.requests
        if expected == "debug" {
            #expect(requests.isEmpty)
            #expect(test.diagnostics.all == ["Event captured locally."])
            return
        }
        try #require(requests.count == 1)
        let envelope = try JSONDecoder().decode([String: JSONValue].self, from: requests[0].body)
        #expect(envelope["env"] == .string(expected))
    }

    private static func options(environment: Environment?) -> Options {
        var options = Options()
        options.environment = environment
        return options
    }

    @Test(arguments: [true, false], [true, false])
    func testHarnessAndPreviewAreSuppressedWithoutNetwork(harness: Bool, preview: Bool) async throws {
        let probe = TestProbe(isTestHarness: harness, isPreview: preview)
        let test = TestEngine(batchSize: 1, probe: probe)
        test.track("sensitive_event")
        await test.engine.flush()
        let requests = await test.transport.requests
        if harness || preview {
            // Suppressed: no network at all, the event is captured in memory.
            #expect(requests.isEmpty)
            #expect(test.diagnostics.all == ["Event captured locally."])
        } else {
            // Not suppressed: the event is sent and tagged production.
            #expect(requests.count == 1)
        }
    }

    @Test func debugLoggingGateSkipsDiagnostics() async {
        // Harness mode (capture-only) with the explicit gate off: zero diagnostics.
        var options = Options()
        options.debugLogging = false
        let test = TestEngine(batchSize: 1, options: options, testHarness: true)
        test.track("gated_event")
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(test.diagnostics.all.isEmpty)
    }

    @Test func debugLoggingGateDefaultsOnInDebugBuilds() async {
        // Harness mode with the default gate (DEBUG build → on): diagnostics present.
        let test = TestEngine(batchSize: 1, testHarness: true)
        test.track("default_log_event")
        await test.engine.flush()
        #expect(test.diagnostics.all == ["Event captured locally."])
    }

    @Test func optOutAndOptInPersistThroughHostStore() async throws {
        let store = RecordingOptOutStore()
        let test = TestEngine(batchSize: 1, optOutStore: store)

        test.track("first_event")
        await test.engine.flush()
        #expect(store.saves.isEmpty)

        test.engine.optOut()
        try #require(await eventually { store.saves == [true] })
        test.track("blocked_event")
        await test.engine.flush()
        var requests = await test.transport.requests
        #expect(requests.count == 1)

        test.engine.optIn()
        try #require(await eventually { store.saves == [true, false] })
        test.track("resumed_event")
        await test.engine.flush()
        requests = await test.transport.requests
        #expect(requests.count == 2)
        #expect(try events(in: requests).map { $0["name"] } == [.string("first_event"), .string("resumed_event")])
    }

    @Test func configureTimeOptOutStartsSuppressed() async throws {
        let store = RecordingOptOutStore(loadValue: true)
        let test = TestEngine(batchSize: 1, optOutStore: store)
        test.track("blocked_event")
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(store.saves.isEmpty) // a load at configure time is not a save

        test.engine.optIn()
        try #require(await eventually { store.saves == [false] })
        await test.engine.flush()

        test.track("resumed_event")
        await test.engine.flush()
        let requests = await test.transport.requests
        #expect(requests.count == 1)
    }

    @Test func optOutDiscardsBufferedEventsAndSession() async throws {
        let test = TestEngine(batchSize: 2) // batch stays pending until flush
        test.track("buffered_event")
        #expect(await test.transport.requests.isEmpty) // buffered, not sent
        test.engine.optOut()
        test.track("after_opt_out")
        await test.engine.flush()
        // Nothing left to send; nothing buffered.
        #expect(await test.transport.requests.isEmpty)

        test.engine.optIn()
        test.track("resumed_event")
        await test.engine.flush()
        let requests = await test.transport.requests
        #expect(requests.count == 1)
        let envelope = try JSONDecoder().decode([String: JSONValue].self, from: requests[0].body)
        #expect(envelope["env"] == .string("production"))
        #expect(try events(in: requests).first?["name"] == .string("resumed_event"))
    }
}
