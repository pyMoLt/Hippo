import Foundation

/// Optional local evaluation data (models, gold sets) for the opt-in live tests.
/// `HIPPO_LAB_DIR` wins; the default is a `lab` folder next to the repository.
enum LabPaths {
    static let root: URL = {
        if let dir = ProcessInfo.processInfo.environment["HIPPO_LAB_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HippoTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repository
            .deletingLastPathComponent()
            .appendingPathComponent("lab", isDirectory: true)
    }()
}
