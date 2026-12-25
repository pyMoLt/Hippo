import XCTest
@testable import HippoCore

/// Data of CortexRAG (Hippo's former name) is carried over by moving, never copied or lost.
final class LegacyMigrationTests: XCTestCase {
    private var base: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("hippo_migration_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: base) }

    private func write(_ path: String, _ text: String) throws {
        let url = base.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String) -> String? {
        (try? Data(contentsOf: base.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }

    func testMovesOldFolderAndRenamesDatabaseWithJournalFiles() throws {
        try write("CortexRAG/settings.json", "{\"accentChoice\":\"pink\"}")
        try write("CortexRAG/Database/cortexrag.sqlite", "db")
        try write("CortexRAG/Database/cortexrag.sqlite-wal", "wal")
        try write("CortexRAG/Database/cortexrag.sqlite-shm", "shm")
        try write("CortexRAG/Models/llama/model.gguf", "weights")

        XCTAssertTrue(LegacyMigration.migrateFolder(in: base))
        let hippo = base.appendingPathComponent("Hippo")
        XCTAssertTrue(LegacyMigration.migrateDatabaseName(in: hippo))

        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("CortexRAG").path))
        XCTAssertEqual(read("Hippo/settings.json"), "{\"accentChoice\":\"pink\"}")
        XCTAssertEqual(read("Hippo/Database/hippo.sqlite"), "db")
        XCTAssertEqual(read("Hippo/Database/hippo.sqlite-wal"), "wal")
        XCTAssertEqual(read("Hippo/Database/hippo.sqlite-shm"), "shm")
        XCTAssertEqual(read("Hippo/Models/llama/model.gguf"), "weights")
        XCTAssertNil(read("Hippo/Database/cortexrag.sqlite"))
    }

    func testNeverOverwritesExistingHippoData() throws {
        try write("CortexRAG/Database/cortexrag.sqlite", "old")
        try write("Hippo/Database/hippo.sqlite", "new")

        XCTAssertFalse(LegacyMigration.migrateFolder(in: base))
        XCTAssertFalse(LegacyMigration.migrateDatabaseName(in: base.appendingPathComponent("Hippo")))
        XCTAssertEqual(read("Hippo/Database/hippo.sqlite"), "new")
        XCTAssertEqual(read("CortexRAG/Database/cortexrag.sqlite"), "old")
    }

    func testDoesNothingWithoutOldData() throws {
        XCTAssertFalse(LegacyMigration.migrateFolder(in: base))
        XCTAssertFalse(LegacyMigration.migrateDatabaseName(in: base.appendingPathComponent("Hippo")))
    }

    func testEnvironmentFallsBackToFormerName() {
        XCTAssertEqual(LegacyMigration.environment("HOME", ["CORTEXRAG_HOME": "/old"]), "/old")
        XCTAssertEqual(LegacyMigration.environment("HOME", ["CORTEXRAG_HOME": "/old", "HIPPO_HOME": "/new"]), "/new")
        XCTAssertNil(LegacyMigration.environment("HOME", ["HIPPO_HOME": ""]))
    }

    func testStoredLexicalRerankerValueStillDecodes() throws {
        let decoded = try JSONDecoder().decode(RerankerModelKind.self, from: Data("\"cortex-neural-hybrid\"".utf8))
        XCTAssertEqual(decoded, .lexicalHybrid)
    }
}

/// Guards the user's real data: a test process must resolve its data folder to a temporary location.
final class TestIsolationTests: XCTestCase {
    func testTestRunsNeverUseRealApplicationSupport() {
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.path
        XCTAssertTrue(LegacyMigration.isRunningTests)
        XCTAssertFalse(LegacyMigration.defaultApplicationSupport().path.hasPrefix(real))
    }
}

/// Theme and accent chosen in CortexRAG carry over to the Flow look; a stored Flow look wins.
final class AppearanceMigrationTests: XCTestCase {
    func testOldThemeAndAccentBecomeFlowAppearance() throws {
        let old = try JSONDecoder().decode(HippoSettings.self, from: Data(#"{"appearanceMode":"dark","accentChoice":"pink"}"#.utf8))
        XCTAssertEqual(old.appearance.colorScheme, .dark)
        XCTAssertEqual(old.appearance.accent, .rose)
    }

    func testStoredFlowAppearanceWinsAndRoundTrips() throws {
        var s = HippoSettings()
        s.appearance = AppearanceSettings(colorScheme: .light, textSize: .large, accent: .teal, glass: .solid, background: .off, motion: .reduced)
        s.accentChoice = .pink
        let back = try JSONDecoder().decode(HippoSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.appearance, s.appearance)
    }

    /// Every stored switch must survive a reload. The decoder is hand-written, so a forgotten key silently falls back to
    /// its default (this happened to `hasCompletedOnboarding`): flip every Bool and check that all come back flipped.
    func testEveryBoolSettingSurvivesReload() throws {
        let defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(HippoSettings())) as! [String: Any]
        var flipped = defaults
        // Mirrors of another setting: `imageVectorsEnabled` follows `imageVectorMode`, which wins when both are stored.
        let derived: Set<String> = ["imageVectorsEnabled"]
        for (key, value) in defaults where !derived.contains(key) {
            if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { flipped[key] = !number.boolValue }
        }
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: JSONSerialization.data(withJSONObject: flipped))
        let back = try JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as! [String: Any]
        var lost: [String] = []
        for (key, value) in flipped where !derived.contains(key) {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { continue }
            if (back[key] as? NSNumber)?.boolValue != number.boolValue { lost.append(key) }
        }
        XCTAssertEqual(lost.sorted(), [], "settings not read back on launch")
    }
}
