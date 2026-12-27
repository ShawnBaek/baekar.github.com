import BaekARCore
import Foundation

/// PNG reader for what BaekAR datasets and assets use: 8-bit grey, RGB,
/// palette and alpha images, and 16-bit greyscale depth. Not interlaced.
public enum PNGDecoder {
    struct Raw {
        var width = 0, height = 0, bitDepth = 0, colourType = 0
        var palette: [UInt8] = []
        var samples: [UInt8] = []  // unfiltered scanlines, no filter bytes
        var channels: Int { [0: 1, 2: 3, 3: 1, 4: 2, 6: 4][colourType]! }
    }

    static func isPNG(_ data: Data) -> Bool { data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) }

    /// 16-bit greyscale samples (depth in millimetres).
    public static func decodeGray16(_ data: Data) throws -> (width: Int, height: Int, pixels: [UInt16]) {
        let raw = try decodeRaw(data)
        guard raw.bitDepth == 16, raw.colourType == 0 else { throw ImageDecodingError.unsupported("expected 16-bit grey PNG") }
        let pixels = (0..<(raw.width * raw.height)).map { UInt16(raw.samples[2 * $0]) << 8 | UInt16(raw.samples[2 * $0 + 1]) }
        return (raw.width, raw.height, pixels)
    }

    public static func decodeRGB(_ data: Data) throws -> RGBImage {
        let raw = try decodeRaw(data)
        let step = raw.bitDepth / 8, stride = raw.channels * step
        var out = [UInt8](repeating: 0, count: raw.width * raw.height * 3)
        for i in 0..<(raw.width * raw.height) {
            let p = i * stride
            switch raw.colourType {
            case 3:
                let entry = Int(raw.samples[p]) * 3
                guard entry + 2 < raw.palette.count else { throw ImageDecodingError.corrupt("palette index") }
                for c in 0..<3 { out[3 * i + c] = raw.palette[entry + c] }
            case 0, 4:
                for c in 0..<3 { out[3 * i + c] = raw.samples[p] }
            default:
                for c in 0..<3 { out[3 * i + c] = raw.samples[p + c * step] }
            }
        }
        return RGBImage(width: raw.width, height: raw.height, pixels: out)
    }

    static func decodeRaw(_ data: Data) throws -> Raw {
        guard isPNG(data) else { throw ImageDecodingError.notRecognized }
        let bytes = [UInt8](data)
        func u32(_ p: Int) -> Int { Int(bytes[p]) << 24 | Int(bytes[p + 1]) << 16 | Int(bytes[p + 2]) << 8 | Int(bytes[p + 3]) }
        var raw = Raw(), compressed = [UInt8](), position = 8, ended = false
        while !ended {
            guard position + 12 <= bytes.count else { throw ImageDecodingError.corrupt("PNG ends early") }
            let length = u32(position), start = position + 8
            guard length <= bytes.count - start - 4 else { throw ImageDecodingError.corrupt("PNG chunk length") }
            let body = bytes[start..<(start + length)]
            switch String(decoding: bytes[(position + 4)..<start], as: UTF8.self) {
            case "IHDR":
                guard length == 13 else { throw ImageDecodingError.corrupt("PNG header") }
                raw.width = u32(start)
                raw.height = u32(start + 4)
                raw.bitDepth = Int(bytes[start + 8])
                raw.colourType = Int(bytes[start + 9])
                guard raw.width > 0, raw.height > 0, raw.width <= 16384, raw.height <= 16384 else {
                    throw ImageDecodingError.unsupported("PNG size \(raw.width)x\(raw.height)")
                }
                guard raw.bitDepth == 8 || (raw.bitDepth == 16 && raw.colourType != 3), [0, 2, 3, 4, 6].contains(raw.colourType),
                      bytes[start + 12] == 0 else {
                    throw ImageDecodingError.unsupported("PNG with depth \(raw.bitDepth), type \(raw.colourType), interlace \(bytes[start + 12])")
                }
            case "PLTE": raw.palette = Array(body)
            case "IDAT": compressed += body
            case "IEND": ended = true
            default: break
            }
            position = start + length + 4
        }
        guard raw.width > 0 else { throw ImageDecodingError.corrupt("PNG without header") }

        let pixelBytes = raw.channels * raw.bitDepth / 8, row = raw.width * pixelBytes
        let lines = try Inflate.zlib(compressed, limit: raw.height * (row + 1))
        guard lines.count == raw.height * (row + 1) else { throw ImageDecodingError.corrupt("PNG data size") }
        var out = [UInt8](repeating: 0, count: raw.height * row)
        for y in 0..<raw.height {
            let filter = lines[y * (row + 1)]
            guard filter <= 4 else { throw ImageDecodingError.corrupt("PNG filter") }
            for x in 0..<row {
                let value = lines[y * (row + 1) + 1 + x]
                let left = x >= pixelBytes ? Int(out[y * row + x - pixelBytes]) : 0
                let up = y > 0 ? Int(out[(y - 1) * row + x]) : 0
                let corner = x >= pixelBytes && y > 0 ? Int(out[(y - 1) * row + x - pixelBytes]) : 0
                let prediction: Int
                switch filter {
                case 0: prediction = 0
                case 1: prediction = left
                case 2: prediction = up
                case 3: prediction = (left + up) / 2
                default:
                    let p = left + up - corner
                    let a = abs(p - left), b = abs(p - up), c = abs(p - corner)
                    prediction = a <= b && a <= c ? left : b <= c ? up : corner
                }
                out[y * row + x] = value &+ UInt8(prediction)
            }
        }
        raw.samples = out
        return raw
    }
}

/// Loads a colour image, choosing the format from its first bytes.
public enum ImageFile {
    public static func decode(_ data: Data) throws -> RGBImage {
        if PNGDecoder.isPNG(data) { return try PNGDecoder.decodeRGB(data) }
        if data.starts(with: [0xFF, 0xD8]) { return try JPEGDecoder.decode(data) }
        throw ImageDecodingError.notRecognized
    }

    public static func load(_ path: String) throws -> RGBImage {
        try decode(Data(contentsOf: URL(fileURLWithPath: path)))
    }
}
