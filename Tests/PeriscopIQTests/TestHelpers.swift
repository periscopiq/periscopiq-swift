import Foundation
import Testing
@testable import PeriscopIQ

actor MockTransport: Transport {
    enum Step: Sendable {
        case response(TransportResponse)
        case networkError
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

struct TestEngine {
    static let appID = "app_test000000000000000000000000"
    static let ingestKey = "pq_ing_production_000000000000000000000000"
    static let context = ContextInfo(platform: "web", osMajor: 14, deviceClass: "desktop", appVersion: "1.2.3", locale: "en-US")

    let engine: Engine
    let transport: MockTransport
    let timers: ManualTimers
    let diagnostics: Diagnostics

    init(
        batchSize: Int = 25, options: Options = Options(), script: [MockTransport.Step] = [],
        configure: Bool = true, testHarness: Bool = false, sessionsEnabled: Bool = false,
        now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_764_145_273) }
    ) {
        let transport = MockTransport(script)
        let timers = ManualTimers()
        let diagnostics = Diagnostics()
        self.transport = transport
        self.timers = timers
        self.diagnostics = diagnostics

        var dependencies = Engine.Dependencies()
        dependencies.transport = transport
        dependencies.sleep = { try await timers.sleep($0, $1) }
        dependencies.now = now
        dependencies.context = { Self.context }
        dependencies.jitter = { $0 / 2 }
        dependencies.diagnostic = { diagnostics.append($0) }
        dependencies.testHarness = testHarness
        dependencies.sessionsEnabled = sessionsEnabled
        engine = Engine(dependencies: dependencies)

        if configure {
            var options = options
            options.batchSize = batchSize
            engine.configure(appID: Self.appID, ingestKey: Self.ingestKey, options: options)
        }
    }

    func track(_ name: String, params: [String: ParamValue]? = nil) {
        engine.track(.event, name, ts: nil, params: params)
    }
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
