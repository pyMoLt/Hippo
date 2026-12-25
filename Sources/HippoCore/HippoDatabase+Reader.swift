import Foundation

// Progress, chapter marks and conversations of the reader. All tables are additive.

extension HippoDatabase {
    func migrateReaderTables() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS document_progress (
                document_id        TEXT PRIMARY KEY,
                status             TEXT NOT NULL DEFAULT 'unread',
                last_page          INTEGER NOT NULL DEFAULT 1,
                last_timestamp_sec REAL NOT NULL DEFAULT 0,
                pages_read_json    TEXT NOT NULL DEFAULT '[]',
                total_pages        INTEGER NOT NULL DEFAULT 0,
                read_seconds       REAL NOT NULL DEFAULT 0,
                zoom_scale         REAL NOT NULL DEFAULT 0,
                two_pages          INTEGER NOT NULL DEFAULT 0,
                sepia_mode         TEXT NOT NULL DEFAULT 'normal',
                updated_at         REAL NOT NULL,
                learned_at         REAL
            );
            CREATE TABLE IF NOT EXISTS section_progress (
                document_id TEXT NOT NULL,
                section_id  TEXT NOT NULL,
                status      TEXT NOT NULL DEFAULT 'unread',
                checked_at  REAL NOT NULL,
                PRIMARY KEY (document_id, section_id)
            );
            CREATE TABLE IF NOT EXISTS reader_chats (
                id            TEXT PRIMARY KEY,
                document_id   TEXT NOT NULL,
                scope_mode    TEXT NOT NULL DEFAULT 'passage',
                messages_json TEXT NOT NULL DEFAULT '[]',
                updated_at    REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_reader_chats_doc ON reader_chats(document_id);
        """)
    }

    // MARK: Progress

    public func saveDocumentProgress(_ p: DocumentProgress) throws {
        try run("""
            INSERT INTO document_progress (document_id, status, last_page, last_timestamp_sec, pages_read_json, total_pages, read_seconds,
                                           zoom_scale, two_pages, sepia_mode, updated_at, learned_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(document_id) DO UPDATE SET
                status=excluded.status, last_page=excluded.last_page, last_timestamp_sec=excluded.last_timestamp_sec,
                pages_read_json=excluded.pages_read_json, total_pages=excluded.total_pages, read_seconds=excluded.read_seconds,
                zoom_scale=excluded.zoom_scale, two_pages=excluded.two_pages, sepia_mode=excluded.sepia_mode,
                updated_at=excluded.updated_at, learned_at=excluded.learned_at
        """, [
            .text(p.documentID), .text(p.status.rawValue), .int(p.lastPage), .double(p.lastTimestamp),
            .text("[" + p.pagesRead.map(String.init).joined(separator: ",") + "]"), .int(p.totalPages), .double(p.readSeconds),
            .double(p.zoomScale), .int(p.twoPages ? 1 : 0), .text(p.paperMode.rawValue), .double(p.updatedAt),
            p.learnedAt.map(BindValue.double) ?? .null,
        ])
    }

    public func documentProgress(id: String) throws -> DocumentProgress? {
        try fetchProgress("WHERE document_id = ?", [.text(id)]).first
    }

    public func allDocumentProgress() throws -> [String: DocumentProgress] {
        Dictionary(try fetchProgress("", []).map { ($0.documentID, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func fetchProgress(_ tail: String, _ binds: [BindValue]) throws -> [DocumentProgress] {
        var out: [DocumentProgress] = []
        try query("""
            SELECT document_id, status, last_page, last_timestamp_sec, pages_read_json, total_pages, read_seconds,
                   zoom_scale, two_pages, sepia_mode, updated_at, learned_at
            FROM document_progress \(tail)
        """, binds) { stmt in
            out.append(DocumentProgress(
                documentID: colText(stmt, 0), status: DocumentProgressStatus(rawValue: colText(stmt, 1)) ?? .unread,
                lastPage: colInt(stmt, 2), lastTimestamp: colDouble(stmt, 3),
                pagesRead: (try? JSONDecoder().decode([Int].self, from: Data(colText(stmt, 4).utf8))) ?? [],
                totalPages: colInt(stmt, 5), readSeconds: colDouble(stmt, 6), zoomScale: colDouble(stmt, 7), twoPages: colInt(stmt, 8) != 0,
                paperMode: ReaderPaperMode(rawValue: colText(stmt, 9)) ?? .normal, updatedAt: colDouble(stmt, 10), learnedAt: colOptionalDouble(stmt, 11)
            ))
        }
        return out
    }

    // MARK: Chapters

    public func sectionProgress(documentID: String) throws -> [String: SectionProgressStatus] {
        var out: [String: SectionProgressStatus] = [:]
        try query("SELECT section_id, status FROM section_progress WHERE document_id = ?", [.text(documentID)]) { stmt in
            out[colText(stmt, 0)] = SectionProgressStatus(rawValue: colText(stmt, 1))
        }
        return out
    }

    public func setSectionProgress(documentID: String, sectionID: String, status: SectionProgressStatus, now: Date = Date()) throws {
        guard status != .unread else {
            return try run("DELETE FROM section_progress WHERE document_id = ? AND section_id = ?", [.text(documentID), .text(sectionID)])
        }
        try run("""
            INSERT INTO section_progress (document_id, section_id, status, checked_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(document_id, section_id) DO UPDATE SET status=excluded.status, checked_at=excluded.checked_at
        """, [.text(documentID), .text(sectionID), .text(status.rawValue), .double(now.timeIntervalSince1970)])
    }

    // MARK: Conversations

    public func saveReaderChat(_ chat: ReaderChat) throws {
        let messages = (try? JSONEncoder().encode(chat.messages)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        try run("""
            INSERT INTO reader_chats (id, document_id, scope_mode, messages_json, updated_at) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET scope_mode=excluded.scope_mode, messages_json=excluded.messages_json, updated_at=excluded.updated_at
        """, [.text(chat.id), .text(chat.documentID), .text(chat.mode.rawValue), .text(messages), .double(chat.updatedAt)])
    }

    /// Conversations about a document, newest first.
    public func readerChats(documentID: String) throws -> [ReaderChat] {
        var out: [ReaderChat] = []
        try query("SELECT id, document_id, scope_mode, messages_json, updated_at FROM reader_chats WHERE document_id = ? ORDER BY updated_at DESC",
                  [.text(documentID)]) { stmt in
            out.append(ReaderChat(
                id: colText(stmt, 0), documentID: colText(stmt, 1), mode: ReaderContextMode(rawValue: colText(stmt, 2)) ?? .passage,
                messages: (try? JSONDecoder().decode([ReaderChatMessage].self, from: Data(colText(stmt, 3).utf8))) ?? [],
                updatedAt: colDouble(stmt, 4)
            ))
        }
        return out
    }

    public func deleteReaderChat(id: String) throws {
        try run("DELETE FROM reader_chats WHERE id = ?", [.text(id)])
    }

    // MARK: Lifecycle of the document

    /// Removes the reading state of a deleted document. Cards and artifacts keep their stored excerpt and title.
    func deleteReaderState(documentID: String) throws {
        for table in ["document_progress", "section_progress", "reader_chats"] {
            try run("DELETE FROM \(table) WHERE document_id = ?", [.text(documentID)])
        }
    }

    /// Two copies of the same file: what the user did in the copy that is removed moves to the one that stays.
    func transferReaderState(from old: String, to new: String) throws {
        try transaction {
            try run("UPDATE reader_annotations SET document_id = ? WHERE document_id = ?", [.text(new), .text(old)])
            try run("UPDATE study_cards SET document_id = ? WHERE document_id = ?", [.text(new), .text(old)])
            try run("UPDATE OR IGNORE section_progress SET document_id = ? WHERE document_id = ?", [.text(new), .text(old)])
            try run("UPDATE reader_chats SET document_id = ? WHERE document_id = ?", [.text(new), .text(old)])
            guard let source = try documentProgress(id: old) else { return }
            guard var target = try documentProgress(id: new) else {
                var moved = source
                moved.documentID = new
                return try saveDocumentProgress(moved)
            }
            target.pagesRead = Array(Set(target.pagesRead + source.pagesRead)).sorted()
            target.readSeconds += source.readSeconds
            // The later decision of the user wins; otherwise the further one.
            if source.status.isManual, !target.status.isManual || source.updatedAt > target.updatedAt {
                target.status = source.status
                target.learnedAt = source.learnedAt
            }
            if source.updatedAt > target.updatedAt {
                target.lastPage = source.lastPage
                target.lastTimestamp = source.lastTimestamp
                target.updatedAt = source.updatedAt
            }
            try saveDocumentProgress(target)
        }
    }

    /// Re-indexing keeps the reading state; only the number of pages follows the document.
    func adoptPageCount(documentID: String, pageCount: Int) throws {
        guard pageCount > 0, var progress = try documentProgress(id: documentID), progress.totalPages != pageCount else { return }
        progress.adopt(totalPages: pageCount)
        try saveDocumentProgress(progress)
    }

    // MARK: Words of the library

    public func countDocuments() throws -> Int {
        var count = 0
        try query("SELECT COUNT(*) FROM documents") { count = colInt($0, 0) }
        return count
    }

    /// In how many documents each word occurs, counted up to `cap`.
    public func documentFrequencies(of words: [String], cap: Int) throws -> [String: Int] {
        var out: [String: Int] = [:]
        for word in words {
            let term = "\"" + word.replacingOccurrences(of: "\"", with: "") + "\""
            try query("SELECT COUNT(*) FROM (SELECT DISTINCT document_id FROM chunks_fts WHERE chunks_fts MATCH ? LIMIT ?)", [.text(term), .int(cap)]) {
                out[word] = colInt($0, 0)
            }
        }
        return out
    }
}
