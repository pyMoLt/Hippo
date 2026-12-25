import Accelerate
import Foundation

/// The chunk vectors of one vector space in memory: normalised, stored compactly as Float16 (default) or
/// symmetrically quantised Int8 (¼ of Float32, ~24 MB for 32k × 768D), scored block by block with Accelerate.
public final class VectorIndex: @unchecked Sendable {
    public enum Precision: Sendable {
        case float16
        case int8
    }

    public let spaceID: String
    public let dimension: Int
    public let precision: Precision
    /// Changes whenever the space's rows change (count and highest rowid): a stale index is rebuilt.
    public let fingerprint: String
    public let chunkIDs: [String]
    public let documentIDs: [String]
    /// Row → index into `documentIDs`.
    let documentOfRow: [Int32]
    public let chunkIndex: [Int32]
    public let pageNumber: [Int32]
    private let vectorsF16: [Float16]
    private let vectorsI8: [Int8]
    private let scalesI8: [Float]

    public var count: Int { chunkIDs.count }
    public var memoryBytes: Int {
        switch precision {
        case .float16: return vectorsF16.count * 2
        case .int8: return vectorsI8.count + scalesI8.count * 4
        }
    }

    public struct Row {
        public var chunkID: String
        public var documentID: String
        public var chunkIndex: Int
        public var pageNumber: Int
        public var vector: [Float]

        public init(chunkID: String, documentID: String, chunkIndex: Int, pageNumber: Int, vector: [Float]) {
            self.chunkID = chunkID
            self.documentID = documentID
            self.chunkIndex = chunkIndex
            self.pageNumber = pageNumber
            self.vector = vector
        }
    }

    /// Streaming builder so SQLite rows pack directly into Float16 or Int8 without holding all Float32 rows in RAM.
    public final class Builder {
        private let spaceID: String
        private let fingerprint: String
        private let precision: Precision
        private var dim: Int = 0
        private var docIDs: [String] = []
        private var docIndex: [String: Int32] = [:]
        private var ids: [String] = []
        private var ofRow: [Int32] = []
        private var chunkIdx: [Int32] = []
        private var pages: [Int32] = []
        private var storeF16: [Float16] = []
        private var storeI8: [Int8] = []
        private var scalesI8: [Float] = []

        public init(spaceID: String, fingerprint: String, precision: Precision = .int8, expectedRows: Int = 0) {
            self.spaceID = spaceID
            self.fingerprint = fingerprint
            self.precision = precision
            if expectedRows > 0 {
                ids.reserveCapacity(expectedRows)
                ofRow.reserveCapacity(expectedRows)
                chunkIdx.reserveCapacity(expectedRows)
                pages.reserveCapacity(expectedRows)
                if precision == .int8 { scalesI8.reserveCapacity(expectedRows) }
            }
        }

        public func append(chunkID: String, documentID: String, chunkIndex: Int, pageNumber: Int, vector: [Float]) {
            guard !vector.isEmpty else { return }
            if dim == 0 {
                dim = vector.count
                if ids.capacity > 0 {
                    switch precision {
                    case .float16: storeF16.reserveCapacity(ids.capacity * dim)
                    case .int8: storeI8.reserveCapacity(ids.capacity * dim)
                    }
                }
            }
            guard vector.count == dim else { return }

            let d: Int32
            if let existing = docIndex[documentID] {
                d = existing
            } else {
                d = Int32(docIDs.count)
                docIndex[documentID] = d
                docIDs.append(documentID)
            }
            ids.append(chunkID)
            ofRow.append(d)
            chunkIdx.append(Int32(chunkIndex))
            pages.append(Int32(pageNumber))

            var normSq: Float = 0
            vDSP_svesq(vector, 1, &normSq, vDSP_Length(dim))
            let invNorm: Float = normSq > 1e-12 ? (1.0 / normSq.squareRoot()) : 0

            switch precision {
            case .float16:
                for v in vector { storeF16.append(Float16(v * invNorm)) }
            case .int8:
                var maxAbs: Float = 0
                vDSP_maxmgv(vector, 1, &maxAbs, vDSP_Length(dim))
                let normMaxAbs = maxAbs * invNorm
                if normMaxAbs > 1e-12 {
                    let rowScale = normMaxAbs / 127.0
                    let quantFactor = invNorm / rowScale
                    scalesI8.append(rowScale)
                    for v in vector {
                        let q = (v * quantFactor).rounded()
                        storeI8.append(Int8(max(-127.0, min(127.0, q))))
                    }
                } else {
                    scalesI8.append(0)
                    for _ in 0..<dim { storeI8.append(0) }
                }
            }
        }

        public func build() -> VectorIndex {
            VectorIndex(
                spaceID: spaceID,
                dimension: dim,
                precision: precision,
                fingerprint: fingerprint,
                chunkIDs: ids,
                documentIDs: docIDs,
                documentOfRow: ofRow,
                chunkIndex: chunkIdx,
                pageNumber: pages,
                vectorsF16: storeF16,
                vectorsI8: storeI8,
                scalesI8: scalesI8
            )
        }
    }

    private init(
        spaceID: String,
        dimension: Int,
        precision: Precision,
        fingerprint: String,
        chunkIDs: [String],
        documentIDs: [String],
        documentOfRow: [Int32],
        chunkIndex: [Int32],
        pageNumber: [Int32],
        vectorsF16: [Float16],
        vectorsI8: [Int8],
        scalesI8: [Float]
    ) {
        self.spaceID = spaceID
        self.dimension = dimension
        self.precision = precision
        self.fingerprint = fingerprint
        self.chunkIDs = chunkIDs
        self.documentIDs = documentIDs
        self.documentOfRow = documentOfRow
        self.chunkIndex = chunkIndex
        self.pageNumber = pageNumber
        self.vectorsF16 = vectorsF16
        self.vectorsI8 = vectorsI8
        self.scalesI8 = scalesI8
    }

    public convenience init(spaceID: String, fingerprint: String, rows: [Row], precision: Precision = .float16) {
        let builder = Builder(spaceID: spaceID, fingerprint: fingerprint, precision: precision, expectedRows: rows.count)
        for row in rows {
            builder.append(chunkID: row.chunkID, documentID: row.documentID,
                           chunkIndex: row.chunkIndex, pageNumber: row.pageNumber, vector: row.vector)
        }
        let built = builder.build()
        self.init(
            spaceID: built.spaceID,
            dimension: built.dimension,
            precision: built.precision,
            fingerprint: built.fingerprint,
            chunkIDs: built.chunkIDs,
            documentIDs: built.documentIDs,
            documentOfRow: built.documentOfRow,
            chunkIndex: built.chunkIndex,
            pageNumber: built.pageNumber,
            vectorsF16: built.vectorsF16,
            vectorsI8: built.vectorsI8,
            scalesI8: built.scalesI8
        )
    }

    /// Cosine similarity of every row to `query`; rows outside the allowed documents or page range get -∞.
    public func scores(query: [Float], allowedDocuments: Set<String>? = nil, pages: ClosedRange<Int>? = nil) -> [Float] {
        let n = count
        guard n > 0, query.count == dimension else { return [Float](repeating: -.infinity, count: n) }
        var q = query
        var norm: Float = 0
        vDSP_svesq(q, 1, &norm, vDSP_Length(dimension))
        if norm > 1e-12 { var s = 1 / norm.squareRoot(); vDSP_vsmul(q, 1, &s, &q, 1, vDSP_Length(dimension)) }

        var out = [Float](repeating: 0, count: n)
        let block = 2048
        var scratch = [Float](repeating: 0, count: block * dimension)

        switch precision {
        case .float16:
            vectorsF16.withUnsafeBufferPointer { half in
                scratch.withUnsafeMutableBufferPointer { full in
                    out.withUnsafeMutableBufferPointer { result in
                        var start = 0
                        while start < n {
                            let rows = min(block, n - start)
                            let elements = rows * dimension
                            var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: half.baseAddress! + start * dimension),
                                                    height: 1, width: vImagePixelCount(elements), rowBytes: elements * 2)
                            var dst = vImage_Buffer(data: full.baseAddress!, height: 1, width: vImagePixelCount(elements),
                                                    rowBytes: elements * 4)
                            vImageConvert_Planar16FtoPlanarF(&src, &dst, vImage_Flags(kvImageNoFlags))
                            vDSP_mmul(full.baseAddress!, 1, q, 1, result.baseAddress! + start, 1,
                                      vDSP_Length(rows), 1, vDSP_Length(dimension))
                            start += rows
                        }
                    }
                }
            }
        case .int8:
            vectorsI8.withUnsafeBufferPointer { int8Buf in
                scratch.withUnsafeMutableBufferPointer { full in
                    out.withUnsafeMutableBufferPointer { result in
                        scalesI8.withUnsafeBufferPointer { scaleBuf in
                            var start = 0
                            while start < n {
                                let rows = min(block, n - start)
                                let elements = rows * dimension
                                vDSP_vflt8(int8Buf.baseAddress! + start * dimension, 1, full.baseAddress!, 1, vDSP_Length(elements))
                                vDSP_mmul(full.baseAddress!, 1, q, 1, result.baseAddress! + start, 1,
                                          vDSP_Length(rows), 1, vDSP_Length(dimension))
                                vDSP_vmul(result.baseAddress! + start, 1, scaleBuf.baseAddress! + start, 1,
                                          result.baseAddress! + start, 1, vDSP_Length(rows))
                                start += rows
                            }
                        }
                    }
                }
            }
        }

        if allowedDocuments != nil || pages != nil {
            let allowedRows: [Bool]? = allowedDocuments.map { allowed in documentIDs.map { allowed.contains($0) } }
            for i in 0..<n {
                if let allowedRows, !allowedRows[Int(documentOfRow[i])] { out[i] = -.infinity; continue }
                if let pages, !pages.contains(Int(pageNumber[i])) { out[i] = -.infinity }
            }
        }
        return out
    }

    public func documentID(ofRow row: Int) -> String { documentIDs[Int(documentOfRow[row])] }

    /// Stored (normalised) vector of a row, e.g. to find passages similar to it.
    public func vector(ofRow row: Int) -> [Float] {
        let base = row * dimension
        switch precision {
        case .float16:
            return (0..<dimension).map { Float(vectorsF16[base + $0]) }
        case .int8:
            let s = scalesI8[row]
            return (0..<dimension).map { Float(vectorsI8[base + $0]) * s }
        }
    }

    /// Mean vector of each group of rows (`group` returns nil for rows that do not count), in one pass.
    func means(groups: Int, group: (_ row: Int) -> Int?) -> [[Float]] {
        var sums = [Float](repeating: 0, count: groups * dimension)
        var line = [Float](repeating: 0, count: dimension)
        for row in 0..<count {
            guard let g = group(row) else { continue }
            let base = row * dimension
            line.withUnsafeMutableBufferPointer { out in
                switch precision {
                case .float16:
                    vectorsF16.withUnsafeBufferPointer { half in
                        var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: half.baseAddress! + base), height: 1, width: vImagePixelCount(dimension), rowBytes: dimension * 2)
                        var dst = vImage_Buffer(data: out.baseAddress!, height: 1, width: vImagePixelCount(dimension), rowBytes: dimension * 4)
                        vImageConvert_Planar16FtoPlanarF(&src, &dst, vImage_Flags(kvImageNoFlags))
                    }
                case .int8:
                    var scale = scalesI8[row]
                    vectorsI8.withUnsafeBufferPointer { vDSP_vflt8($0.baseAddress! + base, 1, out.baseAddress!, 1, vDSP_Length(dimension)) }
                    vDSP_vsmul(out.baseAddress!, 1, &scale, out.baseAddress!, 1, vDSP_Length(dimension))
                }
            }
            sums.withUnsafeMutableBufferPointer { vDSP_vadd($0.baseAddress! + g * dimension, 1, line, 1, $0.baseAddress! + g * dimension, 1, vDSP_Length(dimension)) }
        }
        return (0..<groups).map { Array(sums[($0 * dimension)..<(($0 + 1) * dimension)]) }
    }

    public func row(ofChunk id: String) -> Int? { chunkIDs.firstIndex(of: id) }

    /// Returns an updated index by dropping any rows belonging to `docID` and appending `newRows`
    /// without re-reading or re-decoding surviving vectors from SQLite.
    public func updating(removingDocumentID docID: String, appending newRows: [Row], fingerprint newFingerprint: String) -> VectorIndex {
        let resolvedDim = dimension > 0 ? dimension : (newRows.first?.vector.count ?? 0)
        guard resolvedDim > 0 else {
            return VectorIndex(
                spaceID: spaceID, dimension: 0, precision: precision, fingerprint: newFingerprint,
                chunkIDs: [], documentIDs: [], documentOfRow: [], chunkIndex: [], pageNumber: [],
                vectorsF16: [], vectorsI8: [], scalesI8: []
            )
        }

        let removedDocIdx: Int32? = documentIDs.firstIndex(of: docID).map { Int32($0) }
        let keepCount = removedDocIdx == nil ? count : documentOfRow.reduce(0) { $0 + ($1 == removedDocIdx ? 0 : 1) }
        let totalExpected = keepCount + newRows.count

        var newDocIDs: [String] = []
        var docMap: [String: Int32] = [:]
        newDocIDs.reserveCapacity(documentIDs.count + 1)
        var oldToNewDoc = [Int32](repeating: -1, count: documentIDs.count)
        for (oldIdx, id) in documentIDs.enumerated() where Int32(oldIdx) != removedDocIdx {
            let mapped = Int32(newDocIDs.count)
            oldToNewDoc[oldIdx] = mapped
            docMap[id] = mapped
            newDocIDs.append(id)
        }

        var ids: [String] = []
        var ofRow: [Int32] = []
        var cIdx: [Int32] = []
        var pages: [Int32] = []
        ids.reserveCapacity(totalExpected)
        ofRow.reserveCapacity(totalExpected)
        cIdx.reserveCapacity(totalExpected)
        pages.reserveCapacity(totalExpected)

        var outF16: [Float16] = []
        var outI8: [Int8] = []
        var outScales: [Float] = []
        switch precision {
        case .float16:
            outF16.reserveCapacity(totalExpected * resolvedDim)
        case .int8:
            outI8.reserveCapacity(totalExpected * resolvedDim)
            outScales.reserveCapacity(totalExpected)
        }

        if dimension == resolvedDim, count > 0 {
            if removedDocIdx == nil {
                ids.append(contentsOf: chunkIDs)
                ofRow.append(contentsOf: documentOfRow)
                cIdx.append(contentsOf: chunkIndex)
                pages.append(contentsOf: pageNumber)
                switch precision {
                case .float16: outF16.append(contentsOf: vectorsF16)
                case .int8:
                    outI8.append(contentsOf: vectorsI8)
                    outScales.append(contentsOf: scalesI8)
                }
            } else {
                for r in 0..<count {
                    let oldDoc = Int(documentOfRow[r])
                    let mappedDoc = oldToNewDoc[oldDoc]
                    guard mappedDoc >= 0 else { continue }
                    ids.append(chunkIDs[r])
                    ofRow.append(mappedDoc)
                    cIdx.append(chunkIndex[r])
                    pages.append(pageNumber[r])
                    let base = r * resolvedDim
                    switch precision {
                    case .float16:
                        outF16.append(contentsOf: vectorsF16[base..<(base + resolvedDim)])
                    case .int8:
                        outI8.append(contentsOf: vectorsI8[base..<(base + resolvedDim)])
                        outScales.append(scalesI8[r])
                    }
                }
            }
        }

        for row in newRows where row.vector.count == resolvedDim {
            let d: Int32
            if let existing = docMap[row.documentID] {
                d = existing
            } else {
                d = Int32(newDocIDs.count)
                docMap[row.documentID] = d
                newDocIDs.append(row.documentID)
            }
            ids.append(row.chunkID)
            ofRow.append(d)
            cIdx.append(Int32(row.chunkIndex))
            pages.append(Int32(row.pageNumber))

            var normSq: Float = 0
            vDSP_svesq(row.vector, 1, &normSq, vDSP_Length(resolvedDim))
            let invNorm: Float = normSq > 1e-12 ? (1.0 / normSq.squareRoot()) : 0
            switch precision {
            case .float16:
                for v in row.vector { outF16.append(Float16(v * invNorm)) }
            case .int8:
                var maxAbs: Float = 0
                vDSP_maxmgv(row.vector, 1, &maxAbs, vDSP_Length(resolvedDim))
                let normMaxAbs = maxAbs * invNorm
                if normMaxAbs > 1e-12 {
                    let rowScale = normMaxAbs / 127.0
                    let qf = invNorm / rowScale
                    outScales.append(rowScale)
                    for v in row.vector {
                        let q = (v * qf).rounded()
                        outI8.append(Int8(max(-127.0, min(127.0, q))))
                    }
                } else {
                    outScales.append(0)
                    for _ in 0..<resolvedDim { outI8.append(0) }
                }
            }
        }

        return VectorIndex(
            spaceID: spaceID,
            dimension: resolvedDim,
            precision: precision,
            fingerprint: newFingerprint,
            chunkIDs: ids,
            documentIDs: newDocIDs,
            documentOfRow: ofRow,
            chunkIndex: cIdx,
            pageNumber: pages,
            vectorsF16: outF16,
            vectorsI8: outI8,
            scalesI8: outScales
        )
    }
}
