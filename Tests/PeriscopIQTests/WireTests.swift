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

    @Test func sharedInvalidFixturesAreRejectedWithTheirExpectedCodes() throws {
        let directory = Self.fixtureDirectory.appendingPathComponent("invalid")
        let fixtures = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".expected.json") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        #expect(fixtures.count == 28)
        for fixture in fixtures {
            let raw = try String(contentsOf: fixture, encoding: .utf8)
            let expected = try JSONDecoder().decode(
                [String: String].self,
                from: Data(contentsOf: fixture.deletingPathExtension().appendingPathExtension("expected.json"))
            )
            let result = BatchValidator.validateBatch(rawJSON: raw)
            #expect(result.first?.code == expected["code"], Comment(rawValue: fixture.lastPathComponent))
        }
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
        try Self.expectFixture(requests[0].body, named: "zero-id-basic", normalizeSDK: true)
        try Self.expectFixture(requests[1].body, named: "zero-id-minimal", normalizeSDK: true)
    }

    @Test func encoderCanRepresentCohortFixtureWithoutDerivingAnIdentifier() throws {
        let events = [
            WireEvent(type: "view", ts: 1_764_145_273, name: "checkout",
                      cohortHash: String(repeating: "0", count: 64), sessionSeq: 1),
            WireEvent(type: "value", ts: 1_764_145_273, name: "session", value: 7.5, unit: "usd",
                      cohortHash: String(repeating: "f", count: 64), sessionSeq: 2)
        ]
        let encoder = try BatchEncoder(
            appID: TestEngine.appID, environment: .testflight, privacyMode: .cohort,
            context: TestEngine.context, sdk: SDKInfo(name: "@periscopiq/web", version: "0.1.0")
        )
        try Self.expectFixture(encoder.encode(events.map { try JSONEncoder().encode($0) }), named: "cohort-basic")
    }

    @Test func sessionLifecycleLocallyProducesTheSharedSessionFixture() async throws {
        let end = Date(timeIntervalSince1970: 1_764_145_219)
        let clock = TestDate(end.addingTimeInterval(-15))
        let test = TestEngine(sessionsEnabled: true, now: { clock.now })
        test.engine.foreground()
        test.engine.track(.view, "home", ts: nil, params: nil)
        test.engine.track(.feature, "checkout", ts: nil, params: nil)
        test.engine.track(.feature, "sign_up", ts: nil, params: nil)
        test.engine.track(.feature, "checkout", ts: nil, params: nil)
        // Track and flush the inputs so the worker observes the start time.
        await test.engine.flush()
        clock.set(end)
        await test.engine.flush(background: true)
        await test.engine.flush(background: true)
        let requests = await test.transport.requests
        try #require(requests.count == 2)
        try Self.expectFixture(requests[1].body, named: "session-basic", normalizeSDK: true)
    }

    @Test func sessionSummaryCapsViewsAndDeduplicatesAndCapsFeatures() throws {
        let start = Date(timeIntervalSince1970: 1_764_145_200)
        var summary = SessionSummary(start: start)
        for _ in 0..<30 { summary.record(WireEvent(type: "view", ts: 0, name: "home")) }
        for index in 0..<22 {
            let event = WireEvent(type: "feature", ts: 0, name: "feature_\(index)")
            summary.record(event)
            summary.record(event)
        }
        let session = try #require(summary.event(endingAt: start.addingTimeInterval(1_800)))
        #expect(session.durationBucket == "30m+")
        #expect(session.viewsBucket == "21+")
        #expect(session.features == (0..<20).map { "feature_\($0)" })
        #expect(session.ts == 1_764_147_000)
    }

    @Test func invalidTypedEventsAndConfigurationAreNeverSent() async throws {
        let test = TestEngine(configure: false)
        var invalid = Options()
        invalid.batchSize = 0
        test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: invalid)
        test.track("unconfigured")
        var cohort = Options()
        cohort.privacyMode = .cohort
        test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: cohort)
        test.track("unconfigured")
        test.engine.configure(appID: TestEngine.appID + "\n", ingestKey: TestEngine.ingestKey, options: Options())
        test.track("unconfigured")
        test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: Options())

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

    private static func expectFixture(_ actual: Data, named name: String, normalizeSDK: Bool = false) throws {
        let raw = String(decoding: actual, as: UTF8.self)
        #expect(BatchValidator.validateBatch(rawJSON: raw).isEmpty)
        let decoded = try JSONDecoder().decode([String: JSONValue].self, from: actual)
        var expected = try JSONDecoder().decode([String: JSONValue].self, from: fixture("valid/" + name + ".json"))
        if normalizeSDK {
            expected["sdk"] = .object(["name": .string(SDKInfo.swift.name), "version": .string(SDKInfo.swift.version)])
        }
        #expect(decoded == expected)
    }
}

private final class TestDate: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) { self.date = date }
    var now: Date { lock.withLock { date } }
    func set(_ date: Date) { lock.withLock { self.date = date } }
}
