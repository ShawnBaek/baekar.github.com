import BaekARCore
import BaekARVision
import Foundation

/// Camera path from `VisualOdometry` against the true one.
public struct OdometryBenchmark: Sendable {
    public var frames = 0
    /// Frames before the camera's place was first known.
    public var startFrames = 0
    /// Times the camera was lost afterwards.
    public var losses = 0
    /// Of the frames after the start.
    public var trackedRate = 0.0
    public var latency: [Double] = []
    /// The world with the most frames.
    public var estimate: [TimedPose] = []
    public var reference: [TimedPose] = []
    /// Length of the true path during `estimate`, metres.
    public var length = 0.0
    public var comparison: TrajectoryComparison { TrajectoryComparison(estimate: estimate, reference: reference, withScale: true, step: 30) }

    public static func run(source: any FrameSource, camera: Intrinsics? = nil, frames limit: Int = .max, usesMotion: Bool = true) throws -> OdometryBenchmark {
        var result = OdometryBenchmark()
        var worlds: [Int: [TimedPose]] = [:], tracked = 0
        let odometry = VisualOdometry()
        while result.frames < limit, let frame = try source.next() {
            guard let k = frame.intrinsics ?? camera else { throw TrajectoryError(description: "\(source.name) has no camera intrinsics, which odometry needs") }
            let gray = frame.image.gray, start = DispatchTime.now().uptimeNanoseconds
            let position = odometry.update(gray, camera: k, motion: usesMotion ? frame.motion : nil)
            result.latency.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            result.frames += 1
            if let pose = position.pose {
                tracked += 1
                worlds[position.world, default: []].append(TimedPose(timestamp: frame.timestamp, pose: pose))
            } else if worlds.isEmpty {
                result.startFrames += 1
            }
            if position.state == .lost { result.losses += 1 }
            if let pose = frame.referencePose { result.reference.append(TimedPose(timestamp: frame.timestamp, pose: pose)) }
        }
        result.trackedRate = Double(tracked) / Double(max(1, result.frames - result.startFrames))
        result.estimate = worlds.sorted { $0.key < $1.key }.map(\.value).max { $0.count < $1.count } ?? []
        if let first = result.estimate.first?.timestamp, let last = result.estimate.last?.timestamp {
            let path = result.reference.filter { $0.timestamp >= first && $0.timestamp <= last }
            result.length = zip(path, path.dropFirst()).reduce(0) { $0 + ($1.1.pose.t - $1.0.pose.t).length }
        }
        return result
    }
}
