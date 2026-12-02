import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct TransitionTests {

    // MARK: - Wire shapes

    @Test func zeroIDTransitionIsAggregateOnlyAndValid() async throws {
        let test = TestEngine(batchSize: 1)
        test.engine.transition(flow: "gameplay", from: "home", to: "lobby",
                               ts: nil, stepIndex: 3,
                               params: ["mode": .string("lan_party"), "transport": .boolean(true)])
        await test.engine.flush()

        let requests = await test.transport.requests
        try #require(requests.count == 1)
        let raw = requests[0].utf8String
        #expect(BatchValidator.validateBatch(rawJSON: raw).isEmpty)
        let events = try events(in: requests)
        try #require(events.count == 1)
        let event = events[0]
        #expect(event["type"] == .string("transition"))
        #expect(event["flow"] == .string("gameplay"))
        #expect(event["from"] == .string("home"))
        #expect(event["to"] == .string("lobby"))
        #expect(event["stepIndex"] == .integer(3))
        #expect(event["params"] == .object(["mode": .string("lan_party"), "transport": .bool(true)]))
        // Aggregate-only: never a name, never a session sequence, never a cohort hash.
        #expect(event["name"] == nil)
        #expect(event["sessionSeq"] == nil)
        #expect(event["cohortHash"] == nil)
    }

    @Test func cohortTransitionCarriesTheDerivedCohortHashButNeverASequence() async throws {
        let source = StubCohortIdentifierSource(raw: "000102030405060708090a0b0c0d0e0f")
        var options = Options()
        options.privacyMode = .cohort
        let test = TestEngine(batchSize: 1, options: options, identifierSource: source)
        test.engine.transition(flow: "onboarding", from: "start", to: "done",
                               ts: nil, stepIndex: nil, params: ["transport": .number(2)])
        await test.engine.flush()

        let requests = await test.transport.requests
        try #require(requests.count == 1)
        let raw = requests[0].utf8String
        #expect(BatchValidator.validateBatch(rawJSON: raw).isEmpty)
        let events = try events(in: requests)
        try #require(events.count == 1)
        let event = events[0]
        #expect(event["type"] == .string("transition"))
        #expect(event["flow"] == .string("onboarding"))
        #expect(event["cohortHash"] == .string("d65df89f702eec58ca3c7bf2001c9ffc7cd80553ae01d42a799ba26756142d96"))
        #expect(event["sessionSeq"] == nil)
        #expect(event["name"] == nil)
        #expect(source.calls == 1)
    }

    // MARK: - Malformed input is dropped, never sent

    @Test func malformedTransitionsAreDroppedWithDiagnostics() async throws {
        let test = TestEngine()
        let cases: [(label: String, call: () -> Void, code: String)] = [
            ("flow too long", { test.engine.transition(flow: "a" + String(repeating: "b", count: 48), from: "a", to: "b", ts: nil, stepIndex: nil, params: nil) }, "E_FLOW_GRAMMAR"),
            ("flow grammar", { test.engine.transition(flow: "GamePlay", from: "a", to: "b", ts: nil, stepIndex: nil, params: nil) }, "E_FLOW_GRAMMAR"),
            ("from reserved-name", { test.engine.transition(flow: "ok", from: "app.launch", to: "b", ts: nil, stepIndex: nil, params: nil) }, "E_RESERVED_NAME"),
            ("to reserved-name", { test.engine.transition(flow: "ok", from: "a", to: "app.launch", ts: nil, stepIndex: nil, params: nil) }, "E_RESERVED_NAME"),
            ("from grammar", { test.engine.transition(flow: "ok", from: "Bad Stage", to: "b", ts: nil, stepIndex: nil, params: nil) }, "E_FLOW_GRAMMAR"),
            ("to grammar", { test.engine.transition(flow: "ok", from: "a", to: "Bad Stage", ts: nil, stepIndex: nil, params: nil) }, "E_FLOW_GRAMMAR"),
            ("flow identifier-like", { test.engine.transition(flow: "flow123456789", from: "a", to: "b", ts: nil, stepIndex: nil, params: nil) }, "E_PII_REJECTED"),
            ("stage identifier-like", { test.engine.transition(flow: "ok", from: "stage123456789", to: "b", ts: nil, stepIndex: nil, params: nil) }, "E_PII_REJECTED"),
            ("stepIndex too small", { test.engine.transition(flow: "ok", from: "a", to: "b", ts: nil, stepIndex: 0, params: nil) }, "E_STEP_INDEX"),
            ("stepIndex too large", { test.engine.transition(flow: "ok", from: "a", to: "b", ts: nil, stepIndex: 21, params: nil) }, "E_STEP_INDEX"),
            ("too many params", { test.engine.transition(flow: "ok", from: "a", to: "b", ts: nil, stepIndex: nil, params: ["p1": .boolean(true), "p2": .boolean(true), "p3": .boolean(true)]) }, "E_TOO_MANY_PARAMS"),
            ("param key grammar", { test.engine.transition(flow: "ok", from: "a", to: "b", ts: nil, stepIndex: nil, params: ["1key": .boolean(true)]) }, "E_PARAM_KEY"),
            ("param key untrimmed", { test.engine.transition(flow: "ok", from: "a", to: "b", ts: nil, stepIndex: nil, params: ["key ": .boolean(true)]) }, "E_PARAM_KEY"),
            ("param key too long", { test.engine.transition(flow: "ok", from: "a", to: "b", ts: nil, stepIndex: nil, params: [String(repeating: "k", count: 33): .boolean(true)]) }, "E_PARAM_KEY"),
            ("param identifier-like key", { test.engine.transition(flow: "ok", from: "a", to: "b", ts: nil, stepIndex: nil, params: ["abcdef01234567890123456789012345": .boolean(true)]) }, "E_PII_REJECTED"),
            ("param string too long", { test.engine.transition(flow: "ok", from: "a", to: "b", ts: nil, stepIndex: nil, params: ["k": .string(String(repeating: "x", count: 101))]) }, "E_PARAM_VALUE"),
            ("param number too large", { test.engine.transition(flow: "ok", from: "a", to: "b", ts: nil, stepIndex: nil, params: ["k": .number(16_777_216)]) }, "E_PARAM_VALUE"),
            ("param identifier-like value", { test.engine.transition(flow: "ok", from: "a", to: "b", ts: nil, stepIndex: nil, params: ["k": .string("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")]) }, "E_PII_REJECTED"),
        ]
        for testCase in cases {
            testCase.call()
        }
        // A valid transition at the end must survive — one send, then only valid events.
        test.engine.transition(flow: "gameplay", from: "lobby", to: "playing", ts: nil, stepIndex: 2, params: ["mode": .string("coop")])
        await test.engine.flush()

        let requests = await test.transport.requests
        try #require(requests.count == 1)
        let events = try events(in: requests)
        try #require(events.count == 1)
        #expect(events[0]["flow"] == .string("gameplay"))

        // Each code is expected exactly as many times as cases map to it.
        var expectedCounts: [String: Int] = [:]
        for testCase in cases { expectedCounts[testCase.code, default: 0] += 1 }
        let diagnostics = test.diagnostics.all
        for (code, want) in expectedCounts {
            let got = diagnostics.filter { $0 == "Event dropped (\(code))." }.count
            #expect(got == want, Comment(rawValue: code))
        }
    }

    @Test func zeroIDRejectsExplicitTimestampBelowMinuteGrain() async throws {
        let test = TestEngine()
        test.engine.transition(flow: "ok", from: "a", to: "b",
                               ts: 1_764_145_259, stepIndex: nil, params: nil)
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(test.diagnostics.all == ["Event dropped (E_TS_PRECISION)."])
    }

    @Test func transitionsEmitTheEventWithoutASessionEvent() async throws {
        // A transition is not activity: it is recorded and sent like any other
        // aggregate event, but it never creates or ends a session itself.
        let test = TestEngine(sessionsEnabled: true)
        test.engine.foreground()
        test.engine.transition(flow: "gameplay", from: "lobby", to: "playing", ts: nil, stepIndex: 1, params: nil)
        await test.engine.flush()
        let requests = await test.transport.requests
        let events = try events(in: requests)
        #expect(events.map { $0["type"] } == [.string("transition")])
    }
}
