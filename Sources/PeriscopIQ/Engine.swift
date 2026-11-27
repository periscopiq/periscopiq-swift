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
        let timestamp = ts ?? BatchValidator.timestamp(dependencies.now()) ?? -1
        if let code = BatchValidator.eventValidationCode(
            type: type, name: name, ts: timestamp, params: params, value: value, unit: unit
        ) {
            mailbox.submit(.invalid(code))
            return
        }
        mailbox.submit(.event(WireEvent(
            type: type.wireValue, ts: timestamp, name: name, params: params, value: value, unit: unit
        ), explicitTimestamp: ts != nil))
    }

    /// Records an `info` event (spec §3). The dedup and delivery happen in the pipeline;
    /// this ingress only computes the wire data and validates the API boundary.
    func info(_ name: String, _ value: InfoValue, ts: Int64?) {
        let timestamp = ts ?? BatchValidator.timestamp(dependencies.now()) ?? -1
        if let code = BatchValidator.infoValidationCode(name: name, value: value, ts: timestamp) {
            mailbox.submit(.invalid(code))
            return
        }
        let event = WireEvent(type: "info", ts: timestamp, name: name, infoValue: value)
        mailbox.submit(.info(event, explicitTimestamp: ts != nil))
    }

    /// Grants or withdraws Cohort consent. Resolves after the operation —
    /// including any Cohort deletion — has finished.
    func cohortConsent(granted: Bool) async -> CohortDeletionStatus {
        await withCheckedContinuation { continuation in
            if granted {
                mailbox.grantCohortConsent(continuation)
            } else {
                mailbox.revokeCohortConsent(continuation)
            }
        }
    }

    /// Discards Cohort events and replaces the stored install value. Resolves after
    /// the deletion — and, on success, the re-generation — has finished.
    func resetCohortIdentifier() async -> CohortDeletionStatus {
        await withCheckedContinuation { continuation in
            mailbox.resetCohortIdentifier(continuation)
        }
    }

    func background() { mailbox.submit(.background) }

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

    /// Stops sending and discards buffered events. Resolves after the host
    /// opt-out store callback — if any — has finished.
    func optOut() async {
        await withCheckedContinuation { continuation in
            mailbox.optOut(continuation)
        }
    }

    /// Resumes sending after an opt-out. Resolves after the host opt-out store
    /// callback — if any — has finished.
    func optIn() async {
        await withCheckedContinuation { continuation in
            mailbox.optIn(continuation)
        }
    }
}

private final class FlushTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

private enum Command: Sendable {
    case configure(Config?)
    case event(WireEvent, explicitTimestamp: Bool)
    case info(WireEvent, explicitTimestamp: Bool)
    case invalid(String)
    case flush(FlushTicket, CheckedContinuation<Void, Never>, background: Bool)
    case cancelFlush(FlushTicket)
    case foreground
    case background
    case optOut(CheckedContinuation<Void, Never>)
    case optIn(Int, CheckedContinuation<Void, Never>)
    case grantCohortConsent(Int, CheckedContinuation<CohortDeletionStatus, Never>)
    case revokeCohortConsent(Int, CheckedContinuation<CohortDeletionStatus, Never>)
    case resetCohortIdentifier(Int, CheckedContinuation<CohortDeletionStatus, Never>)

    var isTracking: Bool {
        switch self {
        case .event, .info, .invalid: true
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
    private var cohortRevision = 0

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

    func grantCohortConsent(_ continuation: CheckedContinuation<CohortDeletionStatus, Never>) {
        lock.withLock { commands.append(.grantCohortConsent(cohortRevision, continuation)) }
        signal.yield()
    }

    func revokeCohortConsent(_ continuation: CheckedContinuation<CohortDeletionStatus, Never>) {
        lock.withLock {
            cohortRevision += 1
            commands.append(.revokeCohortConsent(cohortRevision, continuation))
        }
        signal.yield()
    }

    func resetCohortIdentifier(_ continuation: CheckedContinuation<CohortDeletionStatus, Never>) {
        lock.withLock {
            cohortRevision += 1
            commands.append(.resetCohortIdentifier(cohortRevision, continuation))
        }
        signal.yield()
    }

    func optOut(_ continuation: CheckedContinuation<Void, Never>) {
        lock.withLock {
            sendingAllowed = false
            revision += 1
            commands.append(.optOut(continuation))
        }
        signal.yield()
    }

    func optIn(_ continuation: CheckedContinuation<Void, Never>) {
        lock.withLock { commands.append(.optIn(revision, continuation)) }
        signal.yield()
    }

    func allowSending(at revision: Int) {
        lock.withLock {
            if self.revision == revision { sendingAllowed = true }
        }
    }

    func canSend(cohortRevision: Int?) -> Bool {
        lock.withLock {
            sendingAllowed && (cohortRevision == nil || cohortRevision == self.cohortRevision)
        }
    }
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
    private var context: ContextInfo?
    private var consentGranted = false
    private var cohortHash: String?
    private var cohortRevision = 0
    private var requiresCohortDeletion = false
    private var preConfigureWithdrawal = false
    private var sessionSeq: Int64 = 0
    private var infoEmittedNames: Set<String> = []
    private var isForeground = false
    private var hasBackgrounded = false
    private var checkedLaunchVersion = false

    init(dependencies: Engine.Dependencies, mailbox: Mailbox) {
        self.dependencies = dependencies
        self.mailbox = mailbox
    }

    private func securedStore() -> (any SecuredSeam)? {
        if let seam = dependencies.seams?.secured { return seam }
        #if canImport(Security)
        return CohortStorage()
        #else
        return nil
        #endif
    }

    private var configuredForCohort: Bool { config?.options.privacyMode == .cohort }

    private var probe: any EnvironmentProbe {
        dependencies.environmentProbe ?? DefaultEnvironmentProbe()
    }

    private var captureOnly: Bool {
        probe.testHarness() || probe.isPreview() || config?.options.debug == true || config?.options.environment == .debug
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
        case .event(let event, let explicitTimestamp):
            if canTrack(event, explicitTimestamp: explicitTimestamp) { track(event) }
        case .info(let event, let explicitTimestamp):
            if canTrack(event, explicitTimestamp: explicitTimestamp) { trackInfo(event) }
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
            let deadline = background ? Task { [weak self, sleep = dependencies.sleep] in
                do { try await sleep(10, .background) } catch { return }
                await self?.cancelFlush(ticket)
            } : nil
            waiters.append(Waiter(ticket: ticket, through: lastBatchID, continuation: continuation, deadline: deadline))
            flushReadyBatches()
        case .cancelFlush(let ticket):
            cancelFlush(ticket)
        case .foreground:
            guard config != nil, !isForeground else { return }
            isForeground = true
            endSession()
            guard !optedOut, !stopped else { return }
            startSession()
            let automaticEvents = config?.options.automaticEvents
            if hasBackgrounded, automaticEvents?.launch == true {
                emitAppEvent("app.launch", params: ["launch": .string("warm")])
            }
            if automaticEvents?.foreground == true { emitAppEvent("app.foreground") }
        case .background:
            guard config != nil else { return }
            isForeground = false
            hasBackgrounded = true
            endSession()
        case .optOut(let continuation):
            optedOut = true
            discard()
            await config?.options.optOutStore?.save(true)
            continuation.resume()
        case .optIn(let revision, let continuation):
            optedOut = false
            await config?.options.optOutStore?.save(false)
            mailbox.allowSending(at: revision)
            sendNext()
            continuation.resume()
        case .grantCohortConsent(let revision, let continuation):
            cohortRevision = revision
            continuation.resume(returning: grantCohortConsent())
        case .revokeCohortConsent(let revision, let continuation):
            cohortRevision = revision
            if config == nil {
                preConfigureWithdrawal = true
                continuation.resume(returning: .notRequired)
                return
            }
            continuation.resume(returning: revokeCohortConsent())
        case .resetCohortIdentifier(let revision, let continuation):
            cohortRevision = revision
            if config == nil {
                preConfigureWithdrawal = true
                continuation.resume(returning: .notRequired)
                return
            }
            continuation.resume(returning: resetCohortIdentifier())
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
        // Apply the host-supplied durable opt-out preference before any event or send.
        if config.options.optOutPreference {
            optedOut = true
            discard()
        }
        self.config = config
        consentGranted = !config.options.cohortConsentGated
        requiresCohortDeletion = config.options.pendingCohortDeletion
        // A withdrawal (or reset) recorded before configuration is applied before
        // any launch event, seed read or send.
        if preConfigureWithdrawal {
            preConfigureWithdrawal = false
            if configuredForCohort {
                consentGranted = false
                cohortHash = nil
                discard()
                if !captureOnly, let store = securedStore() {
                    _ = deleteCohortIdentity(from: store, appID: config.appID)
                }
            }
        }
        if requiresCohortDeletion {
            // Re-grant stays blocked until the deletion succeeds.
            consentGranted = false
            cohortHash = nil
        }
        context = await dependencies.context()
        if !captureOnly {
            guard let context,
                  let encoder = try? BatchEncoder(
                    appID: config.appID, environment: config.options.environment!,
                    privacyMode: config.options.privacyMode, context: context
                  )
            else {
                self.config = nil
                log("Configuration rejected.")
                return
            }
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
        if config.options.automaticEvents.launch {
            emitAppEvent("app.launch", params: ["launch": .string("cold")])
        }
        checkLaunchVersion()
    }

    private func canTrack(_ event: WireEvent, explicitTimestamp: Bool) -> Bool {
        guard config != nil else {
            log("Event dropped before configuration.")
            return false
        }
        guard !optedOut, !stopped else { return false }
        if explicitTimestamp, (!configuredForCohort || !consentGranted), event.ts % 60 != 0 {
            log("Event dropped (E_TS_PRECISION).")
            return false
        }
        return true
    }

    private func track(_ event: WireEvent) {
        if isForeground || !hasBackgrounded {
            if session == nil { startSession() } else { resetInactivityTimer() }
            if sessionsEnabled { session?.record(event) }
        }
        capture(event, sequence: session != nil)
    }

    private func trackInfo(_ event: WireEvent) {
        guard let name = event.name, isForeground || !hasBackgrounded else { return }
        // Info can be the first event in a session, but only custom tracking calls
        // count as activity that extends a running session.
        if session == nil { startSession() }
        guard !infoEmittedNames.contains(name) else { return }
        if capture(event) {
            infoEmittedNames.insert(name)
        }
    }

    // MARK: - Cohort mode

    private func resolveCohortHash() -> String? {
        if let cohortHash { return cohortHash }
        guard let appID = config?.appID, let store = securedStore() else {
            log("Cohort storage unavailable.")
            return nil
        }
        if requiresCohortDeletion {
            guard deleteCohortIdentity(from: store, appID: appID) == .deleted else { return nil }
        }

        let key = Cohort.seedKey(appID: appID)
        let seed: String
        do {
            if let bytes = try store.data(forKey: key), let stored = String(data: bytes, encoding: .utf8),
               Cohort.isInstallValue(stored) {
                seed = stored
            } else {
                seed = Cohort.generateInstallValue()
                try store.storeData(Data(seed.utf8), forKey: key)
            }
        } catch {
            log("Cohort storage unavailable.")
            return nil
        }
        let hash = Cohort.cohortHash(installValue: seed, appID: appID)
        cohortHash = hash
        return hash
    }

    private func grantCohortConsent() -> CohortDeletionStatus {
        guard configuredForCohort, let appID = config?.appID else { return .notRequired }
        var status: CohortDeletionStatus = .notRequired
        if requiresCohortDeletion {
            guard let store = securedStore() else { return .failed }
            status = deleteCohortIdentity(from: store, appID: appID)
            if status != .deleted { return status }
        }
        guard !consentGranted else { return status }
        discard()
        consentGranted = true
        if isForeground, !optedOut, !stopped { startSession() }
        checkLaunchVersion()
        return status
    }

    private func revokeCohortConsent() -> CohortDeletionStatus {
        guard configuredForCohort, let appID = config?.appID else { return .notRequired }
        consentGranted = false
        cohortHash = nil
        discard()
        if captureOnly { return .notRequired }
        guard let store = securedStore() else { return .failed }
        return deleteCohortIdentity(from: store, appID: appID)
    }

    private func resetCohortIdentifier() -> CohortDeletionStatus {
        guard configuredForCohort, consentGranted, let appID = config?.appID else { return .notRequired }
        cohortHash = nil
        discard()
        if captureOnly { return .notRequired }
        guard let store = securedStore() else { return .failed }
        let status = deleteCohortIdentity(from: store, appID: appID)
        if status != .deleted { return status }
        if !optedOut, !stopped {
            _ = resolveCohortHash()
        }
        return .deleted
    }

    private func deleteCohortIdentity(from store: any SecuredSeam, appID: String) -> CohortDeletionStatus {
        do {
            try store.deleteData(forKey: Cohort.seedKey(appID: appID))
            requiresCohortDeletion = false
            return .deleted
        } catch {
            requiresCohortDeletion = true
            log("Cohort install value deletion failed.")
            return .failed
        }
    }

    // MARK: - Automatic lifecycle events

    private func checkLaunchVersion() {
        // Version history is read-only host-owned input, consulted in Cohort
        // mode only. Zero-ID never emits these events, even with a host store.
        guard let config, let version = context?.appVersion, !checkedLaunchVersion, !optedOut, !stopped,
              config.options.automaticEvents.firstLaunchOfVersion || config.options.automaticEvents.update,
              configuredForCohort, consentGranted,
              let store = config.options.versionStore
        else { return }

        checkedLaunchVersion = true
        let previous = store.lastSeenVersion()
        guard previous != version else { return }
        if config.options.automaticEvents.firstLaunchOfVersion {
            emitAppEvent("app.firstLaunchOfVersion")
        }
        if config.options.automaticEvents.update, let previous, let bucket = Cohort.majorMinor(previous) {
            emitAppEvent("app.update", params: ["fromVersion": .string(bucket)])
        }
    }

    private func emitAppEvent(_ name: String, params: [String: ParamValue]? = nil) {
        guard let ts = BatchValidator.timestamp(dependencies.now()) else { return }
        capture(WireEvent(type: "event", ts: ts, name: name, params: params))
    }

    /// Buffers an event for sending. Returns whether the event was buffered or captured.
    @discardableResult
    private func capture(_ event: WireEvent, sequence: Bool = false) -> Bool {
        // Nothing may be buffered or sent while opted out or stopped.
        guard !optedOut, !stopped else { return false }
        var event = event
        if captureOnly || !configuredForCohort || !consentGranted {
            event.ts -= event.ts % 60
        }
        if captureOnly || (configuredForCohort && !consentGranted) {
            if debugEvents.count == 100 { debugEvents.removeFirst() }
            debugEvents.append(event)
            log("Event captured locally.")
            return true
        }
        if configuredForCohort {
            guard mailbox.canSend(cohortRevision: cohortRevision), let hash = resolveCohortHash() else { return false }
            event.cohortHash = hash
            if sequence, sessionSeq < BatchValidator.maxSafeInteger {
                sessionSeq += 1
                event.sessionSeq = sessionSeq
            }
        }
        guard let encoder, let data = try? eventEncoder.encode(event),
              data.count + encoder.overhead <= BatchValidator.maxBatchBytes
        else {
            log("Event exceeds the batch byte limit.")
            return false
        }

        if let tail = pending.last, !tail.ready {
            if tail.bytes + data.count + 1 + encoder.overhead <= BatchValidator.maxBatchBytes {
                pending[pending.count - 1].append(data)
                pending[pending.count - 1].ready = tail.events.count + 1 >= batchSize
                sendNext()
                return true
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
        return true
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
        let revision = configuredForCohort ? cohortRevision : nil
        guard !paused, !optedOut, !stopped, sending == nil, mailbox.canSend(cohortRevision: revision),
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
                guard mailbox.canSend(cohortRevision: revision) else { return }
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
        infoEmittedNames.removeAll()
        finishWaiters()
        // Preserve a server-imposed pause even if its batch was discarded.
    }

    func shutdown() {
        intervalTask?.cancel()
        retryTask?.cancel()
        discard()
    }

    private func startSession() {
        sessionSeq = 0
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
        infoEmittedNames.removeAll()
        let summary = session
        session = nil
        sessionSeq = 0
        if sessionsEnabled, let event = summary?.event(endingAt: dependencies.now()) {
            capture(event)
        }
    }
}
