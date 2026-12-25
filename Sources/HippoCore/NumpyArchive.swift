import Compression
import Foundation

/// One array from a `.npy` file, as Float in row-major (C) order.
public struct NumpyArray: Sendable, Equatable {
    public var shape: [Int]
    public var values: [Float]

    public var count: Int { shape.reduce(1, *) }
}

/// Reads NumPy `.npz` archives (zip of `.npy` files, stored or deflate-compressed, zip64 sizes) – the format of the
/// jina-reranker-m0 scoring head (`mlp_weights.npz`). Only little-endian float16/32/64 arrays are supported.
public enum NumpyArchive {
    public enum ReadError: Error, CustomStringConvertible {
        case notZip, truncated, unsupportedCompression(UInt16), inflateFailed(String), badNpy(String)
        public var description: String {
            switch self {
            case .notZip: return "Keine npz-Datei".localizedText()
            case .truncated: return "npz-Datei unvollständig".localizedText()
            case .unsupportedCompression(let m): return "Unbekannte Kompression \(m)"
            case .inflateFailed(let n): return "Entpacken fehlgeschlagen: \(n)"
            case .badNpy(let n): return "Ungültiges npy-Array: %@".localizedText("\(n)")
            }
        }
    }

    /// All arrays, keyed by name without the `.npy` extension.
    public static func read(_ url: URL) throws -> [String: NumpyArray] {
        try read(data: Data(contentsOf: url))
    }

    public static func read(data: Data) throws -> [String: NumpyArray] {
        var arrays: [String: NumpyArray] = [:]
        var offset = 0
        let bytes = [UInt8](data)
        func u16(_ o: Int) throws -> UInt16 {
            guard o + 2 <= bytes.count else { throw ReadError.truncated }
            return UInt16(bytes[o]) | UInt16(bytes[o + 1]) << 8
        }
        func u32(_ o: Int) throws -> UInt32 {
            guard o + 4 <= bytes.count else { throw ReadError.truncated }
            return (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[o + $1]) << (8 * $1) }
        }
        func u64(_ o: Int) throws -> UInt64 {
            guard o + 8 <= bytes.count else { throw ReadError.truncated }
            return (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[o + $1]) << (8 * $1) }
        }
        guard (try? u32(0)) == 0x04034b50 else { throw ReadError.notZip }
        // Walk the local file headers; the central directory follows the last one.
        while offset + 30 <= bytes.count, try u32(offset) == 0x04034b50 {
            let method = try u16(offset + 8)
            var compressed = UInt64(try u32(offset + 18))
            var uncompressed = UInt64(try u32(offset + 22))
            let nameLength = Int(try u16(offset + 26))
            let extraLength = Int(try u16(offset + 28))
            let nameStart = offset + 30
            guard nameStart + nameLength + extraLength <= bytes.count else { throw ReadError.truncated }
            let name = String(decoding: bytes[nameStart ..< nameStart + nameLength], as: UTF8.self)
            // Zip64: the real sizes sit in extra field 0x0001 (uncompressed first, then compressed).
            var e = nameStart + nameLength
            let extraEnd = e + extraLength
            while e + 4 <= extraEnd {
                let id = try u16(e), size = Int(try u16(e + 2))
                if id == 0x0001 {
                    var f = e + 4
                    if uncompressed == 0xFFFF_FFFF { uncompressed = try u64(f); f += 8 }
                    if compressed == 0xFFFF_FFFF { compressed = try u64(f) }
                }
                e += 4 + size
            }
            let start = extraEnd
            guard compressed <= UInt64(bytes.count - start) else { throw ReadError.truncated }
            let payload = Array(bytes[start ..< start + Int(compressed)])
            let raw: [UInt8]
            switch method {
            case 0: raw = payload
            case 8: raw = try inflate(payload, size: Int(uncompressed), name: name)
            default: throw ReadError.unsupportedCompression(method)
            }
            let key = name.hasSuffix(".npy") ? String(name.dropLast(4)) : name
            arrays[key] = try parseNpy(raw, name: name)
            offset = start + Int(compressed)
        }
        return arrays
    }

    /// Raw DEFLATE (zip method 8); `COMPRESSION_ZLIB` is raw deflate without a zlib header.
    static func inflate(_ input: [UInt8], size: Int, name: String) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: max(size, 1))
        let written = input.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                compression_decode_buffer(dst.baseAddress!, size, src.baseAddress!, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ReadError.inflateFailed(name) }
        return output
    }

    /// `.npy` v1–v3: magic, version, header length, a Python dict literal, then the data.
    static func parseNpy(_ b: [UInt8], name: String) throws -> NumpyArray {
        guard b.count >= 10, b[0] == 0x93, Array(b[1...5]) == Array("NUMPY".utf8) else { throw ReadError.badNpy(name) }
        let major = b[6]
        let headerLength: Int, headerStart: Int
        if major == 1 {
            headerLength = Int(b[8]) | Int(b[9]) << 8
            headerStart = 10
        } else {
            guard b.count >= 12 else { throw ReadError.badNpy(name) }
            headerLength = (0..<4).reduce(0) { $0 | Int(b[8 + $1]) << (8 * $1) }
            headerStart = 12
        }
        guard headerStart + headerLength <= b.count else { throw ReadError.badNpy(name) }
        let header = String(decoding: b[headerStart ..< headerStart + headerLength], as: UTF8.self)
        func field(_ pattern: String) -> String? {
            guard let r = header.range(of: pattern, options: .regularExpression) else { return nil }
            return String(header[r])
        }
        guard let descrField = field(#"'descr':\s*'[^']*'"#),
              let shapeField = field(#"'shape':\s*\([^)]*\)"#) else { throw ReadError.badNpy(name) }
        let descr = descrField.split(separator: "'").dropFirst(2).first.map(String.init) ?? ""
        let fortran = field(#"'fortran_order':\s*True"#) != nil
        let shape = shapeField.drop { $0 != "(" }.dropFirst().dropLast()
            .split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let count = shape.reduce(1, *)
        let data = b[(headerStart + headerLength)...]
        var values = [Float](repeating: 0, count: count)
        let width: Int
        switch descr {
        case "<f2": width = 2
        case "<f4": width = 4
        case "<f8": width = 8
        default: throw ReadError.badNpy("\(name): \(descr)")
        }
        guard data.count >= count * width else { throw ReadError.badNpy(name) }
        Array(data.prefix(count * width)).withUnsafeBytes { buf in
            for i in 0..<count {
                switch width {
                case 2: values[i] = Float(Float16(bitPattern: UInt16(littleEndian: buf.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))))
                case 4: values[i] = Float(bitPattern: UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
                default: values[i] = Float(Double(bitPattern: UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self))))
                }
            }
        }
        // Fortran order (column-major) → row-major, so callers can always index [row * cols + col].
        if fortran, shape.count == 2 {
            let rows = shape[0], cols = shape[1]
            var rowMajor = [Float](repeating: 0, count: count)
            for r in 0..<rows { for c in 0..<cols { rowMajor[r * cols + c] = values[c * rows + r] } }
            values = rowMajor
        }
        return NumpyArray(shape: shape, values: values)
    }
}
