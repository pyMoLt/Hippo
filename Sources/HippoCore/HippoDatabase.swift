import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class HippoDatabase: @unchecked Sendable {
    public struct DBError: Error, CustomStringConvertible {
        public let message: String
        public var description: String { message }
        public init(_ message: String) { self.message = message }
    }

    private let lock = NSRecursiveLock()
    private var handle: OpaquePointer?
    public let path: String
    /// In-memory vectors per vector space (see `VectorIndex`), rebuilt when the space's rows change.
    private var vectorIndexes: [String: VectorIndex] = [:]
    /// The reader and the topic map use the vectors too, without a search.
    private var vectorIndexUsedAt = Date.distantPast
    public var lastVectorIndexUse: Date { lock.withLock { vectorIndexUsedAt } }
    /// Off: vectors are read from SQLite on every search (tests compare both ways).
    var vectorIndexEnabled = true
    /// Cached: whether the optional trigram index (`chunks_trigram`) exists.
    private var trigramIndexExists: Bool?

    public init(path: String = HippoPaths.databaseURL.path) throws {
        try HippoPaths.ensureDirectories()
        self.path = path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let opened = db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open SQLite DB at \(path)"
            if let db { sqlite3_close(db) }
            throw DBError(msg)
        }
        self.handle = opened
        sqlite3_busy_timeout(opened, 5000)
        try execute("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA foreign_keys = ON;
        """)
        try migrateSchema()
        try detachTopicsFromAreas()
        try migrateVectorSpaces(defaultDimension: HippoSettingsManager.shared.settings.embeddingDimension.rawValue)
        try repairStoredTitles()
    }

    /// One-time repair of document titles that were stored with broken (double-decoded) UTF-8.
    private func repairStoredTitles() throws {
        var fixes: [(String, String)] = []
        try query("SELECT id, title FROM documents") { stmt in
            let title = colText(stmt, 1)
            let repaired = HippoTextSanitizer.repairEncoding(title)
            if repaired != title { fixes.append((colText(stmt, 0), repaired)) }
        }
        for (id, title) in fixes {
            try run("UPDATE documents SET title = ? WHERE id = ?", [.text(title), .text(id)])
        }
    }

    deinit {
        if let handle { sqlite3_close_v2(handle) }
    }

    private func migrateSchema() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS modules (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                icon_name TEXT NOT NULL DEFAULT 'books.vertical.fill',
                created_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS collections (
                id TEXT PRIMARY KEY,
                module_id TEXT NOT NULL DEFAULT '',
                name TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS watched_folders (
                id TEXT PRIMARY KEY,
                collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
                name TEXT NOT NULL,
                path TEXT NOT NULL,
                last_indexed_at REAL
            );

            CREATE TABLE IF NOT EXISTS documents (
                id TEXT PRIMARY KEY,
                collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
                folder_id TEXT REFERENCES watched_folders(id) ON DELETE SET NULL,
                title TEXT NOT NULL,
                file_path TEXT NOT NULL UNIQUE,
                file_hash TEXT NOT NULL DEFAULT '',
                page_count INTEGER NOT NULL DEFAULT 0,
                abstract_summary TEXT NOT NULL DEFAULT '',
                toc_json TEXT NOT NULL DEFAULT '[]',
                index_status TEXT NOT NULL DEFAULT 'pending',
                engine_used TEXT NOT NULL DEFAULT 'llama',
                indexed_at REAL,
                chunk_count INTEGER NOT NULL DEFAULT 0,
                figure_count INTEGER NOT NULL DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS chunks (
                id TEXT PRIMARY KEY,
                document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
                page_number INTEGER NOT NULL,
                chunk_index INTEGER NOT NULL,
                prev_chunk_id TEXT,
                next_chunk_id TEXT,
                breadcrumb TEXT NOT NULL DEFAULT '',
                content TEXT NOT NULL,
                embedding BLOB NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_chunks_doc_page ON chunks(document_id, page_number);
            CREATE INDEX IF NOT EXISTS idx_chunks_doc_idx ON chunks(document_id, chunk_index);

            CREATE VIRTUAL TABLE IF NOT EXISTS chunks_fts USING fts5(
                chunk_id UNINDEXED,
                document_id UNINDEXED,
                breadcrumb,
                content,
                tokenize = 'unicode61 remove_diacritics 2'
            );

            CREATE TABLE IF NOT EXISTS figures (
                id TEXT PRIMARY KEY,
                document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
                page_number INTEGER NOT NULL,
                breadcrumb TEXT NOT NULL DEFAULT '',
                figure_label TEXT NOT NULL DEFAULT '',
                caption_text TEXT NOT NULL DEFAULT '',
                surrounding_context TEXT NOT NULL DEFAULT '',
                cropped_image_path TEXT NOT NULL,
                full_page_image_path TEXT NOT NULL,
                bbox_json TEXT NOT NULL,
                visual_embedding BLOB NOT NULL,
                caption_embedding BLOB NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_figures_doc_page ON figures(document_id, page_number);

            CREATE VIRTUAL TABLE IF NOT EXISTS figures_fts USING fts5(
                figure_id UNINDEXED,
                document_id UNINDEXED,
                figure_label,
                caption_text,
                surrounding_context,
                tokenize = 'unicode61 remove_diacritics 2'
            );

            CREATE TABLE IF NOT EXISTS agent_events (
                id TEXT PRIMARY KEY,
                timestamp REAL NOT NULL,
                source TEXT NOT NULL,
                operation TEXT NOT NULL,
                query TEXT NOT NULL,
                scope_summary TEXT NOT NULL,
                result_count INTEGER NOT NULL,
                figure_count INTEGER NOT NULL,
                latency_ms REAL NOT NULL,
                engine_used TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS saved_sessions (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                scope_summary TEXT NOT NULL DEFAULT '',
                scope_json TEXT NOT NULL DEFAULT '{}',
                turns_json TEXT NOT NULL DEFAULT '[]',
                pinned INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_saved_sessions_updated ON saved_sessions(pinned DESC, updated_at DESC);

            CREATE TABLE IF NOT EXISTS reader_annotations (
                id TEXT PRIMARY KEY,
                document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
                page_number INTEGER NOT NULL,
                kind TEXT NOT NULL DEFAULT 'highlight',
                color TEXT NOT NULL DEFAULT 'yellow',
                selected_text TEXT NOT NULL DEFAULT '',
                note_text TEXT NOT NULL DEFAULT '',
                bbox_json TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_annotations_doc_page ON reader_annotations(document_id, page_number);

            CREATE TABLE IF NOT EXISTS graph_entities (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                canonical TEXT NOT NULL UNIQUE,
                display TEXT NOT NULL,
                entity_type TEXT NOT NULL DEFAULT 'term',
                doc_freq INTEGER NOT NULL DEFAULT 0,
                source_mode TEXT NOT NULL DEFAULT 'nlp'
            );
            CREATE INDEX IF NOT EXISTS idx_graph_entities_canonical ON graph_entities(canonical);

            CREATE TABLE IF NOT EXISTS graph_edges (
                chunk_id TEXT NOT NULL REFERENCES chunks(id) ON DELETE CASCADE,
                document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
                entity_id INTEGER NOT NULL REFERENCES graph_entities(id) ON DELETE CASCADE,
                weight REAL NOT NULL DEFAULT 1.0,
                PRIMARY KEY (chunk_id, entity_id)
            );
            CREATE INDEX IF NOT EXISTS idx_graph_edges_entity ON graph_edges(entity_id);
            CREATE INDEX IF NOT EXISTS idx_graph_edges_doc ON graph_edges(document_id);

            CREATE TABLE IF NOT EXISTS graph_relations (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_entity_id INTEGER NOT NULL REFERENCES graph_entities(id) ON DELETE CASCADE,
                target_entity_id INTEGER NOT NULL REFERENCES graph_entities(id) ON DELETE CASCADE,
                relation TEXT NOT NULL,
                chunk_id TEXT REFERENCES chunks(id) ON DELETE CASCADE,
                document_id TEXT REFERENCES documents(id) ON DELETE CASCADE,
                weight REAL NOT NULL DEFAULT 1.0,
                source_mode TEXT NOT NULL DEFAULT 'nlp'
            );
            CREATE INDEX IF NOT EXISTS idx_graph_rel_src ON graph_relations(source_entity_id);
            CREATE INDEX IF NOT EXISTS idx_graph_rel_tgt ON graph_relations(target_entity_id);

            CREATE TABLE IF NOT EXISTS tree_nodes (
                id TEXT PRIMARY KEY,
                parent_id TEXT,
                document_id TEXT REFERENCES documents(id) ON DELETE CASCADE,
                collection_id TEXT,
                level INTEGER NOT NULL DEFAULT 0,
                kind TEXT NOT NULL DEFAULT 'toc',
                title TEXT NOT NULL,
                summary TEXT NOT NULL DEFAULT '',
                page_start INTEGER NOT NULL DEFAULT 0,
                page_end INTEGER NOT NULL DEFAULT 0,
                chunk_ids_json TEXT NOT NULL DEFAULT '[]',
                embedding BLOB NOT NULL DEFAULT X'',
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_tree_nodes_doc ON tree_nodes(document_id, level);
            CREATE INDEX IF NOT EXISTS idx_tree_nodes_parent ON tree_nodes(parent_id);

            CREATE TABLE IF NOT EXISTS chunk_enrichments (
                chunk_id TEXT PRIMARY KEY REFERENCES chunks(id) ON DELETE CASCADE,
                document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
                context_header TEXT NOT NULL DEFAULT '',
                propositions_json TEXT NOT NULL DEFAULT '[]',
                model_used TEXT NOT NULL DEFAULT '',
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_enrichments_doc ON chunk_enrichments(document_id);

            -- FSRS-5 Study Cards, Review Logs, Exam Goals, Artifacts & Mistake Log
            CREATE TABLE IF NOT EXISTS study_cards (
                id TEXT PRIMARY KEY,
                document_id TEXT NOT NULL DEFAULT '',
                collection_id TEXT NOT NULL DEFAULT '',
                chunk_id TEXT NOT NULL DEFAULT '',
                figure_id TEXT NOT NULL DEFAULT '',
                figure_image_path TEXT NOT NULL DEFAULT '',
                page_number INTEGER NOT NULL DEFAULT 1,
                source_title TEXT NOT NULL DEFAULT '',
                kind TEXT NOT NULL DEFAULT 'basic',
                front TEXT NOT NULL,
                back TEXT NOT NULL,
                occlusion_json TEXT NOT NULL DEFAULT '[]',
                tags_json TEXT NOT NULL DEFAULT '[]',
                stability REAL NOT NULL DEFAULT 0,
                difficulty REAL NOT NULL DEFAULT 0,
                elapsed_days REAL NOT NULL DEFAULT 0,
                scheduled_days REAL NOT NULL DEFAULT 0,
                reps INTEGER NOT NULL DEFAULT 0,
                lapses INTEGER NOT NULL DEFAULT 0,
                state INTEGER NOT NULL DEFAULT 0,
                due_at REAL NOT NULL,
                last_reviewed_at REAL,
                created_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_study_cards_due ON study_cards(due_at);
            CREATE INDEX IF NOT EXISTS idx_study_cards_col ON study_cards(collection_id);
            CREATE INDEX IF NOT EXISTS idx_study_cards_doc ON study_cards(document_id);

            CREATE TABLE IF NOT EXISTS study_review_logs (
                id TEXT PRIMARY KEY,
                card_id TEXT NOT NULL REFERENCES study_cards(id) ON DELETE CASCADE,
                rating INTEGER NOT NULL,
                reviewed_at REAL NOT NULL,
                elapsed_ms INTEGER NOT NULL DEFAULT 0,
                stability_after REAL NOT NULL DEFAULT 0,
                difficulty_after REAL NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_study_reviews_at ON study_review_logs(reviewed_at);

            CREATE TABLE IF NOT EXISTS study_exam_goals (
                id TEXT PRIMARY KEY,
                collection_id TEXT NOT NULL DEFAULT '',
                title TEXT NOT NULL,
                exam_date REAL NOT NULL,
                target_mastery REAL NOT NULL DEFAULT 0.85,
                created_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS study_artifacts (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                title TEXT NOT NULL,
                scope_summary TEXT NOT NULL DEFAULT '',
                collection_id TEXT NOT NULL DEFAULT '',
                markdown TEXT NOT NULL DEFAULT '',
                payload_json TEXT NOT NULL DEFAULT '',
                citations_json TEXT NOT NULL DEFAULT '[]',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_study_artifacts_updated ON study_artifacts(updated_at DESC);

            CREATE TABLE IF NOT EXISTS study_mistakes (
                id TEXT PRIMARY KEY,
                collection_id TEXT NOT NULL DEFAULT '',
                document_id TEXT NOT NULL DEFAULT '',
                page_number INTEGER NOT NULL DEFAULT 1,
                source_title TEXT NOT NULL DEFAULT '',
                question TEXT NOT NULL,
                chosen_answer TEXT NOT NULL DEFAULT '',
                correct_answer TEXT NOT NULL DEFAULT '',
                explanation TEXT NOT NULL DEFAULT '',
                converted_card_id TEXT,
                created_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_study_mistakes_created ON study_mistakes(created_at DESC);
        """)
        try ensureColumn("documents", "is_slide_deck", "INTEGER")
        try migrateArtifactLifecycle()
        try migrateReaderTables()
        try migrateStudyPlanTables()
    }

    /// Pins, archive and trash for artifacts and chats, and counters for their sources.
    private func migrateArtifactLifecycle() throws {
        try ensureColumn("study_artifacts", "lifecycle_state", "TEXT NOT NULL DEFAULT 'active'")
        try ensureColumn("study_artifacts", "pinned", "INTEGER NOT NULL DEFAULT 0")
        try ensureColumn("study_artifacts", "document_id", "TEXT NOT NULL DEFAULT ''")
        try ensureColumn("study_artifacts", "archived_at", "REAL")
        try ensureColumn("study_artifacts", "trashed_at", "REAL")
        try ensureColumn("study_artifacts", "source_count", "INTEGER NOT NULL DEFAULT 0")
        try ensureColumn("study_artifacts", "verified_count", "INTEGER NOT NULL DEFAULT 0")
        try ensureColumn("saved_sessions", "lifecycle_state", "TEXT NOT NULL DEFAULT 'active'")
        try ensureColumn("saved_sessions", "archived_at", "REAL")
        try ensureColumn("saved_sessions", "trashed_at", "REAL")
        try execute("""
            CREATE INDEX IF NOT EXISTS idx_study_artifacts_lifecycle ON study_artifacts(lifecycle_state, updated_at DESC);
            CREATE INDEX IF NOT EXISTS idx_study_artifacts_document ON study_artifacts(document_id);
        """)
    }

    /// Adds a column once; existing rows get its default. Tables are never rebuilt for this.
    func ensureColumn(_ table: String, _ column: String, _ definition: String) throws {
        var exists = false
        try query("SELECT 1 FROM pragma_table_info(?) WHERE name = ?", [.text(table), .text(column)]) { _ in exists = true }
        guard !exists else { return }
        try execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }

    /// Example areas and topics. The app starts with an empty library; tests and demos call this explicitly.
    public func seedExampleLibrary() throws {
        let sys = LibraryModule(id: "mod_systeme", name: "Systeme & Netze", iconName: "server.rack")
        let inf = LibraryModule(id: "mod_informatik", name: "Informatik & KI", iconName: "cpu.fill")
        try saveModule(sys)
        try saveModule(inf)
        try saveCollection(LibraryCollection(id: "col_systems", moduleID: sys.id, name: "Verteilte Systeme"))
        try saveCollection(LibraryCollection(id: "col_databases", moduleID: sys.id, name: "Datenbanksysteme"))
        try saveCollection(LibraryCollection(id: "col_networks", moduleID: sys.id, name: "Rechnernetze"))
        try saveCollection(LibraryCollection(id: "col_ml", moduleID: inf.id, name: "Machine Learning & RAG"))
    }

    /// Older databases bound every topic to an area via a foreign key. Topics may now exist without an
    /// area (`module_id = ''`), so the table is rebuilt once without that constraint.
    private func detachTopicsFromAreas() throws {
        var sql = ""
        try query("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'collections'") { stmt in sql = colText(stmt, 0) }
        guard sql.contains("REFERENCES modules") else { return }
        // Foreign keys off: dropping the old table must not cascade into folders and documents.
        try execute("""
            PRAGMA foreign_keys = OFF;
            BEGIN;
            CREATE TABLE collections_new (
                id TEXT PRIMARY KEY,
                module_id TEXT NOT NULL DEFAULT '',
                name TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL
            );
            INSERT INTO collections_new SELECT id, module_id, name, description, created_at FROM collections;
            DROP TABLE collections;
            ALTER TABLE collections_new RENAME TO collections;
            COMMIT;
            PRAGMA foreign_keys = ON;
        """)
    }

    // MARK: - Low-level SQL Execution

    public func execute(_ sql: String) throws {
        try lock.withLock {
            guard let handle else { throw DBError("Database closed") }
            var err: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
                let msg = err.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
                if let err { sqlite3_free(err) }
                throw DBError("\(msg) in SQL: \(sql.prefix(140))")
            }
        }
    }

    public enum BindValue {
        case int(Int)
        case double(Double)
        case text(String)
        case blob(Data)
        case null
    }

    public func query(_ sql: String, _ binds: [BindValue] = [], row: (OpaquePointer) throws -> Void) throws {
        try lock.withLock {
            guard let handle else { throw DBError("Database closed") }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw DBError("\(String(cString: sqlite3_errmsg(handle))) in: \(sql.prefix(160))")
            }
            defer { sqlite3_finalize(stmt) }
            try bindValues(stmt, binds)
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    try row(stmt)
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw DBError(String(cString: sqlite3_errmsg(handle)))
                }
            }
        }
    }

    public func run(_ sql: String, _ binds: [BindValue] = []) throws {
        try query(sql, binds) { _ in }
    }

    public func transaction<T>(_ block: () throws -> T) throws -> T {
        try lock.withLock {
            try execute("BEGIN IMMEDIATE")
            do {
                let value = try block()
                try execute("COMMIT")
                return value
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    private func bindValues(_ stmt: OpaquePointer, _ binds: [BindValue]) throws {
        guard let handle else { return }
        for (i, val) in binds.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch val {
            case .int(let v): rc = sqlite3_bind_int64(stmt, idx, sqlite3_int64(v))
            case .double(let v): rc = sqlite3_bind_double(stmt, idx, v)
            case .text(let v): rc = sqlite3_bind_text(stmt, idx, v, -1, sqliteTransient)
            case .blob(let d):
                rc = d.withUnsafeBytes { ptr in
                    sqlite3_bind_blob(stmt, idx, ptr.baseAddress, Int32(d.count), sqliteTransient)
                }
            case .null: rc = sqlite3_bind_null(stmt, idx)
            }
            if rc != SQLITE_OK {
                throw DBError(String(cString: sqlite3_errmsg(handle)))
            }
        }
    }

    func colText(_ stmt: OpaquePointer, _ col: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: c)
    }

    func colOptionalText(_ stmt: OpaquePointer, _ col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL, let c = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: c)
    }

    func colInt(_ stmt: OpaquePointer, _ col: Int32) -> Int {
        Int(sqlite3_column_int64(stmt, col))
    }

    func colDouble(_ stmt: OpaquePointer, _ col: Int32) -> Double {
        sqlite3_column_double(stmt, col)
    }

    func colOptionalDouble(_ stmt: OpaquePointer, _ col: Int32) -> Double? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, col)
    }

    func colBlob(_ stmt: OpaquePointer, _ col: Int32) -> Data {
        guard let ptr = sqlite3_column_blob(stmt, col) else { return Data() }
        let count = Int(sqlite3_column_bytes(stmt, col))
        return Data(bytes: ptr, count: count)
    }

    // MARK: - Library Hierarchy CRUD

    public func checkpointWAL() {
        try? execute("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    // Upserts, never INSERT OR REPLACE: REPLACE deletes the row first, and the ON DELETE CASCADE / SET NULL
    // foreign keys would wipe or detach every document of a topic or folder that is merely renamed or moved.
    public func saveModule(_ m: LibraryModule) throws {
        try run(
            "INSERT INTO modules (id, name, icon_name, created_at) VALUES (?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET name = excluded.name, icon_name = excluded.icon_name",
            [.text(m.id), .text(m.name), .text(m.iconName), .double(m.createdAt)]
        )
    }

    /// Deleting an area keeps its topics (and their documents); they simply lose the area.
    public func deleteModule(id: String) throws {
        try run("UPDATE collections SET module_id = '' WHERE module_id = ?", [.text(id)])
        try run("DELETE FROM modules WHERE id = ?", [.text(id)])
    }

    public func listModules() throws -> [LibraryModule] {
        var result: [LibraryModule] = []
        try query("SELECT id, name, icon_name, created_at FROM modules ORDER BY created_at ASC, name ASC") { stmt in
            result.append(LibraryModule(
                id: colText(stmt, 0),
                name: colText(stmt, 1),
                iconName: colText(stmt, 2),
                createdAt: colDouble(stmt, 3)
            ))
        }
        return result
    }

    public func saveCollection(_ c: LibraryCollection) throws {
        try run(
            "INSERT INTO collections (id, module_id, name, description, created_at) VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET module_id = excluded.module_id, name = excluded.name, description = excluded.description",
            [.text(c.id), .text(c.moduleID), .text(c.name), .text(c.description), .double(c.createdAt)]
        )
    }

    public func deleteCollection(id: String) throws {
        let docs = try listDocuments(collectionID: id)
        for doc in docs {
            try deleteDocument(id: doc.id)
        }
        try run("DELETE FROM watched_folders WHERE collection_id = ?", [.text(id)])
        try run("DELETE FROM collections WHERE id = ?", [.text(id)])
    }

    public func listCollections(moduleID: String? = nil) throws -> [LibraryCollection] {
        var result: [LibraryCollection] = []
        let sql: String
        let binds: [BindValue]
        if let moduleID {
            sql = "SELECT id, module_id, name, description, created_at FROM collections WHERE module_id = ? ORDER BY created_at ASC, name ASC"
            binds = [.text(moduleID)]
        } else {
            sql = "SELECT id, module_id, name, description, created_at FROM collections ORDER BY created_at ASC, name ASC"
            binds = []
        }
        try query(sql, binds) { stmt in
            result.append(LibraryCollection(
                id: colText(stmt, 0),
                moduleID: colText(stmt, 1),
                name: colText(stmt, 2),
                description: colText(stmt, 3),
                createdAt: colDouble(stmt, 4)
            ))
        }
        return result
    }

    public func saveWatchedFolder(_ f: WatchedFolder) throws {
        try run(
            "INSERT INTO watched_folders (id, collection_id, name, path, last_indexed_at) VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET collection_id = excluded.collection_id, name = excluded.name, path = excluded.path, last_indexed_at = excluded.last_indexed_at",
            [
                .text(f.id),
                .text(f.collectionID),
                .text(f.name),
                .text(f.path),
                f.lastIndexedAt.map { .double($0) } ?? .null
            ]
        )
    }

    /// Re-files an indexed document (other topic or folder) without touching its chunks and figures.
    public func moveDocument(id: String, collectionID: String, folderID: String?) throws {
        try run("UPDATE documents SET collection_id = ?, folder_id = ? WHERE id = ?",
                [.text(collectionID), folderID.map { .text($0) } ?? .null, .text(id)])
    }

    /// Updates the file path (and optionally hash/collection/folder) of an already indexed document without re-indexing.
    public func updateDocumentFileLocation(
        id: String,
        filePath: String,
        fileHash: String? = nil,
        collectionID: String? = nil,
        folderID: String? = nil
    ) throws {
        let docs = try listDocuments()
        guard let current = docs.first(where: { $0.id == id }) else { return }
        // If another row already occupies `filePath`, remove that duplicate row first.
        for other in docs where other.id != id && (other.filePath as NSString).standardizingPath == (filePath as NSString).standardizingPath {
            try deleteDocument(id: other.id)
        }
        try run(
            "UPDATE documents SET file_path = ?, file_hash = ?, collection_id = ?, folder_id = ? WHERE id = ?",
            [
                .text(filePath),
                .text(fileHash ?? current.fileHash),
                .text(collectionID ?? current.collectionID),
                (folderID ?? current.folderID).map { .text($0) } ?? .null,
                .text(id)
            ]
        )
    }

    /// Removes duplicate documents (same SHA-256 `file_hash`, or same `(collection_id, normalized title, page_count)` when `page_count > 0`),
    /// keeping the copy with an existing file on disk, the deepest subfolder path, and the most chunks.
    @discardableResult
    public func deduplicateDocuments() throws -> Int {
        let allDocs = try listDocuments()
        guard allDocs.count > 1 else { return 0 }

        func bestOf(_ group: [LibraryDocument]) -> LibraryDocument {
            group.max { a, b in
                let aExists = FileManager.default.fileExists(atPath: a.filePath) ? 1 : 0
                let bExists = FileManager.default.fileExists(atPath: b.filePath) ? 1 : 0
                if aExists != bExists { return aExists < bExists }
                let aDepth = (a.filePath as NSString).standardizingPath.components(separatedBy: "/").count
                let bDepth = (b.filePath as NSString).standardizingPath.components(separatedBy: "/").count
                if aDepth != bDepth { return aDepth < bDepth }
                if a.chunkCount != b.chunkCount { return a.chunkCount < b.chunkCount }
                return (a.indexedAt ?? 0) < (b.indexedAt ?? 0)
            }!
        }

        var removedIDs = Set<String>()
        var replacements: [String: String] = [:]

        // 1. Exact SHA-256 content hash duplicates
        let byHash = Dictionary(grouping: allDocs.filter { !$0.fileHash.isEmpty }) { $0.fileHash }
        for (_, group) in byHash where group.count > 1 {
            let keep = bestOf(group)
            for doc in group where doc.id != keep.id {
                removedIDs.insert(doc.id)
                replacements[doc.id] = keep.id
            }
        }

        // 2. Same topic + normalized title + page_count > 0 (e.g. Via Medici parent-folder vs. subfolder copies)
        let remaining = allDocs.filter { !removedIDs.contains($0.id) && $0.pageCount > 0 }
        let byTitlePage = Dictionary(grouping: remaining) { doc -> String in
            let normTitle = HippoTextSanitizer.displayTitle(doc.title)
                .precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return "\(doc.collectionID)|\(normTitle)|\(doc.pageCount)"
        }
        for (_, group) in byTitlePage where group.count > 1 {
            let keep = bestOf(group)
            for doc in group where doc.id != keep.id {
                removedIDs.insert(doc.id)
                replacements[doc.id] = keep.id
            }
        }

        for id in removedIDs {
            // The kept copy can itself be a duplicate found in the second pass.
            var keep = replacements[id]
            while let next = keep.flatMap({ replacements[$0] }) { keep = next }
            if let keep {
                try transferReaderState(from: id, to: keep)
                try transferPlanReferences(from: id, to: keep)
            }
            try deleteDocument(id: id)
        }
        return removedIDs.count
    }

    public func deleteWatchedFolder(id: String, deleteDocuments: Bool = true) throws {
        if deleteDocuments {
            let docs = try listDocuments(folderID: id)
            for doc in docs {
                try deleteDocument(id: doc.id)
            }
        }
        try run("DELETE FROM watched_folders WHERE id = ?", [.text(id)])
    }

    public func listWatchedFolders(collectionID: String? = nil) throws -> [WatchedFolder] {
        var result: [WatchedFolder] = []
        let sql = collectionID != nil
            ? "SELECT id, collection_id, name, path, last_indexed_at FROM watched_folders WHERE collection_id = ? ORDER BY name ASC"
            : "SELECT id, collection_id, name, path, last_indexed_at FROM watched_folders ORDER BY name ASC"
        let binds: [BindValue] = collectionID.map { [.text($0)] } ?? []
        try query(sql, binds) { stmt in
            result.append(WatchedFolder(
                id: colText(stmt, 0),
                collectionID: colText(stmt, 1),
                name: colText(stmt, 2),
                path: colText(stmt, 3),
                lastIndexedAt: colOptionalDouble(stmt, 4)
            ))
        }
        return result
    }

    public func upsertDocument(_ d: LibraryDocument) throws {
        let tocData = (try? JSONEncoder().encode(d.toc)) ?? Data("[]".utf8)
        let tocStr = String(data: tocData, encoding: .utf8) ?? "[]"
        try run("""
            INSERT INTO documents (
                id, collection_id, folder_id, title, file_path, file_hash,
                page_count, abstract_summary, toc_json, index_status, engine_used,
                indexed_at, chunk_count, figure_count, is_slide_deck
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(file_path) DO UPDATE SET
                collection_id = excluded.collection_id,
                folder_id = excluded.folder_id,
                title = excluded.title,
                file_hash = excluded.file_hash,
                page_count = excluded.page_count,
                abstract_summary = excluded.abstract_summary,
                toc_json = excluded.toc_json,
                index_status = excluded.index_status,
                engine_used = excluded.engine_used,
                indexed_at = excluded.indexed_at,
                chunk_count = excluded.chunk_count,
                figure_count = excluded.figure_count,
                is_slide_deck = COALESCE(excluded.is_slide_deck, documents.is_slide_deck);
        """, [
            .text(d.id),
            .text(d.collectionID),
            d.folderID.map { .text($0) } ?? .null,
            .text(d.title),
            .text(d.filePath),
            .text(d.fileHash),
            .int(d.pageCount),
            .text(d.abstractSummary),
            .text(tocStr),
            .text(d.indexStatus),
            .text(d.engineUsed),
            d.indexedAt.map { .double($0) } ?? .null,
            .int(d.chunkCount),
            .int(d.figureCount),
            d.isSlideDeck.map { .int($0 ? 1 : 0) } ?? .null
        ])
    }

    /// PDFs whose pages nobody has looked at yet (indexed before slides were recognised by their shape).
    public func documentsWithoutShape() throws -> [(id: String, path: String)] {
        var found: [(id: String, path: String)] = []
        try query("SELECT id, file_path FROM documents WHERE is_slide_deck IS NULL AND LOWER(file_path) LIKE '%.pdf'") { stmt in
            found.append((colText(stmt, 0), colText(stmt, 1)))
        }
        return found
    }

    public func setSlideDeck(_ isSlideDeck: Bool, documentID: String) throws {
        try run("UPDATE documents SET is_slide_deck = ? WHERE id = ?", [.int(isSlideDeck ? 1 : 0), .text(documentID)])
    }

    public func listDocuments(collectionID: String? = nil, folderID: String? = nil) throws -> [LibraryDocument] {
        var clauses: [String] = []
        var binds: [BindValue] = []
        if let collectionID {
            clauses.append("collection_id = ?")
            binds.append(.text(collectionID))
        }
        if let folderID {
            clauses.append("folder_id = ?")
            binds.append(.text(folderID))
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
            SELECT id, collection_id, folder_id, title, file_path, file_hash,
                   page_count, abstract_summary, toc_json, index_status, engine_used,
                   indexed_at, chunk_count, figure_count, is_slide_deck
            FROM documents \(whereSQL) ORDER BY title ASC
        """
        var docs: [LibraryDocument] = []
        try query(sql, binds) { stmt in
            let tocJSON = colText(stmt, 8)
            let toc = (try? JSONDecoder().decode([TOCItem].self, from: Data(tocJSON.utf8))) ?? []
            docs.append(LibraryDocument(
                id: colText(stmt, 0),
                collectionID: colText(stmt, 1),
                folderID: colOptionalText(stmt, 2),
                title: colText(stmt, 3),
                filePath: colText(stmt, 4),
                fileHash: colText(stmt, 5),
                pageCount: colInt(stmt, 6),
                abstractSummary: colText(stmt, 7),
                toc: toc,
                indexStatus: colText(stmt, 9),
                engineUsed: colText(stmt, 10),
                indexedAt: colOptionalDouble(stmt, 11),
                chunkCount: colInt(stmt, 12),
                figureCount: colInt(stmt, 13),
                isSlideDeck: colOptionalDouble(stmt, 14).map { $0 != 0 }
            ))
        }
        return docs
    }

    public func deleteDocument(id: String) throws {
        var filePath = ""
        try query("SELECT file_path FROM documents WHERE id = ?", [.text(id)]) { stmt in filePath = colText(stmt, 0) }
        try transaction {
            try run("DELETE FROM chunks_fts WHERE document_id = ?", [.text(id)])
            if hasTrigramIndex { try run("DELETE FROM chunks_trigram WHERE document_id = ?", [.text(id)]) }
            try run("DELETE FROM figures_fts WHERE document_id = ?", [.text(id)])
            try run("DELETE FROM documents WHERE id = ?", [.text(id)])
            try deleteReaderState(documentID: id)
        }
        let pageDir = HippoPaths.pagesAssetsDir.appendingPathComponent(id, isDirectory: true)
        let figDir = HippoPaths.figuresAssetsDir.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.removeItem(at: pageDir)
        try? FileManager.default.removeItem(at: figDir)
        // PDF rendition of Word/PowerPoint/EPUB originals (the original file itself is never touched).
        if !filePath.isEmpty, !DocumentFormats.isPDF(filePath) {
            try? FileManager.default.removeItem(at: DocumentFormats.convertedPDFURL(forOriginal: filePath))
            try? FileManager.default.removeItem(at: DocumentFormats.pageTextsURL(forOriginal: filePath))
        }
        // Incrementally patch any cached in-RAM VectorIndex without re-reading SQLite.
        lock.withLock {
            guard !vectorIndexes.isEmpty else { return }
            let spaces = (try? vectorSpaces()) ?? []
            let spaceByID = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
            for (sid, existing) in vectorIndexes {
                if let sp = spaceByID[sid], let newFP = try? vectorFingerprint(sp) {
                    vectorIndexes[sid] = existing.updating(removingDocumentID: id, appending: [], fingerprint: newFP)
                } else {
                    vectorIndexes.removeValue(forKey: sid)
                }
            }
        }
    }

    public func buildLibraryHierarchy(activeUIScope: ScopeFilter = ScopeFilter()) throws -> [LibraryHierarchyModuleNode] {
        let allModules = try listModules()
        let allCols = try listCollections()
        let allFolders = try listWatchedFolders()
        let allDocs = try listDocuments()

        let selMods = Set(activeUIScope.moduleIDs ?? [])
        let selCols = Set(activeUIScope.collectionIDs ?? [])
        let selFols = Set(activeUIScope.folderIDs ?? [])

        // Topics without an area are listed under a synthetic node with an empty ID.
        let knownModuleIDs = Set(allModules.map(\.id))
        let hasLooseTopics = allCols.contains { !knownModuleIDs.contains($0.moduleID) }
        let moduleNodes = allModules + (hasLooseTopics ? [LibraryModule(id: "", name: "Ohne Bereich")] : [])
        return moduleNodes.map { mod in
            let modCols = allCols.filter { mod.id.isEmpty ? !knownModuleIDs.contains($0.moduleID) : $0.moduleID == mod.id }
            let colNodes: [LibraryHierarchyCollectionNode] = modCols.map { col in
                let colFolders = allFolders.filter { $0.collectionID == col.id }
                let colDocs = allDocs.filter { $0.collectionID == col.id }
                let folderNodes: [LibraryHierarchyFolderNode] = colFolders.map { fol in
                    let fDocs = colDocs.filter { $0.folderID == fol.id }
                    return LibraryHierarchyFolderNode(
                        id: fol.id,
                        collectionID: col.id,
                        name: fol.name,
                        path: fol.path,
                        isSelectedInUI: selFols.contains(fol.id),
                        documents: fDocs
                    )
                }
                let directDocs = colDocs.filter { $0.folderID == nil }
                return LibraryHierarchyCollectionNode(
                    id: col.id,
                    moduleID: mod.id,
                    name: col.name,
                    description: col.description,
                    isSelectedInUI: selCols.contains(col.id),
                    folders: folderNodes,
                    directDocuments: directDocs,
                    totalDocumentCount: colDocs.count
                )
            }
            return LibraryHierarchyModuleNode(
                id: mod.id,
                name: mod.name,
                iconName: mod.iconName,
                isSelectedInUI: selMods.contains(mod.id),
                collections: colNodes
            )
        }
    }

    // MARK: - Transactional Document Index Storage

    /// Stores a document's chunks and figures. Text vectors go to `space` (default: the active one): inline for the
    /// EmbeddingGemma 2 index, else into `chunk_vectors`/`figure_vectors` with empty inline columns. Image vectors
    /// (`visualEmbedding`) always go inline.
    public func saveDocumentIndex(
        document: LibraryDocument,
        chunks: [DocumentChunk],
        figures: [DocumentFigure],
        space: VectorSpace? = nil
    ) throws {
        let space = try space ?? activeVectorSpace()
        var savedDocID = document.id
        try transaction {
            var updatedDoc = document
            updatedDoc.chunkCount = chunks.count
            updatedDoc.figureCount = figures.count
            updatedDoc.indexStatus = "indexed"
            updatedDoc.indexedAt = Date().timeIntervalSince1970
            try upsertDocument(updatedDoc)

            // Resolve actual ID in case file_path existed previously
            var docID = updatedDoc.id
            try query("SELECT id FROM documents WHERE file_path = ?", [.text(updatedDoc.filePath)]) { stmt in
                docID = colText(stmt, 0)
            }
            savedDocID = docID
            try adoptPageCount(documentID: docID, pageCount: updatedDoc.pageCount)

            try run("DELETE FROM chunks WHERE document_id = ?", [.text(docID)])
            try run("DELETE FROM chunks_fts WHERE document_id = ?", [.text(docID)])
            let trigram = hasTrigramIndex
            if trigram { try run("DELETE FROM chunks_trigram WHERE document_id = ?", [.text(docID)]) }
            try run("DELETE FROM figures WHERE document_id = ?", [.text(docID)])
            try run("DELETE FROM figures_fts WHERE document_id = ?", [.text(docID)])
            var pendingSpaceRows: [(table: String, column: String, id: String, blob: Data)] = []
            for chunk in chunks {
                let embBlob = space.inline ? VectorMath.encodeFloat32Blob(chunk.embedding) : Data()
                if !space.inline, !chunk.embedding.isEmpty {
                    pendingSpaceRows.append(("chunk_vectors", "chunk_id", chunk.id, VectorMath.encodeFloat32Blob(chunk.embedding)))
                }
                try run("""
                    INSERT INTO chunks (
                        id, document_id, page_number, chunk_index,
                        prev_chunk_id, next_chunk_id, breadcrumb, content, embedding
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [
                    .text(chunk.id),
                    .text(docID),
                    .int(chunk.pageNumber),
                    .int(chunk.chunkIndex),
                    chunk.prevChunkID.map { .text($0) } ?? .null,
                    chunk.nextChunkID.map { .text($0) } ?? .null,
                    .text(chunk.breadcrumb),
                    .text(chunk.content),
                    .blob(embBlob)
                ])

                try run("""
                    INSERT INTO chunks_fts (chunk_id, document_id, breadcrumb, content)
                    VALUES (?, ?, ?, ?)
                """, [
                    .text(chunk.id),
                    .text(docID),
                    .text(chunk.breadcrumb),
                    .text(chunk.content)
                ])
                if trigram {
                    try run("INSERT INTO chunks_trigram (chunk_id, document_id, content) VALUES (?, ?, ?)",
                            [.text(chunk.id), .text(docID), .text(chunk.breadcrumb + "\n" + chunk.content)])
                }
            }

            for fig in figures {
                let bboxData = (try? JSONEncoder().encode(fig.bbox)) ?? Data("{}".utf8)
                let bboxStr = String(data: bboxData, encoding: .utf8) ?? "{}"
                let visBlob = VectorMath.encodeFloat32Blob(fig.visualEmbedding)
                let capBlob = space.inline ? VectorMath.encodeFloat32Blob(fig.captionEmbedding) : Data()
                if !space.inline, !fig.captionEmbedding.isEmpty {
                    pendingSpaceRows.append(("figure_vectors", "figure_id", fig.id, VectorMath.encodeFloat32Blob(fig.captionEmbedding)))
                }

                try run("""
                    INSERT INTO figures (
                        id, document_id, page_number, breadcrumb, figure_label,
                        caption_text, surrounding_context, cropped_image_path,
                        full_page_image_path, bbox_json, visual_embedding, caption_embedding
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [
                    .text(fig.id),
                    .text(docID),
                    .int(fig.pageNumber),
                    .text(fig.breadcrumb),
                    .text(fig.figureLabel),
                    .text(fig.captionText),
                    .text(fig.surroundingContext),
                    .text(fig.croppedImagePath),
                    .text(fig.fullPageImagePath),
                    .text(bboxStr),
                    .blob(visBlob),
                    .blob(capBlob)
                ])

                try run("""
                    INSERT INTO figures_fts (
                        figure_id, document_id, figure_label, caption_text, surrounding_context
                    ) VALUES (?, ?, ?, ?, ?)
                """, [
                    .text(fig.id),
                    .text(docID),
                    .text(fig.figureLabel),
                    .text(fig.captionText),
                    .text(fig.surroundingContext)
                ])
            }
            // Rows of a catalogue space reference the chunks and figures inserted above.
            for row in pendingSpaceRows {
                try run("INSERT OR REPLACE INTO \(row.table) (space_id, \(row.column), vector) VALUES (?, ?, ?)",
                        [.text(space.id), .text(row.id), .blob(row.blob)])
            }
        }
        // Incrementally patch the in-RAM VectorIndex for this space if already resident.
        lock.withLock {
            if let existing = vectorIndexes[space.id], let newFP = try? vectorFingerprint(space) {
                let rows: [VectorIndex.Row] = chunks.compactMap { ch in
                    guard !ch.embedding.isEmpty else { return nil }
                    return VectorIndex.Row(
                        chunkID: ch.id,
                        documentID: savedDocID,
                        chunkIndex: ch.chunkIndex,
                        pageNumber: ch.pageNumber,
                        vector: ch.embedding
                    )
                }
                vectorIndexes[space.id] = existing.updating(removingDocumentID: savedDocID, appending: rows, fingerprint: newFP)
            }
        }
    }

    // MARK: - Scope SQL Builder

    private func buildDocumentScopeSQL(_ scope: ScopeFilter, tableAlias: String = "d") -> (whereClauses: [String], binds: [BindValue]) {
        var clauses: [String] = []
        var binds: [BindValue] = []
        // ID filters of the individual levels. In `matchAnyLevel` mode (desktop checkbox multi-selection)
        // they are OR-combined so that e.g. a collection plus a single PDF of another collection both count.
        var idClauses: [(String, [BindValue])] = []

        func inClause(_ column: String, _ ids: [String]?) {
            guard let ids, !ids.isEmpty else { return }
            let ph = Array(repeating: "?", count: ids.count).joined(separator: ",")
            idClauses.append(("\(column) IN (\(ph))", ids.map { .text($0) }))
        }
        inClause("m.id", scope.moduleIDs)
        inClause("c.id", scope.collectionIDs)
        inClause("\(tableAlias).folder_id", scope.folderIDs)
        inClause("\(tableAlias).id", scope.documentIDs)
        if let prefixes = scope.pathPrefixes, !prefixes.isEmpty {
            let sub = prefixes.map { _ in "substr(\(tableAlias).file_path, 1, length(?)) = ?" }.joined(separator: " OR ")
            idClauses.append(("(\(sub))", prefixes.flatMap { p -> [BindValue] in
                let dir = p.hasSuffix("/") ? p : p + "/"
                return [.text(dir), .text(dir)]
            }))
        }

        if scope.matchAnyLevel == true, !idClauses.isEmpty {
            clauses.append("(" + idClauses.map(\.0).joined(separator: " OR ") + ")")
            for (_, b) in idClauses { binds.append(contentsOf: b) }
        } else {
            for (clause, b) in idClauses {
                clauses.append(clause)
                binds.append(contentsOf: b)
            }
        }

        if let names = scope.moduleNames, !names.isEmpty, scope.matchAnyLevel != true {
            let sub = names.map { _ in "(LOWER(m.id) = LOWER(?) OR LOWER(m.name) LIKE LOWER(?))" }.joined(separator: " OR ")
            clauses.append("(\(sub))")
            for n in names {
                binds.append(.text(n))
                binds.append(.text("%\(n)%"))
            }
        }
        if let names = scope.collectionNames, !names.isEmpty, scope.matchAnyLevel != true {
            let sub = names.map { _ in "(LOWER(c.id) = LOWER(?) OR LOWER(c.name) LIKE LOWER(?))" }.joined(separator: " OR ")
            clauses.append("(\(sub))")
            for n in names {
                binds.append(.text(n))
                binds.append(.text("%\(n)%"))
            }
        }
        let folderTerms = scope.matchAnyLevel == true ? [] : (scope.folderNames ?? []) + (scope.folderPaths ?? [])
        if !folderTerms.isEmpty {
            let sub = folderTerms.map { _ in "(LOWER(COALESCE(wf.id, '')) = LOWER(?) OR LOWER(COALESCE(wf.name, '')) LIKE LOWER(?) OR LOWER(COALESCE(wf.path, '')) LIKE LOWER(?))" }.joined(separator: " OR ")
            clauses.append("(\(sub))")
            for fn in folderTerms {
                binds.append(.text(fn))
                binds.append(.text("%\(fn)%"))
                binds.append(.text("%\(fn)%"))
            }
        }
        if let titles = scope.documentTitles, !titles.isEmpty, scope.matchAnyLevel != true {
            let sub = titles.map { _ in "(LOWER(\(tableAlias).id) = LOWER(?) OR REPLACE(LOWER(\(tableAlias).title), '_', ' ') LIKE LOWER(?) OR LOWER(\(tableAlias).file_path) LIKE LOWER(?))" }.joined(separator: " OR ")
            clauses.append("(\(sub))")
            for t in titles {
                binds.append(.text(t))
                binds.append(.text("%\(t.replacingOccurrences(of: "_", with: " "))%"))
                binds.append(.text("%\(t)%"))
            }
        }
        if let kinds = scope.documentKinds, !kinds.isEmpty {
            let wanted = Set(kinds)
            var matched: [String] = []
            try? query("SELECT id, title, file_path, page_count, is_slide_deck FROM documents") { stmt in
                let kind = DocumentKind.classify(title: colText(stmt, 1), filePath: colText(stmt, 2), pageCount: colInt(stmt, 3),
                                                 isSlideDeck: colOptionalDouble(stmt, 4).map { $0 != 0 })
                if wanted.contains(kind) { matched.append(colText(stmt, 0)) }
            }
            if matched.isEmpty {
                clauses.append("1 = 0")
            } else {
                let ph = Array(repeating: "?", count: matched.count).joined(separator: ",")
                clauses.append("\(tableAlias).id IN (\(ph))")
                binds.append(contentsOf: matched.map { .text($0) })
            }
        }
        return (clauses, binds)
    }

    // MARK: - Hybrid Semantic + FTS5 Search with Context Window & Figures

    // MARK: - Trigram index (optional, built on request)

    /// Second full-text index over word fragments: finds parts of German compounds ("Präeklampsie" in
    /// "Präeklampsiescreening") and survives typos. Optional because it grows the database by about a third.
    public var hasTrigramIndex: Bool {
        lock.withLock {
            if let known = trigramIndexExists { return known }
            var exists = false
            try? query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'chunks_trigram'") { _ in exists = true }
            trigramIndexExists = exists
            return exists
        }
    }

    /// Characters of passage text the trigram index would cover (its size is about 3–4× that).
    public func trigramIndexSourceBytes() throws -> Int64 {
        var bytes: Int64 = 0
        try query("SELECT sum(length(breadcrumb) + length(content)) FROM chunks") { stmt in bytes = Int64(colInt(stmt, 0)) }
        return bytes
    }

    /// Builds the trigram index from all passages (one transaction; ~10–30 s for 30 000 passages).
    public func buildTrigramIndex() throws {
        try transaction {
            try execute("""
                DROP TABLE IF EXISTS chunks_trigram;
                CREATE VIRTUAL TABLE chunks_trigram USING fts5(
                    chunk_id UNINDEXED, document_id UNINDEXED, content, tokenize = 'trigram'
                );
                INSERT INTO chunks_trigram (chunk_id, document_id, content)
                    SELECT id, document_id, breadcrumb || char(10) || content FROM chunks;
            """)
        }
        lock.withLock { trigramIndexExists = true }
    }

    /// Removes the trigram index (the file shrinks only after the next compaction).
    public func removeTrigramIndex() throws {
        try execute("DROP TABLE IF EXISTS chunks_trigram;")
        lock.withLock { trigramIndexExists = false }
    }

    // MARK: - Vectors in memory

    /// Count and highest rowid of the space's vectors: changes with every added, removed or re-indexed passage.
    private func vectorFingerprint(_ space: VectorSpace) throws -> String {
        var fp = ""
        let sql = space.inline
            ? "SELECT count(*), max(rowid) FROM chunks WHERE length(embedding) > 0"
            : "SELECT count(*), max(rowid) FROM chunk_vectors WHERE space_id = ?"
        try query(sql, space.inline ? [] : [.text(space.id)]) { stmt in fp = "\(colInt(stmt, 0))-\(colInt(stmt, 1))" }
        return fp
    }

    /// The space's vectors in memory; built on first use (~0.3 s for 30 000 passages) and after every change.
    public func vectorIndex(for space: VectorSpace) throws -> VectorIndex {
        try lock.withLock {
            vectorIndexUsedAt = Date()
            let fingerprint = try vectorFingerprint(space)
            if let cached = vectorIndexes[space.id], cached.fingerprint == fingerprint { return cached }
            let sql = spaceSQL(space)
            let expected = Int(fingerprint.split(separator: "-").first ?? "") ?? 0
            let useInt8 = expected >= 60_000 || HippoSettingsManager.shared.settings.energyMode == .saver
            let builder = VectorIndex.Builder(
                spaceID: space.id,
                fingerprint: fingerprint,
                precision: useInt8 ? .int8 : .float16,
                expectedRows: expected
            )
            try query("""
                SELECT ch.id, ch.document_id, ch.chunk_index, ch.page_number, \(sql.chunkVector)
                FROM chunks ch \(sql.chunkJoin)
                WHERE length(\(sql.chunkVector)) > 0
            """, sql.binds) { stmt in
                let vec = VectorMath.decodeFloat32Blob(colBlob(stmt, 4))
                builder.append(chunkID: colText(stmt, 0), documentID: colText(stmt, 1),
                               chunkIndex: colInt(stmt, 2), pageNumber: colInt(stmt, 3), vector: vec)
            }
            let index = builder.build()
            vectorIndexes[space.id] = index
            if let handle { sqlite3_db_release_memory(handle) }
            return index
        }
    }

    /// Drops cached in-RAM vector indexes and asks SQLite to release its page cache back to macOS.
    public func clearVectorIndexCache() {
        lock.withLock {
            vectorIndexes.removeAll()
            if let handle { sqlite3_db_release_memory(handle) }
        }
    }

    /// Resolves `scope` to a concrete set of document IDs (or `nil` when unscoped = whole library).
    public func resolveScopedDocumentIDs(_ scope: ScopeFilter) throws -> Set<String>? {
        let (clauses, binds) = buildDocumentScopeSQL(scope, tableAlias: "d")
        return try scopedDocumentIDs(clauses, binds)
    }

    /// Reads one chunk's text by `(documentID, chunkIndex)` for ParentSectionMerger gap bridging.
    public func chunkContent(documentID: String, chunkIndex: Int) -> String? {
        var found: String?
        try? query(
            "SELECT content FROM chunks WHERE document_id = ? AND chunk_index = ? LIMIT 1",
            [.text(documentID), .int(chunkIndex)]
        ) { stmt in
            found = colText(stmt, 0)
        }
        return found
    }

    public func chunkContent(id: String) -> String? {
        var found: String?
        try? query("SELECT content FROM chunks WHERE id = ?", [.text(id)]) { stmt in found = colText(stmt, 0) }
        return found
    }

    /// Documents inside the scope (nil = all), for filtering the in-memory vectors.
    private func scopedDocumentIDs(_ clauses: [String], _ binds: [BindValue]) throws -> Set<String>? {
        guard !clauses.isEmpty else { return nil }
        var ids = Set<String>()
        try query("""
            SELECT d.id FROM documents d
            JOIN collections c ON d.collection_id = c.id
            LEFT JOIN modules m ON c.module_id = m.id
            LEFT JOIN watched_folders wf ON d.folder_id = wf.id
            WHERE \(clauses.joined(separator: " AND "))
        """, binds) { stmt in ids.insert(colText(stmt, 0)) }
        return ids
    }

    public func hybridSearch(
        queryText: String,
        queryVector: [Float],
        scope: ScopeFilter = ScopeFilter(),
        contextChunks: Int = 1,
        includeFigures: Bool = true,
        topK: Int = 8,
        lexicalRerank: Bool? = nil,
        space: VectorSpace? = nil
    ) throws -> [SearchResultItem] {
        let (docClauses, docBinds) = buildDocumentScopeSQL(scope, tableAlias: "d")
        var allClauses = docClauses
        var allBinds = docBinds

        if let pStart = scope.pageStart {
            allClauses.append("ch.page_number >= ?")
            allBinds.append(.int(pStart))
        }
        if let pEnd = scope.pageEnd {
            allClauses.append("ch.page_number <= ?")
            allBinds.append(.int(pEnd))
        }

        let whereSQL = allClauses.isEmpty ? "" : "WHERE " + allClauses.joined(separator: " AND ")

        struct CandidateChunk {
            let chunkID: String
            let docID: String
            let docTitle: String
            let docPath: String
            let colID: String
            let colName: String
            let modID: String
            let modName: String
            let pageNumber: Int
            let chunkIndex: Int
            let breadcrumb: String
            let content: String
            var vectorScore: Double
            var keywordScore: Double
        }

        // Ranking needs only id, document, position and the two scores; title, path, breadcrumb and the full text are
        // loaded afterwards for the few ranked chunks. (Building every chunk with its text took ~1 s per search on a
        // 30 000-chunk library; the ranking itself is unchanged.)
        struct LightChunk {
            let chunkID: String
            let docID: String
            let chunkIndex: Int
            let vectorScore: Double
            var keywordScore: Double
        }
        var candidates: [String: LightChunk] = [:]

        // 1. Vector Cosine Pass over scoped chunks: from memory (a few ms), else from SQLite.
        let searchSpace = try space ?? activeVectorSpace()
        if vectorIndexEnabled, let index = try? vectorIndex(for: searchSpace), index.count > 0,
           index.dimension == queryVector.count {
            let allowed = try scopedDocumentIDs(docClauses, docBinds)
            let pages = scope.pageRange
            let scores = index.scores(query: queryVector, allowedDocuments: allowed, pages: pages)
            for i in 0..<index.count where scores[i] > -.infinity {
                candidates[index.chunkIDs[i]] = LightChunk(chunkID: index.chunkIDs[i], docID: index.documentID(ofRow: i),
                                                           chunkIndex: Int(index.chunkIndex[i]),
                                                           vectorScore: Double(scores[i]), keywordScore: 0)
            }
        } else {
            let spaceSQL = spaceSQL(searchSpace)
            let sql = """
                SELECT ch.id, ch.document_id, ch.chunk_index, \(spaceSQL.chunkVector)
                FROM chunks ch
                \(spaceSQL.chunkJoin)
                JOIN documents d ON ch.document_id = d.id
                JOIN collections c ON d.collection_id = c.id
                LEFT JOIN modules m ON c.module_id = m.id
                LEFT JOIN watched_folders wf ON d.folder_id = wf.id
                \(whereSQL)
            """
            try query(sql, spaceSQL.binds + allBinds) { stmt in
                let cid = colText(stmt, 0)
                let sim = Double(VectorMath.dotProduct(queryVector, colBlob(stmt, 3)))
                candidates[cid] = LightChunk(chunkID: cid, docID: colText(stmt, 1), chunkIndex: colInt(stmt, 2),
                                             vectorScore: sim, keywordScore: 0)
            }
        }

        // 2. Keyword rankings inside the scope (BM25): any word, all words, word stems as substrings (trigram).
        let settings = HippoSettingsManager.shared.settings
        let weights = settings.effectiveSearchWeights(modelID: searchSpace.modelID)
        func ftsRanking(_ table: String, _ match: String?, bm25: String, keepScore: Bool = false) -> [String] {
            guard let match, !match.isEmpty else { return [] }
            var ids: [String] = []
            // Whole library: the best 1 000 are plenty (a common word matches thousands of passages, sorting them all
            // took ~0.3 s). In a scope there is no cut-off: it would drop every hit inside a narrow scope.
            let limit = docClauses.isEmpty && scope.pageStart == nil && scope.pageEnd == nil ? " LIMIT 1000" : ""
            try? query("SELECT chunk_id, -\(bm25) AS s FROM \(table) WHERE \(table) MATCH ? ORDER BY s DESC\(limit)", [.text(match)]) { stmt in
                let cid = colText(stmt, 0)
                guard candidates[cid] != nil else { return }
                ids.append(cid)
                if keepScore { candidates[cid]?.keywordScore = max(0, colDouble(stmt, 1)) }
            }
            return ids
        }
        // The word list also feeds the keyword rule ("Wortregel"), which reads its BM25 score.
        let wordRanking = weights.word > 0 || lexicalRerank ?? settings.enableReranker
            ? ftsRanking("chunks_fts", makeFTSQuery(queryText), bm25: "bm25(chunks_fts, 1.5, 1.0)", keepScore: true) : []
        let exactRanking = weights.exact > 0
            ? ftsRanking("chunks_fts", Self.allWordsFTSQuery(queryText), bm25: "bm25(chunks_fts, 1.5, 1.0)") : []
        let trigramRanking = weights.trigram > 0 && hasTrigramIndex
            ? ftsRanking("chunks_trigram", Self.trigramFTSQuery(queryText), bm25: "bm25(chunks_trigram)") : []

        // 3. Weighted reciprocal rank fusion (k = 60); the vector ranking counts 1.
        let byVector = candidates.values.sorted { $0.vectorScore > $1.vectorScore }.map(\.chunkID)
        let fused = SearchWeights.fuse(vector: byVector, word: weights.word > 0 ? wordRanking : [],
                                       exact: exactRanking, trigram: trigramRanking, weights: weights)

        let useLexicalRerank = lexicalRerank ?? settings.enableReranker
        let initialLimit = useLexicalRerank
            ? max(topK, settings.rerankCandidatePoolSize, settings.retrievalTopKPool)
            : max(1, topK)

        // Shown relevance stays the cosine similarity (fusion scores are tiny rank sums).
        let sortedCandidates = candidates.values
            .map { item -> (LightChunk, Double, Double) in (item, fused[item.chunkID] ?? 0, item.vectorScore) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 > $1.2 }
            .map { ($0.0, max(0, $0.2)) }

        // Merge neighbouring chunks of the same document (they overlap and repeat each other):
        // keep the best-ranked one and widen its context so the neighbour's text stays visible.
        var rankedLight: [(LightChunk, Double)] = []
        var mergedBefore: [String: Int] = [:]
        var mergedAfter: [String: Int] = [:]
        var mergedCount: [String: Int] = [:]
        for (item, score) in sortedCandidates {
            if let primary = rankedLight.first(where: { $0.0.docID == item.docID && abs($0.0.chunkIndex - item.chunkIndex) <= 1 })?.0 {
                let delta = item.chunkIndex - primary.chunkIndex
                if delta < 0 { mergedBefore[primary.chunkID] = 1 }
                if delta > 0 { mergedAfter[primary.chunkID] = 1 }
                mergedCount[primary.chunkID, default: 0] += 1
                continue
            }
            rankedLight.append((item, score))
            if rankedLight.count >= initialLimit { break }
        }

        // Full rows only for the ranked chunks.
        var details: [String: CandidateChunk] = [:]
        if !rankedLight.isEmpty {
            let ph = Array(repeating: "?", count: rankedLight.count).joined(separator: ",")
            try query("""
                SELECT ch.id, d.title, d.file_path, c.id, c.name, m.id, m.name, ch.page_number, ch.breadcrumb, ch.content
                FROM chunks ch
                JOIN documents d ON ch.document_id = d.id
                JOIN collections c ON d.collection_id = c.id
                LEFT JOIN modules m ON c.module_id = m.id
                WHERE ch.id IN (\(ph))
            """, rankedLight.map { .text($0.0.chunkID) }) { stmt in
                let cid = colText(stmt, 0)
                guard let light = candidates[cid] else { return }
                details[cid] = CandidateChunk(
                    chunkID: cid, docID: light.docID, docTitle: colText(stmt, 1), docPath: colText(stmt, 2),
                    colID: colText(stmt, 3), colName: colText(stmt, 4), modID: colText(stmt, 5), modName: colText(stmt, 6),
                    pageNumber: colInt(stmt, 7), chunkIndex: light.chunkIndex, breadcrumb: colText(stmt, 8),
                    content: colText(stmt, 9), vectorScore: light.vectorScore, keywordScore: light.keywordScore
                )
            }
        }
        let ranked: [(CandidateChunk, Double)] = rankedLight.compactMap { light, score in details[light.chunkID].map { ($0, score) } }

        // 4. Assemble Context Before / After & Page Figures
        var candidateResults: [SearchResultItem] = []
        for (idx, (item, combinedScore)) in ranked.enumerated() {
            let (beforeText, afterText) = try fetchAdjacentChunksText(
                documentID: item.docID,
                chunkIndex: item.chunkIndex,
                before: max(contextChunks, mergedBefore[item.chunkID] ?? 0),
                after: max(contextChunks, mergedAfter[item.chunkID] ?? 0)
            )
            let pageImgPath = HippoPaths.pagesAssetsDir
                .appendingPathComponent(item.docID)
                .appendingPathComponent("page_\(item.pageNumber).png").path
            let figs = includeFigures ? try fetchFiguresOnPage(
                documentID: item.docID,
                documentTitle: item.docTitle,
                documentPath: item.docPath,
                collectionName: item.colName,
                moduleName: item.modName,
                pageNumber: item.pageNumber
            ) : []

            candidateResults.append(SearchResultItem(
                rank: idx + 1,
                score: (combinedScore * 1000).rounded() / 1000,
                vectorScore: (item.vectorScore * 1000).rounded() / 1000,
                keywordScore: (item.keywordScore * 1000).rounded() / 1000,
                chunkID: item.chunkID,
                documentID: item.docID,
                documentTitle: item.docTitle,
                documentPath: item.docPath,
                collectionID: item.colID,
                collectionName: item.colName,
                moduleID: item.modID,
                moduleName: item.modName,
                pageNumber: item.pageNumber,
                breadcrumb: item.breadcrumb,
                contextBefore: beforeText,
                matchedContent: item.content,
                contextAfter: afterText,
                fullPageImagePath: pageImgPath,
                figuresOnPage: figs,
                chunkIndex: item.chunkIndex,
                mergedNeighborCount: mergedCount[item.chunkID]
            ))
        }

        // 5. Optional Cross-Encoder Re-Ranking & Threshold Filtering
        if useLexicalRerank && candidateResults.count > 1 {
            let reranked = HippoRerankerService.rerank(
                query: queryText,
                candidates: candidateResults,
                model: settings.selectedRerankerModel,
                topK: topK,
                minScore: settings.minCosineScore
            )
            if !reranked.isEmpty {
                return reranked
            }
        }

        let thresholdFiltered = candidateResults.filter {
            $0.score >= settings.minCosineScore || $0.vectorScore >= settings.minCosineScore
        }
        let sourceList = thresholdFiltered.isEmpty ? candidateResults : thresholdFiltered
        return Array(sourceList.prefix(max(1, topK))).enumerated().map { idx, item in
            var copy = item
            copy.rank = idx + 1
            return copy
        }
    }

    // MARK: - Dedicated Figure & Diagram Search (Visual + Caption Vector + FTS5)

    public func searchFigures(
        queryText: String,
        queryVector: [Float],
        scope: ScopeFilter = ScopeFilter(),
        topK: Int = 8,
        deduplicateByPage: Bool = true,
        space: VectorSpace? = nil,
        imageQueryVector: [Float]? = nil,
        tablesOnly: Bool = false
    ) throws -> [FigureResultItem] {
        let space = try space ?? activeVectorSpace()
        // Image vectors are EmbeddingGemma 2 vectors: compare them with an EmbeddingGemma 2 question vector.
        let imageVector = imageQueryVector ?? (space.modelID == VectorSpace.legacyModelID ? queryVector : nil)
        let spaceSQL = spaceSQL(space)
        let (docClauses, docBinds) = buildDocumentScopeSQL(scope, tableAlias: "d")
        var allClauses = docClauses
        var allBinds = docBinds
        if let pStart = scope.pageStart {
            allClauses.append("f.page_number >= ?")
            allBinds.append(.int(pStart))
        }
        if let pEnd = scope.pageEnd {
            allClauses.append("f.page_number <= ?")
            allBinds.append(.int(pEnd))
        }
        // Before the ranking: only one figure in twenty is a table, behind the best figures hardly any is left.
        if tablesOnly { allClauses.append("(ltrim(f.figure_label) LIKE 'tab%' OR ltrim(f.caption_text) LIKE 'tab%')") }
        let whereSQL = allClauses.isEmpty ? "" : "WHERE " + allClauses.joined(separator: " AND ")

        var ftsBoosts: [String: Double] = [:]
        if let ftsQuery = makeFTSQuery(queryText), !ftsQuery.isEmpty {
            try? query("""
                SELECT figure_id, -bm25(figures_fts, 2.0, 1.5, 1.0) AS score
                FROM figures_fts WHERE figures_fts MATCH ?
            """, [.text(ftsQuery)]) { stmt in
                ftsBoosts[colText(stmt, 0)] = max(0, colDouble(stmt, 1))
            }
        }

        // Score with ids, page, label and vectors only; titles, captions, context and paths are loaded for the
        // returned figures alone (reading every figure row in full cost most of the search time on large libraries).
        struct LightFigure {
            let id: String
            let docID: String
            let page: Int
            let label: String
            let bboxJSON: String
            let score: Double
        }
        let sql = """
            SELECT f.id, f.document_id, f.page_number, f.figure_label, f.bbox_json, f.visual_embedding, \(spaceSQL.figureVector), length(trim(COALESCE(f.caption_text, '')))
            FROM figures f
            \(spaceSQL.figureJoin)
            JOIN documents d ON f.document_id = d.id
            JOIN collections c ON d.collection_id = c.id
            LEFT JOIN modules m ON c.module_id = m.id
            LEFT JOIN watched_folders wf ON d.folder_id = wf.id
            \(whereSQL)
        """
        var light: [LightFigure] = []
        try query(sql, spaceSQL.binds + allBinds) { stmt in
            let fid = colText(stmt, 0)
            let visualBlob = colBlob(stmt, 5)
            let captionBlob = colBlob(stmt, 6)
            let captionLen = colInt(stmt, 7)
            let hasVisual = imageVector != nil && !visualBlob.isEmpty
            let hasCaption = !queryVector.isEmpty && !captionBlob.isEmpty
            guard hasVisual || hasCaption else { return }
            let visual = hasVisual ? Double(VectorMath.dotProduct(imageVector!, visualBlob)) : 0
            let captionScore = hasCaption ? Double(VectorMath.dotProduct(queryVector, captionBlob)) : 0
            // A missing side counts as the other one (no image vector, or the figure is not yet in this space).
            let visSim = hasVisual ? visual : captionScore
            let capSim = hasCaption ? captionScore : visual
            let fts = min(0.25, (ftsBoosts[fid] ?? 0) * 0.04)
            // When a figure has a real caption or AI description (>= 25 chars), its text vector is much
            // sharper (~0.91 MRR) than raw vision (~0.54-0.61 MRR); favour caption while letting strong visual hits rise.
            // Uncaptioned figures and image-to-image queries rely on the visual vector.
            let combined: Double
            if hasCaption && hasVisual && captionLen >= 25 {
                combined = max(capSim, visSim * 0.92) * 0.65 + (capSim * 0.70 + visSim * 0.30) * 0.35 + fts
            } else {
                combined = max(visSim, capSim * 0.95) * 0.65 + ((visSim + capSim) * 0.5) * 0.35 + fts
            }
            light.append(LightFigure(id: fid, docID: colText(stmt, 1), page: colInt(stmt, 2), label: colText(stmt, 3),
                                     bboxJSON: colText(stmt, 4), score: (combined * 1000).rounded() / 1000))
        }

        func area(_ json: String) -> Double {
            guard let r = try? JSONDecoder().decode(NormalizedRect.self, from: Data(json.utf8)) else { return 1 }
            return r.width * r.height
        }
        let sorted = light.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            let aHasNamedCaption = !a.label.hasPrefix("Abb. S.")
            let bHasNamedCaption = !b.label.hasPrefix("Abb. S.")
            if aHasNamedCaption != bHasNamedCaption { return aHasNamedCaption }
            return area(a.bboxJSON) > area(b.bboxJSON)
        }

        var chosen: [LightFigure] = []
        if deduplicateByPage {
            var seenPages = Set<String>()
            for item in sorted where seenPages.insert("\(item.docID)#\(item.page)").inserted {
                chosen.append(item)
                if chosen.count >= max(1, topK) { break }
            }
        } else {
            chosen = Array(sorted.prefix(max(1, topK)))
        }
        guard !chosen.isEmpty else { return [] }

        var full: [String: FigureResultItem] = [:]
        let ph = Array(repeating: "?", count: chosen.count).joined(separator: ",")
        let scores = Dictionary(uniqueKeysWithValues: chosen.map { ($0.id, $0.score) })
        try query("""
            SELECT f.id, f.document_id, d.title, d.file_path, c.name, m.name,
                   f.page_number, f.breadcrumb, f.figure_label, f.caption_text,
                   f.surrounding_context, f.cropped_image_path, f.full_page_image_path, f.bbox_json
            FROM figures f
            JOIN documents d ON f.document_id = d.id
            JOIN collections c ON d.collection_id = c.id
            LEFT JOIN modules m ON c.module_id = m.id
            WHERE f.id IN (\(ph))
        """, chosen.map { .text($0.id) }) { stmt in
            let fid = colText(stmt, 0)
            let bbox = (try? JSONDecoder().decode(NormalizedRect.self, from: Data(colText(stmt, 13).utf8)))
                ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
            full[fid] = FigureResultItem(
                figureID: fid,
                documentID: colText(stmt, 1),
                documentTitle: colText(stmt, 2),
                documentPath: colText(stmt, 3),
                collectionName: colText(stmt, 4),
                moduleName: colText(stmt, 5),
                pageNumber: colInt(stmt, 6),
                breadcrumb: colText(stmt, 7),
                label: colText(stmt, 8),
                caption: colText(stmt, 9),
                surroundingContext: colText(stmt, 10),
                croppedImagePath: colText(stmt, 11),
                fullPageImagePath: colText(stmt, 12),
                bbox: bbox,
                score: scores[fid] ?? 0
            )
        }
        return chosen.compactMap { full[$0.id] }
    }

    // MARK: - Figure caption maintenance

    /// Figures without a real caption ("Abb. S.N-k"), with what is needed to re-derive and re-embed their caption.
    public struct UncaptionedFigure: Sendable {
        public let id: String
        public let documentTitle: String
        public let documentPath: String
        public let pageNumber: Int
        public let bbox: NormalizedRect
        public let label: String
        public let caption: String
        public let context: String
        /// The visual vector is the caption vector (image vectors were off when it was indexed).
        public let visualIsCaption: Bool
    }

    public func listUncaptionedFigures() throws -> [UncaptionedFigure] {
        var out: [UncaptionedFigure] = []
        try query("""
            SELECT f.id, d.title, d.file_path, f.page_number, f.bbox_json, f.figure_label, f.caption_text,
                   f.surrounding_context, f.visual_embedding = f.caption_embedding
            FROM figures f JOIN documents d ON d.id = f.document_id
            WHERE f.figure_label LIKE 'Abb. S.%'
            ORDER BY d.file_path, f.page_number
        """) { stmt in
            let bbox = (try? JSONDecoder().decode(NormalizedRect.self, from: Data(colText(stmt, 4).utf8)))
                ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
            out.append(UncaptionedFigure(id: colText(stmt, 0), documentTitle: colText(stmt, 1), documentPath: colText(stmt, 2),
                                         pageNumber: colInt(stmt, 3), bbox: bbox, label: colText(stmt, 5),
                                         caption: colText(stmt, 6), context: colText(stmt, 7), visualIsCaption: colInt(stmt, 8) == 1))
        }
        return out
    }

    /// Replaces a figure's caption, its keyword-index entry and its caption vector (and the visual vector where that
    /// was only a copy of the caption vector).
    public func updateFigureCaption(id: String, caption: String, captionVector: [Float], visualIsCaption: Bool,
                                    space: VectorSpace? = nil) throws {
        let blob = VectorMath.encodeFloat32Blob(captionVector)
        let space = try space ?? activeVectorSpace()
        try transaction {
            if space.inline {
                try run("UPDATE figures SET caption_text = ?, caption_embedding = ? WHERE id = ?", [.text(caption), .blob(blob), .text(id)])
            } else {
                try run("UPDATE figures SET caption_text = ? WHERE id = ?", [.text(caption), .text(id)])
                try run("INSERT OR REPLACE INTO figure_vectors (space_id, figure_id, vector) VALUES (?, ?, ?)",
                        [.text(space.id), .text(id), .blob(blob)])
            }
            // The visual column holds image-model vectors: only an inline (EmbeddingGemma 2) caption vector may replace it.
            if visualIsCaption && space.inline {
                try run("UPDATE figures SET visual_embedding = ? WHERE id = ?", [.blob(blob), .text(id)])
            }
            try run("UPDATE figures_fts SET caption_text = ? WHERE figure_id = ?", [.text(caption), .text(id)])
        }
    }

    // MARK: - Context Expansion & Overview

    public func fetchAdjacentChunksText(documentID: String, chunkIndex: Int, radius: Int) throws -> (before: String, after: String) {
        try fetchAdjacentChunksText(documentID: documentID, chunkIndex: chunkIndex, before: radius, after: radius)
    }

    public func fetchAdjacentChunksText(documentID: String, chunkIndex: Int, before: Int, after: Int) throws -> (before: String, after: String) {
        let bCount = max(0, before)
        let aCount = max(0, after)
        guard bCount > 0 || aCount > 0 else { return ("", "") }
        var beforeParts: [String] = []
        var afterParts: [String] = []
        try query("""
            SELECT chunk_index, content FROM chunks
            WHERE document_id = ? AND chunk_index BETWEEN ? AND ?
            ORDER BY chunk_index ASC
        """, [.text(documentID), .int(chunkIndex - bCount), .int(chunkIndex + aCount)]) { stmt in
            let idx = colInt(stmt, 0)
            let text = colText(stmt, 1)
            if idx < chunkIndex { beforeParts.append(text) }
            else if idx > chunkIndex { afterParts.append(text) }
        }
        return (beforeParts.joined(separator: "\n\n"), afterParts.joined(separator: "\n\n"))
    }

    public func expandChunkContext(chunkID: String, before: Int = 2, after: Int = 2) throws -> SearchResultItem? {
        if chunkID.hasPrefix("fig:") || chunkID.hasPrefix("fig_") {
            let rawFigID = chunkID.hasPrefix("fig:") ? String(chunkID.dropFirst(4)) : chunkID
            if let figItem = try expandFigureContext(figureID: rawFigID, before: before, after: after) {
                return figItem
            }
        }

        var found: (docID: String, docTitle: String, docPath: String, colID: String, colName: String, modID: String, modName: String, page: Int, idx: Int, breadcrumb: String, content: String)?
        try query("""
            SELECT ch.document_id, d.title, d.file_path, c.id, c.name, m.id, m.name,
                   ch.page_number, ch.chunk_index, ch.breadcrumb, ch.content
            FROM chunks ch
            JOIN documents d ON ch.document_id = d.id
            JOIN collections c ON d.collection_id = c.id
            LEFT JOIN modules m ON c.module_id = m.id
            WHERE ch.id = ?
        """, [.text(chunkID)]) { stmt in
            found = (
                colText(stmt, 0), colText(stmt, 1), colText(stmt, 2),
                colText(stmt, 3), colText(stmt, 4), colText(stmt, 5), colText(stmt, 6),
                colInt(stmt, 7), colInt(stmt, 8), colText(stmt, 9), colText(stmt, 10)
            )
        }
        guard let f = found else { return nil }
        let (bText, aText) = try fetchAdjacentChunksText(documentID: f.docID, chunkIndex: f.idx, before: before, after: after)
        let pageImgPath = HippoPaths.pagesAssetsDir.appendingPathComponent(f.docID).appendingPathComponent("page_\(f.page).png").path
        let figs = try fetchFiguresOnPage(
            documentID: f.docID,
            documentTitle: f.docTitle,
            documentPath: f.docPath,
            collectionName: f.colName,
            moduleName: f.modName,
            pageNumber: f.page
        )
        return SearchResultItem(
            rank: 1,
            score: 1.0,
            vectorScore: 1.0,
            keywordScore: 1.0,
            chunkID: chunkID,
            documentID: f.docID,
            documentTitle: f.docTitle,
            documentPath: f.docPath,
            collectionID: f.colID,
            collectionName: f.colName,
            moduleID: f.modID,
            moduleName: f.modName,
            pageNumber: f.page,
            breadcrumb: f.breadcrumb,
            contextBefore: bText,
            matchedContent: f.content,
            contextAfter: aText,
            fullPageImagePath: pageImgPath,
            figuresOnPage: figs
        )
    }

    private func expandFigureContext(figureID: String, before: Int, after: Int) throws -> SearchResultItem? {
        var foundFig: (
            fig: FigureResultItem,
            colID: String,
            modID: String
        )?
        try query("""
            SELECT f.id, f.document_id, d.title, d.file_path, c.id, c.name, m.id, m.name,
                   f.page_number, f.breadcrumb, f.figure_label, f.caption_text,
                   f.surrounding_context, f.cropped_image_path, f.full_page_image_path, f.bbox_json
            FROM figures f
            JOIN documents d ON f.document_id = d.id
            JOIN collections c ON d.collection_id = c.id
            LEFT JOIN modules m ON c.module_id = m.id
            WHERE f.id = ?
        """, [.text(figureID)]) { stmt in
            let bboxStr = colText(stmt, 15)
            let bbox = (try? JSONDecoder().decode(NormalizedRect.self, from: Data(bboxStr.utf8)))
                ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
            let item = FigureResultItem(
                figureID: colText(stmt, 0),
                documentID: colText(stmt, 1),
                documentTitle: colText(stmt, 2),
                documentPath: colText(stmt, 3),
                collectionName: colText(stmt, 5),
                moduleName: colText(stmt, 7),
                pageNumber: colInt(stmt, 8),
                breadcrumb: colText(stmt, 9),
                label: colText(stmt, 10),
                caption: colText(stmt, 11),
                surroundingContext: colText(stmt, 12),
                croppedImagePath: colText(stmt, 13),
                fullPageImagePath: colText(stmt, 14),
                bbox: bbox,
                score: 1.0
            )
            foundFig = (item, colText(stmt, 4), colText(stmt, 6))
        }
        guard let matched = foundFig else { return nil }
        let fig = matched.fig
        let allFigsOnPage = try fetchFiguresOnPage(
            documentID: fig.documentID,
            documentTitle: fig.documentTitle,
            documentPath: fig.documentPath,
            collectionName: fig.collectionName,
            moduleName: fig.moduleName,
            pageNumber: fig.pageNumber
        )

        // Find chunk indices on this page to gather contextBefore and contextAfter
        var pageChunkIndices: [Int] = []
        var pageChunkTexts: [String] = []
        try query("""
            SELECT chunk_index, content FROM chunks
            WHERE document_id = ? AND page_number = ?
            ORDER BY chunk_index ASC
        """, [.text(fig.documentID), .int(fig.pageNumber)]) { stmt in
            pageChunkIndices.append(colInt(stmt, 0))
            pageChunkTexts.append(colText(stmt, 1))
        }

        var bText = ""
        var aText = ""
        if let firstIdx = pageChunkIndices.first, let lastIdx = pageChunkIndices.last {
            let (beforePart, _) = try fetchAdjacentChunksText(documentID: fig.documentID, chunkIndex: firstIdx, before: before, after: 0)
            let (_, afterPart) = try fetchAdjacentChunksText(documentID: fig.documentID, chunkIndex: lastIdx, before: 0, after: after)
            bText = beforePart
            aText = afterPart
        }

        var result = SearchResultItem(
            figureHit: fig,
            rank: 1,
            score: 1.0,
            collectionID: matched.colID,
            moduleID: matched.modID,
            allFiguresOnPage: allFigsOnPage
        )
        result.contextBefore = bText
        if !pageChunkTexts.isEmpty {
            result.matchedContent = ([fig.label + ": " + fig.caption] + pageChunkTexts).joined(separator: "\n\n")
        }
        result.contextAfter = aText
        return result
    }

    public func fetchFiguresOnPage(
        documentID: String,
        documentTitle: String,
        documentPath: String,
        collectionName: String,
        moduleName: String,
        pageNumber: Int? = nil
    ) throws -> [FigureResultItem] {
        var sql = """
            SELECT id, page_number, breadcrumb, figure_label, caption_text,
                   surrounding_context, cropped_image_path, full_page_image_path, bbox_json
            FROM figures WHERE document_id = ?
        """
        var binds: [BindValue] = [.text(documentID)]
        if let pageNumber {
            sql += " AND page_number = ?"
            binds.append(.int(pageNumber))
        }
        sql += " ORDER BY page_number ASC, id ASC"

        var list: [FigureResultItem] = []
        try query(sql, binds) { stmt in
            let bboxStr = colText(stmt, 8)
            let bbox = (try? JSONDecoder().decode(NormalizedRect.self, from: Data(bboxStr.utf8)))
                ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
            list.append(FigureResultItem(
                figureID: colText(stmt, 0),
                documentID: documentID,
                documentTitle: documentTitle,
                documentPath: documentPath,
                collectionName: collectionName,
                moduleName: moduleName,
                pageNumber: colInt(stmt, 1),
                breadcrumb: colText(stmt, 2),
                label: colText(stmt, 3),
                caption: colText(stmt, 4),
                surroundingContext: colText(stmt, 5),
                croppedImagePath: colText(stmt, 6),
                fullPageImagePath: colText(stmt, 7),
                bbox: bbox,
                score: 1.0
            ))
        }
        return list
    }

    /// Lists indexed figures (or only table figures) across the given documents, optionally filtered by a text query.
    public func listFigures(
        documentIDs: [String]? = nil,
        tablesOnly: Bool = false,
        filterText: String = "",
        limit: Int = 240
    ) throws -> [FigureResultItem] {
        try figures(documentIDs: documentIDs, tablesOnly: tablesOnly, filterText: filterText, limit: limit).items
    }

    /// The first `limit` figures and how many there are in all.
    public func figures(
        documentIDs: [String]? = nil,
        figureID: String? = nil,
        tablesOnly: Bool = false,
        filterText: String = "",
        limit: Int = 240
    ) throws -> (items: [FigureResultItem], total: Int) {
        var sql = """
            SELECT f.id, f.document_id, d.title, d.file_path, c.name, COALESCE(m.name, ''),
                   f.page_number, f.breadcrumb, f.figure_label, f.caption_text,
                   f.surrounding_context, f.cropped_image_path, f.full_page_image_path, f.bbox_json
            FROM figures f
            JOIN documents d ON f.document_id = d.id
            JOIN collections c ON d.collection_id = c.id
            LEFT JOIN modules m ON c.module_id = m.id
            WHERE 1 = 1
        """
        var binds: [BindValue] = []
        if let docIDs = documentIDs {
            guard !docIDs.isEmpty else { return ([], 0) }
            let placeholders = Array(repeating: "?", count: docIDs.count).joined(separator: ",")
            sql += " AND f.document_id IN (\(placeholders))"
            binds.append(contentsOf: docIDs.map { .text($0) })
        }
        if let figureID {
            sql += " AND f.id = ?"
            binds.append(.text(figureID))
        }
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            sql += " AND (LOWER(f.figure_label) LIKE LOWER(?) OR LOWER(f.caption_text) LIKE LOWER(?) OR LOWER(f.surrounding_context) LIKE LOWER(?) OR LOWER(d.title) LIKE LOWER(?) OR LOWER(f.breadcrumb) LIKE LOWER(?))"
            let pat = "%\(q)%"
            binds.append(contentsOf: [.text(pat), .text(pat), .text(pat), .text(pat), .text(pat)])
        }
        sql += " ORDER BY d.title ASC, f.page_number ASC, f.id ASC"
        var list: [FigureResultItem] = [], total = 0
        try query(sql, binds) { stmt in
            let label = colText(stmt, 8)
            let caption = colText(stmt, 9)
            if tablesOnly && !SearchFusion.isTableFigure(label: label, caption: caption) { return }
            total += 1
            if list.count >= limit { return }
            let bboxStr = colText(stmt, 13)
            let bbox = (try? JSONDecoder().decode(NormalizedRect.self, from: Data(bboxStr.utf8)))
                ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
            list.append(FigureResultItem(
                figureID: colText(stmt, 0),
                documentID: colText(stmt, 1),
                documentTitle: colText(stmt, 2),
                documentPath: colText(stmt, 3),
                collectionName: colText(stmt, 4),
                moduleName: colText(stmt, 5),
                pageNumber: colInt(stmt, 6),
                breadcrumb: colText(stmt, 7),
                label: label,
                caption: caption,
                surroundingContext: colText(stmt, 10),
                croppedImagePath: colText(stmt, 11),
                fullPageImagePath: colText(stmt, 12),
                bbox: bbox,
                score: 1.0
            ))
        }
        return (list, total)
    }

    public func getDocumentOverview(titleOrID: String) throws -> DocumentOverviewPayload? {
        var match: (LibraryDocument, String, String)?
        let sql = """
            SELECT d.id, d.collection_id, d.folder_id, d.title, d.file_path, d.file_hash,
                   d.page_count, d.abstract_summary, d.toc_json, d.index_status, d.engine_used,
                   d.indexed_at, d.chunk_count, d.figure_count, c.name, m.name, d.is_slide_deck
            FROM documents d
            JOIN collections c ON d.collection_id = c.id
            LEFT JOIN modules m ON c.module_id = m.id
            WHERE d.id = ? OR REPLACE(LOWER(d.title), '_', ' ') LIKE LOWER(?) OR LOWER(d.file_path) LIKE LOWER(?)
            ORDER BY (d.id = ?) DESC, LENGTH(d.title) ASC
            LIMIT 1
        """
        let spaced = titleOrID.replacingOccurrences(of: "_", with: " ")
        try query(sql, [.text(titleOrID), .text("%\(spaced)%"), .text("%\(titleOrID)%"), .text(titleOrID)]) { stmt in
            let tocJSON = colText(stmt, 8)
            let toc = (try? JSONDecoder().decode([TOCItem].self, from: Data(tocJSON.utf8))) ?? []
            let doc = LibraryDocument(
                id: colText(stmt, 0),
                collectionID: colText(stmt, 1),
                folderID: colOptionalText(stmt, 2),
                title: colText(stmt, 3),
                filePath: colText(stmt, 4),
                fileHash: colText(stmt, 5),
                pageCount: colInt(stmt, 6),
                abstractSummary: colText(stmt, 7),
                toc: toc,
                indexStatus: colText(stmt, 9),
                engineUsed: colText(stmt, 10),
                indexedAt: colOptionalDouble(stmt, 11),
                chunkCount: colInt(stmt, 12),
                figureCount: colInt(stmt, 13),
                isSlideDeck: colOptionalDouble(stmt, 16).map { $0 != 0 }
            )
            match = (doc, colText(stmt, 14), colText(stmt, 15))
        }
        guard let (doc, colName, modName) = match else { return nil }
        let figs = try fetchFiguresOnPage(
            documentID: doc.id,
            documentTitle: doc.title,
            documentPath: doc.filePath,
            collectionName: colName,
            moduleName: modName,
            pageNumber: nil
        )
        return DocumentOverviewPayload(document: doc, collectionName: colName, moduleName: modName, figures: figs)
    }

    // MARK: - Document Reader Access

    public struct ChunkLocator: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var pageNumber: Int
        public var chunkIndex: Int
        public var breadcrumb: String
        public var content: String
    }

    /// All chunks of a document in reading order (used by the reader's section list).
    public func listChunks(documentID: String) throws -> [ChunkLocator] {
        var list: [ChunkLocator] = []
        try query("""
            SELECT id, page_number, chunk_index, breadcrumb, content FROM chunks
            WHERE document_id = ? ORDER BY chunk_index ASC
        """, [.text(documentID)]) { stmt in
            list.append(ChunkLocator(
                id: colText(stmt, 0),
                pageNumber: colInt(stmt, 1),
                chunkIndex: colInt(stmt, 2),
                breadcrumb: colText(stmt, 3),
                content: colText(stmt, 4)
            ))
        }
        return list
    }

    /// Indexed text of a page range, grouped by page (chunk overlap is not removed).
    public func readPages(documentID: String, from start: Int, to end: Int) throws -> [(page: Int, text: String)] {
        var byPage: [Int: [String]] = [:]
        try query("""
            SELECT page_number, content FROM chunks
            WHERE document_id = ? AND page_number BETWEEN ? AND ?
            ORDER BY chunk_index ASC
        """, [.text(documentID), .int(start), .int(end)]) { stmt in
            byPage[colInt(stmt, 0), default: []].append(colText(stmt, 1))
        }
        return byPage.keys.sorted().map { ($0, byPage[$0]!.joined(separator: "\n\n")) }
    }

    // MARK: - Saved Search Sessions & Reader Annotations

    public func saveSession(_ session: SavedSearchSession) throws {
        let enc = JSONEncoder()
        let scopeJSON = String(data: (try? enc.encode(session.scope)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
        let turnsJSON = String(data: (try? enc.encode(session.turns)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        try run("""
            INSERT INTO saved_sessions (id, title, scope_summary, scope_json, turns_json, pinned, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                scope_summary = excluded.scope_summary,
                scope_json = excluded.scope_json,
                turns_json = excluded.turns_json,
                pinned = excluded.pinned,
                updated_at = excluded.updated_at
        """, [
            .text(session.id),
            .text(session.title),
            .text(session.scopeSummary),
            .text(scopeJSON),
            .text(turnsJSON),
            .int(session.pinned ? 1 : 0),
            .double(session.createdAt),
            .double(session.updatedAt)
        ])
    }

    /// Chats in one lifecycle state; `nil` lists all of them.
    public func listSessions(state: ArtifactLifecycleState? = .active, limit: Int = 80) throws -> [SavedSearchSession] {
        var out: [SavedSearchSession] = []
        let dec = JSONDecoder()
        var binds: [BindValue] = state.map { [.text($0.rawValue)] } ?? []
        binds.append(.int(limit))
        try query("""
            SELECT id, title, scope_summary, scope_json, turns_json, pinned, created_at, updated_at, lifecycle_state
            FROM saved_sessions
            \(state == nil ? "" : "WHERE lifecycle_state = ?")
            ORDER BY pinned DESC, updated_at DESC
            LIMIT ?
        """, binds) { stmt in
            let scope = (try? dec.decode(ScopeFilter.self, from: Data(colText(stmt, 3).utf8))) ?? ScopeFilter()
            let turns = (try? dec.decode([SavedSessionTurn].self, from: Data(colText(stmt, 4).utf8))) ?? []
            out.append(SavedSearchSession(
                id: colText(stmt, 0),
                title: colText(stmt, 1),
                scopeSummary: colText(stmt, 2),
                scope: scope,
                turns: turns,
                pinned: colInt(stmt, 5) != 0,
                createdAt: colDouble(stmt, 6),
                updatedAt: colDouble(stmt, 7),
                lifecycleState: ArtifactLifecycleState(rawValue: colText(stmt, 8)) ?? .active
            ))
        }
        return out
    }

    public func setSessionLifecycle(id: String, state: ArtifactLifecycleState, now: Date = Date()) throws {
        try setLifecycle(table: "saved_sessions", id: id, state: state, now: now)
    }

    public func togglePinSession(id: String, pinned: Bool) throws {
        try run("UPDATE saved_sessions SET pinned = ? WHERE id = ?", [.int(pinned ? 1 : 0), .text(id)])
    }

    public func deleteSession(id: String) throws {
        try run("DELETE FROM saved_sessions WHERE id = ?", [.text(id)])
    }

    public func saveAnnotation(_ annotation: ReaderAnnotation) throws {
        let bboxJSON: String
        if let bbox = annotation.bbox, let data = try? JSONEncoder().encode(bbox) {
            bboxJSON = String(data: data, encoding: .utf8) ?? ""
        } else {
            bboxJSON = ""
        }
        try run("""
            INSERT INTO reader_annotations (
                id, document_id, page_number, kind, color, selected_text, note_text, bbox_json, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                page_number = excluded.page_number,
                kind = excluded.kind,
                color = excluded.color,
                selected_text = excluded.selected_text,
                note_text = excluded.note_text,
                bbox_json = excluded.bbox_json,
                updated_at = excluded.updated_at
        """, [
            .text(annotation.id),
            .text(annotation.documentID),
            .int(annotation.pageNumber),
            .text(annotation.kind.rawValue),
            .text(annotation.color.rawValue),
            .text(annotation.selectedText),
            .text(annotation.noteText),
            .text(bboxJSON),
            .double(annotation.createdAt),
            .double(annotation.updatedAt)
        ])
    }

    public func listAnnotations(
        documentID: String? = nil,
        kind: AnnotationKind? = nil,
        filterText: String = "",
        limit: Int = 400
    ) throws -> [ReaderAnnotation] {
        var clauses: [String] = []
        var binds: [BindValue] = []
        if let documentID {
            clauses.append("document_id = ?")
            binds.append(.text(documentID))
        }
        if let kind {
            clauses.append("kind = ?")
            binds.append(.text(kind.rawValue))
        }
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            clauses.append("(LOWER(selected_text) LIKE LOWER(?) OR LOWER(note_text) LIKE LOWER(?))")
            let pat = "%\(q)%"
            binds.append(.text(pat))
            binds.append(.text(pat))
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        binds.append(.int(limit))
        let dec = JSONDecoder()
        var out: [ReaderAnnotation] = []
        try query("""
            SELECT id, document_id, page_number, kind, color, selected_text, note_text, bbox_json, created_at, updated_at
            FROM reader_annotations
            \(whereSQL)
            ORDER BY page_number ASC, created_at DESC
            LIMIT ?
        """, binds) { stmt in
            let bboxStr = colText(stmt, 7)
            let bbox = bboxStr.isEmpty ? nil : (try? dec.decode(NormalizedRect.self, from: Data(bboxStr.utf8)))
            out.append(ReaderAnnotation(
                id: colText(stmt, 0),
                documentID: colText(stmt, 1),
                pageNumber: colInt(stmt, 2),
                kind: AnnotationKind(rawValue: colText(stmt, 3)) ?? .highlight,
                color: AnnotationColor(rawValue: colText(stmt, 4)) ?? .yellow,
                selectedText: colText(stmt, 5),
                noteText: colText(stmt, 6),
                bbox: bbox,
                createdAt: colDouble(stmt, 8),
                updatedAt: colDouble(stmt, 9)
            ))
        }
        return out
    }

    public func deleteAnnotation(id: String) throws {
        try run("DELETE FROM reader_annotations WHERE id = ?", [.text(id)])
    }

    /// Lists highlights/notes/bookmarks across a scoped set of documents (nil = entire library).
    public func listScopedAnnotations(documentIDs: [String]? = nil, limit: Int = 200) throws -> [(annotation: ReaderAnnotation, documentTitle: String, collectionID: String)] {
        if let ids = documentIDs, ids.isEmpty { return [] }
        var whereSQL = ""
        var binds: [BindValue] = []
        if let ids = documentIDs {
            let ph = Array(repeating: "?", count: ids.count).joined(separator: ",")
            whereSQL = "WHERE a.document_id IN (\(ph))"
            binds.append(contentsOf: ids.map(BindValue.text))
        }
        binds.append(.int(limit))
        let dec = JSONDecoder()
        var out: [(ReaderAnnotation, String, String)] = []
        try query("""
            SELECT a.id, a.document_id, a.page_number, a.kind, a.color, a.selected_text, a.note_text, a.bbox_json, a.created_at, a.updated_at,
                   COALESCE(d.title, ''), COALESCE(d.collection_id, '')
            FROM reader_annotations a
            LEFT JOIN documents d ON d.id = a.document_id
            \(whereSQL)
            ORDER BY a.updated_at DESC
            LIMIT ?
        """, binds) { stmt in
            let bboxStr = colText(stmt, 7)
            let bbox = bboxStr.isEmpty ? nil : (try? dec.decode(NormalizedRect.self, from: Data(bboxStr.utf8)))
            let ann = ReaderAnnotation(
                id: colText(stmt, 0),
                documentID: colText(stmt, 1),
                pageNumber: colInt(stmt, 2),
                kind: AnnotationKind(rawValue: colText(stmt, 3)) ?? .highlight,
                color: AnnotationColor(rawValue: colText(stmt, 4)) ?? .yellow,
                selectedText: colText(stmt, 5),
                noteText: colText(stmt, 6),
                bbox: bbox,
                createdAt: colDouble(stmt, 8),
                updatedAt: colDouble(stmt, 9)
            )
            out.append((ann, colText(stmt, 10), colText(stmt, 11)))
        }
        return out
    }

    // MARK: - Study Cards (FSRS-5), Review Logs, Exam Goals, Artifacts & Mistakes

    public func saveStudyCard(_ card: StudyCard) throws {
        let enc = JSONEncoder()
        let occJSON = (try? String(decoding: enc.encode(card.occlusions), as: UTF8.self)) ?? "[]"
        let tagsJSON = (try? String(decoding: enc.encode(card.tags), as: UTF8.self)) ?? "[]"
        try run("""
            INSERT INTO study_cards (
                id, document_id, collection_id, chunk_id, figure_id, figure_image_path,
                page_number, source_title, kind, front, back, occlusion_json, tags_json,
                stability, difficulty, elapsed_days, scheduled_days, reps, lapses,
                state, due_at, last_reviewed_at, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                document_id=excluded.document_id,
                collection_id=excluded.collection_id,
                chunk_id=excluded.chunk_id,
                figure_id=excluded.figure_id,
                figure_image_path=excluded.figure_image_path,
                page_number=excluded.page_number,
                source_title=excluded.source_title,
                kind=excluded.kind,
                front=excluded.front,
                back=excluded.back,
                occlusion_json=excluded.occlusion_json,
                tags_json=excluded.tags_json,
                stability=excluded.stability,
                difficulty=excluded.difficulty,
                elapsed_days=excluded.elapsed_days,
                scheduled_days=excluded.scheduled_days,
                reps=excluded.reps,
                lapses=excluded.lapses,
                state=excluded.state,
                due_at=excluded.due_at,
                last_reviewed_at=excluded.last_reviewed_at
        """, [
            .text(card.id), .text(card.documentID), .text(card.collectionID), .text(card.chunkID),
            .text(card.figureID), .text(card.figureImagePath), .int(card.pageNumber), .text(card.sourceTitle),
            .text(card.kind.rawValue), .text(card.front), .text(card.back), .text(occJSON), .text(tagsJSON),
            .double(card.stability), .double(card.difficulty), .double(card.elapsedDays), .double(card.scheduledDays),
            .int(card.reps), .int(card.lapses), .int(card.state.rawValue), .double(card.dueAt),
            card.lastReviewedAt.map(BindValue.double) ?? .null, .double(card.createdAt),
        ])
    }

    public func listStudyCards(
        collectionIDs: [String]? = nil,
        documentIDs: [String]? = nil,
        dueOnly: Bool = false,
        now: Date = Date(),
        limit: Int = 500
    ) throws -> [StudyCard] {
        var clauses: [String] = []
        var binds: [BindValue] = []
        if let cols = collectionIDs {
            if cols.isEmpty { return [] }
            let ph = Array(repeating: "?", count: cols.count).joined(separator: ",")
            clauses.append("(collection_id IN (\(ph)) OR collection_id = '')")
            binds.append(contentsOf: cols.map(BindValue.text))
        }
        if let docs = documentIDs {
            if docs.isEmpty { return [] }
            let ph = Array(repeating: "?", count: docs.count).joined(separator: ",")
            clauses.append("(document_id IN (\(ph)) OR document_id = '')")
            binds.append(contentsOf: docs.map(BindValue.text))
        }
        if dueOnly {
            clauses.append("due_at <= ?")
            binds.append(.double(now.timeIntervalSince1970))
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        binds.append(.int(limit))
        let dec = JSONDecoder()
        var out: [StudyCard] = []
        try query("""
            SELECT id, document_id, collection_id, chunk_id, figure_id, figure_image_path,
                   page_number, source_title, kind, front, back, occlusion_json, tags_json,
                   stability, difficulty, elapsed_days, scheduled_days, reps, lapses,
                   state, due_at, last_reviewed_at, created_at
            FROM study_cards
            \(whereSQL)
            ORDER BY due_at ASC, created_at DESC
            LIMIT ?
        """, binds) { stmt in
            let occs = (try? dec.decode([OcclusionMask].self, from: Data(colText(stmt, 11).utf8))) ?? []
            let tags = (try? dec.decode([String].self, from: Data(colText(stmt, 12).utf8))) ?? []
            let lastRev: Double? = sqlite3_column_type(stmt, 21) == SQLITE_NULL ? nil : colDouble(stmt, 21)
            out.append(StudyCard(
                id: colText(stmt, 0),
                documentID: colText(stmt, 1),
                collectionID: colText(stmt, 2),
                chunkID: colText(stmt, 3),
                figureID: colText(stmt, 4),
                figureImagePath: colText(stmt, 5),
                pageNumber: colInt(stmt, 6),
                sourceTitle: colText(stmt, 7),
                kind: StudyCardKind(rawValue: colText(stmt, 8)) ?? .basic,
                front: colText(stmt, 9),
                back: colText(stmt, 10),
                occlusions: occs,
                tags: tags,
                stability: colDouble(stmt, 13),
                difficulty: colDouble(stmt, 14),
                elapsedDays: colDouble(stmt, 15),
                scheduledDays: colDouble(stmt, 16),
                reps: colInt(stmt, 17),
                lapses: colInt(stmt, 18),
                state: FSRSState(rawValue: colInt(stmt, 19)) ?? .new,
                dueAt: colDouble(stmt, 20),
                lastReviewedAt: lastRev,
                createdAt: colDouble(stmt, 22)
            ))
        }
        return out
    }

    public func deleteStudyCard(id: String) throws {
        try run("DELETE FROM study_cards WHERE id = ?", [.text(id)])
    }

    public func recordStudyReview(card: StudyCard, log: StudyReviewLog) throws {
        try saveStudyCard(card)
        try run("""
            INSERT OR REPLACE INTO study_review_logs (
                id, card_id, rating, reviewed_at, elapsed_ms, stability_after, difficulty_after
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
        """, [
            .text(log.id), .text(log.cardID), .int(log.rating.rawValue),
            .double(log.reviewedAt), .int(log.elapsedMs),
            .double(log.stabilityAfter), .double(log.difficultyAfter),
        ])
    }

    public func reviewsCountSince(_ since: Date) throws -> Int {
        var count = 0
        try query("SELECT count(*) FROM study_review_logs WHERE reviewed_at >= ?", [.double(since.timeIntervalSince1970)]) {
            count = colInt($0, 0)
        }
        return count
    }

    public func saveExamGoal(_ goal: StudyExamGoal) throws {
        try run("""
            INSERT INTO study_exam_goals (id, collection_id, title, exam_date, target_mastery, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                collection_id=excluded.collection_id,
                title=excluded.title,
                exam_date=excluded.exam_date,
                target_mastery=excluded.target_mastery
        """, [
            .text(goal.id), .text(goal.collectionID), .text(goal.title),
            .double(goal.examDate), .double(goal.targetMastery), .double(goal.createdAt),
        ])
    }

    public func listExamGoals() throws -> [StudyExamGoal] {
        var out: [StudyExamGoal] = []
        try query("""
            SELECT id, collection_id, title, exam_date, target_mastery, created_at
            FROM study_exam_goals
            ORDER BY exam_date ASC
        """) { stmt in
            out.append(StudyExamGoal(
                id: colText(stmt, 0),
                collectionID: colText(stmt, 1),
                title: colText(stmt, 2),
                examDate: colDouble(stmt, 3),
                targetMastery: colDouble(stmt, 4),
                createdAt: colDouble(stmt, 5)
            ))
        }
        return out
    }

    public func deleteExamGoal(id: String) throws {
        try run("DELETE FROM study_exam_goals WHERE id = ?", [.text(id)])
    }

    private static let artifactColumns = """
        id, kind, title, scope_summary, collection_id, markdown, payload_json, citations_json, created_at, updated_at,
        lifecycle_state, pinned, document_id, archived_at, trashed_at, source_count, verified_count
    """

    public func saveStudyArtifact(_ artifact: StudyArtifact) throws {
        try run("""
            INSERT INTO study_artifacts (\(Self.artifactColumns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                kind=excluded.kind,
                title=excluded.title,
                scope_summary=excluded.scope_summary,
                collection_id=excluded.collection_id,
                markdown=excluded.markdown,
                payload_json=excluded.payload_json,
                citations_json=excluded.citations_json,
                updated_at=excluded.updated_at,
                lifecycle_state=excluded.lifecycle_state,
                pinned=excluded.pinned,
                document_id=excluded.document_id,
                archived_at=excluded.archived_at,
                trashed_at=excluded.trashed_at,
                source_count=excluded.source_count,
                verified_count=excluded.verified_count
        """, [
            .text(artifact.id), .text(artifact.kind.rawValue), .text(artifact.title),
            .text(artifact.scopeSummary), .text(artifact.collectionID), .text(artifact.markdown),
            .text(artifact.payloadJSON), .text(artifact.citationsJSON),
            .double(artifact.createdAt), .double(artifact.updatedAt),
            .text(artifact.lifecycleState.rawValue), .int(artifact.pinned ? 1 : 0), .text(artifact.documentID),
            artifact.archivedAt.map(BindValue.double) ?? .null, artifact.trashedAt.map(BindValue.double) ?? .null,
            .int(artifact.sourceCount), .int(artifact.verifiedCount),
        ])
    }

    public func listStudyArtifacts(
        kind: StudyArtifactKind? = nil,
        state: ArtifactLifecycleState? = nil,
        limit: Int = 100
    ) throws -> [StudyArtifact] {
        var clauses: [String] = []
        var binds: [BindValue] = []
        if let kind { clauses.append("kind = ?"); binds.append(.text(kind.rawValue)) }
        if let state { clauses.append("lifecycle_state = ?"); binds.append(.text(state.rawValue)) }
        binds.append(.int(limit))
        return try fetchArtifacts("\(clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")) ORDER BY updated_at DESC LIMIT ?", binds)
    }

    public func studyArtifact(id: String) throws -> StudyArtifact? {
        try fetchArtifacts("WHERE id = ?", [.text(id)]).first
    }

    private func fetchArtifacts(_ tail: String, _ binds: [BindValue]) throws -> [StudyArtifact] {
        var out: [StudyArtifact] = []
        try query("SELECT \(Self.artifactColumns) FROM study_artifacts \(tail)", binds) { stmt in
            // An unknown kind was written by a newer version of the app; it is skipped here, not shown as something else.
            guard let kind = StudyArtifactKind(rawValue: colText(stmt, 1)) else { return }
            out.append(StudyArtifact(
                id: colText(stmt, 0),
                kind: kind,
                title: colText(stmt, 2),
                scopeSummary: colText(stmt, 3),
                collectionID: colText(stmt, 4),
                markdown: colText(stmt, 5),
                payloadJSON: colText(stmt, 6),
                citationsJSON: colText(stmt, 7),
                createdAt: colDouble(stmt, 8),
                updatedAt: colDouble(stmt, 9),
                lifecycleState: ArtifactLifecycleState(rawValue: colText(stmt, 10)) ?? .active,
                pinned: colInt(stmt, 11) != 0,
                documentID: colText(stmt, 12),
                archivedAt: colOptionalDouble(stmt, 13),
                trashedAt: colOptionalDouble(stmt, 14),
                sourceCount: colInt(stmt, 15),
                verifiedCount: colInt(stmt, 16)
            ))
        }
        return out
    }

    public func deleteStudyArtifact(id: String) throws {
        try run("DELETE FROM study_artifacts WHERE id = ?", [.text(id)])
    }

    // MARK: Pins, archive, trash & clean-up

    /// Stores the content of an artifact the user is working on (quiz answers, notes) without touching its state.
    public func updateArtifactPayload(id: String, payloadJSON: String, now: Date = Date()) throws {
        try run("UPDATE study_artifacts SET payload_json = ?, updated_at = ? WHERE id = ?",
                [.text(payloadJSON), .double(now.timeIntervalSince1970), .text(id)])
    }

    /// Marks one source as checked by the user. Returns the updated anchors.
    @discardableResult
    public func setArtifactSourceVerified(id: String, anchorIndex: Int, verified: Bool) throws -> [SourceAnchor] {
        try transaction {
            guard var anchors = try studyArtifact(id: id)?.anchors,
                  let position = anchors.firstIndex(where: { $0.index == anchorIndex }) else { return [] }
            anchors[position].verifiedByUser = verified
            try run("UPDATE study_artifacts SET citations_json = ?, source_count = ?, verified_count = ? WHERE id = ?", [
                .text(SourceAnchor.encodeList(anchors)), .int(anchors.count),
                .int(anchors.filter(\.verifiedByUser).count), .text(id),
            ])
            return anchors
        }
    }

    public func setArtifactPinned(id: String, pinned: Bool) throws {
        try run("UPDATE study_artifacts SET pinned = ? WHERE id = ?", [.int(pinned ? 1 : 0), .text(id)])
    }

    public func setArtifactLifecycle(id: String, state: ArtifactLifecycleState, now: Date = Date()) throws {
        try setLifecycle(table: "study_artifacts", id: id, state: state, now: now)
    }

    private func setLifecycle(table: String, id: String, state: ArtifactLifecycleState, now: Date) throws {
        let time = BindValue.double(now.timeIntervalSince1970)
        switch state {
        case .active:
            // Restoring counts as use, otherwise the next clean-up would archive it again.
            try run("UPDATE \(table) SET lifecycle_state = 'active', archived_at = NULL, trashed_at = NULL, updated_at = ? WHERE id = ?", [time, .text(id)])
        case .archived:
            try run("UPDATE \(table) SET lifecycle_state = 'archived', archived_at = ?, trashed_at = NULL WHERE id = ?", [time, .text(id)])
        case .trashed:
            try run("UPDATE \(table) SET lifecycle_state = 'trashed', trashed_at = ? WHERE id = ?", [time, .text(id)])
        }
    }

    /// Archives artifacts and chats that were not used for `archiveAfterDays` and deletes what has been in the archive
    /// or trash for `deleteAfterDays`; 0 means never.
    ///
    /// Never touched: anything pinned, active study plans, flashcards and reader annotations (they live in their own
    /// tables, which this method does not write to).
    @discardableResult
    public func sweepArtifactLifecycle(archiveAfterDays: Int, deleteAfterDays: Int, now: Date = Date()) throws -> ArtifactSweepResult {
        guard archiveAfterDays > 0 || deleteAfterDays > 0 else { return ArtifactSweepResult() }
        let time = now.timeIntervalSince1970
        return try transaction {
            var result = ArtifactSweepResult()
            func count(_ table: String, _ condition: String, _ binds: [BindValue], bytes: String) throws -> (rows: Int, bytes: Int) {
                var found = (0, 0)
                try query("SELECT COUNT(*), COALESCE(SUM(\(bytes)), 0) FROM \(table) WHERE \(condition)", binds) { stmt in
                    found = (colInt(stmt, 0), colInt(stmt, 1))
                }
                return found
            }
            let tables = [
                (name: "study_artifacts", guardClause: "AND NOT (kind = 'study_plan' AND lifecycle_state = 'active')",
                 bytes: "LENGTH(CAST(markdown AS BLOB)) + LENGTH(CAST(payload_json AS BLOB)) + LENGTH(CAST(citations_json AS BLOB))"),
                (name: "saved_sessions", guardClause: "", bytes: "LENGTH(CAST(turns_json AS BLOB))"),
            ]
            for table in tables {
                // Delete first: what is archived in this run starts its own waiting period.
                if deleteAfterDays > 0 {
                    let condition = "pinned = 0 AND lifecycle_state IN ('archived', 'trashed') AND COALESCE(trashed_at, archived_at, updated_at) < ? \(table.guardClause)"
                    let binds: [BindValue] = [.double(time - Double(deleteAfterDays) * 86_400)]
                    let found = try count(table.name, condition, binds, bytes: table.bytes)
                    if found.rows > 0 { try run("DELETE FROM \(table.name) WHERE \(condition)", binds) }
                    result.deleted += found.rows
                    result.freedBytes += Int64(found.bytes)
                }
                if archiveAfterDays > 0 {
                    let condition = "pinned = 0 AND lifecycle_state = 'active' AND updated_at < ? \(table.guardClause)"
                    let limit = BindValue.double(time - Double(archiveAfterDays) * 86_400)
                    let found = try count(table.name, condition, [limit], bytes: "0")
                    if found.rows > 0 {
                        try run("UPDATE \(table.name) SET lifecycle_state = 'archived', archived_at = ? WHERE \(condition)", [.double(time), limit])
                    }
                    result.archived += found.rows
                }
            }
            return result
        }
    }

    /// Adds a wrong answer. A question answered wrongly again replaces its earlier entry and keeps its card.
    public func recordStudyMistake(_ mistake: StudyMistakeEntry) throws {
        var entry = mistake
        try query("SELECT converted_card_id FROM study_mistakes WHERE question = ? AND document_id = ? AND converted_card_id IS NOT NULL LIMIT 1",
                  [.text(mistake.question), .text(mistake.documentID)]) { entry.convertedToCardID = colText($0, 0) }
        try run("DELETE FROM study_mistakes WHERE question = ? AND document_id = ?", [.text(mistake.question), .text(mistake.documentID)])
        try saveStudyMistake(entry)
    }

    public func saveStudyMistake(_ mistake: StudyMistakeEntry) throws {
        try run("""
            INSERT INTO study_mistakes (
                id, collection_id, document_id, page_number, source_title,
                question, chosen_answer, correct_answer, explanation, converted_card_id, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                converted_card_id=excluded.converted_card_id
        """, [
            .text(mistake.id), .text(mistake.collectionID), .text(mistake.documentID),
            .int(mistake.pageNumber), .text(mistake.sourceTitle), .text(mistake.question),
            .text(mistake.chosenAnswer), .text(mistake.correctAnswer), .text(mistake.explanation),
            mistake.convertedToCardID.map(BindValue.text) ?? .null, .double(mistake.createdAt),
        ])
    }

    public func listStudyMistakes(limit: Int = 100) throws -> [StudyMistakeEntry] {
        var out: [StudyMistakeEntry] = []
        try query("""
            SELECT id, collection_id, document_id, page_number, source_title,
                   question, chosen_answer, correct_answer, explanation, converted_card_id, created_at
            FROM study_mistakes
            ORDER BY created_at DESC
            LIMIT ?
        """, [.int(limit)]) { stmt in
            let cardID: String? = sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : colText(stmt, 9)
            out.append(StudyMistakeEntry(
                id: colText(stmt, 0),
                collectionID: colText(stmt, 1),
                documentID: colText(stmt, 2),
                pageNumber: colInt(stmt, 3),
                sourceTitle: colText(stmt, 4),
                question: colText(stmt, 5),
                chosenAnswer: colText(stmt, 6),
                correctAnswer: colText(stmt, 7),
                explanation: colText(stmt, 8),
                convertedToCardID: cardID,
                createdAt: colDouble(stmt, 10)
            ))
        }
        return out
    }

    public func deleteStudyMistake(id: String) throws {
        try run("DELETE FROM study_mistakes WHERE id = ?", [.text(id)])
    }

    /// Reads top Graph-Store entities (with related concepts & a sample passage) for the Model-free Lexicon & Mindmap.
    public func listGraphLexiconTerms(
        documentIDs: [String]? = nil,
        searchQuery: String = "",
        entityIDs: [Int64]? = nil,
        limit: Int = 80
    ) throws -> [(entityID: Int64, display: String, entityType: String, docFreq: Int, sampleDocumentID: String, samplePage: Int, sampleExcerpt: String, sampleTitle: String)] {
        if let docs = documentIDs, docs.isEmpty { return [] }
        var clauses: [String] = ["length(e.display) >= 3"]
        var binds: [BindValue] = []
        if let docs = documentIDs {
            let ph = Array(repeating: "?", count: docs.count).joined(separator: ",")
            clauses.append("ge.document_id IN (\(ph))")
            binds.append(contentsOf: docs.map(BindValue.text))
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            clauses.append("e.canonical LIKE ?")
            binds.append(.text("%\(q)%"))
        }
        if let entityIDs {
            clauses.append("e.id IN (" + entityIDs.map(String.init).joined(separator: ",") + ")")
        }
        binds.append(.int(limit))
        let whereSQL = "WHERE " + clauses.joined(separator: " AND ")
        var out: [(Int64, String, String, Int, String, Int, String, String)] = []
        // With a single MAX, SQLite takes the other columns from the same row: page, text and title belong to one passage,
        // the one with the greatest weight, preferably in a document about the term.
        try query("""
            SELECT e.id, e.display, e.entity_type, COUNT(DISTINCT ge.document_id) AS df,
                   ge.document_id, c.page_number, c.content, d.title,
                   MAX(ge.weight + CASE WHEN instr(lower(d.title), lower(e.display)) > 0 THEN 100 ELSE 0 END)
            FROM graph_entities e
            JOIN graph_edges ge ON ge.entity_id = e.id
            JOIN chunks c ON c.id = ge.chunk_id
            JOIN documents d ON d.id = ge.document_id
            \(whereSQL)
            GROUP BY e.id
            ORDER BY df DESC, COUNT(ge.chunk_id) DESC
            LIMIT ?
        """, binds) { stmt in
            out.append((
                sqlite3_column_int64(stmt, 0),
                colText(stmt, 1),
                colText(stmt, 2),
                colInt(stmt, 3),
                colText(stmt, 4),
                colInt(stmt, 5),
                colText(stmt, 6),
                colText(stmt, 7)
            ))
        }
        return out
    }

    /// How often every term of the graph store occurs: in documents and passages of the scope, and in documents of the whole library.
    public func graphTermFrequencies(documentIDs: [String]? = nil) throws -> [(entityID: Int64, display: String, entityType: String, documents: Int, passages: Int, libraryDocuments: Int)] {
        if let documentIDs, documentIDs.isEmpty { return [] }
        let filter = documentIDs.map { "WHERE ge.document_id IN (" + Array(repeating: "?", count: $0.count).joined(separator: ",") + ")" } ?? ""
        var out: [(Int64, String, String, Int, Int, Int)] = []
        try query("""
            SELECT e.id, e.display, e.entity_type, t.documents, t.passages, e.doc_freq
            FROM (SELECT ge.entity_id AS id, COUNT(DISTINCT ge.document_id) AS documents, COUNT(*) AS passages FROM graph_edges ge \(filter) GROUP BY ge.entity_id) t
            JOIN graph_entities e ON e.id = t.id
            WHERE length(e.display) >= 3 AND t.passages >= 2
        """, (documentIDs ?? []).map(BindValue.text)) { stmt in
            out.append((sqlite3_column_int64(stmt, 0), colText(stmt, 1), colText(stmt, 2), colInt(stmt, 3), colInt(stmt, 4), colInt(stmt, 5)))
        }
        return out
    }

    /// Reads top related entity display names for a given graph entity (used by Lexicon & Mindmap), without everyday words
    /// that stand in more than a fifth of all documents.
    public func relatedGraphTerms(entityID: Int64, limit: Int = 8) throws -> [(display: String, relation: String, weight: Double)] {
        var out: [(String, String, Double)] = []
        try query("""
            SELECT e2.display, r.relation, SUM(r.weight) AS w
            FROM graph_relations r
            JOIN graph_entities e2 ON e2.id = CASE WHEN r.source_entity_id = ? THEN r.target_entity_id ELSE r.source_entity_id END
            WHERE (r.source_entity_id = ? OR r.target_entity_id = ?) AND e2.id != ?
              AND (e2.doc_freq * 5 <= (SELECT COUNT(*) FROM documents) OR (SELECT COUNT(*) FROM documents) < 12)
            GROUP BY e2.id, r.relation
            ORDER BY w DESC
            LIMIT ?
        """, [.int(Int(entityID)), .int(Int(entityID)), .int(Int(entityID)), .int(Int(entityID)), .int(limit)]) { stmt in
            out.append((colText(stmt, 0), colText(stmt, 1), colDouble(stmt, 2)))
        }
        return out
    }

    // MARK: - RAG-Store 2.0 Stats & Enrichment Helpers

    public struct GraphStoreStats: Equatable, Sendable {
        public var entityCount: Int = 0
        public var edgeCount: Int = 0
        public var relationCount: Int = 0
        public var indexedDocumentCount: Int = 0
        public var llmRelationCount: Int = 0
        public var isBuilt: Bool { entityCount > 0 && edgeCount > 0 }

        public init(entityCount: Int = 0, edgeCount: Int = 0, relationCount: Int = 0, indexedDocumentCount: Int = 0, llmRelationCount: Int = 0) {
            self.entityCount = entityCount
            self.edgeCount = edgeCount
            self.relationCount = relationCount
            self.indexedDocumentCount = indexedDocumentCount
            self.llmRelationCount = llmRelationCount
        }
    }

    public struct TreeStoreStats: Equatable, Sendable {
        public var nodeCount: Int = 0
        public var documentCount: Int = 0
        public var raptorClusterCount: Int = 0
        public var isBuilt: Bool { nodeCount > 0 }

        public init(nodeCount: Int = 0, documentCount: Int = 0, raptorClusterCount: Int = 0) {
            self.nodeCount = nodeCount
            self.documentCount = documentCount
            self.raptorClusterCount = raptorClusterCount
        }
    }

    public struct EnrichmentStats: Equatable, Sendable {
        public var enrichedChunkCount: Int = 0
        public var enrichedDocumentCount: Int = 0
        public var isBuilt: Bool { enrichedChunkCount > 0 }

        public init(enrichedChunkCount: Int = 0, enrichedDocumentCount: Int = 0) {
            self.enrichedChunkCount = enrichedChunkCount
            self.enrichedDocumentCount = enrichedDocumentCount
        }
    }

    public func graphStoreStats() throws -> GraphStoreStats {
        var s = GraphStoreStats()
        try query("SELECT count(*) FROM graph_entities") { s.entityCount = colInt($0, 0) }
        try query("SELECT count(*), count(DISTINCT document_id) FROM graph_edges") {
            s.edgeCount = colInt($0, 0)
            s.indexedDocumentCount = colInt($0, 1)
        }
        try query("SELECT count(*), COALESCE(SUM(CASE WHEN source_mode = 'llm' THEN 1 ELSE 0 END), 0) FROM graph_relations") {
            s.relationCount = colInt($0, 0)
            s.llmRelationCount = colInt($0, 1)
        }
        return s
    }

    public func treeStoreStats() throws -> TreeStoreStats {
        var s = TreeStoreStats()
        try query("SELECT count(*), count(DISTINCT document_id), COALESCE(SUM(CASE WHEN kind = 'raptor_cluster' THEN 1 ELSE 0 END), 0) FROM tree_nodes") {
            s.nodeCount = colInt($0, 0)
            s.documentCount = colInt($0, 1)
            s.raptorClusterCount = colInt($0, 2)
        }
        return s
    }

    public func enrichmentStats() throws -> EnrichmentStats {
        var s = EnrichmentStats()
        try query("SELECT count(*), count(DISTINCT document_id) FROM chunk_enrichments") {
            s.enrichedChunkCount = colInt($0, 0)
            s.enrichedDocumentCount = colInt($0, 1)
        }
        return s
    }

    public func clearGraphStore(documentIDs: [String]? = nil) throws {
        try transaction {
            if let ids = documentIDs, !ids.isEmpty {
                let ph = Array(repeating: "?", count: ids.count).joined(separator: ",")
                let binds = ids.map { BindValue.text($0) }
                try run("DELETE FROM graph_relations WHERE document_id IN (\(ph))", binds)
                try run("DELETE FROM graph_edges WHERE document_id IN (\(ph))", binds)
                try run("DELETE FROM graph_entities WHERE id NOT IN (SELECT DISTINCT entity_id FROM graph_edges)")
            } else {
                try run("DELETE FROM graph_relations")
                try run("DELETE FROM graph_edges")
                try run("DELETE FROM graph_entities")
            }
        }
    }

    public func clearTreeStore(documentIDs: [String]? = nil) throws {
        try transaction {
            if let ids = documentIDs, !ids.isEmpty {
                let ph = Array(repeating: "?", count: ids.count).joined(separator: ",")
                try run("DELETE FROM tree_nodes WHERE document_id IN (\(ph)) OR kind = 'raptor_cluster'", ids.map { .text($0) })
            } else {
                try run("DELETE FROM tree_nodes")
            }
        }
    }

    public func clearEnrichments(documentIDs: [String]? = nil) throws {
        try transaction {
            if let ids = documentIDs, !ids.isEmpty {
                let ph = Array(repeating: "?", count: ids.count).joined(separator: ",")
                try run("DELETE FROM chunk_enrichments WHERE document_id IN (\(ph))", ids.map { .text($0) })
            } else {
                try run("DELETE FROM chunk_enrichments")
            }
        }
    }

    public struct ChunkEnrichmentRecord: Equatable, Sendable {
        public var chunkID: String
        public var documentID: String
        public var contextHeader: String
        public var propositions: [String]
        public var modelUsed: String

        public init(chunkID: String, documentID: String, contextHeader: String, propositions: [String], modelUsed: String = "") {
            self.chunkID = chunkID
            self.documentID = documentID
            self.contextHeader = contextHeader
            self.propositions = propositions
            self.modelUsed = modelUsed
        }
    }

    public func saveChunkEnrichment(_ record: ChunkEnrichmentRecord) throws {
        let propsJSON = String(data: (try? JSONEncoder().encode(record.propositions)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        try run("""
            INSERT INTO chunk_enrichments (chunk_id, document_id, context_header, propositions_json, model_used, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(chunk_id) DO UPDATE SET
                context_header = excluded.context_header,
                propositions_json = excluded.propositions_json,
                model_used = excluded.model_used,
                updated_at = excluded.updated_at
        """, [
            .text(record.chunkID),
            .text(record.documentID),
            .text(record.contextHeader),
            .text(propsJSON),
            .text(record.modelUsed),
            .double(Date().timeIntervalSince1970)
        ])
    }

    public func loadChunkEnrichments(chunkIDs: [String]) throws -> [String: ChunkEnrichmentRecord] {
        guard !chunkIDs.isEmpty else { return [:] }
        let ph = Array(repeating: "?", count: chunkIDs.count).joined(separator: ",")
        let dec = JSONDecoder()
        var out: [String: ChunkEnrichmentRecord] = [:]
        try query("""
            SELECT chunk_id, document_id, context_header, propositions_json, model_used
            FROM chunk_enrichments
            WHERE chunk_id IN (\(ph))
        """, chunkIDs.map { .text($0) }) { stmt in
            let cid = colText(stmt, 0)
            let props = (try? dec.decode([String].self, from: Data(colText(stmt, 3).utf8))) ?? []
            out[cid] = ChunkEnrichmentRecord(
                chunkID: cid,
                documentID: colText(stmt, 1),
                contextHeader: colText(stmt, 2),
                propositions: props,
                modelUsed: colText(stmt, 4)
            )
        }
        return out
    }

    /// Those of the chunks that lie in the documents and pages of the scope; nil when the scope is the whole library.
    public func chunksInScope(_ ids: [String], scope: ScopeFilter) throws -> Set<String>? {
        let allowed = try resolveScopedDocumentIDs(scope).map { Set($0) }
        guard allowed != nil || scope.pageStart != nil || scope.pageEnd != nil else { return nil }
        let pages = scope.pageRange ?? Int.min...Int.max
        var found = Set<String>()
        let wanted = Array(Set(ids))
        for start in stride(from: 0, to: wanted.count, by: 500) {
            let part = wanted[start..<min(start + 500, wanted.count)]
            try query("SELECT id, document_id, page_number FROM chunks WHERE id IN (\(part.map { _ in "?" }.joined(separator: ",")))", part.map { .text($0) }) { stmt in
                if allowed?.contains(colText(stmt, 1)) ?? true, pages.contains(colInt(stmt, 2)) { found.insert(colText(stmt, 0)) }
            }
        }
        return found
    }

    /// Loads full `SearchResultItem` entries for an ordered list of `(chunkID, score)` pairs (used by Graph-Store & Tree-Store).
    public func materializeSearchResults(
        rankedChunks: [(chunkID: String, score: Double)],
        contextChunks: Int = 1,
        includeFigures: Bool = true
    ) throws -> [SearchResultItem] {
        guard !rankedChunks.isEmpty else { return [] }
        let ids = rankedChunks.map(\.chunkID)
        let ph = Array(repeating: "?", count: ids.count).joined(separator: ",")
        struct RowData {
            let chunkID: String
            let docID: String
            let docTitle: String
            let docPath: String
            let colID: String
            let colName: String
            let modID: String
            let modName: String
            let pageNumber: Int
            let chunkIndex: Int
            let breadcrumb: String
            let content: String
        }
        var rows: [String: RowData] = [:]
        try query("""
            SELECT ch.id, ch.document_id, d.title, d.file_path, c.id, c.name, COALESCE(m.id, ''), COALESCE(m.name, ''),
                   ch.page_number, ch.chunk_index, ch.breadcrumb, ch.content
            FROM chunks ch
            JOIN documents d ON ch.document_id = d.id
            JOIN collections c ON d.collection_id = c.id
            LEFT JOIN modules m ON c.module_id = m.id
            WHERE ch.id IN (\(ph))
        """, ids.map { .text($0) }) { stmt in
            let cid = colText(stmt, 0)
            rows[cid] = RowData(
                chunkID: cid,
                docID: colText(stmt, 1),
                docTitle: colText(stmt, 2),
                docPath: colText(stmt, 3),
                colID: colText(stmt, 4),
                colName: colText(stmt, 5),
                modID: colText(stmt, 6),
                modName: colText(stmt, 7),
                pageNumber: colInt(stmt, 8),
                chunkIndex: colInt(stmt, 9),
                breadcrumb: colText(stmt, 10),
                content: colText(stmt, 11)
            )
        }

        var results: [SearchResultItem] = []
        results.reserveCapacity(rankedChunks.count)
        for (idx, entry) in rankedChunks.enumerated() {
            guard let r = rows[entry.chunkID] else { continue }
            let (beforeText, afterText) = try fetchAdjacentChunksText(
                documentID: r.docID,
                chunkIndex: r.chunkIndex,
                before: contextChunks,
                after: contextChunks
            )
            let pageImgPath = HippoPaths.pagesAssetsDir
                .appendingPathComponent(r.docID)
                .appendingPathComponent("page_\(r.pageNumber).png").path
            let figs = includeFigures ? try fetchFiguresOnPage(
                documentID: r.docID,
                documentTitle: r.docTitle,
                documentPath: r.docPath,
                collectionName: r.colName,
                moduleName: r.modName,
                pageNumber: r.pageNumber
            ) : []
            let scoreRounded = (max(0, min(1, entry.score)) * 1000).rounded() / 1000
            results.append(SearchResultItem(
                rank: idx + 1,
                score: scoreRounded,
                vectorScore: scoreRounded,
                keywordScore: 0,
                chunkID: r.chunkID,
                documentID: r.docID,
                documentTitle: r.docTitle,
                documentPath: r.docPath,
                collectionID: r.colID,
                collectionName: r.colName,
                moduleID: r.modID,
                moduleName: r.modName,
                pageNumber: r.pageNumber,
                breadcrumb: r.breadcrumb,
                contextBefore: beforeText,
                matchedContent: r.content,
                contextAfter: afterText,
                fullPageImagePath: pageImgPath,
                figuresOnPage: figs,
                chunkIndex: r.chunkIndex
            ))
        }
        return results
    }

    // MARK: - Agent Telemetry Logging

    public func logAgentEvent(_ event: AgentActivityEvent) throws {
        try run("""
            INSERT INTO agent_events (
                id, timestamp, source, operation, query, scope_summary,
                result_count, figure_count, latency_ms, engine_used
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, [
            .text(event.id),
            .double(event.timestamp),
            .text(event.source),
            .text(event.operation),
            .text(event.query),
            .text(event.scopeSummary),
            .int(event.resultCount),
            .int(event.figureCount),
            .double(event.latencyMs),
            .text(event.engineUsed)
        ])
        // Keep the activity log bounded (only the newest entries are ever shown).
        if Int.random(in: 0..<50) == 0 {
            try? run("DELETE FROM agent_events WHERE id NOT IN (SELECT id FROM agent_events ORDER BY timestamp DESC LIMIT 1000)")
        }
    }

    public func listAgentEvents(limit: Int = 50) throws -> [AgentActivityEvent] {
        var events: [AgentActivityEvent] = []
        try query("""
            SELECT id, timestamp, source, operation, query, scope_summary,
                   result_count, figure_count, latency_ms, engine_used
            FROM agent_events ORDER BY timestamp DESC LIMIT ?
        """, [.int(limit)]) { stmt in
            events.append(AgentActivityEvent(
                id: colText(stmt, 0),
                timestamp: colDouble(stmt, 1),
                source: colText(stmt, 2),
                operation: colText(stmt, 3),
                query: colText(stmt, 4),
                scopeSummary: colText(stmt, 5),
                resultCount: colInt(stmt, 6),
                figureCount: colInt(stmt, 7),
                latencyMs: colDouble(stmt, 8),
                engineUsed: colText(stmt, 9)
            ))
        }
        return events
    }

    /// Query words without stop words, all required (prefix match): passages that contain every term.
    static func allWordsFTSQuery(_ raw: String) -> String? {
        let rules = LanguageRules.current()
        let tokens = raw.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !rules.stopWords.contains($0.lowercased()) }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }

    /// Word stems (inflection dropped) as substrings for the trigram index: finds parts of German compounds.
    static func trigramFTSQuery(_ raw: String) -> String? {
        let tokens = raw.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 4 }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { t in "\"" + String(t.prefix(max(4, t.count - 2))).lowercased() + "\"" }.joined(separator: " OR ")
    }

    private func makeFTSQuery(_ raw: String) -> String? {
        let tokens = raw
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " OR ")
    }
}
