import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct WireTests {
    private static let fixtureDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("spec/fixtures")

    private static func fixture(_ path: String) throws -> Data {
        try Data(contentsOf: fixtureDirectory.appendingPathComponent(path))
    }

    /// Expected (code, path) pairs for every shared invalid fixture, generated from the
    /// server validator (`packages/schemas/src/index.ts`, `validateBatch`) — the reference.
    /// `spec/fixtures/` is not editable; the table lives here.
    private static let fixtureExpectations: [String: [BatchIssue]] = [
        "app-foreground-extra-param.json": [BatchIssue(code: "E_RESERVED_NAME", path: "events.0.name")],
        "app-id-missing-prefix.json": [BatchIssue(code: "E_APP_ID", path: "appId")],
        "app-launch-invalid-param.json": [BatchIssue(code: "E_RESERVED_NAME", path: "events.0.name")],
        "app-lifecycle-wrong-type.json": [BatchIssue(code: "E_RESERVED_NAME", path: "events.0.name")],
        "app-unknown-name.json": [BatchIssue(code: "E_RESERVED_NAME", path: "events.0.name")],
        "app-update-bad-from-version.json": [BatchIssue(code: "E_RESERVED_NAME", path: "events.0.name")],
        "batch-too-large.json": [BatchIssue(code: "E_BATCH_TOO_LARGE", path: "")],
        "cohort-field-format.json": [BatchIssue(code: "E_COHORT_FIELD_FORMAT", path: "events.0.cohortHash"), BatchIssue(code: "E_COHORT_FIELD_FORMAT", path: "events.1.sessionSeq")],
        "cohort-field-in-zero-id.json": [BatchIssue(code: "E_COHORT_FIELD_IN_ZERO_ID", path: "events.0.cohortHash")],
        "env-unknown.json": [BatchIssue(code: "E_ENV", path: "env")],
        "event-type-unknown.json": [BatchIssue(code: "E_EVENT_TYPE", path: "events.0.type")],
        "events-empty.json": [BatchIssue(code: "E_NO_EVENTS", path: "events")],
        "events-not-array.json": [BatchIssue(code: "E_EVENTS_TYPE", path: "events")],
        "info-bad-value.json": [BatchIssue(code: "E_INFO_VALUE", path: "events.0.value")],
        "info-uppercase-value.json": [BatchIssue(code: "E_INFO_VALUE", path: "events.0.value")],
        "name-grammar-violation.json": [BatchIssue(code: "E_NAME_GRAMMAR", path: "events.0.name")],
        "param-key-too-long.json": [BatchIssue(code: "E_PARAM_KEY", path: "events.0.params")],
        "param-value-too-long.json": [BatchIssue(code: "E_PARAM_VALUE", path: "events.0.params")],
        "platform-not-allowed.json": [BatchIssue(code: "E_CONTEXT", path: "context")],
        "privacy-mode-unknown.json": [BatchIssue(code: "E_PRIVACY_MODE", path: "privacyMode")],
        "sdk-version-not-semver.json": [BatchIssue(code: "E_SDK", path: "sdk")],
        "session-bad-bucket.json": [BatchIssue(code: "E_SESSION_BUCKET", path: "events.0.durationBucket")],
        "session-bad-views-bucket.json": [BatchIssue(code: "E_SESSION_BUCKET", path: "events.0.viewsBucket")],
        "session-feature-grammar.json": [BatchIssue(code: "E_FEATURE_GRAMMAR", path: "events.0.features")],
        "session-id-field.json": [BatchIssue(code: "E_SESSION_ID_FIELD", path: "events.0")],
        "session-seq.json": [BatchIssue(code: "E_SESSION_SEQ", path: "events.0")],
        "session-too-many-features.json": [BatchIssue(code: "E_TOO_MANY_FEATURES", path: "events.0.features")],
        "too-many-events.json": [BatchIssue(code: "E_TOO_MANY_EVENTS", path: "events")],
        "too-many-params.json": [BatchIssue(code: "E_TOO_MANY_PARAMS", path: "events.0.params")],
        "ts-not-coarse.json": [BatchIssue(code: "E_TS_PRECISION", path: "events.0.ts")],
        "unit-too-long.json": [BatchIssue(code: "E_UNIT", path: "events.1.unit")],
        "unknown-event-field.json": [BatchIssue(code: "E_UNKNOWN_FIELD", path: "events.0")],
        "unparseable.json": [BatchIssue(code: "E_PARSE", path: "")],
        "v-not-literal-1.json": [BatchIssue(code: "E_VERSION", path: "v")],
        "value-event-missing-value.json": [BatchIssue(code: "E_VALUE_REQUIRED", path: "events.1.value")],
    ]

    @Test func sharedInvalidFixturesMatchTheServerReasonCodesAndPaths() throws {
        let directory = Self.fixtureDirectory.appendingPathComponent("invalid")
        let fixtures = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".expected.json") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        #expect(fixtures.count == 35)
        for fixture in fixtures {
            let raw = try String(contentsOf: fixture, encoding: .utf8)
            let expected = try #require(Self.fixtureExpectations[fixture.lastPathComponent],
                                         Comment(rawValue: fixture.lastPathComponent))
            let actual = BatchValidator.validateBatch(rawJSON: raw)
            #expect(actual == expected, Comment(rawValue: fixture.lastPathComponent))
        }
    }

    /// An inline variant of the shared fixture set: `"params": []` is a record-level
    /// problem, so the server rejects it with `E_PARAM_KEY` — the same code and path
    /// shape as the shared params fixtures.
    /// `platform: "tvos"` (first-class since #253) validates alongside the rest of the context.
    @Test func tvosPlatformContextValidates() {
        let raw = """
        {
          "v": 1,
          "appId": "app_test000000000000000000000000",
          "env": "production",
          "sdk": {"name": "@periscopiq/swift", "version": "0.1.0"},
          "privacyMode": "zero_id",
          "context": {
            "platform": "tvos",
            "osMajor": 14,
            "deviceClass": "tv",
            "appVersion": "1.2.3",
            "locale": "en-US"
          },
          "events": [
            {
              "type": "view",
              "name": "checkout",
              "ts": 1764145200
            }
          ]
        }
        """
        #expect(BatchValidator.validateBatch(rawJSON: raw).isEmpty)
    }

    @Test func paramsArrayIsRejectedWithTheServerReasonCodeAndPath() {
        let raw = """
        {
          "v": 1,
          "appId": "app_test000000000000000000000000",
          "env": "production",
          "sdk": {"name": "@periscopiq/web", "version": "0.1.0"},
          "privacyMode": "zero_id",
          "context": {
            "platform": "web",
            "osMajor": 14,
            "deviceClass": "desktop",
            "appVersion": "1.2.3",
            "locale": "en-US"
          },
          "events": [
            {
              "type": "view",
              "name": "checkout",
              "ts": 1764145200,
              "params": []
            }
          ]
        }
        """
        #expect(BatchValidator.validateBatch(rawJSON: raw) == [BatchIssue(code: "E_PARAM_KEY", path: "events.0.params")])
    }

    @Test func sharedZeroIDFixturesAreProducedByTracking() async throws {
        let test = TestEngine(now: { Date(timeIntervalSince1970: 1_764_145_259) })
        test.engine.track(.view, "checkout", ts: nil, params: [
            "source": .string("email"), "price": .number(42), "success": .boolean(true)
        ])
        test.engine.track(.value, "session", ts: 1_764_145_200, params: nil, value: 3.5, unit: "usd")
        await test.engine.flush()
        test.engine.track(.feature, "search", ts: nil, params: ["channel": .string("organic")])
        await test.engine.flush()

        let requests = await test.transport.requests
        try #require(requests.count == 2)
        try Self.expectFixture(requests[0].body, named: "zero-id-basic", normalizeSDK: true, normalizeTestMode: true)
        try Self.expectFixture(requests[1].body, named: "zero-id-minimal", normalizeSDK: true, normalizeTestMode: true)
    }

    @Test func encoderCanRepresentCohortFixtureWithoutDerivingAnIdentifier() throws {
        let events = [
            WireEvent(type: "view", ts: 1_764_145_273, name: "checkout",
                      cohortHash: "d65df89f702eec58ca3c7bf2001c9ffc7cd80553ae01d42a799ba26756142d96", sessionSeq: 1),
            WireEvent(type: "value", ts: 1_764_145_273, name: "session", value: 7.5, unit: "usd",
                      cohortHash: "c7e7c55ab3b94e2ba2a234c9439f9d21377aec16d1f404d07ad78174b643f755", sessionSeq: 2)
        ]
        let encoder = try BatchEncoder(
            appID: TestEngine.appID, environment: .testflight, privacyMode: .cohort,
            context: TestEngine.context, sdk: SDKInfo(name: "@periscopiq/web", version: "0.1.0")
        )
        try Self.expectFixture(encoder.encode(events.map { try JSONEncoder().encode($0) }), named: "cohort-basic")
    }

    @Test func encoderProducesTheBatchTestModeFixture() throws {
        let event = WireEvent(type: "view", ts: 1_764_145_200, name: "checkout")
        let encoder = try BatchEncoder(
            appID: TestEngine.appID, environment: .debug, privacyMode: .zeroId,
            context: TestEngine.context, sdk: SDKInfo(name: "@periscopiq/web", version: "0.1.0"),
            testMode: true
        )
        try Self.expectFixture(encoder.encode([try JSONEncoder().encode(event)]), named: "batch-test-mode")
    }

    @Test func sharedInfoFixtureIsProducedByTracking() async throws {
        let test = TestEngine(now: { Date(timeIntervalSince1970: 1_764_145_219) })
        test.engine.info("theme", .token("dark"), ts: nil)
        test.engine.info("onboarding_completed", .boolean(true), ts: nil)
        await test.engine.flush()
        let requests = await test.transport.requests
        try #require(requests.count == 1)
        try Self.expectFixture(requests[0].body, named: "info-basic", normalizeSDK: true, normalizeTestMode: true)
    }

    @Test func sharedLifecycleShapeIsProducedByForegrounding() async throws {
        let test = TestEngine(sessionsEnabled: false, automaticEvents: AutomaticEvents(),
                              now: { Date(timeIntervalSince1970: 1_764_145_200) })
        test.engine.foreground()
        test.engine.background()
        await test.engine.flush(background: true)
        test.engine.foreground()
        await test.engine.flush()

        let requests = await test.transport.requests
        try #require(requests.count == 2)
        for request in requests {
            #expect(BatchValidator.validateBatch(rawJSON: request.utf8String).isEmpty)
        }
        // app.launch is emitted once per process start (cold, at configure); warm
        // launch is no longer emitted (M10). Each foreground transition emits one
        // app.foreground.
        let events = try events(in: requests)
        #expect(events.map { $0["name"] } == [.string("app.launch"), .string("app.foreground"), .string("app.foreground")])
        #expect(events.first?["params"] == .object(["launch": .string("cold")]))
        #expect(events.last?["params"] == nil)
    }

    @Test func encoderCanRepresentTheCohortLifecycleFixture() throws {
        let events = [
            WireEvent(type: "event", ts: 1_764_145_200, name: "app.firstLaunchOfVersion",
                      cohortHash: "200a8831031f20d52268aa4149b845c2036b23475eb709ea6abd2c332924ea05"),
            WireEvent(type: "event", ts: 1_764_145_200, name: "app.update", params: ["fromVersion": .string("2.3")],
                      cohortHash: "d51d5c53540c1bcfabc1d87cac6ab400e897823027fc7a9e1c4fa74755e78207")
        ]
        let context = ContextInfo(platform: "web", osMajor: 14, deviceClass: "desktop", appVersion: "2.4.0", locale: "en-US")
        let encoder = try BatchEncoder(
            appID: TestEngine.appID, environment: .production, privacyMode: .cohort,
            context: context, sdk: SDKInfo(name: "@periscopiq/web", version: "0.1.0")
        )
        try Self.expectFixture(encoder.encode(events.map { try JSONEncoder().encode($0) }), named: "app-lifecycle-cohort")
    }

    @Test func sessionLifecycleLocallyProducesTheSharedSessionFixture() async throws {
        let end = Date(timeIntervalSince1970: 1_764_145_219)
        let clock = TestDate(end.addingTimeInterval(-15))
        let monoClock = TestMonotonicClock()
        let test = TestEngine(sessionsEnabled: true, now: { clock.now }, monotonicClock: monoClock)
        test.engine.foreground()
        test.engine.track(.view, "home", ts: nil, params: nil)
        test.engine.track(.feature, "checkout", ts: nil, params: nil)
        test.engine.track(.feature, "sign_up", ts: nil, params: nil)
        test.engine.track(.feature, "checkout", ts: nil, params: nil)
        // Track and flush the inputs so the worker observes the start time.
        await test.engine.flush()
        clock.set(end)
        monoClock.set(15)
        test.engine.background()
        await test.engine.flush(background: true)
        test.engine.background()
        await test.engine.flush(background: true)
        let requests = await test.transport.requests
        try #require(requests.count == 2)
        try Self.expectFixture(requests[1].body, named: "session-basic", normalizeSDK: true, normalizeTestMode: true)
    }

    @Test func sessionSummaryCapsViewsAndDeduplicatesAndCapsFeatures() throws {
        let start = ContinuousClock.now
        var summary = SessionSummary(start: start)
        for _ in 0..<30 { summary.record(WireEvent(type: "view", ts: 0, name: "home")) }
        for index in 0..<22 {
            let event = WireEvent(type: "feature", ts: 0, name: "feature_\(index)")
            summary.record(event)
            summary.record(event)
        }
        let session = try #require(summary.event(endingAt: start + .seconds(1_800), ts: Date(timeIntervalSince1970: 1_764_147_000)))
        #expect(session.durationBucket == "30m+")
        #expect(session.viewsBucket == "21+")
        #expect(session.features == (0..<20).map { "feature_\($0)" })
        #expect(session.ts == 1_764_147_000)
    }

    @Test(arguments: [
        (0.0, 0, "lt10s", "0"), (9.99, 1, "lt10s", "1"), (10.0, 2, "10-30s", "2-3"),
        (29.99, 3, "10-30s", "2-3"), (30.0, 4, "30s-1m", "4-6"), (59.99, 6, "30s-1m", "4-6"),
        (60.0, 7, "1-3m", "7-10"), (179.99, 10, "1-3m", "7-10"),
        (180.0, 11, "3-10m", "11-20"), (599.99, 20, "3-10m", "11-20"),
        (600.0, 21, "10-30m", "21+"), (1_799.99, 21, "10-30m", "21+"), (1_800.0, 21, "30m+", "21+")
    ])
    func sessionBucketBoundaries(duration: TimeInterval, views: Int, durationBucket: String, viewsBucket: String) throws {
        let start = ContinuousClock.now
        let ts = Date(timeIntervalSince1970: 1_764_145_200)
        var summary = SessionSummary(start: start)
        for _ in 0..<views { summary.record(WireEvent(type: "view", ts: 0, name: "home")) }
        let event = try #require(summary.event(endingAt: start + .seconds(duration), ts: ts))
        #expect(event.durationBucket == durationBucket)
        #expect(event.viewsBucket == viewsBucket)
    }

    @Test func invalidTypedEventsAndConfigurationAreNeverSent() async throws {
        let test = TestEngine(configure: false)
        var invalid = Options()
        invalid.batchSize = 0
        test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: invalid)
        test.track("unconfigured")
        var cohort = Options()
        cohort.privacyMode = .cohort
        cohort.endpoint = URL(string: "http://127.0.0.1/v1/ingest") // HTTP override — unsafe, config rejected
        test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: cohort)
        test.track("unconfigured")
        test.engine.configure(appID: TestEngine.appID + "\n", ingestKey: TestEngine.ingestKey, options: Options())
        test.track("unconfigured")
        var autoOff = Options()
        autoOff.automaticEvents = AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: false, update: false)
        test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: autoOff)

        test.track("bad\n")
        test.track("invalid", params: [" spaced": .boolean(true)])
        test.track("invalid", params: ["key\u{FEFF}": .boolean(true)])
        test.track("invalid", params: ["text": .string(String(repeating: "🧪", count: 51))])
        test.track("invalid", params: ["number": .number(.infinity)])
        test.engine.track(.value, "invalid", ts: nil, params: nil, value: .nan)
        test.engine.track(.value, "invalid", ts: nil, params: nil, value: 1, unit: String(repeating: "🧪", count: 17))
        test.engine.track(.event, "invalid", ts: 1_764_145_201, params: nil)
        test.engine.track(.event, "invalid", ts: BatchValidator.maxSafeInteger + 29, params: nil)
        test.track("valid", params: ["text": .string(String(repeating: "🧪", count: 50))])
        await test.engine.flush()
        #expect(try events(in: await test.transport.requests).map { $0["name"] } == [.string("valid")])
        #expect(test.diagnostics.all.filter { $0 == "Configuration rejected." }.count == 3)
    }

    @Test func ingestNumberPolicyAndUnitTokenAreEnforcedAtTheAPIBoundary() async throws {
        let test = TestEngine()
        // Integers below 2^24 and non-integer floats with |v| ≤ 1e12.
        test.engine.track(.event, "ok_small_int", ts: nil, params: ["n": .number(1_000_000)])
        test.engine.track(.event, "ok_float", ts: nil, params: ["n": .number(0.25)])
        test.engine.track(.event, "drop_int", ts: nil, params: ["n": .number(16_777_216)])
        test.engine.track(.event, "drop_float", ts: nil, params: ["n": .number(1.5e12)])
        test.engine.track(.value, "drop_value", ts: nil, params: nil, value: 16_777_216, unit: "s")
        test.engine.track(.value, "ok_s", ts: nil, params: nil, value: 0.25, unit: "s")
        test.engine.track(.value, "drop_unit", ts: nil, params: nil, value: 1.5, unit: "USD")
        test.engine.track(.value, "ok_kb", ts: nil, params: nil, value: 12.5, unit: "mb")
        await test.engine.flush()
        let events = try events(in: await test.transport.requests)
        #expect(events.map { $0["name"] } == [
            .string("ok_small_int"), .string("ok_float"), .string("ok_s"), .string("ok_kb")
        ])
        #expect(test.diagnostics.all.filter { $0 == "Event dropped (E_PARAM_VALUE)." }.count == 2)
        #expect(test.diagnostics.all.filter { $0 == "Event dropped (E_VALUE_REQUIRED)." }.count == 1)
        #expect(test.diagnostics.all.filter { $0 == "Event dropped (E_UNIT)." }.count == 1)
    }

    @Test func configurationRejectsUnsafeEndpointsAndOutOfRangeIntervals() {
        var options = Options()
        for address in [
            "http://127.0.0.1/v1/ingest", "https://example.invalid/path",
            "https://example.invalid/v1/ingest?extra=yes", "https://user@example.invalid/v1/ingest"
        ] {
            guard let endpoint = URL(string: address) else {
                Issue.record("Invalid test URL")
                continue
            }
            options.endpoint = endpoint
            #expect(Config(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: options) == nil)
        }
        options.endpoint = nil
        options.environment = .testflight
        #expect(Config(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: options)?.endpoint.absoluteString
            == "https://ingest.staging.periscopiq.com/v1/ingest")
        options.flushIntervalSeconds = 601
        #expect(Config(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: options) == nil)
    }

    private static func expectFixture(
        _ actual: Data, named name: String, normalizeSDK: Bool = false, normalizeTestMode: Bool = false
    ) throws {
        let raw = String(decoding: actual, as: UTF8.self)
        #expect(BatchValidator.validateBatch(rawJSON: raw).isEmpty)
        var decoded = try JSONDecoder().decode([String: JSONValue].self, from: actual)
        var expected = try JSONDecoder().decode([String: JSONValue].self, from: fixture("valid/" + name + ".json"))
        if normalizeSDK {
            expected["sdk"] = .object(["name": .string(SDKInfo.swift.name), "version": .string(SDKInfo.swift.version)])
        }
        if normalizeTestMode { decoded["test"] = nil }
        #expect(decoded == expected)
    }
}

