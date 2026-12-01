import Foundation
import Testing
@testable import PeriscopIQ

/// The default probe — the process-environment-detected environment and the
/// Xcode Previews markers. Tests run serially because the probe reads the
/// process environment.
@Suite(.serialized)
struct ProbeTests {
    /// Runs `body` with a marker visible to the process, then restores the
    /// environment.
    private func withMarker(_ name: String, value: String?, body: () async throws -> Void) async throws {
        let previous = ProcessInfo.processInfo.environment[name]
        if let value {
            setenv(name, value, 1)
        } else {
            unsetenv(name)
        }
        defer {
            if let previous { setenv(name, previous, 1) } else { unsetenv(name) }
        }
        try await body()
    }

    @Test func defaultProbeDetectsPreviews() async throws {
        for marker in ["XCODE_RUNNING_FOR_PREVIEWS", "XCODE_RUNNING_FROM_PREVIEW"] {
            try await withMarker(marker, value: "1") {
                // Previews only exist where SwiftUI does; on Linux the probe never reports one.
                #if canImport(SwiftUI)
                #expect(DefaultEnvironmentProbe().isPreview())
                #else
                #expect(!DefaultEnvironmentProbe().isPreview())
                #endif
            }
        }
    }

    @Test func defaultProbeNotPreviewWithoutMarker() async throws {
        try await withMarker("XCODE_RUNNING_FOR_PREVIEWS", value: nil) {
            try await withMarker("XCODE_RUNNING_FROM_PREVIEW", value: nil) {
                #expect(!DefaultEnvironmentProbe().isPreview())
            }
        }
    }

    @Test func defaultProbeInDebugBuilds() async throws {
        #if DEBUG
        #expect(await DefaultEnvironmentProbe().environment() == .debug)
        #endif
    }

    // MARK: - StoreKit 2 environment mapping (#255)

    @Test(arguments: [
        (false, AppStoreEnvironment.sandbox, Environment.testflight),
        (false, AppStoreEnvironment.production, Environment.production),
        (false, AppStoreEnvironment.xcode, Environment.debug),
        (true, AppStoreEnvironment.production, Environment.debug),
        (true, AppStoreEnvironment.sandbox, Environment.debug),
        (false, nil, Environment.production)
    ])
    func debugAndStoreKitMappingIsExplicit(debugBuild: Bool, appStore: AppStoreEnvironment?, expected: Environment) async throws {
        #expect(DefaultEnvironmentProbe.resolveEnvironment(debugBuild: debugBuild, appStore: appStore) == expected)
    }

    @Test func releaseProbingWithNoReadableStoreKitFallsBackToProduction() async {
        // The probe is sync-readable only in release; in DEBUG builds the compile-time
        // flag wins, so this test asserts the release-mode mapping via the static seam.
        #expect(DefaultEnvironmentProbe.resolveEnvironment(debugBuild: false, appStore: nil) == .production)
    }

    @Test func defaultProbeReadsTheInjectedStoreKitEnvironment() async throws {
        let test = DefaultEnvironmentProbe(appStoreEnvironment: { .sandbox })
        // Compile-time default in DEBUG builds is .debug; exercise the resolved value
        // through the static seam to keep the mapping covered in both build configs.
        #expect(DefaultEnvironmentProbe.resolveEnvironment(
            debugBuild: DefaultEnvironmentProbe.isDebugBuild,
            appStore: await test.appStoreEnvironment()
        ) == (DefaultEnvironmentProbe.isDebugBuild ? .debug : .testflight))
    }

    /// The default probe with production configured: a preview never sends and
    /// never touches the store.
    @Test func productionConfiguredPreviewNeverSendsOrTouchesStorage() async throws {
        let seam = RecordingLegacySeedCleanup()
        var options = Options()
        options.privacyMode = .cohort
        options.environment = .production
        let test = TestEngine(options: options, configure: false,
                              probe: DefaultEnvironmentProbe(),
                              seams: PersistenceSeams(legacySeedCleanup: seam))
        try await withMarker("XCODE_RUNNING_FOR_PREVIEWS", value: "1") {
            test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: options)
            test.track("preview_event")
            await test.engine.flush()
            #expect(await test.transport.requests.isEmpty)
            #expect(seam.calls == 0)
        }
    }

    /// A capture-only (preview) run that re-launches must still never send.
    @Test func previewRunsNeverEmitVersionEvents() async throws {
        let seam = RecordingLegacySeedCleanup()
        let store = MemoryVersionStore("1.1.5")
        var options = Options()
        options.privacyMode = .cohort
        options.environment = .production
        options.versionStore = store
        let test = TestEngine(options: options, configure: false,
                              probe: DefaultEnvironmentProbe(),
                              seams: PersistenceSeams(legacySeedCleanup: seam),
                              automaticEvents: AutomaticEvents(launch: false, foreground: false,
                                                             firstLaunchOfVersion: true, update: true))
        try await withMarker("XCODE_RUNNING_FOR_PREVIEWS", value: "1") {
            test.engine.configure(appID: TestEngine.appID, ingestKey: TestEngine.ingestKey, options: options)
            test.engine.foreground()
            await test.engine.flush()
            #expect(await test.transport.requests.isEmpty)
            #expect(store.lastSeenVersion() == "1.1.5")
            #expect(seam.calls == 0)
        }
    }
}
