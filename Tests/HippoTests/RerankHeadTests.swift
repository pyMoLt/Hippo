import Compression
import XCTest
@testable import HippoCore

final class RerankHeadTests: XCTestCase {
    // MARK: GGUF metadata

    private func ggufString(_ s: String) -> Data { le(UInt64(s.utf8.count)) + Data(s.utf8) }
    private func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

    func testGGUFMetadataReadsScalarsArraysAndStrings() throws {
        var d = Data("GGUF".utf8) + le(UInt32(3)) + le(UInt64(0)) + le(UInt64(3))
        d += ggufString("general.architecture") + le(UInt32(8)) + ggufString("llama")
        d += ggufString("lscout.rerank.head") + le(UInt32(9)) + le(UInt32(6)) + le(UInt64(3))
        for f in [Float(0.5), -1.25, 2] { d += le(f.bitPattern) }
        d += ggufString("lscout.rerank.bias") + le(UInt32(6)) + le(Float(0.75).bitPattern)
        let meta = try GGUFMetadata(data: d)
        XCTAssertEqual(meta.version, 3)
        XCTAssertEqual(meta.string("general.architecture"), "llama")
        XCTAssertEqual(meta.floats("lscout.rerank.head"), [0.5, -1.25, 2])
        XCTAssertEqual(meta.floats("lscout.rerank.bias"), [0.75])
        XCTAssertThrowsError(try GGUFMetadata(data: d.prefix(40)))
        XCTAssertThrowsError(try GGUFMetadata(data: Data("NOPE".utf8)))
    }

    // MARK: npz

    private func npy(descr: String, shape: String, fortran: Bool = false, payload: Data) -> Data {
        var header = "{'descr': '\(descr)', 'fortran_order': \(fortran ? "True" : "False"), 'shape': \(shape), }"
        while (10 + header.utf8.count + 1) % 64 != 0 { header += " " }
        header += "\n"
        return Data([0x93]) + Data("NUMPY".utf8) + Data([1, 0]) + le(UInt16(header.utf8.count)) + Data(header.utf8) + payload
    }

    private func zipEntry(name: String, content: Data, deflate: Bool) -> Data {
        var body = content
        if deflate {
            var out = [UInt8](repeating: 0, count: content.count + 64)
            let n = content.withUnsafeBytes { src in
                compression_encode_buffer(&out, out.count, src.bindMemory(to: UInt8.self).baseAddress!, content.count, nil, COMPRESSION_ZLIB)
            }
            body = Data(out.prefix(n))
        }
        // Zip64 sizes like numpy writes them: 0xFFFFFFFF in the header, the real ones in extra field 0x0001.
        var d = le(UInt32(0x04034b50)) + le(UInt16(45)) + le(UInt16(0)) + le(UInt16(deflate ? 8 : 0))
        d += le(UInt32(0)) + le(UInt32(0)) + le(UInt32.max) + le(UInt32.max)
        d += le(UInt16(name.utf8.count)) + le(UInt16(20)) + Data(name.utf8)
        d += le(UInt16(1)) + le(UInt16(16)) + le(UInt64(content.count)) + le(UInt64(body.count))
        return d + body
    }

    func testNpzReadsFloat16FortranAndFloat64() throws {
        // 2×3 matrix [[1,2,3],[4,5,6]] stored column-major as float16.
        let colMajor: [Float16] = [1, 4, 2, 5, 3, 6]
        var w = Data()
        for v in colMajor { w += le(v.bitPattern) }
        let m = npy(descr: "<f2", shape: "(2, 3)", fortran: true, payload: w)
        let b = npy(descr: "<f8", shape: "(1,)", payload: le(Double(-0.5).bitPattern))
        let archive = zipEntry(name: "W1.npy", content: m, deflate: true) + zipEntry(name: "lb.npy", content: b, deflate: false)
            + le(UInt32(0x02014b50))
        let arrays = try NumpyArchive.read(data: archive)
        XCTAssertEqual(arrays["W1"], NumpyArray(shape: [2, 3], values: [1, 2, 3, 4, 5, 6]))
        XCTAssertEqual(arrays["lb"]?.values, [-0.5])
    }

    // MARK: Heads

    func testLinearAndMLPHeads() {
        let linear = RerankHead.linear(weights: [1, 2], bias: 0.5)
        XCTAssertEqual(linear.inputSize, 2)
        XCTAssertEqual(linear.scores([[1, 1], [0, -1]]), [3.5, -1.5])
        // input 2 → hidden 2 → 1: relu([x0 + x1, x0 − x1] + b1) · [1, 2] + b2 − lb.
        let mlp = RerankHead.mlp(w1: [1, 1, 1, -1], b1: [0, 0], w2: [1, 2], b2: 1, logitBias: 0.5)
        XCTAssertEqual(mlp.inputSize, 2)
        XCTAssertEqual(mlp.scores([[2, 1], [1, 2]]), [3 + 2 + 0.5, 3 + 0 + 0.5])
    }

    func testPromptsMatchTheLab() {
        XCTAssertEqual(RerankPrompt.nemotron(query: "Dosis <Kind>", document: "[1] Text"),
                       "query: Dosis <\u{200C}Kind>\n\npassage: [\u{200C}1] Text")
        XCTAssertEqual(RerankPrompt.jinaM0(query: "q", document: "d"), "**Document**:\nd\n**Query**:\nq<|box_end|>")
        XCTAssertEqual(RerankPrompt.passage(title: "T", breadcrumb: "B", content: String(repeating: "x", count: 3000)).count, 2000)
        XCTAssertEqual(RerankPrompt.figurePassage(title: "Gyn", label: "E-1.7", caption: "Plazenta", context: "Text"),
                       "Gyn\nAbbildung E-1.7: Plazenta\nText")
        XCTAssertEqual(RerankPrompt.figurePassage(title: "Gyn", label: "", caption: "", context: "Text"), "Gyn\nAbbildung\nText")
    }
}
