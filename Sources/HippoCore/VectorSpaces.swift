import Foundation
import SQLite3

/// One embedding model's index. Text search runs on the active space; a new model's space is filled in the
/// background (status `building`) while the old one keeps answering, then it becomes active and the old one is
/// `retired` until the user deletes it.
///
/// The EmbeddingGemma 2 index from before the model catalogue stays where it was (`inline`: `chunks.embedding` and
/// `figures.caption_embedding`), so existing libraries need no re-indexing. Spaces of other models live in
/// `chunk_vectors` / `figure_vectors`. Image vectors (`figures.visual_embedding`) belong to the image model,
/// EmbeddingGemma 2, whatever the text space is.
public struct VectorSpace: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case active, building, retired }
    public let id: String
    public let modelID: String
    public let dimension: Int
    public let inline: Bool
    public var status: Status
    public let createdAt: Double

    public init(id: String, modelID: String, dimension: Int, inline: Bool, status: Status, createdAt: Double = Date().timeIntervalSince1970) {
        self.id = id
        self.modelID = modelID
        self.dimension = dimension
        self.inline = inline
        self.status = status
        self.createdAt = createdAt
    }

    public static func makeID(model: String, dimension: Int) -> String { "\(model)@\(dimension)" }
    public static let legacyModelID = "embeddinggemma-2"
}

public struct VectorSpaceProgress: Sendable, Equatable {
    public var chunksDone: Int
    public var chunksTotal: Int
    public var figuresDone: Int
    public var figuresTotal: Int
    public var isComplete: Bool { chunksDone >= chunksTotal && figuresDone >= figuresTotal }
    public var fraction: Double {
        let total = chunksTotal + figuresTotal
        return total == 0 ? 1 : Double(chunksDone + figuresDone) / Double(total)
    }
}

/// Text a space needs to embed for one chunk or figure.
public struct PendingVectorInput: Sendable, Equatable {
    public let id: String
    public let title: String
    public let body: String
}

extension HippoDatabase {
    static let vectorSpaceSchema = """
        CREATE TABLE IF NOT EXISTS vector_spaces (
            id TEXT PRIMARY KEY,
            model_id TEXT NOT NULL,
            dimension INTEGER NOT NULL,
            inline INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS chunk_vectors (
            space_id TEXT NOT NULL REFERENCES vector_spaces(id) ON DELETE CASCADE,
            chunk_id TEXT NOT NULL REFERENCES chunks(id) ON DELETE CASCADE,
            vector BLOB NOT NULL,
            PRIMARY KEY (space_id, chunk_id)
        );
        CREATE INDEX IF NOT EXISTS idx_chunk_vectors_chunk ON chunk_vectors(chunk_id);
        CREATE TABLE IF NOT EXISTS figure_vectors (
            space_id TEXT NOT NULL REFERENCES vector_spaces(id) ON DELETE CASCADE,
            figure_id TEXT NOT NULL REFERENCES figures(id) ON DELETE CASCADE,
            vector BLOB NOT NULL,
            PRIMARY KEY (space_id, figure_id)
        );
        CREATE INDEX IF NOT EXISTS idx_figure_vectors_figure ON figure_vectors(figure_id);
    """

    /// Creates the tables and registers the existing inline index as the EmbeddingGemma 2 space (dimension read
    /// from the stored vectors; a new library starts with the configured dimension).
    func migrateVectorSpaces(defaultDimension: Int) throws {
        try execute(Self.vectorSpaceSchema)
        var count = 0
        try query("SELECT COUNT(*) FROM vector_spaces") { count = colInt($0, 0) }
        guard count == 0 else { return }
        var dimension = defaultDimension
        try query("SELECT length(embedding) FROM chunks WHERE length(embedding) > 0 LIMIT 1") { dimension = colInt($0, 0) / 4 }
        let id = VectorSpace.makeID(model: VectorSpace.legacyModelID, dimension: dimension)
        try run("INSERT INTO vector_spaces (id, model_id, dimension, inline, status, created_at) VALUES (?, ?, ?, 1, 'active', ?)",
                [.text(id), .text(VectorSpace.legacyModelID), .int(dimension), .double(Date().timeIntervalSince1970)])
    }

    private func readSpaces(_ whereSQL: String = "", _ binds: [BindValue] = []) throws -> [VectorSpace] {
        var out: [VectorSpace] = []
        try query("SELECT id, model_id, dimension, inline, status, created_at FROM vector_spaces \(whereSQL) ORDER BY created_at", binds) { s in
            out.append(VectorSpace(id: colText(s, 0), modelID: colText(s, 1), dimension: colInt(s, 2), inline: colInt(s, 3) == 1,
                                   status: VectorSpace.Status(rawValue: colText(s, 4)) ?? .retired, createdAt: colDouble(s, 5)))
        }
        return out
    }

    public func vectorSpaces() throws -> [VectorSpace] { try readSpaces() }

    public func vectorSpace(id: String) throws -> VectorSpace? { try readSpaces("WHERE id = ?", [.text(id)]).first }

    /// The space searches run on. Always exists (created by the migration).
    public func activeVectorSpace() throws -> VectorSpace {
        if let active = try readSpaces("WHERE status = 'active'").last { return active }
        throw DBError("No active vector space")
    }

    /// Space of `modelID` with `dimension`; created as `building` when missing. An existing space keeps its status.
    @discardableResult
    public func ensureVectorSpace(modelID: String, dimension: Int) throws -> VectorSpace {
        let id = VectorSpace.makeID(model: modelID, dimension: dimension)
        if let existing = try vectorSpace(id: id) { return existing }
        try run("INSERT INTO vector_spaces (id, model_id, dimension, inline, status, created_at) VALUES (?, ?, ?, 0, 'building', ?)",
                [.text(id), .text(modelID), .int(dimension), .double(Date().timeIntervalSince1970)])
        return try vectorSpace(id: id)!
    }

    /// Makes `id` the search space; the previously active one is kept as `retired`.
    public func activateVectorSpace(id: String) throws {
        try transaction {
            try run("UPDATE vector_spaces SET status = 'retired' WHERE status = 'active' AND id != ?", [.text(id)])
            try run("UPDATE vector_spaces SET status = 'active' WHERE id = ?", [.text(id)])
        }
    }

    /// Deletes a space that is not active. Inline vectors are emptied (the chunk and figure rows stay); image vectors
    /// are not touched. Returns false for the active space.
    @discardableResult
    public func deleteVectorSpace(id: String) throws -> Bool {
        guard let space = try vectorSpace(id: id), space.status != .active else { return false }
        try transaction {
            if space.inline {
                try run("UPDATE chunks SET embedding = x''")
                try run("UPDATE figures SET caption_embedding = x''")
            }
            try run("DELETE FROM vector_spaces WHERE id = ?", [.text(id)])
        }
        return true
    }

    public func vectorProgress(spaceID: String) throws -> VectorSpaceProgress {
        guard let space = try vectorSpace(id: spaceID) else { return VectorSpaceProgress(chunksDone: 0, chunksTotal: 0, figuresDone: 0, figuresTotal: 0) }
        var p = VectorSpaceProgress(chunksDone: 0, chunksTotal: 0, figuresDone: 0, figuresTotal: 0)
        try query("SELECT COUNT(*) FROM chunks") { p.chunksTotal = colInt($0, 0) }
        try query("SELECT COUNT(*) FROM figures") { p.figuresTotal = colInt($0, 0) }
        if space.inline {
            try query("SELECT COUNT(*) FROM chunks WHERE length(embedding) > 0") { p.chunksDone = colInt($0, 0) }
            try query("SELECT COUNT(*) FROM figures WHERE length(caption_embedding) > 0") { p.figuresDone = colInt($0, 0) }
        } else {
            try query("SELECT COUNT(*) FROM chunk_vectors WHERE space_id = ?", [.text(spaceID)]) { p.chunksDone = colInt($0, 0) }
            try query("SELECT COUNT(*) FROM figure_vectors WHERE space_id = ?", [.text(spaceID)]) { p.figuresDone = colInt($0, 0) }
        }
        return p
    }

    /// Chunks without a vector in the space (title + breadcrumb + text, as at indexing time).
    public func chunksMissingVectors(spaceID: String, inline: Bool, limit: Int) throws -> [PendingVectorInput] {
        let missing = inline
            ? "length(ch.embedding) = 0"
            : "NOT EXISTS (SELECT 1 FROM chunk_vectors v WHERE v.space_id = ? AND v.chunk_id = ch.id)"
        var out: [PendingVectorInput] = []
        try query("""
            SELECT ch.id, d.title, ch.breadcrumb, ch.content FROM chunks ch JOIN documents d ON d.id = ch.document_id
            WHERE \(missing) LIMIT ?
        """, (inline ? [] : [.text(spaceID)]) + [.int(limit)]) { s in
            out.append(PendingVectorInput(id: colText(s, 0), title: colText(s, 1), body: "\(colText(s, 2))\n\(colText(s, 3))"))
        }
        return out
    }

    /// Figures without a caption vector in the space (label + caption + context, as at indexing time).
    public func figuresMissingVectors(spaceID: String, inline: Bool, limit: Int) throws -> [PendingVectorInput] {
        let missing = inline
            ? "length(f.caption_embedding) = 0"
            : "NOT EXISTS (SELECT 1 FROM figure_vectors v WHERE v.space_id = ? AND v.figure_id = f.id)"
        var out: [PendingVectorInput] = []
        try query("""
            SELECT f.id, d.title, f.figure_label, f.caption_text, f.surrounding_context
            FROM figures f JOIN documents d ON d.id = f.document_id WHERE \(missing) LIMIT ?
        """, (inline ? [] : [.text(spaceID)]) + [.int(limit)]) { s in
            out.append(PendingVectorInput(id: colText(s, 0), title: colText(s, 1),
                                          body: "\(colText(s, 2)): \(colText(s, 3)). \(colText(s, 4))"))
        }
        return out
    }

    public func storeChunkVectors(_ vectors: [(id: String, vector: [Float])], space: VectorSpace) throws {
        try transaction {
            for (id, vector) in vectors {
                let blob = VectorMath.encodeFloat32Blob(vector)
                if space.inline {
                    try run("UPDATE chunks SET embedding = ? WHERE id = ?", [.blob(blob), .text(id)])
                } else {
                    try run("INSERT OR REPLACE INTO chunk_vectors (space_id, chunk_id, vector) VALUES (?, ?, ?)",
                            [.text(space.id), .text(id), .blob(blob)])
                }
            }
        }
    }

    public func storeFigureVectors(_ vectors: [(id: String, vector: [Float])], space: VectorSpace) throws {
        try transaction {
            for (id, vector) in vectors {
                let blob = VectorMath.encodeFloat32Blob(vector)
                if space.inline {
                    try run("UPDATE figures SET caption_embedding = ? WHERE id = ?", [.blob(blob), .text(id)])
                } else {
                    try run("INSERT OR REPLACE INTO figure_vectors (space_id, figure_id, vector) VALUES (?, ?, ?)",
                            [.text(space.id), .text(id), .blob(blob)])
                }
            }
        }
    }

    /// SQL pieces that read the space's text vectors in the search queries.
    struct SpaceSQL {
        let chunkJoin: String
        let chunkVector: String
        let figureJoin: String
        let figureVector: String
        let binds: [BindValue]
    }

    func spaceSQL(_ space: VectorSpace) -> SpaceSQL {
        if space.inline {
            return SpaceSQL(chunkJoin: "", chunkVector: "ch.embedding", figureJoin: "", figureVector: "f.caption_embedding", binds: [])
        }
        return SpaceSQL(chunkJoin: "JOIN chunk_vectors sv ON sv.chunk_id = ch.id AND sv.space_id = ?",
                        chunkVector: "sv.vector",
                        figureJoin: "LEFT JOIN figure_vectors sv ON sv.figure_id = f.id AND sv.space_id = ?",
                        figureVector: "sv.vector",
                        binds: [.text(space.id)])
    }
}
