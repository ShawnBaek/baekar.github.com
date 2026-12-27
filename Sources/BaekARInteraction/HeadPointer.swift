import BaekARCore

/// Turns the direction of the head into a pointer: look at something, pinch,
/// and it moves with your gaze. Made for headphones with motion sensors
/// (CMHeadphoneMotionManager on iOS and macOS), which report rotation only and
/// whose heading drifts.
public struct HeadPointer: Sendable {
    /// Turn of the head, in radians, that moves the pointer from the middle of
    /// the frame to its left or right edge.
    public var range: Double
    private var neutral: (yaw: Double, pitch: Double)?

    public init(range: Double = 0.3) { self.range = range }

    /// The next reading becomes straight ahead.
    public mutating func recenter() { neutral = nil }

    /// - Parameters:
    ///   - yaw: radians, growing when the head turns left (`CMAttitude.yaw`).
    ///   - pitch: radians, growing when the head looks up (`CMAttitude.pitch`).
    /// - Returns: a position inside a frame of this size. Looking past an edge
    ///   shifts what counts as straight ahead, as when a mouse reaches the edge
    ///   of the desk, so drift never leaves the pointer stuck.
    public mutating func update(yaw: Double, pitch: Double, width: Int, height: Int) -> Point2 {
        let limitX = range, limitY = range * Double(height) / Double(width)
        var middle = neutral ?? (yaw, pitch)
        var x = Self.wrapped(middle.yaw - yaw), y = middle.pitch - pitch  // right and down
        let insideX = max(-limitX, min(limitX, x)), insideY = max(-limitY, min(limitY, y))
        middle.yaw += insideX - x
        middle.pitch += insideY - y
        (x, y) = (insideX, insideY)
        neutral = middle
        return Point2((x / limitX + 1) / 2 * Double(width - 1), (y / limitY + 1) / 2 * Double(height - 1))
    }

    /// The same angle between -180 and 180 degrees.
    private static func wrapped(_ angle: Double) -> Double { atan2(sin(angle), cos(angle)) }
}
