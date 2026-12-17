import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct OnboardingTests {
    @Test func offlineOnboardingIsAggregateAndRespectsOptOut() async throws {
        let television = PlatformContext.mapping(for: .tvOS)
        #expect(television.platform == "tvos")
        #expect(television.device == "tv")
        for (platform, device) in [("ios", "phone"), television] {
            var options = Options()
            options.environment = .debug
            options.testMode = true
            let context = ContextInfo(platform: platform, osMajor: 17, deviceClass: device,
                                      appVersion: "1.0.0", locale: "en-US")
            let test = TestEngine(options: options, context: context)
            let steps = ["onboarding.started", "tutorial.completed", "first_export.completed"]
            test.engine.foreground()
            for step in steps { test.track(step) }
            await test.engine.backgroundAndFlush()
            let requests = await test.transport.requests
            try #require(requests.count == 1)
            let body = requests[0].utf8String
            #expect(BatchValidator.validateBatch(rawJSON: body).isEmpty)
            let events = try events(in: requests)
            #expect(events.compactMap { $0["name"] } == steps.map { .string($0) })
            #expect(events.last?["type"] == .string("session"))
            #expect(!body.contains("cohortHash") && !body.contains("sessionSeq"))
            if ProcessInfo.processInfo.environment["PRINT_SAMPLE_BATCH"] == "1" {
                print("ONBOARDING_FIXTURE " + body)
            }
            await test.engine.optOut()
            test.track("ignored")
            await test.engine.flush()
            #expect(await test.transport.requests.count == 1)
        }
    }
}
