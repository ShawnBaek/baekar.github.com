import Foundation

/// The 21 joints of one hand, in the order MediaPipe and Apple Vision share.
public enum HandJoint: Int, CaseIterable, Sendable {
    case wrist
    case thumbCMC, thumbMP, thumbIP, thumbTip
    case indexMCP, indexPIP, indexDIP, indexTip
    case middleMCP, middlePIP, middleDIP, middleTip
    case ringMCP, ringPIP, ringDIP, ringTip
    case littleMCP, littlePIP, littleDIP, littleTip
}

/// One hand in one image.
public struct HandLandmarks: Equatable, Sendable {
    public struct Joint: Equatable, Sendable {
        /// Image pixels, top-left origin.
        public var position: Point2
        public var confidence: Double
        public init(position: Point2, confidence: Double) {
            self.position = position
            self.confidence = confidence
        }
    }
    /// Joints that were located.
    public var joints: [HandJoint: Joint]

    public init(joints: [HandJoint: Joint]) { self.joints = joints }

    /// Joints connected by bones, for drawing.
    public static let bones: [(HandJoint, HandJoint)] = [
        (.wrist, .thumbCMC), (.thumbCMC, .thumbMP), (.thumbMP, .thumbIP), (.thumbIP, .thumbTip),
        (.wrist, .indexMCP), (.indexMCP, .indexPIP), (.indexPIP, .indexDIP), (.indexDIP, .indexTip),
        (.middleMCP, .middlePIP), (.middlePIP, .middleDIP), (.middleDIP, .middleTip),
        (.ringMCP, .ringPIP), (.ringPIP, .ringDIP), (.ringDIP, .ringTip),
        (.wrist, .littleMCP), (.littleMCP, .littlePIP), (.littlePIP, .littleDIP), (.littleDIP, .littleTip),
        (.indexMCP, .middleMCP), (.middleMCP, .ringMCP), (.ringMCP, .littleMCP),
    ]
}
