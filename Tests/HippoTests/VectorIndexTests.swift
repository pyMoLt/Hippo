import XCTest
@testable import HippoCore

final class VectorIndexTests: XCTestCase {
    private func randomVector<G: RandomNumberGenerator>(_ dim: Int, _ g: inout G) -> [Float] {
        (0..<dim).map { _ in Float.random(in: -1...1, using: &g) }
    }

    func testScoresMatchCosineAndFilters() {
        var g = SystemRandomNumberGenerator()
        let rows = (0..<300).map { i in
            VectorIndex.Row(chunkID: "c\(i)", documentID: "d\(i % 7)", chunkIndex: i, pageNumber: i % 20,
                            vector: randomVector(64, &g))
        }
        let index = VectorIndex(spaceID: "s", fingerprint: "f", rows: rows)
        let q = randomVector(64, &g)
        let scores = index.scores(query: q)
        for (i, row) in rows.enumerated() {
            XCTAssertEqual(scores[i], VectorMath.cosineSimilarity(q, row.vector), accuracy: 2e-3)
        }
        let filtered = index.scores(query: q, allowedDocuments: ["d1", "d3"], pages: 5...10)
        for (i, row) in rows.enumerated() {
            let inScope = ["d1", "d3"].contains(row.documentID) && (5...10).contains(row.pageNumber)
            XCTAssertEqual(filtered[i] > -.infinity, inScope)
        }
        XCTAssertEqual(index.memoryBytes, 300 * 64 * 2)
        XCTAssertEqual(index.row(ofChunk: "c42"), 42)
        XCTAssertEqual(VectorMath.cosineSimilarity(index.vector(ofRow: 42), rows[42].vector), 1, accuracy: 1e-3)
    }

    private struct SeededRNG: RandomNumberGenerator {
        var state: UInt64 = 0x5EED_CAFE_1234_5678
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    func testInt8QuantizedIndexHalvesMemoryWithHighFidelity() {
        var g = SeededRNG()
        let rows = (0..<400).map { i in
            VectorIndex.Row(chunkID: "c\(i)", documentID: "d\(i % 5)", chunkIndex: i, pageNumber: i % 10,
                            vector: randomVector(256, &g))
        }
        let f16 = VectorIndex(spaceID: "s", fingerprint: "f", rows: rows, precision: .float16)
        let i8 = VectorIndex(spaceID: "s", fingerprint: "f", rows: rows, precision: .int8)
        XCTAssertLessThan(i8.memoryBytes, f16.memoryBytes * 6 / 10, "Int8 must use ~half the RAM of Float16")

        let q = randomVector(256, &g)
        let s16 = f16.scores(query: q)
        let s8 = i8.scores(query: q)
        for i in 0..<rows.count {
            XCTAssertEqual(s8[i], s16[i], accuracy: 8e-3)
        }
        let top16 = s16.enumerated().sorted { $0.element > $1.element }.prefix(5).map(\.offset)
        let top8 = s8.enumerated().sorted { $0.element > $1.element }.prefix(5).map(\.offset)
        XCTAssertEqual(top8.first, top16.first)
        XCTAssertEqual(Set(top8), Set(top16))
        XCTAssertEqual(VectorMath.cosineSimilarity(i8.vector(ofRow: 17), rows[17].vector), 1, accuracy: 2e-3)
    }

    /// Real library copy: the in-memory search returns the same hits as reading SQLite, and is fast.
    /// `HIPPO_VECTOR_DB=<copy of hippo.sqlite>` (never the real database).
    func testSameHitsAsSQLiteOnALibraryCopy() throws {
        guard let path = ProcessInfo.processInfo.environment["HIPPO_VECTOR_DB"] else { throw XCTSkip("no database copy") }
        let db = try HippoDatabase(path: path)
        let space = try db.activeVectorSpace()
        let start = Date()
        let index = try db.vectorIndex(for: space)
        print("VectorIndex: \(index.count) Abschnitte, \(index.memoryBytes >> 20) MB, Aufbau \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        for probe in stride(from: 0, to: index.count, by: max(1, index.count / 5)) {
            let q = index.vector(ofRow: probe)
            let t = Date()
            _ = index.scores(query: q)
            print("Bewertung aller Abschnitte: \(String(format: "%.1f", Date().timeIntervalSince(t) * 1000)) ms")
            db.vectorIndexEnabled = true
            let fast = try db.hybridSearch(queryText: "", queryVector: q, topK: 8, lexicalRerank: false, space: space)
            db.vectorIndexEnabled = false
            let slow = try db.hybridSearch(queryText: "", queryVector: q, topK: 8, lexicalRerank: false, space: space)
            XCTAssertEqual(fast.prefix(5).map(\.chunkID), slow.prefix(5).map(\.chunkID))
        }
        // Whole passage search with a text query (keyword lists included), timed.
        db.vectorIndexEnabled = true
        for text in ["Therapie der Endometriose", "Magnesium bei Präeklampsie Dosierung", "Lithium Intoxikation"] {
            let q = index.vector(ofRow: 100)
            let t = Date()
            _ = try db.hybridSearch(queryText: text, queryVector: q, topK: 8, space: space)
            print("hybridSearch „\(text)“: \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        }
    }
}

final class SearchWeightsTests: XCTestCase {
    func testRecommendedWeightsFollowTheLab() {
        XCTAssertEqual(SearchWeights.recommended(for: "nemotron-3.5-embed-1b"), SearchWeights(word: 0, exact: 0.25, trigram: 0))
        XCTAssertEqual(SearchWeights.recommended(for: "embeddinggemma-2"), SearchWeights(word: 0, exact: 0.25, trigram: 0.25))
        var s = HippoSettings()
        s.customSearchWeights = true
        s.searchWeights = SearchWeights(word: 0.5, exact: 0, trigram: 0)
        XCTAssertEqual(s.effectiveSearchWeights(modelID: "embeddinggemma-2").word, 0.5)
    }

    func testWeightedRRF() {
        let w = SearchWeights(word: 0, exact: 0.5, trigram: 0)
        let scores = SearchWeights.fuse(vector: ["a", "b", "c"], word: ["c"], exact: ["c"], trigram: ["b"], weights: w)
        // c: 1/63 + 0.5/61 beats a: 1/61; word and trigram lists have weight 0.
        XCTAssertGreaterThan(scores["c"]!, scores["a"]!)
        XCTAssertEqual(scores["b"]!, 1 / 62.0, accuracy: 1e-12)
    }

    func testQueriesForExactAndTrigramLists() {
        XCTAssertEqual(HippoDatabase.allWordsFTSQuery("Magnesium bei Präeklampsie"), "\"Magnesium\"* AND \"Präeklampsie\"*")
        XCTAssertNil(HippoDatabase.allWordsFTSQuery("und der"))
        XCTAssertEqual(HippoDatabase.trigramFTSQuery("Präeklampsie Mg"), "\"präeklamps\"")
    }
}
