// The joints of a hand, as C functions (include/baekar.h).

import BaekARCore
import BaekARVision

/// NULL when the bytes are not a model of tools/models/convert_hand.py.
@c(baekar_hand_create)
public func baekarHandCreate(_ model: UnsafePointer<UInt8>?, _ length: Int64) -> UnsafeMutableRawPointer? {
    guard let model, length > 0, let tracker = HandTracker([UInt8](UnsafeBufferPointer(start: model, count: Int(length)))) else { return nil }
    return Unmanaged.passRetained(tracker).toOpaque()
}

@c(baekar_hand_destroy)
public func baekarHandDestroy(_ handle: UnsafeMutableRawPointer?) {
    if let handle { Unmanaged<HandTracker>.fromOpaque(handle).release() }
}

/// 1 with x, y of 21 joints in `out`, 0 without a hand, -1 for bad input.
@c(baekar_hand_update)
public func baekarHandUpdate(_ handle: UnsafeMutableRawPointer, _ pixels: UnsafePointer<UInt8>?, _ width: Int32, _ height: Int32,
                             _ stride: Int32, _ channels: Int32, _ out: UnsafeMutablePointer<Float>) -> Int32 {
    let w = Int(width), h = Int(height), row = Int(stride), n = Int(channels)
    guard let pixels, w > 0, h > 0, w <= 16384, h <= 16384, n == 1 || n == 3 || n == 4, row >= w * n else { return -1 }
    let (green, blue) = n == 1 ? (0, 0) : (1, 2)
    let image = RGBImage(width: w, height: h, pixels: [UInt8](unsafeUninitializedCapacity: 3 * w * h) { rgb, count in
        var k = 0
        for y in 0..<h {
            for x in 0..<w {
                let p = pixels + y * row + x * n
                rgb[k] = p[0]
                rgb[k + 1] = p[green]
                rgb[k + 2] = p[blue]
                k += 3
            }
        }
        count = k
    })
    guard let hand = Unmanaged<HandTracker>.fromOpaque(handle).takeUnretainedValue().update(image) else { return 0 }
    for i in 0..<21 {
        let p = hand.joints[HandJoint(rawValue: i)!]!.position
        out[2 * i] = Float(p.x)
        out[2 * i + 1] = Float(p.y)
    }
    return 1
}
