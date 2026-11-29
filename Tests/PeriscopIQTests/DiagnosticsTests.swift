import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct DiagnosticsTests {
    @Test func diagnosticsAreOffByDefault() async {
        let test = TestEngine()
        #expect(test.engine.measure(operation: "db.fetch") { 7 } == 7)
        test.engine.recordError(NSError(domain: "com.example", code: 7))
        test.engine.recordLaunchTimeIfEnabled()
        test.engine.recordHang(milliseconds: 2_000, source: .timer)
        test.engine.recordHang(milliseconds: 2_000, source: .metricKit)
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
    }

    @Test func measuredOperationEmitsOnlyItsFixedDurationBucket() async throws {
        var options = Options()
        options.diagnostics = DiagnosticsOptions(durations: true)
        let test = TestEngine(options: options)
        let result = test.engine.measure(operation: "database.fetch") { 42 }
        #expect(result == 42)
        await test.engine.flush()

        let emitted = try #require(events(in: await test.transport.requests).first)
        #expect(emitted["type"] == .string("value"))
        #expect(emitted["name"] == .string("database.fetch"))
        #expect(emitted["durationBucket"].flatMap { value -> String? in
            if case .string(let bucket) = value { return bucket }
            return nil
        }.map(BatchValidator.durationHistogramBuckets.contains) == true)
        #expect(emitted["value"] == nil)
        #expect(emitted["unit"] == nil)
        #expect(emitted["params"] == nil)
    }

    @Test func errorEventsExcludeMessagesPathsAndUserInfo() async throws {
        var options = Options()
        options.diagnostics = DiagnosticsOptions(errors: true)
        let test = TestEngine(options: options)
        let error = NSError(
            domain: "com.example.storage",
            code: 17,
            userInfo: [
                NSLocalizedDescriptionKey: "Sensitive account text at /Users/alice/private.txt",
                NSFilePathErrorKey: "/Users/alice/private.txt",
                "private_context": "do not send"
            ]
        )
        test.engine.recordError(error)
        await test.engine.flush()

        let emitted = try #require(events(in: await test.transport.requests).first)
        #expect(Set(emitted.keys) == Set(["type", "domain", "name", "code", "ts"]))
        #expect(emitted["type"] == .string("error"))
        #expect(emitted["domain"] == .string("com.example.storage"))
        #expect(emitted["name"] == .string("nserror"))
        #expect(emitted["code"] == .string("n17"))
        let raw = String(decoding: await test.transport.requests[0].body, as: UTF8.self)
        #expect(!raw.contains("Sensitive account text"))
        #expect(!raw.contains("/Users/alice"))
        #expect(!raw.contains("private_context"))
        #expect(!raw.contains("do not send"))
    }

    @Test func identifierLikeErrorTokensAreDropped() {
        #expect(RedactedError.make(from: NSError(domain: "com.example", code: 123_456_789)) == nil)
        #expect(RedactedError.make(from: NSError(domain: "host.10.0.0.1", code: 1)) == nil)
        #expect(RedactedError.make(from: NSError(domain: "com.example", code: 12_345)) != nil)
    }

    @Test func launchAndHangEventsUseNonReservedNames() async throws {
        var options = Options()
        options.diagnostics = DiagnosticsOptions(launchTime: true, mainThreadHangs: true)
        let test = TestEngine(options: options)
        test.engine.recordLaunchTimeIfEnabled()
        test.engine.recordHang(milliseconds: 1_500, source: .timer)
        await test.engine.flush()

        let emitted = try events(in: await test.transport.requests)
        let expectedNames: [JSONValue] = HangSource.timerAvailable
            ? [.string("perf.launch_time"), .string("perf.hang")] : [.string("perf.launch_time")]
        #expect(emitted.map { $0["name"] } == expectedNames)
        #expect(emitted.allSatisfy { $0["type"] == .string("value") })
        #expect(emitted.allSatisfy { $0["durationBucket"] != nil && $0["value"] == nil && $0["unit"] == nil })
        if HangSource.timerAvailable { #expect(emitted[1]["durationBucket"] == .string("1024_2048ms")) }
    }

    @Test func everyEmittableDiagnosticMatchesServerSchemaRules() async throws {
        var options = Options()
        options.diagnostics = DiagnosticsOptions(
            launchTime: true, mainThreadHangs: true, metricKit: true, durations: true, errors: true
        )
        let test = TestEngine(options: options)
        test.engine.recordLaunchTimeIfEnabled()
        for milliseconds in [0.5, 300, 1_500, 40_000] {
            test.engine.recordHang(milliseconds: milliseconds, source: .timer)
        }
        _ = test.engine.measure(operation: "database.fetch") { 1 }
        test.engine.recordError(NSError(domain: "com.example.storage", code: 17))
        await test.engine.flush()

        let emitted = try events(in: await test.transport.requests)
        #expect(emitted.count == 3 + (HangSource.timerAvailable ? 4 : 0))
        for event in emitted {
            #expect(ServerSchemaFixture.violations(event).isEmpty, "\(event)")
        }
        // The fixture must keep rejecting what the real server rejects.
        let rejected: [String: JSONValue] = [
            "type": .string("value"), "name": .string("app.hang"), "ts": .integer(60),
            "durationBucket": .string("1_2ms")
        ]
        #expect(ServerSchemaFixture.violations(rejected) == ["E_RESERVED_NAME"])
    }

    @Test func appNamespaceDiagnosticsAreRejectedLikeTheServer() async {
        var options = Options()
        options.diagnostics = DiagnosticsOptions(durations: true)
        let test = TestEngine(options: options)
        _ = test.engine.measure(operation: "app.hang") { 1 }
        _ = test.engine.measure(operation: "app.launch_time") { 1 }
        await test.engine.flush()
        #expect(await test.transport.requests.isEmpty)
        #expect(BatchValidator.diagnosticDurationValidationCode(name: "app.hang", ts: 60, bucket: "1_2ms") == "E_RESERVED_NAME")
    }

    @Test func onlyOneHangSourceIsAcceptedWhenBothAreEnabled() async throws {
        var options = Options()
        options.diagnostics = DiagnosticsOptions(mainThreadHangs: true, metricKit: true)
        let test = TestEngine(options: options)
        test.engine.recordHang(milliseconds: 1_500, source: .timer)
        test.engine.recordHang(milliseconds: 1_500, source: .metricKit)
        await test.engine.flush()
        let emitted = try events(in: await test.transport.requests)
        #expect(emitted.count == (HangSource.timerAvailable ? 1 : 0))

        let both = DiagnosticsOptions(mainThreadHangs: true, metricKit: true)
        #expect(HangSource.resolve(both, timerAvailable: true, metricKitAvailable: true) == .timer)
        #expect(HangSource.resolve(both, timerAvailable: false, metricKitAvailable: true) == .metricKit)
        #expect(HangSource.resolve(both, timerAvailable: false, metricKitAvailable: false) == nil)
        #expect(HangSource.resolve(DiagnosticsOptions(), timerAvailable: true, metricKitAvailable: true) == nil)
    }

    @Test func hangGapSubtractsIntervalAndAppliesThreshold() {
        var tracker = HangGapTracker()
        #expect(tracker.tick(at: 0) == nil)
        #expect(tracker.tick(at: 500) == nil)
        #expect(tracker.tick(at: 1_000 + 249) == nil)
        #expect(tracker.tick(at: 1_249 + 500 + 250) == 250)
        #expect(tracker.tick(at: 1_999 + 500 + 1_500) == 1_500)
    }

    @Test func hangGapIgnoresBackgroundedPeriods() {
        var tracker = HangGapTracker()
        tracker.reset(at: 0)
        tracker.pause()
        #expect(tracker.tick(at: 3_600_000) == nil)
        tracker.reset(at: 3_600_100)
        #expect(tracker.tick(at: 3_600_600) == nil)
    }

    @Test func metricKitPayloadsFromOtherBuildsAreDropped() {
        #expect(MetricKitPayloadFilter.accepts(payloadBuild: "42", currentBuild: "42"))
        #expect(!MetricKitPayloadFilter.accepts(payloadBuild: "41", currentBuild: "42"))
        #expect(!MetricKitPayloadFilter.accepts(payloadBuild: nil, currentBuild: "42"))
        #expect(!MetricKitPayloadFilter.accepts(payloadBuild: "42", currentBuild: nil))
    }

    @Test func launchRulesSkipActiveBackgroundAndPrewarmedLaunches() async throws {
        #expect(LaunchPolicy.shouldRecord(activeAtConfigure: false, backgroundLaunch: false, prewarmed: false))
        #expect(!LaunchPolicy.shouldRecord(activeAtConfigure: true, backgroundLaunch: false, prewarmed: false))
        #expect(!LaunchPolicy.shouldRecord(activeAtConfigure: false, backgroundLaunch: true, prewarmed: false))
        #expect(!LaunchPolicy.shouldRecord(activeAtConfigure: false, backgroundLaunch: false, prewarmed: true))

        let now = Date(timeIntervalSince1970: 1_000)
        #expect(LaunchPolicy.milliseconds(processStart: now - 2, configuredAt: now - 1, now: now) == 2_000)
        #expect(LaunchPolicy.milliseconds(processStart: nil, configuredAt: now - 1, now: now) == 1_000)
        #expect(LaunchPolicy.milliseconds(processStart: now + 5, configuredAt: now - 1, now: now) == 1_000)

        var options = Options()
        options.diagnostics = DiagnosticsOptions(launchTime: true)
        let skipped = TestEngine(options: options)
        skipped.engine.noteLaunchContext(activeAtConfigure: true, backgroundLaunch: false, prewarmed: false)
        skipped.engine.recordLaunchTimeIfEnabled()
        await skipped.engine.flush()
        #expect(await skipped.transport.requests.isEmpty)

        let recorded = TestEngine(options: options)
        recorded.engine.noteLaunchContext(activeAtConfigure: false, backgroundLaunch: false, prewarmed: false)
        recorded.engine.recordLaunchTimeIfEnabled()
        recorded.engine.recordLaunchTimeIfEnabled()
        await recorded.engine.flush()
        #expect(try events(in: await recorded.transport.requests).count == 1)
    }

    @Test @MainActor func asyncMeasureCompilesFromMainActorWithIsolatedState() async {
        final class Model { var value = 0 }
        let model = Model()
        let result = await PeriscopIQ.measure(operation: "model.load") {
            model.value += 1
            return model.value
        }
        #expect(result == 1)
    }

    @Test func disabledMeasureOverheadIsSmallRelativeToTheEnabledPath() {
        let test = TestEngine()
        let iterations = 20_000
        func run(_ body: () -> Void) -> Double {
            let start = ContinuousClock.now
            for _ in 0..<iterations { body() }
            return DurationHistogram.milliseconds(start.duration(to: .now))
        }
        let baseline = run { _ = (1 as Int) &+ 1 }
        let disabled = run { _ = test.engine.measure(operation: "benchmark.operation") { 1 } }
        // Generous: a disabled call may cost far more than a trivial closure, but must stay
        // within 50 microseconds per call even on a loaded shared runner.
        #expect(disabled <= baseline + 50.0 / 1_000 * Double(iterations))
    }
}
