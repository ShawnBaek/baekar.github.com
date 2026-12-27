// zlib / deflate decompression (RFC 1950, RFC 1951), for PNG.

import Foundation

public enum ImageDecodingError: Error, CustomStringConvertible, Equatable {
    case notRecognized
    case corrupt(String)
    case unsupported(String)

    public var description: String {
        switch self {
        case .notRecognized: return "not a PNG or JPEG image"
        case .corrupt(let what): return "corrupt image: \(what)"
        case .unsupported(let what): return "unsupported image: \(what)"
        }
    }
}

enum Inflate {
    /// Canonical Huffman code decoded bit by bit from per-length counts.
    struct Code {
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int] = []

        init(lengths: [Int]) {
            for l in lengths { counts[l] += 1 }
            counts[0] = 0
            var offsets = [Int](repeating: 0, count: 17)
            for l in 1..<16 { offsets[l + 1] = offsets[l] + counts[l] }
            symbols = [Int](repeating: 0, count: offsets[16])
            for (symbol, l) in lengths.enumerated() where l != 0 {
                symbols[offsets[l]] = symbol
                offsets[l] += 1
            }
        }
    }

    struct Reader {
        let bytes: [UInt8]
        var position: Int
        var bitBuffer: UInt32 = 0
        var bitCount = 0

        mutating func bits(_ n: Int) throws -> Int {
            while bitCount < n {
                guard position < bytes.count else { throw ImageDecodingError.corrupt("deflate data ends early") }
                bitBuffer |= UInt32(bytes[position]) << UInt32(bitCount)
                position += 1
                bitCount += 8
            }
            let value = Int(bitBuffer & ((1 << UInt32(n)) - 1))
            bitBuffer >>= UInt32(n)
            bitCount -= n
            return value
        }

        mutating func symbol(_ code: Code) throws -> Int {
            var value = 0, first = 0, index = 0
            for length in 1..<16 {
                value |= try bits(1)
                let count = code.counts[length]
                if value - count < first { return code.symbols[index + value - first] }
                index += count
                first = (first + count) << 1
                value <<= 1
            }
            throw ImageDecodingError.corrupt("bad Huffman code")
        }
    }

    static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    static let fixedLiterals = Code(lengths: (0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 })
    static let fixedDistances = Code(lengths: [Int](repeating: 5, count: 30))

    /// Decompresses a zlib stream; output beyond `limit` bytes is an error.
    static func zlib(_ data: [UInt8], limit: Int) throws -> [UInt8] {
        guard data.count >= 6, data[0] & 0x0f == 8, (Int(data[0]) << 8 | Int(data[1])) % 31 == 0, data[1] & 0x20 == 0 else {
            throw ImageDecodingError.corrupt("bad zlib header")
        }
        var reader = Reader(bytes: data, position: 2)
        var out = [UInt8]()
        out.reserveCapacity(limit)
        var last = false
        while !last {
            last = try reader.bits(1) == 1
            switch try reader.bits(2) {
            case 0:
                reader.bitBuffer = 0
                reader.bitCount = 0
                let p = reader.position
                guard p + 4 <= data.count else { throw ImageDecodingError.corrupt("deflate data ends early") }
                let length = Int(data[p]) | Int(data[p + 1]) << 8
                guard length == ~(Int(data[p + 2]) | Int(data[p + 3]) << 8) & 0xffff, p + 4 + length <= data.count,
                      out.count + length <= limit else { throw ImageDecodingError.corrupt("bad stored block") }
                out.append(contentsOf: data[(p + 4)..<(p + 4 + length)])
                reader.position = p + 4 + length
            case 1:
                try block(&reader, &out, fixedLiterals, fixedDistances, limit)
            case 2:
                let literalCount = try reader.bits(5) + 257, distanceCount = try reader.bits(5) + 1
                let codeCount = try reader.bits(4) + 4
                var codeLengths = [Int](repeating: 0, count: 19)
                let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
                for i in 0..<codeCount { codeLengths[order[i]] = try reader.bits(3) }
                let code = Code(lengths: codeLengths)
                var lengths = [Int]()
                while lengths.count < literalCount + distanceCount {
                    let s = try reader.symbol(code)
                    switch s {
                    case 0..<16: lengths.append(s)
                    case 16:
                        guard let previous = lengths.last else { throw ImageDecodingError.corrupt("bad code lengths") }
                        lengths += [Int](repeating: previous, count: 3 + (try reader.bits(2)))
                    case 17: lengths += [Int](repeating: 0, count: 3 + (try reader.bits(3)))
                    default: lengths += [Int](repeating: 0, count: 11 + (try reader.bits(7)))
                    }
                }
                guard lengths.count == literalCount + distanceCount else { throw ImageDecodingError.corrupt("bad code lengths") }
                try block(&reader, &out, Code(lengths: Array(lengths[..<literalCount])),
                          Code(lengths: Array(lengths[literalCount...])), limit)
            default:
                throw ImageDecodingError.corrupt("bad deflate block")
            }
        }
        return out
    }

    private static func block(_ reader: inout Reader, _ out: inout [UInt8], _ literals: Code, _ distances: Code,
                              _ limit: Int) throws {
        while true {
            let s = try reader.symbol(literals)
            if s < 256 {
                guard out.count < limit else { throw ImageDecodingError.corrupt("too much image data") }
                out.append(UInt8(s))
            } else if s == 256 {
                return
            } else {
                guard s - 257 < 29 else { throw ImageDecodingError.corrupt("bad length") }
                let length = lengthBase[s - 257] + (try reader.bits(lengthExtra[s - 257]))
                let d = try reader.symbol(distances)
                guard d < 30 else { throw ImageDecodingError.corrupt("bad distance") }
                let distance = distanceBase[d] + (try reader.bits(distanceExtra[d]))
                guard distance <= out.count, out.count + length <= limit else {
                    throw ImageDecodingError.corrupt("bad back reference")
                }
                for _ in 0..<length { out.append(out[out.count - distance]) }
            }
        }
    }
}
