#if os(macOS)
import BaekAR
import Vision

/// Apple's on-device hand pose model.
struct VisionHandDetector {
    private static let joints: [(HandJoint, VNHumanHandPoseObservation.JointName)] = [
        (.wrist, .wrist),
        (.thumbCMC, .thumbCMC), (.thumbMP, .thumbMP), (.thumbIP, .thumbIP), (.thumbTip, .thumbTip),
        (.indexMCP, .indexMCP), (.indexPIP, .indexPIP), (.indexDIP, .indexDIP), (.indexTip, .indexTip),
        (.middleMCP, .middleMCP), (.middlePIP, .middlePIP), (.middleDIP, .middleDIP), (.middleTip, .middleTip),
        (.ringMCP, .ringMCP), (.ringPIP, .ringPIP), (.ringDIP, .ringDIP), (.ringTip, .ringTip),
        (.littleMCP, .littleMCP), (.littlePIP, .littlePIP), (.littleDIP, .littleDIP), (.littleTip, .littleTip),
    ]

    private let request: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 1
        return r
    }()

    /// Joints in pixels of a `width` x `height` image of the same view.
    func detect(_ buffer: CVPixelBuffer, width: Int, height: Int) -> HandLandmarks? {
        try? VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up).perform([request])
        guard let points = try? request.results?.first?.recognizedPoints(.all) else { return nil }
        var joints: [HandJoint: HandLandmarks.Joint] = [:]
        for (joint, name) in Self.joints {
            // Vision puts the origin at the bottom left.
            guard let p = points[name], p.confidence > 0 else { continue }
            joints[joint] = .init(position: Point2(p.location.x * Double(width) - 0.5, (1 - p.location.y) * Double(height) - 0.5),
                                  confidence: Double(p.confidence))
        }
        return joints.isEmpty ? nil : HandLandmarks(joints: joints)
    }
}
#endif
