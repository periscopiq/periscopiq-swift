import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct InfoTests {
    @Test(arguments: [true, false])
    func deduplicatesByNameAcrossFlushesUntilSessionEnds(sessionsEnabled: Bool) async throws {
        let test = TestEngine(sessionsEnabled: sessionsEnabled)
        test.engine.foreground()
        test.engine.info("theme", .token("dark"), ts: nil)
        await test.engine.flush()
        test.engine.info("theme", .token("dark"), ts: nil)
        test.engine.info("theme", .token("light"), ts: nil)
        await test.engine.flush()
        #expect(await test.transport.requests.count == 1)

        test.engine.background()
        test.engine.foreground()
        test.engine.info("theme", .token("light"), ts: nil)
        await test.engine.flush()
        let info = try events(in: await test.transport.requests).filter { $0["type"] == .string("info") }
        #expect(info.map { $0["value"] } == [.string("dark"), .string("light")])
    }

    @Test func infoAdmissionIsBoundedPerSession() async throws {
        // At most 100 distinct info names are admitted per session; the 101st is dropped.
        let test = TestEngine()
        for index in 0..<101 {
            test.engine.info("name_\(index)", .token("value"), ts: nil)
        }
        await test.engine.flush()
        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.count == 100)
        #expect(test.diagnostics.all.filter { $0 == "Info dropped (admission cap reached)." }.count == 1)
    }

    @Test func rejectsInvalidValuesAndReservedNamesWithoutReplacingTheFirstValidValue() async throws {
        let test = TestEngine()
        for token in ["free text", "UPPERCASE", "", String(repeating: "a", count: 33), "dark\n"] {
            test.engine.info("theme", .token(token), ts: nil)
        }
        test.engine.info("theme", .token("dark"), ts: nil)
        test.engine.info("app.launch", .boolean(true), ts: nil)
        test.engine.track(.event, "app.foreground", ts: nil, params: nil)
        test.engine.track(.feature, "app.firstLaunchOfVersion", ts: nil, params: nil)
        await test.engine.flush()

        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.map { $0["name"] } == [.string("theme")])
        #expect(test.diagnostics.all == Array(repeating: "Event dropped (E_INFO_VALUE).", count: 5)
                + Array(repeating: "Event dropped (E_RESERVED_NAME).", count: 3))
    }

    @Test func infoDoesNotExtendTheFiveMinuteInactivityTimeout() async throws {
        let test = TestEngine(batchSize: 1)
        test.engine.foreground()
        test.engine.info("enabled", .boolean(true), ts: nil)
        await test.engine.flush()
        try #require(await eventually { await test.timers.has(.inactivity) })
        test.engine.info("enabled", .boolean(false), ts: nil)
        await test.engine.flush()
        #expect(await test.timers.fire(.inactivity) == 300)
        try #require(await eventually { await test.transport.requests.count == 2 })
        test.engine.info("enabled", .boolean(false), ts: nil)
        await test.engine.flush()

        let tracked = try events(in: await test.transport.requests)
        #expect(tracked.map { $0["type"] } == [.string("info"), .string("session"), .string("info")])
        #expect(tracked.map { $0["value"] } == [.bool(true), nil, .bool(false)])
    }
}
