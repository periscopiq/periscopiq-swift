import Foundation

/// Synchronous ingress for the public API. The worker applies commands in submission
/// order so a tracking call after configure or opt-out sees that change.
final class Engine: Sendable {
    struct Dependencies: Sendable {
        enum Timer: Sendable, Equatable { case interval, retry, background, inactivity }
        var transport: any Transport = URLSessionTransport()
        var now: @Sendable () -> Date = { Date() }
        /// Monotonic clock used for the session duration bucket. Never moves
        /// backward and is unaffected by wall-clock adjustments.
        var monotonicNow: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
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
        /// Compile configuration used to resolve `Options.testMode` when unset.
        var isDebugBuild: @Sendable () -> Bool = {
            #if DEBUG
            true
            #else
            false
            #endif
        }
        /// Probe for environment/preview/test-harness detection. Defaults to
        /// the platform-appropriate default probe.
        var environmentProbe: (any EnvironmentProbe)? = nil
        /// Cohort identifier source (Cohort mode only). `nil` resolves the
        /// platform source at first delivery. Zero-ID never touches it.
        var cohortIdentifierSource: (any CohortIdentifierSource)? = nil
        /// Internal persistence seams. The Zero-ID path never invokes any of
        /// them; tests inject recorders to prove that.
        var seams: PersistenceSeams? = nil
    }

    private let mailbox = Mailbox()
    private let dependencies: Dependencies
    private let worker: Task<Void, Never>
    private let diagnosticsState = DiagnosticsState()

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

    /// Ingress timestamps: every command is stamped here, before it enters the
    /// mailbox, so pipeline processing time never leaks into wire timestamps or
    /// session boundaries.
    private func ingress() -> (wall: Date, monotonic: ContinuousClock.Instant) {
        (dependencies.now(), dependencies.monotonicNow())
    }

    @discardableResult
    func configure(appID: String, ingestKey: String, options: Options) -> Bool {
        let (wall, mono) = ingress()
        // The environment is resolved asynchronously in the pipeline: the StoreKit
        // reading is async, and an explicit environment is always honoured.
        let resolved = options
        let shapeValid = Config.shapeValid(appID: appID, ingestKey: ingestKey, options: resolved)
        var shouldInstallDiagnostics = false
        if shapeValid {
            if diagnosticsState.configure(resolved.diagnostics, launchStart: ProcessStart.date() ?? wall) {
                shouldInstallDiagnostics = !resolved.optOutPreference
            } else if diagnosticsState.currentOptions != resolved.diagnostics {
                mailbox.submit(.invalid("E_DIAGNOSTICS_IGNORED"))
            }
        }
        mailbox.submit(.configure(appID: appID, ingestKey: ingestKey, options: resolved, wall: wall, monotonic: mono))
        return shouldInstallDiagnostics
    }

    func measure<T>(operation: String, _ body: () throws -> T) rethrows -> T {
        guard diagnosticsState.isEnabled(\.durations) else { return try body() }
        let start = ContinuousClock.now
        defer { recordMeasuredDuration(operation, start: start) }
        return try body()
    }

    func measure<T>(
        operation: String,
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        guard diagnosticsState.isEnabled(\.durations) else { return try await body() }
        let start = ContinuousClock.now
        defer { recordMeasuredDuration(operation, start: start) }
        return try await body()
    }

    func recordError(_ error: any Error) {
        guard diagnosticsState.isEnabled(\.errors) else { return }
        guard let redacted = RedactedError.make(from: error) else {
            mailbox.submit(.invalid("E_ERROR_TOKEN"))
            return
        }
        let timestamp = BatchValidator.timestamp(dependencies.now()) ?? -1
        let event = WireEvent(
            type: "error", ts: timestamp, name: redacted.name, domain: redacted.domain, code: redacted.code
        )
        mailbox.submit(.diagnostic(event))
    }

    func noteLaunchContext(activeAtConfigure: Bool, backgroundLaunch: Bool, prewarmed: Bool) {
        diagnosticsState.evaluateLaunchContext(
            activeAtConfigure: activeAtConfigure, backgroundLaunch: backgroundLaunch, prewarmed: prewarmed
        )
    }

    func recordLaunchTimeIfEnabled() {
        guard let milliseconds = diagnosticsState.takeLaunchMilliseconds(
            processStart: ProcessStart.date(), now: dependencies.now()
        ) else { return }
        submitDiagnosticDuration(DiagnosticNames.launchTime, milliseconds: milliseconds)
    }

    /// Only the resolved hang source is accepted, so one stall is never counted twice.
    func recordHang(milliseconds: Double, source: HangSource) {
        guard diagnosticsState.hangSource == source else { return }
        submitDiagnosticDuration(DiagnosticNames.hang, milliseconds: milliseconds)
    }

    private func recordMeasuredDuration(_ operation: String, start: ContinuousClock.Instant) {
        submitDiagnosticDuration(operation, milliseconds: DurationHistogram.milliseconds(start.duration(to: .now)))
    }

    private func submitDiagnosticDuration(_ name: String, milliseconds: Double) {
        let timestamp = BatchValidator.timestamp(dependencies.now()) ?? -1
        guard let bucket = DurationHistogram.bucket(milliseconds: milliseconds) else {
            mailbox.submit(.invalid("E_DURATION"))
            return
        }
        if let code = BatchValidator.diagnosticDurationValidationCode(name: name, ts: timestamp, bucket: bucket) {
            mailbox.submit(.invalid(code))
            return
        }
        let event = WireEvent(type: "value", ts: timestamp, name: name, durationBucket: bucket)
        mailbox.submit(.diagnostic(event))
    }

    func track(_ type: EventType, _ name: String, ts: Int64?, params: [String: ParamValue]?, value: Double? = nil, unit: String? = nil) {
        let (wall, mono) = ingress()
        let timestamp = ts ?? BatchValidator.timestamp(wall) ?? -1
        if let code = BatchValidator.eventValidationCode(
            type: type, name: name, ts: timestamp, params: params, value: value, unit: unit
        ) {
            mailbox.submit(.invalid(code))
            return
        }
        mailbox.submit(.event(
            WireEvent(type: type.wireValue, ts: timestamp, name: name, params: params, value: value, unit: unit),
            explicitTimestamp: ts != nil, wall: wall, monotonic: mono
        ))
    }

    /// Records an aggregate-only stage→stage edge inside one named flow (#257).
    /// Never carries a name, sessionSeq, or (in Zero-ID) a cohortHash.
    func transition(flow: String, from: String, to: String, ts: Int64?, stepIndex: Int?, params: [String: ParamValue]?) {
        let (wall, mono) = ingress()
        let timestamp = ts ?? BatchValidator.timestamp(wall) ?? -1
        if let code = BatchValidator.transitionValidationCode(
            flow: flow, from: from, to: to, ts: timestamp, stepIndex: stepIndex, params: params
        ) {
            mailbox.submit(.invalid(code))
            return
        }
        let event = WireEvent(
            type: "transition", ts: timestamp, params: params,
            flow: flow, from: from, to: to, stepIndex: stepIndex
        )
        mailbox.submit(.transition(event, explicitTimestamp: ts != nil, wall: wall, monotonic: mono))
    }

    /// Records an `info` event (spec §3). The dedup and delivery happen in the pipeline;
    /// this ingress only computes the wire data and validates the API boundary.
    func info(_ name: String, _ value: InfoValue, ts: Int64?) {
        let (wall, mono) = ingress()
        let timestamp = ts ?? BatchValidator.timestamp(wall) ?? -1
        if let code = BatchValidator.infoValidationCode(name: name, value: value, ts: timestamp) {
            mailbox.submit(.invalid(code))
            return
        }
        let event = WireEvent(type: "info", ts: timestamp, name: name, infoValue: value)
        mailbox.submit(.info(event, explicitTimestamp: ts != nil, wall: wall, monotonic: mono))
    }

    /// Sets a cross-device identifier for the cohort hash (Cohort mode only).
    /// `nil` reverts to the platform default. Zero-ID ignores the call — the
    /// identifier source is never read or created.
    func setUserIdentifier(_ identifier: String?) {
        mailbox.setUserIdentifier(identifier)
    }

    /// Enables normal collection after a `.none` configuration (sdk-spec §8).
    /// Resolves after the in-process transition has finished. The durable
    /// switch is host-owned — this is not persisted by the SDK.
    func enableCollection() async {
        await withCheckedContinuation { continuation in
            mailbox.enableCollection(continuation)
        }
    }

    func background() {
        let (wall, mono) = ingress()
        mailbox.submit(.background(wall: wall, monotonic: mono))
    }

    /// Ends the foreground session and flushes — one ordered operation, behind a single
    /// ticket so callers can cancel it as a whole (e.g. the UIKit background-task
    /// expiration handler). The flush carries the 10-second background deadline.
    func backgroundAndFlush() async {
        let (wall, mono) = ingress()
        let ticket = FlushTicket()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                mailbox.submit(.backgroundFlush(ticket, continuation: continuation, wall: wall, monotonic: mono))
            }
        } onCancel: {
            ticket.cancel()
            mailbox.submit(.cancelFlush(ticket))
        }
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

    func foreground() {
        let (wall, mono) = ingress()
        mailbox.submit(.foreground(wall: wall, monotonic: mono))
    }

    /// Stops sending and discards buffered events. Resolves after the host
    /// opt-out store callback — if any — has finished.
    func optOut() async {
        DiagnosticsRuntime.stop()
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
        DiagnosticsRuntime.install(diagnosticsState.currentOptions)
    }
}

private final class FlushTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

private enum Command: Sendable {
    case configure(appID: String, ingestKey: String, options: Options, wall: Date, monotonic: ContinuousClock.Instant)
    case event(WireEvent, explicitTimestamp: Bool, wall: Date, monotonic: ContinuousClock.Instant)
    case diagnostic(WireEvent)
    case info(WireEvent, explicitTimestamp: Bool, wall: Date, monotonic: ContinuousClock.Instant)
    case transition(WireEvent, explicitTimestamp: Bool, wall: Date, monotonic: ContinuousClock.Instant)
    case invalid(String)
    case flush(FlushTicket, CheckedContinuation<Void, Never>, background: Bool)
    case cancelFlush(FlushTicket)
    case foreground(wall: Date, monotonic: ContinuousClock.Instant)
    case background(wall: Date, monotonic: ContinuousClock.Instant)
    case backgroundFlush(FlushTicket, continuation: CheckedContinuation<Void, Never>, wall: Date, monotonic: ContinuousClock.Instant)
    case optOut(CheckedContinuation<Void, Never>)
    case optIn(Int, CheckedContinuation<Void, Never>)
    case setUserIdentifier(String?)
    case enableCollection(CheckedContinuation<Void, Never>)
    /// `generation` identifies the timer it armed; only the matching generation is
    /// applied, which is what makes expiration serialized with the rest of the queue.
    case inactivityExpiry(generation: Int, wall: Date, monotonic: ContinuousClock.Instant)

    var isTracking: Bool {
        switch self {
        case .event, .diagnostic, .info, .transition: true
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

    func setUserIdentifier(_ identifier: String?) {
        lock.withLock { commands.append(.setUserIdentifier(identifier)) }
        signal.yield()
    }

    func enableCollection(_ continuation: CheckedContinuation<Void, Never>) {
        lock.withLock { commands.append(.enableCollection(continuation)) }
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

    func canSend() -> Bool {
        lock.withLock { sendingAllowed }
    }

    func finish() { signal.finish() }
}

private actor Pipeline {
    private struct Batch {
        let id: Int
        let idempotencyKey: String
        var events: [Data] = []
        var bytes = 0
        var ready = false
        var attempts = 0

        init(id: Int, idempotencyKey: String = UUID().uuidString.lowercased(), ready: Bool = false, attempts: Int = 0) {
            self.id = id
            self.idempotencyKey = idempotencyKey
            self.ready = ready
            self.attempts = attempts
        }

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
    private var inactivityGeneration = 0
    private var context: ContextInfo?
    private var cohortIdentifierSource: (any CohortIdentifierSource)? = nil
    private var sessionSeq: Int64 = 0
    private var infoEmittedNames: Set<String> = []
    private var isForeground = false
    private var hasBackgrounded = false
    private var checkedLaunchVersion = false
    private var collectionEnabled = true
    private var explicitUserIdentifier: String? = nil
    private var cachedIdentifier: String? = nil
    private var cachedCohortHash: String? = nil

    /// Maximum distinct info names admitted per session. A name admitted is dropped with
    /// a fixed diagnostic once the cap is reached; the cap keeps the per-session dedup set
    /// bounded (sdk-spec §3.2).
    static let maxInfoNamesPerSession = 100

    init(dependencies: Engine.Dependencies, mailbox: Mailbox) {
        self.dependencies = dependencies
        self.mailbox = mailbox
    }

    private func legacyCleanup() -> (any LegacySeedCleanup)? {
        if let seam = dependencies.seams?.legacySeedCleanup { return seam }
        #if canImport(Security)
        return CohortIdentifier.LegacyKeychainSeedCleanup()
        #else
        return nil
        #endif
    }

    private func identifierSource() -> any CohortIdentifierSource {
        if let source = cohortIdentifierSource { return source }
        if let source = dependencies.cohortIdentifierSource {
            cohortIdentifierSource = source
            return source
        }
        let source = CohortIdentifier.platformSource(appID: config?.appID ?? "")
        cohortIdentifierSource = source
        return source
    }

    private var configuredForCohort: Bool { config?.options.privacyMode == .cohort }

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
        case .configure(let appID, let ingestKey, let options, let wall, let mono):
            await configure(appID: appID, ingestKey: ingestKey, options: options, wall: wall, monotonic: mono)
        case .event(let event, let explicitTimestamp, let wall, let mono):
            if canTrack(event, explicitTimestamp: explicitTimestamp) {
                track(event, wall: wall, monotonic: mono)
            }
        case .diagnostic(let event):
            if canTrack(event, explicitTimestamp: false) {
                capture(event, includeCohortIdentity: event.type != "error")
            }
        case .info(let event, let explicitTimestamp, let wall, let mono):
            if canTrack(event, explicitTimestamp: explicitTimestamp) {
                trackInfo(event, wall: wall, monotonic: mono)
            }
        case .transition(let event, let explicitTimestamp, _, _):
            if canTrack(event, explicitTimestamp: explicitTimestamp) {
                capture(event)
            }
        case .invalid(let code):
            if config == nil {
                log("Event dropped before configuration.")
            } else {
                log("Event dropped (" + code + ").")
            }
        case .flush(let ticket, let continuation, let background):
            if ticket.isCancelled {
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
        case .foreground(let wall, let mono):
            guard config != nil, !isForeground else { return }
            isForeground = true
            endSession(at: wall, monotonic: mono)
            guard !optedOut, !stopped, collectionEnabled else { return }
            if configuredForCohort && !captureOnly && resolveCohortHash() == nil { return }
            startSession(at: wall, monotonic: mono)
            if config?.options.automaticEvents.foreground == true {
                emitAppEvent("app.foreground", params: nil, ts: wall)
            }
        case .background(let wall, let mono):
            guard config != nil else { return }
            isForeground = false
            hasBackgrounded = true
            endSession(at: wall, monotonic: mono)
        case .backgroundFlush(let ticket, let continuation, let wall, let mono):
            if ticket.isCancelled {
                continuation.resume()
                return
            }
            guard config != nil else {
                continuation.resume()
                return
            }
            isForeground = false
            hasBackgrounded = true
            endSession(at: wall, monotonic: mono)
            let deadline = Task { [weak self, sleep = dependencies.sleep] in
                do { try await sleep(10, .background) } catch { return }
                await self?.cancelFlush(ticket)
            }
            waiters.append(Waiter(ticket: ticket, through: lastBatchID, continuation: continuation, deadline: deadline))
            flushReadyBatches()
        case .optOut(let continuation):
            optedOut = true
            explicitUserIdentifier = nil
            cachedIdentifier = nil
            cachedCohortHash = nil
            cohortIdentifierSource = nil
            discard()
            await config?.options.optOutStore?.save(true)
            continuation.resume()
        case .optIn(let revision, let continuation):
            optedOut = false
            await config?.options.optOutStore?.save(false)
            mailbox.allowSending(at: revision)
            sendNext()
            continuation.resume()
        case .setUserIdentifier(let identifier):
            applySetUserIdentifier(identifier)
        case .enableCollection(let continuation):
            collectionEnabled = true
            sendNext()
            continuation.resume()
        case .inactivityExpiry(let generation, let wall, let mono):
            guard generation == inactivityGeneration else { return }
            endSession(at: wall, monotonic: mono)
        }
    }

    private func configure(appID: String, ingestKey: String, options: Options, wall: Date, monotonic: ContinuousClock.Instant) async {
        // A configured app instance has a single configuration, including after a
        // terminal ingest response. An invalid initial call may be corrected.
        guard self.config == nil else { return }
        var resolved = options
        if resolved.environment == nil {
            resolved.environment = await probe.environment()
        }
        guard let config = Config(appID: appID, ingestKey: ingestKey, options: resolved) else {
            log("Configuration rejected.")
            return
        }
        // Apply the host-supplied durable opt-out preference before any event or send.
        if config.options.optOutPreference {
            optedOut = true
            explicitUserIdentifier = nil
            cachedIdentifier = nil
            cachedCohortHash = nil
            cohortIdentifierSource = nil
            discard()
        }
        self.config = config
        collectionEnabled = config.options.preConsentCollection != .none
        if !collectionEnabled {
            log("Collection disabled (preConsentCollection: .none).")
        }
        context = await dependencies.context()
        if !captureOnly {
            guard let context,
                  let encoder = try? BatchEncoder(
                    appID: config.appID, environment: config.options.environment!,
                    privacyMode: config.options.privacyMode, context: context,
                    testMode: config.options.resolvedTestMode(isDebugBuild: dependencies.isDebugBuild())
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
            if configuredForCohort, !optedOut, collectionEnabled, let cleanup = legacyCleanup() {
                cleanup.deleteLegacySeed(appID: config.appID)
            }
        }
        if config.options.automaticEvents.launch {
            emitAppEvent("app.launch", params: ["launch": .string("cold")], ts: wall)
        }
        checkLaunchVersion(ts: wall)
    }

    private func canTrack(_ event: WireEvent, explicitTimestamp: Bool) -> Bool {
        guard config != nil else {
            log("Event dropped before configuration.")
            return false
        }
        guard !optedOut, !stopped, collectionEnabled else { return false }
        if configuredForCohort, !captureOnly, event.type != "error", resolveCohortHash() == nil { return false }
        if explicitTimestamp, !configuredForCohort, event.ts % 60 != 0 {
            log("Event dropped (E_TS_PRECISION).")
            return false
        }
        return true
    }

    private func track(_ event: WireEvent, wall: Date, monotonic: ContinuousClock.Instant) {
        if isForeground || !hasBackgrounded {
            if session == nil { startSession(at: wall, monotonic: monotonic) } else { resetInactivityTimer() }
            if sessionsEnabled { session?.record(event) }
        }
        capture(event, sequence: session != nil)
    }

    private func trackInfo(_ event: WireEvent, wall: Date, monotonic: ContinuousClock.Instant) {
        guard let name = event.name, isForeground || !hasBackgrounded else { return }
        // Info can be the first event in a session, but only custom tracking calls
        // count as activity that extends a running session.
        if session == nil { startSession(at: wall, monotonic: monotonic) }
        guard !infoEmittedNames.contains(name) else { return }
        guard infoEmittedNames.count < Self.maxInfoNamesPerSession else {
            log("Info dropped (admission cap reached).")
            return
        }
        if capture(event) {
            infoEmittedNames.insert(name)
        }
    }

    // MARK: - Cohort mode

    private func applySetUserIdentifier(_ identifier: String?) {
        guard configuredForCohort else {
            if identifier != nil { log("setUserIdentifier ignored (Zero-ID mode).") }
            explicitUserIdentifier = nil
            return
        }
        guard !optedOut, !stopped, collectionEnabled else { return }
        if let identifier, identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            log("setUserIdentifier ignored (identifier must not be empty).")
            return
        }
        guard identifier != explicitUserIdentifier else { return }
        // Never send an outstanding batch or summary under a replacement identity.
        discard()
        explicitUserIdentifier = identifier
        cachedIdentifier = nil
        cachedCohortHash = nil
    }

    private func resolveNamedIdentifier() -> String? {
        // The raw identifier — explicit override, or the platform source.
        // Never leaves the device; only its hash is sent.
        if let explicit = explicitUserIdentifier { return explicit }
        if let cached = cachedIdentifier { return cached }
        let appID = config?.appID ?? ""
        guard let identifier = identifierSource().identifier(appID: appID, appVersion: context?.appVersion),
              !identifier.isEmpty else { return nil }
        cachedIdentifier = identifier
        return identifier
    }

    private func resolveCohortHash() -> String? {
        if let cached = cachedCohortHash { return cached }
        guard let identifier = resolveNamedIdentifier() else {
            log("Cohort identifier unavailable.")
            return nil
        }
        let hash = Cohort.hash(identifier: identifier, clientSalt: config?.options.clientSalt ?? "")
        cachedCohortHash = hash
        return hash
    }

    // MARK: - Automatic lifecycle events

    private func checkLaunchVersion(ts: Date) {
        // Version history is read-only host-owned input, consulted in both
        // Cohort and Zero-ID modes when the host supplies a VersionStore and
        // enables either version event. Zero-ID without a host store never
        // emits these events and never touches any storage seam.
        guard let config, let version = context?.appVersion, !checkedLaunchVersion, !optedOut, !stopped, collectionEnabled,
              config.options.automaticEvents.firstLaunchOfVersion || config.options.automaticEvents.update,
              let store = config.options.versionStore
        else { return }

        checkedLaunchVersion = true
        let previous = store.lastSeenVersion()
        guard previous != version else { return }
        if config.options.automaticEvents.firstLaunchOfVersion {
            emitAppEvent("app.firstLaunchOfVersion", params: nil, ts: ts)
        }
        if config.options.automaticEvents.update, let previous, let bucket = Cohort.majorMinor(previous) {
            emitAppEvent("app.update", params: ["fromVersion": .string(bucket)], ts: ts)
        }
    }

    private func emitAppEvent(_ name: String, params: [String: ParamValue]? = nil, ts: Date) {
        guard let ts = BatchValidator.timestamp(ts) else { return }
        capture(WireEvent(type: "event", ts: ts, name: name, params: params))
    }

    /// Buffers an event for sending. Returns whether the event was buffered or captured.
    @discardableResult
    private func capture(
        _ event: WireEvent, sequence: Bool = false, includeCohortIdentity: Bool = true
    ) -> Bool {
        // Nothing may be buffered or sent while opted out, stopped or collection is disabled.
        guard !optedOut, !stopped, collectionEnabled else { return false }
        var event = event
        if captureOnly || !configuredForCohort {
            event.ts -= event.ts % 60
        }
        if captureOnly {
            if debugEvents.count == 100 { debugEvents.removeFirst() }
            debugEvents.append(event)
            log("Event captured locally.")
            return true
        }
        if configuredForCohort, includeCohortIdentity {
            guard let hash = resolveCohortHash() else { return false }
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
        guard !paused, !optedOut, !stopped, collectionEnabled, sending == nil, mailbox.canSend(),
              let config, let encoder, pending.first?.ready == true
        else { return }

        var batch = pending.removeFirst()
        batch.attempts += 1
        sending = batch
        let request = TransportRequest(
            url: config.endpoint,
            headers: [
                "Authorization": "Bearer " + config.ingestKey,
                "Content-Type": "application/json",
                "Idempotency-Key": batch.idempotencyKey,
            ],
            body: encoder.encode(batch.events)
        )
        sendTask = Task { [weak self, transport = dependencies.transport] in
            let response: TransportResponse?
            do {
                try Task.checkCancellation()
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
            if batch.events.count == 1 {
                log("Ingest rejected an oversized event (413).")
            } else {
                log("Ingest rejected an oversized batch (413); retrying smaller batches.")
                batchSize = max(1, batchSize / 2)
                pending = shrinkBatches([batch] + pending)
                enforceQueueLimit()
            }
        case 429:
            let hint = response?.retryAfterSeconds
            let delay = hint.flatMap { $0.isFinite && $0 >= 0 ? min($0, URLSessionTransport.maxRetryAfterSeconds) : nil }
                ?? backoff(batch.attempts)
            retry(batch)
            pause(delay)
        case 0, 408, 500...599:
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

    private func shrinkBatches(_ batches: [Batch]) -> [Batch] {
        batches.flatMap { batch -> [Batch] in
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
        let waiter = waiters.remove(at: index)
        waiter.deadline?.cancel()
        waiter.continuation.resume()
        // A background flush evicts only its own batch boundary — later foreground
        // events and the new session must survive the deadline or manual cancel.
        if waiter.deadline != nil {
            evictCoveredBatches(through: waiter.through)
        }
        sendNext()
    }

    private func evictCoveredBatches(through: Int) {
        if let current = sending, current.id <= through {
            sendTask?.cancel()
            sendTask = nil
            sending = nil
        }
        pending.removeAll { $0.id <= through }
    }

    private func discard() {
        inactivityGeneration += 1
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

    private func startSession(at wall: Date, monotonic: ContinuousClock.Instant) {
        sessionSeq = 0
        session = SessionSummary(start: monotonic)
        resetInactivityTimer()
    }

    private func resetInactivityTimer() {
        inactivityGeneration += 1
        let generation = inactivityGeneration
        inactivityTask?.cancel()
        inactivityTask = Task { [weak self, sleep = dependencies.sleep] in
            do { try await sleep(300, .inactivity) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.submitInactivityExpiry(generation)
        }
    }

    private func submitInactivityExpiry(_ generation: Int) {
        let wall = dependencies.now()
        let mono = dependencies.monotonicNow()
        mailbox.submit(.inactivityExpiry(generation: generation, wall: wall, monotonic: mono))
    }

    private func endSession(at wall: Date, monotonic: ContinuousClock.Instant) {
        inactivityGeneration += 1
        inactivityTask?.cancel()
        infoEmittedNames.removeAll()
        let summary = session
        session = nil
        sessionSeq = 0
        if sessionsEnabled, let event = summary?.event(endingAt: monotonic, ts: wall) {
            capture(event)
        }
    }
}
