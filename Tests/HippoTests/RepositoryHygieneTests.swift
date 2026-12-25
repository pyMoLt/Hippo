import Foundation
import Testing
@testable import HippoCore

/// The repository contains no machine paths, and data of the former app name still migrates.
@Suite("Repository hygiene & migration compatibility")
struct RepositoryHygieneTests {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test("No tracked source, script or README contains an absolute home path")
    func noAbsoluteHomePaths() throws {
        let pattern = try Regex(#"/Users/[A-Za-z0-9._-]+/"#)
        var offenders: [String] = []
        for folder in ["Sources", "Tests", "Scripts"] {
            let root = Self.repository.appendingPathComponent(folder)
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            while let url = files?.nextObject() as? URL {
                guard ["swift", "sh", "py", "patch"].contains(url.pathExtension), url.path != #filePath else { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                if text.contains(pattern) { offenders.append(url.lastPathComponent) }
            }
        }
        let readme = try String(contentsOf: Self.repository.appendingPathComponent("README.md"), encoding: .utf8)
        if readme.contains(pattern) { offenders.append("README.md") }
        #expect(offenders.isEmpty, "Absolute home paths in \(offenders)")
    }

    @Test("The former app name appears in Sources only in LegacyMigration")
    func formerNameOnlyInMigration() throws {
        let former = LegacyMigration.legacyFolderName.lowercased()
        var offenders: Set<String> = []
        let files = FileManager.default.enumerator(at: Self.repository.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "swift", url.lastPathComponent != "LegacyMigration.swift" else { continue }
            if try String(contentsOf: url, encoding: .utf8).lowercased().contains(former) { offenders.insert(url.lastPathComponent) }
        }
        #expect(offenders.isEmpty, "Former name in \(offenders)")
    }

    @Test("Environment variables of the former app name keep working as fallback")
    func legacyEnvironmentFallback() {
        let old = "\(LegacyMigration.legacyFolderName.uppercased())_SOCKET"
        #expect(LegacyMigration.environment("SOCKET", [old: "/tmp/old.sock"]) == "/tmp/old.sock")
        #expect(LegacyMigration.environment("SOCKET", [old: "/tmp/old.sock", "HIPPO_SOCKET": "/tmp/new.sock"]) == "/tmp/new.sock")
        #expect(LegacyMigration.environment("SOCKET", [:]) == nil)
    }
}
