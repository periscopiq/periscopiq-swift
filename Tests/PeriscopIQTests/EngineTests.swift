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
        test.engine.background()
        await test.engine.flush(background: true)
        #expect(try events(in: await test.transport.requests).first?["name"] == .string("exit"))
    }

    @Test func backgroundDeadlineCancelsSendAndDropsPendingEvents() async throws {
        let test = TestEngine(batchSize: 1, script: [.blocked])
        test.track("active")
        test.track("waiting")
        test.engine.background()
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

    @Test func independentFlushesGetDistinctIdempotencyKeys() async throws {
        let test = TestEngine(batchSize: 1)
        test.track("same")
        test.track("same")
        try #require(await eventually { await test.transport.requests.count == 2 })
        let requests = await test.transport.requests
        let keys = requests.compactMap { $0.headers["Idempotency-Key"] }
        #expect(keys.count == 2)
        #expect(keys[0] != keys[1])
        let request = URLSessionTransport.urlRequest(requests[0])
        #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == keys[0])
    }

    @Test func retriesRequestTimeout() async throws {
        let test = TestEngine(batchSize: 1, script: [.response(.init(statusCode: 408))])
        test.track("timeout")
        try #require(await eventually { await test.timers.has(.retry) })
        #expect(await test.timers.fire(.retry) == 0.25)
        await test.engine.flush()
        #expect(await test.transport.requests.count == 2)
        #expect(Set(await test.transport.requests.map(\.body)).count == 1)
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
        #expect(URLSessionTransport.parseRetryAfter("999999999999999999999999999999", now: date)
            == URLSessionTransport.maxRetryAfterSeconds)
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
        await test.engine.optOut()
        test.track("opted_out")
        await test.engine.flush()
        try #require(await eventually { await test.transport.cancellations == 1 })
        await test.engine.optIn()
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
        await test.engine.optIn()
        test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: Options())
        test.track("later")
        await test.engine.flush()
        #expect(try events(in: await test.transport.requests).map { $0["name"] } == [.string("bad"), .string("unauthorized")])
    }

    @Test func oversizedBatchesAreSplitAndOnlyUnsendableEventsAreDropped() async throws {
        let test = TestEngine(batchSize: 4, script: Array(repeating: .response(.init(statusCode: 413)), count: 3))
        for index in 0..<4 { test.track("event_\(index)") }
        await test.engine.flush()
        test.track("after_413")
        await test.engine.flush()
        let requests = await test.transport.requests
        #expect(try requests.map { try events(in: [$0]).count } == [4, 2, 1, 1, 1, 1, 1])
        let keys = requests.compactMap { $0.headers["Idempotency-Key"] }
        #expect(keys.count == requests.count)
        let bodiesByKey = Dictionary(grouping: requests, by: { $0.headers["Idempotency-Key"] ?? "" })
            .mapValues { Set($0.map(\.body)) }
        #expect(bodiesByKey.values.allSatisfy { $0.count == 1 })
        let batches = try requests.map { request in
            try events(in: [request]).compactMap { $0["name"] }
        }
        #expect(batches == [
            [.string("event_0"), .string("event_1"), .string("event_2"), .string("event_3")],
            [.string("event_0"), .string("event_1")],
            [.string("event_0")],
            [.string("event_1")],
            [.string("event_2")],
            [.string("event_3")],
            [.string("after_413")]
        ])
    }

    @Test func publicAPIIsSafeBeforeConfigure() async throws {
        let test = TestEngine(configure: false)
        test.track("early")
        await test.engine.optOut()
        await test.engine.flush()
        #expect(test.diagnostics.all == ["Event dropped before configuration."])
        #expect(await test.transport.requests.isEmpty)

        #expect(PlatformContext.isTestHarness)
        await Task.detached {
            PeriscopIQ.view("early")
            PeriscopIQ.feature("early")
            PeriscopIQ.event("early")
            PeriscopIQ.value("early", 42)
            await PeriscopIQ.optOut()
            await PeriscopIQ.flush()
            await PeriscopIQ.optIn()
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

    @Test func debugEnvironmentSendsWithTestMarker() async throws {
        var options = Options()
        options.environment = .debug
        let test = TestEngine(batchSize: 1, options: options)
        test.track("sensitive_event")
        await test.engine.flush()
        let requests = await test.transport.requests
        try #require(requests.count == 1)
        let envelope = try JSONDecoder().decode([String: JSONValue].self, from: requests[0].body)
        #expect(envelope["env"] == .string("debug"))
        #expect(envelope["test"] == .bool(true))
    }

    @Test func backgroundDeadlineEvictsOnlyItsOwnBatchBoundary() async throws {
        // A background flush deadline must drop only the batches its flush covered —
        // later foreground events and the new session survive the expiration.
        let test = TestEngine(batchSize: 1, script: [.blocked])
        test.track("active")
        try #require(await eventually { await test.transport.requests.count == 1 })
        test.engine.background()
        let flush = Task { await test.engine.flush(background: true) }
        try #require(await eventually { await test.timers.has(.background) })
        // A quick foreground return while the old flush is still pending.
        test.engine.foreground()
        test.track("new_event")
        // Fire the deadline: the covered batches (in-flight + session event) are evicted.
        #expect(await test.timers.fire(.background) == 10)
        await flush.value
        await test.engine.flush()
        let requests = await test.transport.requests
        let names = try events(in: Array(requests.dropFirst())).map { $0["name"] }
        #expect(names == [.string("new_event")])
        // The in-flight covered batch was cancelled, not resent.
        #expect(requests.count == 2)
    }

    @Test func activityTimestampsAreStampedAtIngressNotProcessingTime() async throws {
        // The pipeline is blocked inside configure; the track command waits in the
        // mailbox. The wire timestamp must come from ingress, not processing time.
        let gate = ContextGate()
        let clock = TestDate(Date(timeIntervalSince1970: 1_764_145_123))
        let test = TestEngine(contextOverride: { await gate.wait() }, now: { clock.now })
        try #require(await eventually { gate.isWaiting })
        // The track is submitted while the pipeline is blocked, then the wall clock
        // advances; the ingress timestamp must freeze at the submit time.
        test.track("early")
        clock.set(Date(timeIntervalSince1970: 1_764_145_999))
        gate.release(TestEngine.context)
        await test.engine.flush()
        let tracked = try events(in: await test.transport.requests)
        // 1_764_145_123 quantized to the minute: 1_764_145_080.
        #expect(tracked.first?["ts"] == JSONValue.integer(1_764_145_080))
    }

    @Test func inactivityExpiryIsSerializedWithPendingCommands() async throws {
        // Activity submitted before the inactivity cutoff must not lose its session
        // to a serialized expiry command.
        let store = BlockingOptOutStore()
        let test = TestEngine(optOutStore: store)
        test.engine.foreground()
        test.track("warmup")
        try #require(await eventually { await test.timers.has(.inactivity) })
        // Block the pipeline inside the opt-in save so the commands pile up behind it.
        let optInTask = Task { await test.engine.optIn() }
        try #require(await eventually { await store.isBlocked })
        test.track("recent")
        #expect(await test.timers.fire(.inactivity) == 300)
        // The stale expiry command is now queued behind the recent track command.
        store.release()
        await optInTask.value
        await test.engine.flush()
        var requests = await test.transport.requests
        let names = try events(in: requests).map { $0["name"] }
        #expect(names == [.string("warmup"), .string("recent")])
        // The session survived the stale expiry — no session event yet.
        #expect(try events(in: requests).compactMap { $0["type"] }.allSatisfy { $0 != .string("session") })
        // A background ends the session and emits exactly one session event.
        test.engine.background()
        await test.engine.flush(background: true)
        requests = await test.transport.requests
        let sessionEvents = try events(in: requests).filter { $0["type"] == .string("session") }
        #expect(sessionEvents.count == 1)
        // The session contains the two warmup/recent events (0 views, 0 features).
        let session = try #require(sessionEvents.first)
        #expect(session["durationBucket"] == .string("lt10s"))
        #expect(session["viewsBucket"] == .string("0"))
        #expect(session["features"] == nil)
    }

    @Test func invalidCallsDoNotConsumeTrackingCapacity() async throws {
        // Malformed calls are diagnostics, not tracking events — they must not
        // consume the mailbox's 1,000-command tracking budget.
        let gate = ContextGate()
        let test = TestEngine(batchSize: 100, contextOverride: { await gate.wait() })
        try #require(await eventually { gate.isWaiting })
        test.track("valid_0")
        for index in 1..<1_000 { test.track("valid_to_\(index)") }
        for index in 0..<1_100 { test.track("INVALID_\(index)") }
        gate.release(TestEngine.context)
        await test.engine.flush()
        let tracked = try events(in: await test.transport.requests)
        // Every valid event made it through; the invalid calls produced only diagnostics.
        #expect(tracked.count == 1_000)
        #expect(tracked.contains(where: { $0["name"] == .string("valid_0") }))
        #expect(test.diagnostics.all.filter { $0 == "Event dropped (E_NAME_GRAMMAR)." }.count == 1_100)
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
