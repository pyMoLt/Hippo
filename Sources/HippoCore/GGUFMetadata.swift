import Foundation

/// Reads the key/value metadata at the start of a GGUF file (no tensors). Used for values llama.cpp does not expose
/// as numbers, e.g. the linear scoring head that the Nemotron rerank GGUF stores as `lscout.rerank.head`.
/// Format: https://github.com/ggml-org/ggml/blob/master/docs/gguf.md
public struct GGUFMetadata: Sendable {
    public enum Value: Sendable, Equatable {
        case int(Int64), uint(UInt64), float(Double), bool(Bool), string(String)
        case array([Value])

        public var doubleValue: Double? {
            switch self {
            case .int(let v): return Double(v)
            case .uint(let v): return Double(v)
            case .float(let v): return v
            case .bool(let v): return v ? 1 : 0
            default: return nil
            }
        }
    }

    public enum ReadError: Error, CustomStringConvertible {
        case notGGUF, truncated, unsupportedType(UInt32)
        public var description: String {
            switch self {
            case .notGGUF: return "Keine GGUF-Datei".localizedText()
            case .truncated: return "GGUF-Datei unvollständig".localizedText()
            case .unsupportedType(let t): return "Unbekannter GGUF-Typ \(t)"
            }
        }
    }

    public let version: UInt32
    public let values: [String: Value]

    /// Floats of a numeric array (or a single number).
    public func floats(_ key: String) -> [Float]? {
        switch values[key] {
        case .array(let items): return items.compactMap { $0.doubleValue.map(Float.init) }
        case let v?: return v.doubleValue.map { [Float($0)] }
        case nil: return nil
        }
    }

    public func string(_ key: String) -> String? {
        if case .string(let s)? = values[key] { return s }
        return nil
    }

    /// Reads only as much of the file as the metadata needs (grows the window when a large array follows).
    public init(contentsOf url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var window = 1 << 20
        while true {
            try handle.seek(toOffset: 0)
            let data = handle.readData(ofLength: window)
            do {
                try self.init(data: data)
                return
            } catch ReadError.truncated where data.count == window {
                window *= 4
            }
        }
    }

    public init(data: Data) throws {
        var r = Reader(data: data)
        guard try r.bytes(4) == Data("GGUF".utf8) else { throw ReadError.notGGUF }
        version = try r.u32()
        _ = try r.u64() // tensor count
        let count = try r.u64()
        var values: [String: Value] = [:]
        for _ in 0..<count {
            let key = try r.string()
            let type = try r.u32()
            values[key] = try r.value(type: type)
        }
        self.values = values
    }

    private struct Reader {
        let data: Data
        var offset = 0

        mutating func bytes(_ n: Int) throws -> Data {
            guard n >= 0, offset + n <= data.count else { throw ReadError.truncated }
            defer { offset += n }
            return data.subdata(in: data.startIndex + offset ..< data.startIndex + offset + n)
        }

        mutating func scalar<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard offset + size <= data.count else { throw ReadError.truncated }
            var v: T = 0
            withUnsafeMutableBytes(of: &v) { dst in
                data.copyBytes(to: dst, from: data.startIndex + offset ..< data.startIndex + offset + size)
            }
            offset += size
            return T(littleEndian: v)
        }

        mutating func u32() throws -> UInt32 { try scalar(UInt32.self) }
        mutating func u64() throws -> UInt64 { try scalar(UInt64.self) }

        mutating func string() throws -> String {
            let n = try u64()
            guard n <= UInt64(data.count) else { throw ReadError.truncated }
            return String(decoding: try bytes(Int(n)), as: UTF8.self)
        }

        mutating func value(type: UInt32) throws -> Value {
            switch type {
            case 0: return .uint(UInt64(try scalar(UInt8.self)))
            case 1: return .int(Int64(try scalar(Int8.self)))
            case 2: return .uint(UInt64(try scalar(UInt16.self)))
            case 3: return .int(Int64(try scalar(Int16.self)))
            case 4: return .uint(UInt64(try u32()))
            case 5: return .int(Int64(try scalar(Int32.self)))
            case 6: return .float(Double(Float(bitPattern: try u32())))
            case 7: return .bool(try scalar(UInt8.self) != 0)
            case 8: return .string(try string())
            case 9:
                let itemType = try u32()
                let n = try u64()
                guard n <= UInt64(data.count) else { throw ReadError.truncated }
                if itemType == 6 { // f32 arrays (scoring heads): read in one go
                    let raw = try bytes(Int(n) * 4)
                    return .array(raw.withUnsafeBytes { buf in
                        (0..<Int(n)).map { .float(Double(Float(bitPattern: UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))))) }
                    })
                }
                var items: [Value] = []
                items.reserveCapacity(Int(min(n, 1 << 16)))
                for _ in 0..<n { items.append(try value(type: itemType)) }
                return .array(items)
            case 10: return .uint(try u64())
            case 11: return .int(try scalar(Int64.self))
            case 12: return .float(Double(bitPattern: try u64()))
            default: throw ReadError.unsupportedType(type)
            }
        }
    }
}
