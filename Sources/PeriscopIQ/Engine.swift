import Foundation

/// Synchronous ingress for the public API. The worker applies commands in submission
/// order so a tracking call after configure or opt-out sees that change.
final class Engine: Sendable {
    struct Dependencies: Sendable {
        enum Timer: Sendable, Equatable { case interval, retry, background, inactivity }
        var transport: any Transport = URLSessionTransport()
        var now: @Sendable () -> Date = { Date() }
        var sleep: @Sendable (TimeInterval, Timer) async throws -> Void = { seconds, _ in
            // Sleep in bounded chunks so even a very long Retry-After is representable.
            var remaining = seconds
            while remaining > 86_400 {
                try await Task.sleep(for: .seconds(86_400))
                remaining -= 86_400
            }
            try await Task.sleep(for: .seconds(remaining))
        }
        var jitter: @Sendable (TimeInterval) -> TimeInterval = { .random(in: 0...$0) }
        var diagnostic: @Sendable (String) -> Void = { print("[PeriscopIQ] " + $0) }
        var context: @Sendable () async -> ContextInfo? = { await PlatformContext.collect() }
        /// Probe for environment/preview/test-harness detection. Defaults to
        /// the platform-appropriate default probe.
        var environmentProbe: (any EnvironmentProbe)? = nil
        /// Internal persistence seams. The Zero-ID path never invokes any of
        /// them; tests inject recorders to prove that.
        var seams: PersistenceSeams? = nil
    }

    private let mailbox = Mailbox()
    private let dependencies: Dependencies
    private let worker: Task<Void, Never>

    init(dependencies: Dependencies = Dependencies()) {
        self.dependencies = dependencies
        let mailbox = mailbox
        let pipeline = Pipeline(dependencies: dependencies, mailbox: mailbox)
        worker = Task {
            for await _ in mailbox.signals {
                while let command = mailbox.next() {
                    await pipeline.process(command)
                }
            }
            await pipeline.shutdown()
        }
    }

    deinit { mailbox.finish() }

    private func probe() -> any EnvironmentProbe {
        dependencies.environmentProbe ?? DefaultEnvironmentProbe()
    }

    func configure(appID: String, ingestKey: String, options: Options) {
        var resolved = options
        if resolved.environment == nil { resolved.environment = probe().environment() }
        mailbox.submit(.configure(Config(appID: appID, ingestKey: ingestKey, options: resolved)))
    }

    func track(_ type: EventType, _ name: String, ts: Int64?, params: [String: ParamValue]?, value: Double? = nil, unit: String? = nil) {
        let now = dependencies.now().timeIntervalSince1970
        let minute = (now / 60).rounded(.down)
        let timestamp = ts ?? ((0...Double(BatchValidator.maxSafeInteger / 60)).contains(minute)
            ? Int64(minute) * 60 : -1)
        if let code = BatchValidator.eventValidationCode(
            type: type, name: name, ts: timestamp, params: params, value: value, unit: unit, privacyMode: .zeroId
        ) {
            mailbox.submit(.invalid(code))
            return
        }
        mailbox.submit(.event(WireEvent(
            type: type.wireValue, ts: timestamp, name: name, params: params, value: value, unit: unit
        )))
    }

    func flush(background: Bool = false) async {
        let ticket = FlushTicket()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                mailbox.submit(.flush(ticket, continuation, background: background))
            }
        } onCancel: {
            ticket.cancel()
            mailbox.submit(.cancelFlush(ticket))
        }
    }

    func foreground() { mailbox.submit(.foreground) }
    func optOut() { mailbox.optOut() }
    func optIn() { mailbox.optIn() }
}

private final class FlushTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

private enum Command: Sendable {
    case configure(Config?)
    case event(WireEvent)
    case invalid(String)
    case flush(FlushTicket, CheckedContinuation<Void, Never>, background: Bool)
    case cancelFlush(FlushTicket)
    case foreground
    case optOut
    case optIn(Int)

    var isTracking: Bool {
        switch self {
        case .event, .invalid: true
        default: false
        }
    }
}

/// Only the handoff is lock-protected. Batch state, encoding and I/O run in the actor.
private final class Mailbox: @unchecked Sendable {
    let signals: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation
    private let lock = NSLock()
    private var commands: [Command] = []
    private var trackingCount = 0
    private var revision = 0
    private var sendingAllowed = true

    init() {
        (signals, signal) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func submit(_ command: Command) {
        lock.withLock {
            if command.isTracking {
                if trackingCount == 1_000, let oldest = commands.firstIndex(where: \.isTracking) {
                    commands.remove(at: oldest)
                } else {
                    trackingCount += 1
                }
            }
            commands.append(command)
        }
        signal.yield()
    }

    func next() -> Command? {
        lock.withLock {
            guard !commands.isEmpty else { return nil }
            let command = commands.removeFirst()
            if command.isTracking { trackingCount -= 1 }
            return command
        }
    }

    func optOut() {
        lock.withLock {
            sendingAllowed = false
            revision += 1
            commands.append(.optOut)
        }
        signal.yield()
    }

    func optIn() {
        lock.withLock { commands.append(.optIn(revision)) }
        signal.yield()
    }

    func allowSending(at revision: Int) {
        lock.withLock {
            if self.revision == revision { sendingAllowed = true }
        }
    }

    var canSend: Bool { lock.withLock { sendingAllowed } }
    func finish() { signal.finish() }
}

private actor Pipeline {
    private struct Batch {
        let id: Int
        var events: [Data] = []
        var bytes = 0
        var ready = false
        var attempts = 0

        mutating func append(_ data: Data) {
            bytes += data.count + (events.isEmpty ? 0 : 1)
            events.append(data)
        }
    }

    private struct Waiter {
        let ticket: FlushTicket
        let through: Int
        let continuation: CheckedContinuation<Void, Never>
        let deadline: Task<Void, Never>?
    }

    private let dependencies: Engine.Dependencies
    private let mailbox: Mailbox
    private let eventEncoder = JSONEncoder()
    private var config: Config?
    private var encoder: BatchEncoder?
    private var batchSize = 25
    private var pending: [Batch] = []
    private var lastBatchID = 0
    private var sendTask: Task<Void, Never>?
    private var sending: Batch?
    private var paused = false
    private var retryTask: Task<Void, Never>?
    private var intervalTask: Task<Void, Never>?
    private var waiters: [Waiter] = []
    private var optedOut = false
    private var stopped = false
    private var debugEvents: [WireEvent] = []
    private var session: SessionSummary?
    private var inactivityTask: Task<Void, Never>?

    init(dependencies: Engine.Dependencies, mailbox: Mailbox) {
        self.dependencies = dependencies
        self.mailbox = mailbox
    }

    private var probe: any EnvironmentProbe {
        dependencies.environmentProbe ?? DefaultEnvironmentProbe()
    }

    private var captureOnly: Bool {
        probe.testHarness() || probe.isPreview() || config?.options.debug == true
    }

    private var sessionsEnabled: Bool {
        config?.options.sessionsEnabled ?? true
    }

    private var debugLoggingEnabled: Bool {
        guard let config else {
            #if DEBUG
            return true
            #else
            return false
            #endif
        }
        return config.options.resolvedDebugLogging
    }

    private func log(_ message: String) {
        guard debugLoggingEnabled else { return }
        dependencies.diagnostic(message)
    }

    func process(_ command: Command) async {
        switch command {
        case .configure(let config):
            await configure(config)
        case .event(let event):
            track(event)
        case .invalid(let code):
            if config == nil {
                log("Event dropped before configuration.")
            } else {
                log("Event dropped (" + code + ").")
            }
        case .flush(let ticket, let continuation, let background):
            if ticket.isCancelled {
                if background { discard() }
                continuation.resume()
                return
            }
            if background { endSession() }
            let deadline = background ? Task { [weak self, sleep = dependencies.sleep] in
                do { try await sleep(10, .background) } catch { return }
                await self?.cancelFlush(ticket)
            } : nil
            waiters.append(Waiter(ticket: ticket, through: lastBatchID, continuation: continuation, deadline: deadline))
            flushReadyBatches()
        case .cancelFlush(let ticket):
            cancelFlush(ticket)
        case .foreground:
            endSession()
            if sessionsEnabled, config != nil, !optedOut, !stopped { startSession() }
        case .optOut:
            optedOut = true
            discard()
            config?.options.optOutStore?.save(true)
        case .optIn(let revision):
            optedOut = false
            config?.options.optOutStore?.save(false)
            mailbox.allowSending(at: revision)
            sendNext()
        }
    }

    private func configure(_ config: Config?) async {
        // A configured app instance has a single configuration, including after a
        // terminal ingest response. An invalid initial call may be corrected.
        guard self.config == nil else { return }
        guard let config else {
            log("Configuration rejected.")
            return
        }
        // Apply the host-persisted opt-out preference at launch.
        if config.options.optOutStore?.load() == true {
            optedOut = true
            discard()
        }
        if captureOnly {
            self.config = config
            return
        }
        guard let context = await dependencies.context(),
              let encoder = try? BatchEncoder(
                appID: config.appID, environment: config.options.environment!,
                privacyMode: config.options.privacyMode, context: context
              )
        else {
            log("Configuration rejected.")
            return
        }
        self.config = config
        self.encoder = encoder
        batchSize = config.options.batchSize
        let interval = TimeInterval(config.options.flushIntervalSeconds)
        intervalTask = Task { [weak self, sleep = dependencies.sleep] in
            while !Task.isCancelled {
                do { try await sleep(interval, .interval) } catch { return }
                await self?.flushReadyBatches()
            }
        }
    }

    private func track(_ event: WireEvent) {
        guard config != nil else {
            log("Event dropped before configuration.")
            return
        }
        guard !optedOut, !stopped else { return }
        if sessionsEnabled {
            if session == nil { startSession() } else { resetInactivityTimer() }
            session?.record(event)
        }
        capture(event)
    }

    private func capture(_ event: WireEvent) {
        // Nothing may be buffered or sent while opted out or stopped.
        guard !optedOut, !stopped else { return }
        if captureOnly {
            if debugEvents.count == 100 { debugEvents.removeFirst() }
            debugEvents.append(event)
            log("Event captured locally.")
            return
        }
        guard let encoder, let data = try? eventEncoder.encode(event),
              data.count + encoder.overhead <= BatchValidator.maxBatchBytes
        else {
            log("Event exceeds the batch byte limit.")
            return
        }

        if let tail = pending.last, !tail.ready {
            if tail.bytes + data.count + 1 + encoder.overhead <= BatchValidator.maxBatchBytes {
                pending[pending.count - 1].append(data)
                pending[pending.count - 1].ready = tail.events.count + 1 >= batchSize
                sendNext()
                return
            }
            pending[pending.count - 1].ready = true
        }

        lastBatchID += 1
        var batch = Batch(id: lastBatchID)
        batch.append(data)
        batch.ready = batchSize == 1
        pending.append(batch)
        enforceQueueLimit()
        sendNext()
    }

    private func enforceQueueLimit() {
        if pending.count > 10 {
            pending.removeFirst(pending.count - 10)
            log("Oldest unsent batch dropped.")
        }
    }

    private func flushReadyBatches() {
        if !pending.isEmpty { pending[pending.count - 1].ready = true }
        sendNext()
    }

    private func sendNext() {
        finishWaiters()
        guard !paused, !optedOut, !stopped, sending == nil, mailbox.canSend,
              let config, let encoder, pending.first?.ready == true
        else { return }

        var batch = pending.removeFirst()
        batch.attempts += 1
        sending = batch
        let request = TransportRequest(
            url: config.endpoint,
            headers: ["Authorization": "Bearer " + config.ingestKey, "Content-Type": "application/json"],
            body: encoder.encode(batch.events)
        )
        sendTask = Task { [weak self, transport = dependencies.transport, mailbox] in
            let response: TransportResponse?
            do {
                try Task.checkCancellation()
                guard mailbox.canSend else { return }
                response = try await transport.send(request)
            } catch {
                response = nil
            }
            guard !Task.isCancelled else { return }
            await self?.complete(response)
        }
    }

    private func complete(_ response: TransportResponse?) {
        // A task cancelled on opt-out or deadline may have finished just before
        // cancellation. Its completion must not mutate the current queue.
        guard !Task.isCancelled, let batch = sending else { return }
        sending = nil
        sendTask = nil
        switch response?.statusCode ?? 0 {
        case 202:
            break
        case 401:
            log("Ingest rejected the key (401). Sending stopped.")
            stopped = true
            discard()
        case 413:
            log("Ingest rejected an oversized batch (413).")
            if batch.events.count == 1 && batchSize == 1 {
                stopped = true
                discard()
            } else {
                batchSize = max(1, batchSize / 2)
                shrinkPendingBatches()
            }
        case 429:
            let hint = response?.retryAfterSeconds
            let delay = hint.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? backoff(batch.attempts)
            retry(batch)
            pause(delay)
        case 0, 500...599:
            if retry(batch) { pause(dependencies.jitter(backoff(batch.attempts))) }
        default:
            log("Ingest rejected a batch.")
        }
        sendNext()
    }

    @discardableResult
    private func retry(_ batch: Batch) -> Bool {
        guard batch.attempts < 5 else {
            log("Batch dropped after five attempts.")
            return false
        }
        pending.insert(batch, at: 0)
        enforceQueueLimit()
        return pending.first?.id == batch.id
    }

    private func backoff(_ attempts: Int) -> TimeInterval {
        min(0.5 * pow(2, Double(attempts - 1)), 30)
    }

    private func pause(_ seconds: TimeInterval) {
        paused = true
        retryTask = Task { [weak self, sleep = dependencies.sleep] in
            do { try await sleep(seconds, .retry) } catch { return }
            await self?.resumeSending()
        }
    }

    private func resumeSending() {
        paused = false
        retryTask = nil
        sendNext()
    }

    private func shrinkPendingBatches() {
        pending = pending.flatMap { batch -> [Batch] in
            guard batch.events.count > batchSize else {
                var batch = batch
                if batch.events.count == batchSize { batch.ready = true }
                return [batch]
            }
            return stride(from: 0, to: batch.events.count, by: batchSize).map { start in
                var part = Batch(id: batch.id, ready: true, attempts: batch.attempts)
                for data in batch.events[start..<min(start + batchSize, batch.events.count)] { part.append(data) }
                return part
            }
        }
        enforceQueueLimit()
    }

    private func finishWaiters() {
        let oldestID = sending?.id ?? pending.first?.id
        waiters.removeAll { waiter in
            if let oldestID, oldestID <= waiter.through { return false }
            waiter.deadline?.cancel()
            waiter.continuation.resume()
            return true
        }
    }

    private func cancelFlush(_ ticket: FlushTicket) {
        guard let index = waiters.firstIndex(where: { $0.ticket === ticket }) else { return }
        if waiters[index].deadline != nil {
            discard()
        } else {
            waiters.remove(at: index).continuation.resume()
        }
    }

    private func discard() {
        sendTask?.cancel()
        sendTask = nil
        sending = nil
        pending.removeAll()
        debugEvents.removeAll()
        inactivityTask?.cancel()
        session = nil
        finishWaiters()
        // Preserve a server-imposed pause even if its batch was discarded.
    }

    func shutdown() {
        intervalTask?.cancel()
        retryTask?.cancel()
        discard()
    }

    private func startSession() {
        session = SessionSummary(start: dependencies.now())
        resetInactivityTimer()
    }

    private func resetInactivityTimer() {
        inactivityTask?.cancel()
        inactivityTask = Task { [weak self, sleep = dependencies.sleep] in
            do { try await sleep(300, .inactivity) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.endSessionIfCurrent()
        }
    }

    private func endSessionIfCurrent() {
        if !Task.isCancelled { endSession() }
    }

    private func endSession() {
        inactivityTask?.cancel()
        if let summary = session {
            session = nil
            if let event = summary.event(endingAt: dependencies.now()) { capture(event) }
        }
    }
}
