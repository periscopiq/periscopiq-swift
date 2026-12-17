import Foundation
import Testing
@testable import PeriscopIQ

actor MockTransport: Transport {
    enum Step: Sendable {
        case response(TransportResponse)
        case networkError
        case timeout(Int)
        case blocked
    }

    private let script: [Step]
    private(set) var requests: [TransportRequest] = []
    private(set) var cancellations = 0
    private var blocked: CheckedContinuation<Void, any Error>?

    init(_ script: [Step] = []) { self.script = script }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        let index = requests.count
        requests.append(request)
        if index < script.count {
            switch script[index] {
            case .response(let response):
                return response
            case .networkError:
                throw URLError(.notConnectedToInternet)
            case .timeout(let milliseconds):
                try await Task.sleep(for: .milliseconds(milliseconds))
                throw URLError(.timedOut)
            case .blocked:
                do {
                    try await withTaskCancellationHandler {
                        try Task.checkCancellation()
                        try await withCheckedThrowingContinuation { blocked = $0 }
                    } onCancel: {
                        Task { await self.cancelBlocked() }
                    }
                } catch {
                    cancellations += 1
                    throw error
                }
            }
        }
        return TransportResponse(statusCode: 202)
    }

    private func cancelBlocked() {
        blocked?.resume(throwing: CancellationError())
        blocked = nil
    }

    func release() {
        blocked?.resume()
        blocked = nil
    }
}

actor ManualTimers {
    typealias Kind = Engine.Dependencies.Timer

    private struct Entry {
        let kind: Kind
        let seconds: TimeInterval
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var nextID = 0
    private var pending: [Int: Entry] = [:]
    private(set) var firedRetryDelays: [TimeInterval] = []

    func sleep(_ seconds: TimeInterval, _ kind: Kind) async throws {
        nextID += 1
        let id = nextID
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = Entry(kind: kind, seconds: seconds, continuation: continuation)
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func has(_ kind: Kind) -> Bool { pending.values.contains { $0.kind == kind } }

    func fire(_ kind: Kind) -> TimeInterval? {
        guard let id = pending.keys.sorted().first(where: { pending[$0]?.kind == kind }),
              let entry = pending.removeValue(forKey: id) else { return nil }
        if kind == .retry { firedRetryDelays.append(entry.seconds) }
        entry.continuation.resume()
        return entry.seconds
    }

    private func cancel(_ id: Int) {
        pending.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
    }
}

final class Diagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

/// A controllable wall clock for tests.
final class TestDate: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) { self.date = date }
    var now: Date { lock.withLock { date } }
    func set(_ date: Date) { lock.withLock { self.date = date } }
}

/// A controllable monotonic clock for session-duration buckets.
final class TestMonotonicClock: @unchecked Sendable {
    private let lock = NSLock()
    private let base = ContinuousClock.now
    private var offset: TimeInterval = 0

    func now() -> ContinuousClock.Instant {
        lock.withLock { base + .seconds(offset) }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { offset += seconds }
    }

    func set(_ seconds: TimeInterval) {
        lock.withLock { offset = seconds }
    }
}

/// A controllable context gate — lets a test block the pipeline inside
/// `configure` while tracking commands are submitted, to prove that commands
/// are stamped at ingress.
final class ContextGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ContextInfo?, Never>?

    func wait() async -> ContextInfo? {
        await withCheckedContinuation { continuation in
            lock.withLock { self.continuation = continuation }
        }
    }

    var isWaiting: Bool { lock.withLock { continuation != nil } }

    func release(_ info: ContextInfo?) {
        let continuation = lock.withLock { () -> CheckedContinuation<ContextInfo?, Never>? in
            let result = self.continuation
            self.continuation = nil
            return result
        }
        continuation?.resume(returning: info)
    }
}

/// An opt-out store whose save blocks until released, used to freeze the
/// pipeline while commands pile up behind it.
final class BlockingOptOutStore: OptOutStore, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    func save(_ optedOut: Bool) async {
        await withCheckedContinuation { continuation in
            lock.withLock { self.continuation = continuation }
        }
    }

    var isBlocked: Bool { lock.withLock { continuation != nil } }

    func release() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            let result = self.continuation
            self.continuation = nil
            return result
        }
        continuation?.resume()
    }
}

/// Test-injectable probe. Tests that need a concrete environment/preview/
/// harness branch pass one explicitly; the fixture-driven tests use the
/// default (production-tagged, not in a harness).
final class TestProbe: EnvironmentProbe, @unchecked Sendable {
    let tag: Environment
    let harness: Bool
    let preview: Bool

    init(tag: Environment = .production, isTestHarness: Bool = false, isPreview: Bool = false) {
        self.tag = tag
        self.harness = isTestHarness
        self.preview = isPreview
    }

    func environment() async -> Environment { tag }
    func testHarness() -> Bool { harness }
    func isPreview() -> Bool { preview }
}

struct TestEngine {
    static let appID = "app_test000000000000000000000000"
    static let ingestKey = "pq_ing_production_000000000000000000000000"
    static let context = ContextInfo(platform: "web", osMajor: 14, deviceClass: "desktop", appVersion: "1.2.3", locale: "en-US")

    let engine: Engine
    let transport: MockTransport
    let timers: ManualTimers
    let diagnostics: Diagnostics
    let monotonicClock: TestMonotonicClock
    private let identifierSource: (any CohortIdentifierSource)?

    /// Number of times the injected cohort identifier source resolved.
    /// Returns 0 when no source was injected.
    var identifierSourceCalls: Int {
        (identifierSource as? StubCohortIdentifierSource)?.calls ?? 0
    }

    init(
        batchSize: Int = 25, options: Options = Options(), script: [MockTransport.Step] = [],
        configure: Bool = true, testHarness: Bool = false, sessionsEnabled: Bool = true,
        probe: (any EnvironmentProbe)? = nil, seams: PersistenceSeams? = nil,
        optOutStore: (any OptOutStore)? = nil,
        optOutPreference: Bool = false,
        identifierSource: (any CohortIdentifierSource)? = nil,
        automaticEvents: AutomaticEvents? = nil,
        isDebugBuild: Bool? = nil,
        context: ContextInfo = Self.context,
        contextOverride: (@Sendable () async -> ContextInfo?)? = nil,
        now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_764_145_273) },
        monotonicClock: TestMonotonicClock? = nil
    ) {
        let transport = MockTransport(script)
        let timers = ManualTimers()
        let diagnostics = Diagnostics()
        let monoClock = monotonicClock ?? TestMonotonicClock()
        self.transport = transport
        self.timers = timers
        self.diagnostics = diagnostics
        self.monotonicClock = monoClock

        var resolvedOptions = options
        resolvedOptions.batchSize = batchSize
        resolvedOptions.sessionsEnabled = sessionsEnabled
        // Default to automatic events OFF so the batch-1/2 exact-match tests keep their
        // original expectations — the lifecycle tests enable them explicitly.
        resolvedOptions.automaticEvents = automaticEvents ?? AutomaticEvents(launch: false, foreground: false,
                                                                           firstLaunchOfVersion: false, update: false)
        if optOutStore != nil { resolvedOptions.optOutStore = optOutStore }
        if optOutPreference { resolvedOptions.optOutPreference = true }

        var dependencies = Engine.Dependencies()
        dependencies.transport = transport
        dependencies.sleep = { try await timers.sleep($0, $1) }
        dependencies.now = now
        dependencies.monotonicNow = { monoClock.now() }
        let contextOverrideClosure = contextOverride
        let plainContext = context
        dependencies.context = contextOverrideClosure ?? { plainContext }
        if let isDebugBuild { dependencies.isDebugBuild = { isDebugBuild } }
        dependencies.jitter = { $0 / 2 }
        dependencies.diagnostic = { diagnostics.append($0) }
        dependencies.environmentProbe = probe ?? TestProbe(isTestHarness: testHarness)
        // Lifecycle tests require an available source even on platforms without IDFV.
        dependencies.cohortIdentifierSource = identifierSource ?? StubCohortIdentifierSource(raw: "fixture-source")
        dependencies.seams = seams
        self.identifierSource = identifierSource
        engine = Engine(dependencies: dependencies)

        if configure {
            engine.configure(appID: Self.appID, ingestKey: Self.ingestKey, options: resolvedOptions)
        }
    }

    func track(_ name: String, params: [String: ParamValue]? = nil) {
        engine.track(.event, name, ts: nil, params: params)
    }
}

/// A seam recorder for the storage-monitor tests.
final class RecordingSeam: DefaultsSeam, FileSeam, LegacySeedCleanup, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [String] = []

    private func record(_ name: String) {
        lock.withLock { calls.append(name) }
    }

    func setValue(_ value: Bool, forKey key: String) { record("defaults.setValue") }
    func value(forKey key: String) -> Bool { record("defaults.value"); return false }

    func deleteLegacySeed(appID: String) { record("legacySeedCleanup.deleteLegacySeed") }

    func writeData(_ data: Data, to destination: URL) throws { record("files.writeData") }
    func data(from source: URL) throws -> Data { record("files.data"); return Data() }

    var allCalls: [String] { lock.withLock { calls } }
}

extension TransportRequest {
    var utf8String: String { String(decoding: body, as: UTF8.self) }
}

/// A recording, returning-a-fixed-identifier cohort identifier source.
final class StubCohortIdentifierSource: CohortIdentifierSource, @unchecked Sendable {
    let raw: String
    private let lock = NSLock()
    private var count = 0

    init(raw: String) { self.raw = raw }

    var calls: Int { lock.withLock { count } }

    func identifier(appID: String, appVersion: String?) -> String? {
        lock.withLock { count += 1 }
        return raw
    }
}

/// A counting legacy-seed cleanup stub.
final class RecordingLegacySeedCleanup: LegacySeedCleanup, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls = 0

    func deleteLegacySeed(appID: String) { lock.withLock { calls += 1 } }
}

/// Opt-out store recorder used by opt-out tests.
final class RecordingOptOutStore: OptOutStore, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var saveCalls: [Bool] = []

    func save(_ optedOut: Bool) async {
        lock.withLock { saveCalls.append(optedOut) }
    }

    var saves: [Bool] { lock.withLock { saveCalls } }
}

func eventually(_ predicate: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(4)
    repeat {
        if await predicate() { return true }
        do { try await Task.sleep(for: .milliseconds(2)) } catch { return false }
    } while ContinuousClock.now < deadline
    return false
}

func events(in requests: [TransportRequest]) throws -> [[String: JSONValue]] {
    try requests.flatMap { request -> [[String: JSONValue]] in
        let envelope = try JSONDecoder().decode([String: JSONValue].self, from: request.body)
        let rawEvents = try #require(envelope["events"])
        guard case .array(let events) = rawEvents else {
            Issue.record("Expected an event array")
            return []
        }
        return events.compactMap { event -> [String: JSONValue]? in
            if case .object(let fields) = event { return fields }
            Issue.record("Expected an event object")
            return nil
        }
    }
}
