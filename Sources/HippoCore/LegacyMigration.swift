import Foundation

/// Carries data and settings of CortexRAG (Hippo's former name) over to Hippo, once and without copying:
/// the old Application Support folder is moved (same volume, so this is a rename) and the database file is renamed.
/// Old environment variables (`CORTEXRAG_HOME`, `CORTEXRAG_SOCKET`, …) keep working as fallbacks.
public enum LegacyMigration {
    public static let legacyFolderName = "CortexRAG"
    public static let folderName = "Hippo"
    public static let legacyDatabaseName = "cortexrag.sqlite"
    public static let databaseName = "hippo.sqlite"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var applicationSupportDone = false

    /// `HIPPO_<name>`, else the former `CORTEXRAG_<name>`.
    public static func environment(_ name: String, _ env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        for key in ["HIPPO_\(name)", "CORTEXRAG_\(name)"] {
            if let value = env[key], !value.isEmpty { return value }
        }
        return nil
    }

    /// True inside test runs: they must never read, create or move the user's real data folder.
    public static let isRunningTests: Bool = NSClassFromString("XCTestCase") != nil

    /// Default data folder (`~/Library/Application Support/Hippo`), moved over from CortexRAG on first use.
    /// Test runs get a private temporary folder instead.
    public static func defaultApplicationSupport(fileManager fm: FileManager = .default) -> URL {
        if isRunningTests {
            return fm.temporaryDirectory.appendingPathComponent("hippo-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        lock.withLock {
            if !applicationSupportDone {
                migrateFolder(in: base, fileManager: fm)
                applicationSupportDone = true
            }
        }
        return base.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Moves `<base>/CortexRAG` to `<base>/Hippo` when only the old folder exists. Returns true when it moved.
    @discardableResult
    public static func migrateFolder(in base: URL, fileManager fm: FileManager = .default) -> Bool {
        let old = base.appendingPathComponent(legacyFolderName, isDirectory: true)
        let new = base.appendingPathComponent(folderName, isDirectory: true)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return false }
        do {
            try fm.moveItem(at: old, to: new)
            return true
        } catch {
            FileHandle.standardError.write(Data("Hippo: could not move \(old.path) to \(new.path): \(error)\n".utf8))
            return false
        }
    }

    /// Renames `Database/cortexrag.sqlite` (with its `-wal` / `-shm` files) to `hippo.sqlite` inside a data folder.
    /// Returns true when it renamed the database.
    @discardableResult
    public static func migrateDatabaseName(in dataFolder: URL, fileManager fm: FileManager = .default) -> Bool {
        let dir = dataFolder.appendingPathComponent("Database", isDirectory: true)
        let old = dir.appendingPathComponent(legacyDatabaseName)
        let new = dir.appendingPathComponent(databaseName)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return false }
        do {
            for suffix in ["-wal", "-shm"] {
                let from = URL(fileURLWithPath: old.path + suffix)
                if fm.fileExists(atPath: from.path) {
                    try fm.moveItem(at: from, to: URL(fileURLWithPath: new.path + suffix))
                }
            }
            try fm.moveItem(at: old, to: new)
            return true
        } catch {
            FileHandle.standardError.write(Data("Hippo: could not rename the database in \(dir.path): \(error)\n".utf8))
            return false
        }
    }
}
