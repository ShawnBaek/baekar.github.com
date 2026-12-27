#if os(macOS)
import BaekAR
import CoreVideo

extension RGBImage {
    /// Copies a 32BGRA pixel buffer.
    init?(bgra buffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        self.init(width: width, height: height, pixels: [UInt8](unsafeUninitializedCapacity: width * height * 3) { out, count in
            var o = 0
            for y in 0..<height {
                let row = base + y * rowBytes
                for x in 0..<width {
                    out[o] = row[4 * x + 2]
                    out[o + 1] = row[4 * x + 1]
                    out[o + 2] = row[4 * x]
                    o += 3
                }
            }
            count = o
        })
    }
}
#endif
