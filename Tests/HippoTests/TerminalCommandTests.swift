import Foundation
import Testing
@testable import HippoCore

@Suite("Short command in the Terminal")
struct TerminalCommandTests {
    final class Log: @unchecked Sendable { var scripts: [String] = []; var refuses = false }

    /// A folder with a space and a quote in its path; `asAdministrator` runs the script without a password.
    private func make(_ log: Log = Log(), folders: Int = 2) throws -> (root: URL, command: TerminalCommand, folders: [String]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hippo it's \(UUID().uuidString)")
        let app = root.appendingPathComponent("Hippo.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let tool = app.appendingPathComponent("hippo-cli")
        try Data("#!/bin/sh\necho works\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let bins = (0..<folders).map { root.appendingPathComponent("bin \($0)").path }
        for bin in bins.dropFirst() { try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true) }
        let command = TerminalCommand(tool: tool.path, folders: bins) { script, _ in
            if log.refuses { throw TerminalCommand.Failure.cancelled }
            log.scripts.append(script)
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/bin/sh"); process.arguments = ["-c", script]
            try process.run(); process.waitUntilExit()
            if process.terminationStatus != 0 { throw TerminalCommand.Failure.failed(script) }
        }
        return (root, command, bins)
    }

    @Test("Set up and removed, with a password only where it is needed", arguments: TerminalCommand.Name.allCases)
    func roundTrip(name: TerminalCommand.Name) throws {
        let log = Log(), (root, command, bins) = try make(log)
        defer { try? FileManager.default.removeItem(at: root) }
        // The first folder does not exist yet: the way of a fresh Mac.
        #expect(command.state(name) == .missing && command.needsPassword(name))
        try command.install(name, reason: "")
        #expect(command.state(name) == .installed && log.scripts.count == 1)
        let process = Process(), out = Pipe(); process.executableURL = URL(fileURLWithPath: bins[0] + "/" + name.rawValue); process.standardOutput = out
        try process.run(); process.waitUntilExit()
        #expect(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "works\n")
        try command.remove(name, reason: "")
        #expect(command.state(name) == .missing && log.scripts.count == 1, "the folder is writable now")
    }

    @Test("A second name goes where the first one is")
    func sameFolder() throws {
        let log = Log(), (root, command, bins) = try make(log)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(atPath: bins[1] + "/hippo-cli", withDestinationPath: command.tool)
        #expect(command.state(.hippoCLI) == .installed && !command.needsPassword(.hippo))
        try command.install(.hippo, reason: "")
        #expect(FileManager.default.fileExists(atPath: bins[1] + "/hippo") && log.scripts.isEmpty)
    }

    @Test("Another program with this name stays untouched, a link to a moved Hippo is renewed")
    func foreign() throws {
        let (root, command, bins) = try make()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("other".utf8).write(to: URL(fileURLWithPath: bins[1] + "/hippo"))
        #expect(command.state(.hippo) == .taken)
        #expect(throws: TerminalCommand.Failure.taken) { try command.install(.hippo, reason: "") }
        try command.remove(.hippo, reason: "")
        #expect(try String(contentsOfFile: bins[1] + "/hippo", encoding: .utf8) == "other")

        try FileManager.default.createSymbolicLink(atPath: bins[1] + "/hippo-cli", withDestinationPath: "/Old/Hippo.app/Contents/MacOS/hippo-cli")
        #expect(command.state(.hippoCLI) == .missing)
        try command.install(.hippoCLI, reason: "")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: bins[1] + "/hippo-cli") == command.tool)
    }

    @Test("Cancelling the password question changes nothing")
    func cancelled() throws {
        let log = Log(), (root, command, _) = try make(log)
        defer { try? FileManager.default.removeItem(at: root) }
        log.refuses = true
        #expect(throws: TerminalCommand.Failure.cancelled) { try command.install(.hippoCLI, reason: "") }
        #expect(command.state(.hippoCLI) == .missing)
    }
}
