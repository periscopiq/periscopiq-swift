import Foundation
import Testing
@testable import PeriscopIQ

@Suite(.timeLimit(.minutes(1)))
struct StorageTests {

    private func makeLifecycle(mode: PrivacyMode = .zeroId) -> (test: TestEngine, recorder: RecordingSeam, stub: StubCohortIdentifierSource) {
        let recorder = RecordingSeam()
        let stub = StubCohortIdentifierSource(raw: "test-identifier")
        let seams = PersistenceSeams(defaults: recorder, legacySeedCleanup: recorder, files: recorder)
        var options = Options()
        options.privacyMode = mode
        options.debugLogging = false
        let test = TestEngine(options: options, seams: seams, identifierSource: stub, automaticEvents: AutomaticEvents(
            firstLaunchOfVersion: true, update: true
        ))
        return (test, recorder, stub)
    }

    @Test func zeroIdWritesNothingThroughAnyPersistenceSeam() async throws {
        let (test, recorder, stub) = makeLifecycle()

        // Full lifecycle: tracking → explicit flush → session end → opt-out →
        // opt-in → final flush.
        test.engine.foreground()
        test.track("view_a")
        test.track("feature_b")
        await test.engine.flush()
        test.engine.background()
        await test.engine.flush(background: true) // ends the session

        await test.engine.optOut()
        await test.engine.flush()
        await test.engine.optIn()
        await test.engine.flush()

        // The SDK itself invoked no storage seam — not once.
        #expect(recorder.allCalls.isEmpty)
        // And in Zero-ID the identifier source is never built or resolved —
        // no IDFV, no UserDefaults, no Keychain.
        #expect(stub.calls == 0)
        // Sanity: the lifecycle actually delivered traffic (views + session).
        let requests = await test.transport.requests
        #expect(requests.isEmpty == false)
        let bodies = requests.compactMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0.body) }
        let eventTypes = bodies.flatMap { $0["events"].flatMap { asArray(of: $0) } ?? [] }
        let names = eventTypes.compactMap { asObject(of: $0)?["name"] }
        #expect(names.contains(.string("app.launch")))
        #expect(names.contains(.string("app.foreground")))
        #expect(!names.contains(.string("app.firstLaunchOfVersion")))
        #expect(!names.contains(.string("app.update")))
        #expect(names.contains { $0 == .string("view_a") })
        #expect(names.contains { $0 == .string("feature_b") })
        let sessionEvents = eventTypes.filter { asObject(of: $0)?["type"] == .string("session") }
        #expect(sessionEvents.count == 1)

        // Zero-ID: no wire event may carry any identifier field.
        for event in eventTypes {
            guard let fields = asObject(of: event) else { continue }
            #expect(fields["cohortHash"] == nil)
            #expect(fields["sessionSeq"] == nil)
        }
    }

    @Test func zeroIdWithFreshHostVersionStoreTouchesNoSeamsAndSendsNoIdentifiers() async throws {
        let recorder = RecordingSeam()
        let stub = StubCohortIdentifierSource(raw: "test-identifier")
        let seams = PersistenceSeams(defaults: recorder, legacySeedCleanup: recorder, files: recorder)
        let store = MemoryVersionStore(nil)
        var options = Options()
        options.privacyMode = .zeroId
        options.debugLogging = false
        options.versionStore = store
        let test = TestEngine(
            options: options,
            seams: seams,
            identifierSource: stub,
            automaticEvents: AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: false)
        )

        await test.engine.flush()

        #expect(recorder.allCalls.isEmpty)
        #expect(stub.calls == 0)
        #expect(store.lastSeenVersion() == nil)
        let requests = await test.transport.requests
        #expect(requests.count == 1)
        let bodies = requests.compactMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0.body) }
        let eventTypes = bodies.flatMap { $0["events"].flatMap { asArray(of: $0) } ?? [] }
        let names = eventTypes.compactMap { asObject(of: $0)?["name"] }
        #expect(names == [.string("app.firstLaunchOfVersion")])
        for event in eventTypes {
            guard let fields = asObject(of: event) else { continue }
            #expect(fields["cohortHash"] == nil)
            #expect(fields["sessionSeq"] == nil)
        }
    }

    @Test func zeroIdWithPriorHostVersionStoreTouchesNoSeamsAndSendsNoIdentifiers() async throws {
        let recorder = RecordingSeam()
        let stub = StubCohortIdentifierSource(raw: "test-identifier")
        let seams = PersistenceSeams(defaults: recorder, legacySeedCleanup: recorder, files: recorder)
        let store = MemoryVersionStore("1.0.0")
        var options = Options()
        options.privacyMode = .zeroId
        options.debugLogging = false
        options.versionStore = store
        let test = TestEngine(
            options: options,
            seams: seams,
            identifierSource: stub,
            automaticEvents: AutomaticEvents(launch: false, foreground: false, firstLaunchOfVersion: true, update: true)
        )

        await test.engine.flush()

        #expect(recorder.allCalls.isEmpty)
        #expect(stub.calls == 0)
        #expect(store.lastSeenVersion() == "1.0.0")
        let requests = await test.transport.requests
        #expect(requests.count == 1)
        let bodies = requests.compactMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0.body) }
        let eventTypes = bodies.flatMap { $0["events"].flatMap { asArray(of: $0) } ?? [] }
        let objects = eventTypes.compactMap { asObject(of: $0) }
        #expect(objects.map { $0["name"] } == [.string("app.firstLaunchOfVersion"), .string("app.update")])
        #expect(objects.last?["params"] == .object(["fromVersion": .string("1.0")]))
        for fields in objects {
            #expect(fields["cohortHash"] == nil)
            #expect(fields["sessionSeq"] == nil)
        }
    }

    @Test func cohortLifecycleUsesOnlyTheOneTimeLegacyCleanup() async {
        let (test, recorder, stub) = makeLifecycle(mode: .cohort)
        test.engine.foreground()
        test.track("before_configure")
        test.engine.info("theme", .token("dark"), ts: nil)
        test.engine.background()
        await test.engine.flush(background: true)
        // Cohort mode's only seam call is the one-time legacy seed deletion at
        // configure time — no defaults, no files, nothing else.
        #expect(recorder.allCalls == ["legacySeedCleanup.deleteLegacySeed"])
        // The identifier source was resolved once and lazily, at first delivery.
        #expect(stub.calls == 1)
    }

    private func asArray(of value: JSONValue) -> [JSONValue]? {
        if case .array(let events) = value { return events }
        return nil
    }

    private func asObject(of value: JSONValue) -> [String: JSONValue]? {
        if case .object(let fields) = value { return fields }
        return nil
    }
    #if !os(Linux)
    @Test(arguments: [PrivacyMode.zeroId, .cohort])
    func zeroIdAndCohortWriteNothingToSharedDefaultsOrFilesystem(mode: PrivacyMode) async throws {
        let defaultsBefore = snapshotDefaults()
        let before = snapshotTopLevelEntries()

        let (test, recorder, stub) = makeLifecycle(mode: mode)
        test.engine.foreground()
        test.track("view_a")
        test.track("feature_b")
        await test.engine.flush()
        test.engine.background()
        await test.engine.flush(background: true)
        await test.engine.optOut()
        await test.engine.flush()
        await test.engine.optIn()
        await test.engine.flush()

        // Cohort mode additionally performs the one-time legacy seed deletion
        // and resolves the identifier once at first delivery.
        let expectedCalls = mode == .cohort ? ["legacySeedCleanup.deleteLegacySeed"] : []
        #expect(recorder.allCalls == expectedCalls)
        #expect(stub.calls == (mode == .cohort ? 1 : 0))
        // The shared UserDefaults domain must be unchanged throughout.
        #expect(snapshotDefaults() == defaultsBefore)

        // No new file whose name carries the SDK's brand may appear in the
        // temporary directory or the app-family Library dirs.
        let after = snapshotTopLevelEntries()
        let sdkNamed = Set(after.keys).subtracting(Set(before.keys)).filter {
            $0.localizedCaseInsensitiveContains("PeriscopIQ")
        }
        #expect(sdkNamed.isEmpty, Comment(rawValue: sdkNamed.joined(separator: ", ")))
    }

    #endif

    #if !os(Linux)
    /// Top-level entries of the temp directory and the app-family Library
    /// subdirectories, keyed by "<dir>:<name>" for stable line-by-line compares.
    private func snapshotTopLevelEntries() -> [String: String] {
        var snapshot: [String: String] = [:]
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let roots: [(String, URL)] = [
            ("tmp", URL(fileURLWithPath: NSTemporaryDirectory())),
            ("caches", home.appendingPathComponent("Library/Caches")),
            ("application-support", home.appendingPathComponent("Library/Application Support"))
        ]
        for (label, root) in roots {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil
            ) else { continue }
            for entry in entries.sorted(by: { $0.path < $1.path }) {
                snapshot["\(label):\(entry.lastPathComponent)"] = entry.path
            }
        }
        return snapshot
    }

    private func snapshotDefaults() -> String {
        // A canonical string of the raw defaults values (sorted keys) — a stable
        // comparison target for the "no writes" assertion.
        func canonical(_ value: Any) -> String {
            switch value {
            case let dict as [String: Any]:
                let keys = dict.keys.sorted()
                return "{" + keys.map { "\"\($0)\":" + canonical(dict[$0]!) }.joined(separator: ",") + "}"
            case let array as [Any]:
                return "[" + array.map { canonical($0) }.joined(separator: ",") + "]"
            case let number as NSNumber:
                return number.stringValue
            case let string as String:
                return "\"\(string)\""
            case let url as URL:
                return "\"\(url.absoluteString)\""
            case let date as Date:
                return "\"\(date.timeIntervalSince1970)\""
            case let data as Data:
                return "\"\(data.count)\""
            default:
                return "\"\(String(describing: value))\""
            }
        }
        let representation = UserDefaults.standard.dictionaryRepresentation()
        return canonical(representation)
    }
    #endif
}
