import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct ConformanceDriverTests {
    private struct Fixture: Decodable {
        let version: Int
        let scenarios: [Scenario]
    }

    private struct Scenario: Decodable {
        struct Input: Decodable {
            let events: Int?
            let batchSize: Int?
        }

        struct Response: Decodable {
            let status: Int?
            let headers: [String: String]?
            let timeout: Bool?
            let timeoutMs: Int?
        }

        let id: String
        let description: String
        let input: Input?
        let responses: [Response]?
        let expectedAttempts: Int?
        let expectedBatchSizes: [Int]?
        let expectedRetryAfterMs: Int?
        let expectedPrivacyMode: String?
        let forbidCohortHash: Bool?
        let expectedMethod: String?
    }

    private struct ConformanceViolation: Error, Equatable {
        let message: String
    }

    private static let fixtureURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Tests/ConformanceFixtures/scenarios.json")

    private static func fixture() throws -> Fixture {
        try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: fixtureURL))
    }

    private static func scenario(_ id: String) throws -> Scenario {
        guard let scenario = try fixture().scenarios.first(where: { $0.id == id }) else {
            throw ConformanceViolation(message: "Unknown shared scenario: \(id)")
        }
        return scenario
    }

    private static func mockSteps(_ scenario: Scenario) -> [MockTransport.Step] {
        (scenario.responses ?? []).map { response in
            if response.timeout == true {
                return .timeout(response.timeoutMs ?? 50)
            }
            let retryAfterHeader = response.headers?
                .first(where: { $0.key.lowercased() == "retry-after" }).map(\.value)
            let retryAfter = retryAfterHeader.flatMap(Double.init)
            return .response(TransportResponse(statusCode: response.status ?? 202, retryAfterSeconds: retryAfter))
        }
    }

    private static func engine(_ scenario: Scenario, batchSize: Int? = nil) -> TestEngine {
        var options = Options()
        options.endpoint = URL(string: "https://ingest.example.test/v1/ingest")
        return TestEngine(
            batchSize: batchSize ?? scenario.input?.batchSize ?? 25,
            options: options,
            script: mockSteps(scenario),
            sessionsEnabled: false
        )
    }

    private static func assertConformant(_ requests: [TransportRequest]) throws {
        for request in requests {
            guard request.url.absoluteString == "https://ingest.example.test/v1/ingest",
                  request.url.query == nil
            else {
                throw ConformanceViolation(message: "SDK request must not put credentials in the URL")
            }
            guard request.headers["Content-Type"] == "application/json",
                  request.headers["Authorization"] == "Bearer " + TestEngine.ingestKey,
                  let idempotencyKey = request.headers["Idempotency-Key"],
                  UUID(uuidString: idempotencyKey) != nil
            else {
                throw ConformanceViolation(message: "SDK request is missing authentication or idempotency metadata")
            }

            let raw = request.utf8String
            guard BatchValidator.validateBatch(rawJSON: raw).isEmpty,
                  let data = raw.data(using: .utf8),
                  let payload = try? JSONDecoder().decode([String: JSONValue].self, from: data)
            else {
                throw ConformanceViolation(message: "SDK request does not match batch.v1")
            }
            guard payload["privacyMode"] == .string("zero_id") else {
                throw ConformanceViolation(message: "Zero-ID SDK must not switch privacy modes")
            }
            if case .array(let events) = payload["events"],
               events.contains(where: { event in
                   if case .object(let fields) = event { return fields["cohortHash"] != nil }
                   return false
               }) {
                throw ConformanceViolation(message: "Zero-ID SDK request contains a cohort identifier")
            }
        }
    }

    private func recordEvents(_ count: Int, on engine: Engine) {
        for index in 0..<count {
            engine.track(.view, "event_\(index)", ts: nil, params: nil)
        }
    }

    private func finishRetries(_ test: TestEngine, attempts: Int) async throws {
        let flush = Task { await test.engine.flush() }
        for _ in 1..<attempts {
            try #require(await eventually { await test.timers.has(.retry) })
            _ = await test.timers.fire(.retry)
        }
        await flush.value
    }

    @Test func fixtureContainsEverySharedScenario() throws {
        let fixture = try Self.fixture()
        #expect(fixture.version == 1)
        #expect(fixture.scenarios.map(\.id) == [
            "batching", "retry-429", "retry-5xx", "retry-timeout",
            "retry-limit", "opt-out", "privacy-mode", "payload-validity",
        ])
    }

    @Test func batchesAccordingToTheSharedScenario() async throws {
        let scenario = try Self.scenario("batching")
        let test = Self.engine(scenario)
        recordEvents(scenario.input?.events ?? 0, on: test.engine)
        await test.engine.flush()

        let requests = await test.transport.requests
        try Self.assertConformant(requests)
        let sizes = try requests.map { request -> Int in
            guard case .array(let events)? = try JSONDecoder().decode(
                [String: JSONValue].self, from: request.body
            )["events"] else { throw ConformanceViolation(message: "Missing event array") }
            return events.count
        }
        #expect(sizes == (scenario.expectedBatchSizes ?? []))
    }

    @Test func rateLimitHonorsRetryAfterAndReusesRequestIdentity() async throws {
        let scenario = try Self.scenario("retry-429")
        let test = Self.engine(scenario)
        test.track("rate_limited")
        try await finishRetries(test, attempts: scenario.expectedAttempts ?? 2)

        let requests = await test.transport.requests
        try Self.assertConformant(requests)
        #expect(requests.count == scenario.expectedAttempts)
        #expect(requests.map(\.body).allSatisfy { $0 == requests.first?.body })
        #expect(requests.compactMap { $0.headers["Idempotency-Key"] }.uniqued().count == 1)
        #expect(await test.timers.firedRetryDelays.first == Double(scenario.expectedRetryAfterMs ?? 0) / 1000)
    }

    @Test(arguments: ["retry-5xx", "retry-timeout"])
    func transientFailuresRetryTheSameBatch(scenarioID: String) async throws {
        let scenario = try Self.scenario(scenarioID)
        let test = Self.engine(scenario)
        test.track("retry_me")
        try await finishRetries(test, attempts: scenario.expectedAttempts ?? 2)

        let requests = await test.transport.requests
        try Self.assertConformant(requests)
        #expect(requests.count == scenario.expectedAttempts)
        #expect(requests.map(\.body).allSatisfy { $0 == requests.first?.body })
        #expect(requests.compactMap { $0.headers["Idempotency-Key"] }.uniqued().count == 1)
    }

    @Test func transientFailuresStopAfterTheSharedAttemptLimit() async throws {
        let scenario = try Self.scenario("retry-limit")
        let test = Self.engine(scenario)
        test.track("drop_after_limit")
        try await finishRetries(test, attempts: scenario.expectedAttempts ?? 5)

        let requests = await test.transport.requests
        try Self.assertConformant(requests)
        #expect(requests.count == scenario.expectedAttempts)
        #expect(requests.compactMap { $0.headers["Idempotency-Key"] }.uniqued().count == 1)
    }

    @Test func optOutDropsBufferedAndSubsequentEvents() async throws {
        let scenario = try Self.scenario("opt-out")
        let test = Self.engine(scenario)
        test.track("before_opt_out")
        await test.engine.optOut()
        test.track("after_opt_out")
        await test.engine.flush()
        #expect(await test.transport.requests.count == scenario.expectedAttempts)
    }

    @Test func privacyModeStaysZeroIDWithoutCohortHashes() async throws {
        let scenario = try Self.scenario("privacy-mode")
        let test = Self.engine(scenario)
        test.track("zero_id_only")
        await test.engine.flush()

        let requests = await test.transport.requests
        try Self.assertConformant(requests)
        let payload = try JSONDecoder().decode(
            [String: JSONValue].self, from: try #require(requests.first).body
        )
        #expect(payload["privacyMode"] == .string(scenario.expectedPrivacyMode ?? ""))
        if scenario.forbidCohortHash == true,
           case .array(let events)? = payload["events"] {
            #expect(events.allSatisfy { event in
                if case .object(let fields) = event { return fields["cohortHash"] == nil }
                return false
            })
        }
    }

    @Test func plantedPrivacyProtocolViolationFailsConformance() async throws {
        let scenario = try Self.scenario("privacy-mode")
        let test = Self.engine(scenario)
        test.track("valid")
        await test.engine.flush()
        let request = try #require(await test.transport.requests.first)
        var payload = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        payload["privacyMode"] = "cohort"
        var events = try #require(payload["events"] as? [[String: Any]])
        var event = try #require(events.first)
        event["cohortHash"] = String(repeating: "a", count: 64)
        event["sessionSeq"] = 1
        events[0] = event
        payload["events"] = events
        let invalidBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let invalidRequest = TransportRequest(url: request.url, headers: request.headers, body: invalidBody)

        let error = #expect(throws: ConformanceViolation.self) {
            try Self.assertConformant([invalidRequest])
        }
        #expect(error?.message == "Zero-ID SDK must not switch privacy modes")
    }

    @Test func payloadUsesTheSharedHTTPMethodAndValidBatchSchema() async throws {
        let scenario = try Self.scenario("payload-validity")
        let test = Self.engine(scenario)
        test.track("valid_payload")
        await test.engine.flush()

        let requests = await test.transport.requests
        try Self.assertConformant(requests)
        #expect(requests.count == 1)
        #expect(URLSessionTransport.urlRequest(try #require(requests.first)).httpMethod == scenario.expectedMethod)
    }
}

private extension Array where Element == String {
    func uniqued() -> [String] { Array(Set(self)) }
}
