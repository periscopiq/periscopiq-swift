#if os(macOS) || os(Linux)
import Foundation
import Testing
@testable import PeriscopIQ

@Suite
struct StorageGuardTests {
    @Test func guardPassesCleanSourcesAndRejectsStorageAndIdentifierViolations() throws {
        let temporaryRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("periscopiq-storage-guard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let source = temporaryRoot.appendingPathComponent("Sources/Probe.swift")
        try FileManager.default.createDirectory(
            at: source.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try "struct Probe {}".write(to: source, atomically: true, encoding: .utf8)

        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/check-zero-id-apis.sh")
        let clean = try runGuard(script: script, root: temporaryRoot)
        #expect(clean.status == 0)

        for violationSource in [
            "let value = UserDefaults.standard",
            "let value = FileManager.default",
            "let value = UIDevice.current.identifierForVendor",
            "let value = getifaddrs"
        ] {
            try violationSource.write(to: source, atomically: true, encoding: .utf8)
            let violation = try runGuard(script: script, root: temporaryRoot)
            #expect(violation.status != 0)
            #expect(violation.output.contains("Probe.swift"))
        }
    }

    @Test func allowlistExemptsOnlyCohortApisInListedFiles() throws {
        let temporaryRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("periscopiq-storage-guard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let source = temporaryRoot.appendingPathComponent("Sources/Probe.swift")
        let scripts = temporaryRoot.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(
            at: source.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try "Sources/Probe.swift\n".write(
            to: scripts.appendingPathComponent("check-zero-id-apis.allowlist"), atomically: true, encoding: .utf8
        )
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/check-zero-id-apis.sh")

        try "let value = UserDefaults(suiteName: \"x\")".write(to: source, atomically: true, encoding: .utf8)
        #expect(try runGuard(script: script, root: temporaryRoot).status == 0)
        for violationSource in ["let value = FileManager.default", "let value = getifaddrs"] {
            try violationSource.write(to: source, atomically: true, encoding: .utf8)
            #expect(try runGuard(script: script, root: temporaryRoot).status != 0)
        }
    }

    private func runGuard(script: URL, root: URL) throws -> (status: Int32, output: String) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, root.path]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
#endif
