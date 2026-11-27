import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct EngineTests {
    @Test func batchesByCountAndExplicitFlush() async throws {
        let test = TestEngine(batchSize: 3)
        test.track("first")
        test.track("second")
        test.track("third")
        try #require(await eventually { await test.transport.requests.count == 1 })
        test.track("fourth")
        await test.engine.flush()
        await test.engine.flush()
        let requests = await test.transport.requests
        #expect(requests.count == 2)
        #expect(try events(in: [requests[0]]).compactMap { $0["name"] } == [.string("first"), .string("second"), .string("third")])
        #expect(try events(in: [requests[1]]).first?["name"] == .string("fourth"))
        #expect(requests[0].url.absoluteString == "https://ingest.periscopiq.com/v1/ingest")
        let request = URLSessionTransport.urlRequest(requests[0])
        #expect(request.httpMethod == "POST")
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + TestEngine.ingestKey)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func intervalRepeatsEvenWithNoWork() async throws {
        let test = TestEngine()
        for name in ["first", "second"] {
            try #require(await eventually { await test.timers.has(.interval) })
            #expect(await test.timers.fire(.interval) == 30)
            try #require(await eventually { await test.timers.has(.interval) })
            test.track(name)
            // Submitting the background-independent timer after the input has
            // reached the pipeline is observable through the next interval.
            let received = name == "first" ? 1 : 2
            let sent = await eventually {
                let count = await test.transport.requests.count
                if count < received { _ = await test.timers.fire(.interval) }
                return count == received
            }
            try #require(sent)
        }
        #expect(try events(in: await test.transport.requests).map { $0["name"] } == [.string("first"), .string("second")])
    }

    @Test func backgroundFlushSendsPartialBatch() async throws {
        let test = TestEngine()
        test.track("exit")
        await test.engine.flush(background: true)
        #expect(try events(in: await test.transport.requests).first?["name"] == .string("exit"))
    }

    @Test func backgroundDeadlineCancelsSendAndDropsPendingEvents() async throws {
        let test = TestEngine(batchSize: 1, script: [.blocked])
        test.track("active")
        test.track("waiting")
        let flush = Task { await test.engine.flush(background: true) }
        try #require(await eventually { await test.timers.has(.background) })
        try #require(await eventually { await test.transport.requests.count == 1 })
        #expect(await test.timers.fire(.background) == 10)
        await flush.value
        try #require(await eventually { await test.transport.cancellations == 1 })
        await test.engine.flush()
        #expect(await test.transport.requests.count == 1)
    }

    @Test func retriesNetworkAndServerErrorsWithJitterAndStopsAtFive() async throws {
        let test = TestEngine(batchSize: 1, script: [
            .networkError, .response(.init(statusCode: 503)), .networkError,
            .response(.init(statusCode: 500)), .response(.init(statusCode: 503))
        ])
        test.track("retried")
        for delay in [0.25, 0.5, 1, 2] {
            try #require(await eventually { await test.timers.has(.retry) })
            #expect(await test.timers.fire(.retry) == delay)
        }
        await test.engine.flush()
        let requests = await test.transport.requests
        #expect(requests.count == 5)
        #expect(Set(requests.map(\.body)).count == 1)
    }

    @Test func rateLimitPausesAllBatchesAndConsumesAttempts() async throws {
        let test = TestEngine(batchSize: 1, script:
            [.response(.init(statusCode: 429, retryAfterSeconds: 17))]
            + Array(repeating: .response(.init(statusCode: 429)), count: 4)
        )
        test.track("limited")
        test.track("next")
        for (index, delay) in [17.0, 1, 2, 4, 8].enumerated() {
            try #require(await eventually { await test.timers.has(.retry) })
            #expect(await test.transport.requests.count == index + 1)
            #expect(await test.timers.fire(.retry) == delay)
        }
        await test.engine.flush()
        #expect(try events(in: await test.transport.requests).map { $0["name"] }
            == Array(repeating: .string("limited"), count: 5) + [.string("next")])
    }

    @Test func rateLimitSurvivesEvictionOfTheRetriedBatch() async throws {
        let test = TestEngine(batchSize: 1, script: [.response(.init(statusCode: 429, retryAfterSeconds: 60))])
        test.track("limited")
        try #require(await eventually { await test.timers.has(.retry) })
        for index in 0..<10 { test.track("event_\(index)") }
        try #require(await eventually { test.diagnostics.all.contains("Oldest unsent batch dropped.") })
        #expect(await test.transport.requests.count == 1)

        #expect(await test.timers.fire(.retry) == 60)
        await test.engine.flush()
        #expect(try events(in: await test.transport.requests).map { $0["name"] }
            == [.string("limited")] + (0..<10).map { .string("event_\($0)") })
    }

    @Test func parsesRetryAfterSecondsAndHTTPDates() {
        let date = Date(timeIntervalSince1970: 1_445_412_400)
        #expect(URLSessionTransport.parseRetryAfter(" 30 ", now: date) == 30)
        for value in ["Wed, 21 Oct 2015 07:28:00 GMT", "Wednesday, 21-Oct-15 07:28:00 GMT", "Wed Oct 21 07:28:00 2015"] {
            #expect(URLSessionTransport.parseRetryAfter(value, now: date) == 80)
        }
        #expect(URLSessionTransport.parseRetryAfter("Wed, 21 Oct 2015 07:28:00 GMT", now: date.addingTimeInterval(100)) == 0)
        for value in ["-1", "0.5", "nan", "inf", "garbage", ""] {
            #expect(URLSessionTransport.parseRetryAfter(value, now: date) == nil)
        }
    }

    @Test func dropsOldestUnsentBatchesWhileTransportIsStalled() async throws {
        let test = TestEngine(batchSize: 1, script: [.blocked])
        test.track("in_flight")
        try #require(await eventually { await test.transport.requests.count == 1 })
        for index in 0..<12 { test.track("event_\(index)") }
        // This also establishes that the last command has reached the actor
        // before releasing the stalled request.
        try #require(await eventually {
            test.diagnostics.all.filter { $0 == "Oldest unsent batch dropped." }.count == 2
        })
        await test.transport.release()
        await test.engine.flush()
        #expect(try events(in: await test.transport.requests).map { $0["name"] }
            == [.string("in_flight")] + (2..<12).map { .string("event_\($0)") })
    }

    @Test func optOutCancelsInFlightAndDiscardsQueuedEvents() async throws {
        let test = TestEngine(batchSize: 1, script: [.blocked])
        test.track("active")
        try #require(await eventually { await test.transport.requests.count == 1 })
        test.track("pending")
        test.engine.optOut()
        test.track("opted_out")
        await test.engine.flush()
        try #require(await eventually { await test.transport.cancellations == 1 })
        test.engine.optIn()
        test.track("resumed")
        await test.engine.flush()
        #expect(try events(in: await test.transport.requests).map { $0["name"] } == [.string("active"), .string("resumed")])
    }

    @Test func badRequestDropsAndUnauthorizedPermanentlyStopsThisInstance() async throws {
        let test = TestEngine(batchSize: 1, script: [
            .response(.init(statusCode: 400)), .response(.init(statusCode: 401))
        ])
        test.track("bad")
        test.track("unauthorized")
        test.track("waiting")
        await test.engine.flush()
        test.engine.optIn()
        test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: Options())
        test.track("later")
        await test.engine.flush()
        #expect(try events(in: await test.transport.requests).map { $0["name"] } == [.string("bad"), .string("unauthorized")])
    }

    @Test func tooLargeDropsRejectedBatchAndShrinksUntilMinimum() async throws {
        let test = TestEngine(batchSize: 4, script: Array(repeating: .response(.init(statusCode: 413)), count: 3))
        for size in [4, 2, 1] {
            for index in 0..<size { test.track("event_\(index)") }
            await test.engine.flush()
        }
        test.track("stopped")
        await test.engine.flush()
        let requests = await test.transport.requests
        #expect(try requests.map { try events(in: [$0]).count } == [4, 2, 1])
    }

    @Test func publicAPIIsSafeBeforeConfigure() async throws {
        let test = TestEngine(configure: false)
        test.track("early")
        test.engine.optOut()
        await test.engine.flush()
        #expect(test.diagnostics.all == ["Event dropped before configuration."])
        #expect(await test.transport.requests.isEmpty)

        #expect(PlatformContext.isTestHarness)
        await Task.detached {
            PeriscopIQ.view("early")
            PeriscopIQ.feature("early")
            PeriscopIQ.event("early")
            PeriscopIQ.value("early", 42)
            PeriscopIQ.optOut()
            await PeriscopIQ.flush()
            PeriscopIQ.optIn()
            PeriscopIQ.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey)
            PeriscopIQ.event("configured")
            await PeriscopIQ.flush()
        }.value
    }

    @Test func concurrentCallsAreSafeAndKeepEveryEventWithinCapacity() async throws {
        let test = TestEngine(batchSize: 20)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<96 {
                group.addTask { test.track("event_\(index)") }
            }
        }
        await test.engine.flush()
        let requests = await test.transport.requests
        #expect(try requests.map { try events(in: [$0]).count } == [20, 20, 20, 20, 16])
        let names = try events(in: requests).compactMap { $0["name"] }
        for index in 0..<96 { #expect(names.contains(.string("event_\(index)"))) }
    }

    @Test(arguments: [0, 2])
    func debugAndTestHarnessCaptureWithoutSending(mode: Int) async {
        var options = Options()
        options.debug = mode == 0
        let test = TestEngine(batchSize: 1, options: options, testHarness: mode == 2)
        test.track("sensitive_event")
        test.track("INVALID")
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(test.diagnostics.all == ["Event captured locally.", "Event dropped (E_NAME_GRAMMAR)."])
    }

    @Test func debugEnvironmentSendsTaggedDebugTraffic() async throws {
        var options = Options()
        options.environment = .debug
        let test = TestEngine(batchSize: 1, options: options)
        test.track("sensitive_event")
        await test.engine.flush()
        let requests = await test.transport.requests
        try #require(requests.count == 1)
        let envelope = try JSONDecoder().decode([String: JSONValue].self, from: requests[0].body)
        #expect(envelope["env"] == .string("debug"))
        #expect(try events(in: requests).first?["name"] == .string("sensitive_event"))
    }

    @Test func byteLimitSplitsBatchesEvenBelowCountLimit() async throws {
        let test = TestEngine(batchSize: 100)
        let params = Dictionary(uniqueKeysWithValues: (0..<10).map {
            ("param_\($0)", ParamValue.string(String(repeating: "🧪", count: 50)))
        })
        for index in 0..<60 { test.track("event_\(index)", params: params) }
        await test.engine.flush()
        let requests = await test.transport.requests
        #expect(requests.count > 1)
        #expect(try events(in: requests).count == 60)
        for request in requests {
            #expect(request.body.count <= 64 * 1024)
            #expect(BatchValidator.validateBatch(rawJSON: String(decoding: request.body, as: UTF8.self)).isEmpty)
        }
    }
}
