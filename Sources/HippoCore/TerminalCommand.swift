import Foundation

/// The short name of the command-line tool in the Terminal: a link in a folder that the Terminal searches.
/// The full path into the app always works; this is for people who type the command themselves.
public struct TerminalCommand: Sendable {
    public enum Name: String, CaseIterable, Sendable { case hippoCLI = "hippo-cli", hippo }

    public enum State: Equatable, Sendable {
        case missing, installed
        /// Another program has this name. It is never replaced.
        case taken
    }

    public enum Failure: Error, Equatable { case cancelled, taken, temporaryLocation, failed(String) }

    let tool: String
    /// Searched for the name; new links go into the first one unless Hippo already has a link in another.
    let folders: [String]
    /// Runs a shell script as administrator. macOS asks for the password.
    let asAdministrator: @Sendable (_ script: String, _ reason: String) throws -> Void

    init(tool: String, folders: [String], asAdministrator: @escaping @Sendable (String, String) throws -> Void = Self.askForPassword) {
        self.tool = tool
        self.folders = folders
        self.asAdministrator = asAdministrator
    }

    /// The tool inside this app. `HIPPO_BIN_DIR` replaces the folders for a test copy.
    public init(app: Bundle = .main) {
        let folders = LegacyMigration.environment("BIN_DIR").map { [$0] }
            ?? ["/usr/local/bin", NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin"]
        self.init(tool: app.bundleURL.appendingPathComponent("Contents/MacOS/hippo-cli").path, folders: folders)
    }

    /// Started from a disk image or, by macOS, from a random path: a link would lead nowhere tomorrow.
    public var isInTemporaryLocation: Bool {
        let volume = try? URL(fileURLWithPath: tool).resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return tool.contains("/AppTranslocation/") || volume?.volumeIsReadOnly == true
    }

    public func needsPassword(_ name: Name) -> Bool { !FileManager.default.isWritableFile(atPath: folder(for: name)) }

    public func state(_ name: Name) -> State {
        let found = folders.map { owner(of: $0 + "/" + name.rawValue) }
        return found.contains(.thisApp) ? .installed : found.contains(.other) ? .taken : .missing
    }

    public func install(_ name: Name, reason: String) throws {
        guard !isInTemporaryLocation else { throw Failure.temporaryLocation }
        switch state(name) {
        case .installed: return
        case .taken: throw Failure.taken
        case .missing: break
        }
        let folder = folder(for: name), link = folder + "/" + name.rawValue
        if needsPassword(name) {
            let (directory, target) = (Self.quoted(folder), Self.quoted(link))
            try asAdministrator("mkdir -p \(directory) && { [ ! -e \(target) ] || [ -L \(target) ]; } && ln -sfn \(Self.quoted(tool)) \(target)", reason)
        } else {
            if owner(of: link) == .otherHippo { try FileManager.default.removeItem(atPath: link) }
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: tool)
        }
        guard state(name) == .installed else { throw Failure.failed(link) }
    }

    public func remove(_ name: Name, reason: String) throws {
        for folder in folders {
            let link = folder + "/" + name.rawValue
            guard owner(of: link) == .thisApp else { continue }
            if FileManager.default.isWritableFile(atPath: folder) {
                try FileManager.default.removeItem(atPath: link)
            } else {
                try asAdministrator("[ -L \(Self.quoted(link)) ] && rm \(Self.quoted(link))", reason)
            }
        }
    }

    // MARK: Links

    private enum Owner { case nobody, thisApp, otherHippo, other }

    private func owner(of path: String) -> Owner {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else {
            return FileManager.default.fileExists(atPath: path) ? .other : .nobody
        }
        if target == tool { return .thisApp }
        // The app was moved, or this is a second copy: the link may be renewed.
        return target.hasSuffix(".app/Contents/MacOS/hippo-cli") ? .otherHippo : .other
    }

    private func folder(for name: Name) -> String {
        folders.first { [.thisApp, .otherHippo].contains(owner(of: $0 + "/" + name.rawValue)) }
            ?? folders.first { folder in Name.allCases.contains { owner(of: folder + "/" + $0.rawValue) == .thisApp } }
            ?? folders[0]
    }

    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static let askForPassword: @Sendable (String, String) throws -> Void = { script, reason in
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // Script and reason are arguments, so nothing in them can become AppleScript.
        process.arguments = ["-e", "on run argv", "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges", "-e", "end run", script, reason]
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return }
        throw message.contains("-128") ? Failure.cancelled : Failure.failed(message)
    }
}
