import Foundation

/// What earlier checks of the watched folders found out about files that brought no new document:
/// copies of a known document, touched but unchanged files, and files that cannot be read.
/// Without it every check would open all of them again.
struct FolderCheckMemory: Equatable {
    struct Entry: Codable, Equatable {
        /// Date of change of the file when it was tried.
        var modified: Double
        /// The document it is a copy of; nil for a file that could not be read.
        var documentID: String?
    }

    private(set) var entries: [String: Entry] = [:]

    static func key(_ path: String) -> String {
        (path as NSString).standardizingPath.precomposedStringWithCanonicalMapping
    }

    static func modified(_ url: URL) -> Double {
        var url = url
        url.removeAllCachedResourceValues()
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
    }

    mutating func settle(_ path: String, modified: Double, documentID: String?) {
        entries[Self.key(path)] = Entry(modified: modified, documentID: documentID)
    }

    /// The file needs no second look: it is as it was, and the document it repeats is still in the library.
    func isSettled(_ path: String, modified: Double, documentIDs: Set<String>) -> Bool {
        guard let entry = entries[Self.key(path)], entry.modified == modified else { return false }
        return entry.documentID.map(documentIDs.contains) ?? true
    }

    // MARK: On disk

    init() {}

    init(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        entries = (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    /// Files that could not be read are left out: each start of the app gives them one more chance.
    func write(to url: URL) {
        let kept = entries.filter { $0.value.documentID != nil }
        guard let data = try? JSONEncoder().encode(kept) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
