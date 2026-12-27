import BaekARCore

/// Recognizes thumb and index fingertip held together. The distance is
/// measured in palm lengths, so it does not depend on how far the hand is,
/// and the start and end limits differ so the pinch does not flicker.
public struct PinchGesture: Sendable {
    public var startRatio: Double
    public var endRatio: Double
    public var minimumConfidence: Double
    public private(set) var isPinching = false

    public init(startRatio: Double = 0.25, endRatio: Double = 0.40, minimumConfidence: Double = 0.3) {
        self.startRatio = startRatio
        self.endRatio = endRatio
        self.minimumConfidence = minimumConfidence
    }

    /// Fingertip distance in palm lengths (wrist to middle-finger base); nil
    /// when one of the joints is missing.
    public func ratio(_ hand: HandLandmarks?) -> Double? {
        func position(_ joint: HandJoint) -> Point2? {
            guard let j = hand?.joints[joint], j.confidence >= minimumConfidence else { return nil }
            return j.position
        }
        guard let thumb = position(.thumbTip), let index = position(.indexTip),
              let wrist = position(.wrist), let middle = position(.middleMCP) else { return nil }
        let palm = wrist.distance(to: middle)
        return palm >= 1 ? thumb.distance(to: index) / palm : nil
    }

    /// Returns whether the hand is pinching after this frame.
    @discardableResult
    public mutating func update(_ hand: HandLandmarks?) -> Bool {
        guard let r = ratio(hand) else {
            isPinching = false
            return false
        }
        isPinching = isPinching ? r <= endRatio : r < startRatio
        return isPinching
    }
}
