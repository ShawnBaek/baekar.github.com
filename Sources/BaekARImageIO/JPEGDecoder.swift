// Baseline (sequential Huffman) JPEG decoder, ITU-T T.81. The 2012 marker
// images and the iPhone recordings are baseline; progressive files throw.

import BaekARCore
import Foundation

public enum JPEGDecoder {
    private struct Component {
        var id: UInt8 = 0
        var h = 1, v = 1
        var quantizer = 0, dcTable = 0, acTable = 0
        var predictor = 0
        var stride = 0, rows = 0
        var samples: [UInt8] = []
    }

    /// Huffman table: a 9-bit lookup, then canonical decoding for long codes.
    private struct Huffman {
        var fast = [UInt16](repeating: 0, count: 512)  // length << 8 | symbol
        var maxCode = [Int](repeating: -1, count: 18)
        var offset = [Int](repeating: 0, count: 17)
        var symbols: [UInt8] = []

        init(counts: [Int], symbols: [UInt8]) throws {
            self.symbols = symbols
            var code = 0, k = 0
            for length in 1...16 {
                offset[length] = k - code
                for _ in 0..<counts[length - 1] {
                    guard code < 1 << length else { throw ImageDecodingError.corrupt("JPEG Huffman table") }
                    if length <= 9 {
                        let first = code << (9 - length)
                        for i in 0..<(1 << (9 - length)) { fast[first + i] = UInt16(length) << 8 | UInt16(symbols[k]) }
                    }
                    code += 1
                    k += 1
                }
                if counts[length - 1] > 0 { maxCode[length] = code - 1 }
                code <<= 1
            }
        }
    }

    private struct BitReader {
        let bytes: UnsafeBufferPointer<UInt8>
        var position: Int
        var buffer: UInt64 = 0
        var count = 0

        @inline(__always)
        mutating func fill() {
            while count <= 48 {
                var byte: UInt8 = 0
                if position < bytes.count {
                    byte = bytes[position]
                    if byte == 0xFF {
                        // A stuffed zero follows real data; anything else is
                        // a marker: feed zeros until the scan ends.
                        if position + 1 < bytes.count, bytes[position + 1] == 0 { position += 2 } else { byte = 0 }
                    } else {
                        position += 1
                    }
                }
                buffer = buffer << 8 | UInt64(byte)
                count += 8
            }
        }

        @inline(__always)
        mutating func bits(_ n: Int) -> Int {
            if n == 0 { return 0 }
            if count < n { fill() }
            count -= n
            return Int(truncatingIfNeeded: buffer >> UInt64(count)) & ((1 << n) - 1)
        }

        /// Reads `n` bits as the signed value T.81 calls EXTEND.
        @inline(__always)
        mutating func signed(_ n: Int) -> Int {
            if n == 0 { return 0 }
            let v = bits(n)
            return v < 1 << (n - 1) ? v - (1 << n) + 1 : v
        }

        @inline(__always)
        mutating func symbol(_ table: Huffman) throws -> Int {
            if count < 16 { fill() }
            let peek = Int(truncatingIfNeeded: buffer >> UInt64(count - 16)) & 0xffff
            let entry = table.fast[peek >> 7]
            if entry != 0 {
                count -= Int(entry >> 8)
                return Int(entry & 0xff)
            }
            for length in 10...16 {
                let code = peek >> (16 - length)
                if code <= table.maxCode[length] {
                    let index = code + table.offset[length]
                    guard index >= 0, index < table.symbols.count else { break }
                    count -= length
                    return Int(table.symbols[index])
                }
            }
            throw ImageDecodingError.corrupt("JPEG Huffman code")
        }
    }

    private static let zigzag = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
        35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
    ]

    /// cos((2x+1) u pi / 16) * c(u) / 2, row x, column u.
    private static let basis: [Float] = (0..<64).map { i in
        let x = Double(i / 8), u = Double(i % 8)
        return Float(cos((2 * x + 1) * u * Double.pi / 16) * (u == 0 ? 0.5.squareRoot() : 1) / 2)
    }

    public static func decode(_ data: Data) throws -> RGBImage {
        let bytes = [UInt8](data)
        return try bytes.withUnsafeBufferPointer { try decode($0) }
    }

    private static func decode(_ bytes: UnsafeBufferPointer<UInt8>) throws -> RGBImage {
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { throw ImageDecodingError.notRecognized }
        var quantizers = [[Float]](repeating: [], count: 4)
        var dc = [Huffman?](repeating: nil, count: 4), ac = [Huffman?](repeating: nil, count: 4)
        var components: [Component] = []
        var width = 0, height = 0, restartInterval = 0, adobeTransform: UInt8?
        var position = 2
        var scanned = false

        while !scanned {
            guard position + 4 <= bytes.count else { throw ImageDecodingError.corrupt("JPEG ends early") }
            guard bytes[position] == 0xFF else { throw ImageDecodingError.corrupt("JPEG marker") }
            let marker = bytes[position + 1]
            if marker == 0xFF { position += 1; continue }
            let length = Int(bytes[position + 2]) << 8 | Int(bytes[position + 3])
            var p = position + 4
            let end = position + 2 + length
            guard length >= 2, end <= bytes.count else { throw ImageDecodingError.corrupt("JPEG segment length") }
            position = end
            switch marker {
            case 0xDB:
                while p < end {
                    let wide = bytes[p] >> 4 != 0, id = Int(bytes[p] & 0x0f)
                    p += 1
                    guard id < 4, p + (wide ? 128 : 64) <= end else { throw ImageDecodingError.corrupt("JPEG quantizer") }
                    var table = [Float](repeating: 0, count: 64)
                    for i in 0..<64 {
                        table[zigzag[i]] = wide ? Float(Int(bytes[p]) << 8 | Int(bytes[p + 1])) : Float(bytes[p])
                        p += wide ? 2 : 1
                    }
                    quantizers[id] = table
                }
            case 0xC4:
                while p < end {
                    guard p + 17 <= end else { throw ImageDecodingError.corrupt("JPEG Huffman table") }
                    let isAC = bytes[p] >> 4 != 0, id = Int(bytes[p] & 0x0f)
                    let counts = (1...16).map { Int(bytes[p + $0]) }
                    let total = counts.reduce(0, +)
                    p += 17
                    guard id < 4, total <= 256, p + total <= end else { throw ImageDecodingError.corrupt("JPEG Huffman table") }
                    let table = try Huffman(counts: counts, symbols: Array(bytes[p..<(p + total)]))
                    if isAC { ac[id] = table } else { dc[id] = table }
                    p += total
                }
            case 0xC0, 0xC1:
                guard p + 6 <= end, bytes[p] == 8 else { throw ImageDecodingError.unsupported("JPEG precision") }
                height = Int(bytes[p + 1]) << 8 | Int(bytes[p + 2])
                width = Int(bytes[p + 3]) << 8 | Int(bytes[p + 4])
                let count = Int(bytes[p + 5])
                p += 6
                guard width > 0, height > 0, width <= 16384, height <= 16384 else { throw ImageDecodingError.unsupported("JPEG size") }
                guard count == 1 || count == 3, p + 3 * count <= end else { throw ImageDecodingError.unsupported("JPEG with \(count) components") }
                components = try (0..<count).map { i in
                    var c = Component()
                    c.id = bytes[p + 3 * i]
                    c.h = Int(bytes[p + 3 * i + 1] >> 4)
                    c.v = Int(bytes[p + 3 * i + 1] & 0x0f)
                    c.quantizer = Int(bytes[p + 3 * i + 2])
                    guard 1...4 ~= c.h, 1...4 ~= c.v, c.quantizer < 4 else { throw ImageDecodingError.corrupt("JPEG sampling") }
                    if count == 1 { c.h = 1; c.v = 1 }
                    return c
                }
            case 0xC2, 0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF:
                throw ImageDecodingError.unsupported("progressive, lossless or arithmetic-coded JPEG")
            case 0xDD:
                guard p + 2 <= end else { throw ImageDecodingError.corrupt("JPEG restart interval") }
                restartInterval = Int(bytes[p]) << 8 | Int(bytes[p + 1])
            case 0xEE:
                if p + 12 <= end, bytes[p..<(p + 5)].elementsEqual("Adobe".utf8) { adobeTransform = bytes[p + 11] }
            case 0xDA:
                guard !components.isEmpty, p < end, Int(bytes[p]) == components.count, p + 1 + 2 * components.count <= end else {
                    throw ImageDecodingError.unsupported("JPEG scan layout")
                }
                for i in 0..<components.count {
                    guard let c = components.firstIndex(where: { $0.id == bytes[p + 1 + 2 * i] }) else {
                        throw ImageDecodingError.corrupt("JPEG scan component")
                    }
                    components[c].dcTable = Int(bytes[p + 2 + 2 * i] >> 4)
                    components[c].acTable = Int(bytes[p + 2 + 2 * i] & 0x0f)
                    guard components[c].dcTable < 4, components[c].acTable < 4 else { throw ImageDecodingError.corrupt("JPEG scan table") }
                }
                try decodeScan(bytes, end, width, height, restartInterval, &components, quantizers, dc, ac)
                scanned = true
            default: break
            }
        }
        return assemble(width, height, components, rgb: adobeTransform == 0 && components.count == 3)
    }

    private static func decodeScan(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ width: Int, _ height: Int,
                                   _ restartInterval: Int, _ components: inout [Component], _ quantizers: [[Float]],
                                   _ dc: [Huffman?], _ ac: [Huffman?]) throws {
        let hMax = components.map(\.h).max()!, vMax = components.map(\.v).max()!
        let mcusX = (width + 8 * hMax - 1) / (8 * hMax), mcusY = (height + 8 * vMax - 1) / (8 * vMax)
        var tables: [(dc: Huffman, ac: Huffman, q: [Float])] = []
        for i in components.indices {
            guard let d = dc[components[i].dcTable], let a = ac[components[i].acTable], quantizers[components[i].quantizer].count == 64 else {
                throw ImageDecodingError.corrupt("JPEG table missing")
            }
            tables.append((d, a, quantizers[components[i].quantizer]))
            components[i].stride = mcusX * components[i].h * 8
            components[i].rows = mcusY * components[i].v * 8
            components[i].samples = [UInt8](repeating: 0, count: components[i].stride * components[i].rows)
        }
        var reader = BitReader(bytes: bytes, position: start)
        var block = [Float](repeating: 0, count: 64), scratch = block
        for mcu in 0..<(mcusX * mcusY) {
            if restartInterval > 0, mcu > 0, mcu % restartInterval == 0 {
                reader.buffer = 0
                reader.count = 0
                while reader.position + 1 < bytes.count,
                      !(bytes[reader.position] == 0xFF && 0xD0...0xD7 ~= bytes[reader.position + 1]) { reader.position += 1 }
                reader.position += 2
                for i in components.indices { components[i].predictor = 0 }
            }
            let mx = mcu % mcusX, my = mcu / mcusX
            for i in components.indices {
                for by in 0..<components[i].v {
                    for bx in 0..<components[i].h {
                        for k in 0..<64 { block[k] = 0 }
                        let size = try reader.symbol(tables[i].dc)
                        guard size <= 15 else { throw ImageDecodingError.corrupt("JPEG coefficient") }
                        components[i].predictor += reader.signed(size)
                        block[0] = Float(components[i].predictor) * tables[i].q[0]
                        var k = 1
                        while k < 64 {
                            let s = try reader.symbol(tables[i].ac)
                            let run = s >> 4, size = s & 15
                            if size == 0 {
                                if run != 15 { break }
                                k += 16
                                continue
                            }
                            k += run
                            guard k < 64 else { throw ImageDecodingError.corrupt("JPEG coefficient") }
                            let z = zigzag[k]
                            block[z] = Float(reader.signed(size)) * tables[i].q[z]
                            k += 1
                        }
                        let stride = components[i].stride
                        let origin = (my * components[i].v + by) * 8 * stride + (mx * components[i].h + bx) * 8
                        inverseDCT(&block, &scratch, &components[i].samples, origin, stride)
                    }
                }
            }
        }
    }

    private static func inverseDCT(_ block: inout [Float], _ scratch: inout [Float], _ out: inout [UInt8],
                                   _ origin: Int, _ stride: Int) {
        basis.withUnsafeBufferPointer { b in
            // Rows of coefficients, then columns.
            for v in 0..<8 {
                for x in 0..<8 {
                    var sum: Float = 0
                    for u in 0..<8 { sum += block[v * 8 + u] * b[x * 8 + u] }
                    scratch[v * 8 + x] = sum
                }
            }
            for x in 0..<8 {
                for y in 0..<8 {
                    var sum: Float = 128.5
                    for v in 0..<8 { sum += scratch[v * 8 + x] * b[y * 8 + v] }
                    out[origin + y * stride + x] = UInt8(max(0, min(255, sum)))
                }
            }
        }
    }

    private static func assemble(_ width: Int, _ height: Int, _ c: [Component], rgb: Bool) -> RGBImage {
        var out = [UInt8](repeating: 0, count: width * height * 3)
        let hMax = c.map(\.h).max()!, vMax = c.map(\.v).max()!
        @inline(__always) func clamp(_ v: Int) -> UInt8 { UInt8(max(0, min(255, v))) }
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 3
                @inline(__always) func sample(_ i: Int) -> Int {
                    Int(c[i].samples[(y * c[i].v / vMax) * c[i].stride + x * c[i].h / hMax])
                }
                let l = sample(0)
                if c.count == 1 {
                    out[o] = UInt8(l); out[o + 1] = UInt8(l); out[o + 2] = UInt8(l)
                } else if rgb {
                    out[o] = UInt8(l); out[o + 1] = UInt8(sample(1)); out[o + 2] = UInt8(sample(2))
                } else {
                    let cb = sample(1) - 128, cr = sample(2) - 128
                    out[o] = clamp(l + (91881 * cr + 32768) >> 16)
                    out[o + 1] = clamp(l - (22554 * cb + 46802 * cr - 32768) >> 16)
                    out[o + 2] = clamp(l + (116130 * cb + 32768) >> 16)
                }
            }
        }
        return RGBImage(width: width, height: height, pixels: out)
    }
}
