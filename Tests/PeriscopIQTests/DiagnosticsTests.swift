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
        test.engine.recordHang(milliseconds: 2_000)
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

    @Test func launchAndHangFlagsEmitOnlyBucketedMeasurements() async throws {
        var options = Options()
        options.diagnostics = DiagnosticsOptions(launchTime: true, mainThreadHangs: true)
        let test = TestEngine(options: options)
        test.engine.recordLaunchTimeIfEnabled()
        test.engine.recordHang(milliseconds: 1_500)
        await test.engine.flush()

        let emitted = try events(in: await test.transport.requests)
        #expect(emitted.count == 2)
        #expect(emitted.map { $0["name"] } == [.string("app.launch_time"), .string("app.hang")])
        #expect(emitted.allSatisfy { $0["type"] == .string("value") })
        #expect(emitted.allSatisfy { $0["durationBucket"] != nil && $0["value"] == nil && $0["unit"] == nil })
        #expect(emitted[1]["durationBucket"] == .string("1024_2048ms"))
    }

    @Test func metricKitFlagAllowsHangDiagnosticEvents() async throws {
        var options = Options()
        options.diagnostics = DiagnosticsOptions(metricKit: true)
        let test = TestEngine(options: options)
        test.engine.recordHang(milliseconds: 32_768)
        await test.engine.flush()

        let emitted = try #require(events(in: await test.transport.requests).first)
        #expect(emitted["name"] == .string("app.hang"))
        #expect(emitted["durationBucket"] == .string("32768ms_plus"))
        #expect(Set(emitted.keys) == Set(["type", "name", "ts", "durationBucket"]))
    }

    @Test func disabledMeasureOverheadStaysWithinDocumentedBudget() {
        let test = TestEngine()
        let iterations = 20_000
        let start = ContinuousClock.now
        for _ in 0..<iterations {
            _ = test.engine.measure(operation: "benchmark.operation") { 1 }
        }
        let elapsedMilliseconds = DurationHistogram.milliseconds(start.duration(to: .now))
        #expect(elapsedMilliseconds / Double(iterations) < 0.01)
    }
}
