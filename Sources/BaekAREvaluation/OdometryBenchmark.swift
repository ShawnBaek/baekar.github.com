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
    /// Metres per unit from the accelerometer, for the frames of `estimate` that had it.
    public var scales: [(timestamp: Double, estimate: ScaleEstimator.Estimate)] = []
    public var comparison: TrajectoryComparison { TrajectoryComparison(estimate: estimate, reference: reference, withScale: true, step: 30) }
    /// The path in metres as the accelerometer tells them, without fitting the
    /// scale to the truth. nil if it never told.
    public var metricComparison: TrajectoryComparison? {
        guard let scale = scales.last?.estimate.metresPerUnit else { return nil }
        let metres = estimate.map { TimedPose(timestamp: $0.timestamp, pose: Pose($0.pose.r, $0.pose.t * scale)) }
        return TrajectoryComparison(estimate: metres, reference: reference, withScale: false, step: 30)
    }

    public static func run(source: any FrameSource, camera: Intrinsics? = nil, frames limit: Int = .max, usesMotion: Bool = true) throws -> OdometryBenchmark {
        var result = OdometryBenchmark()
        var worlds: [Int: [TimedPose]] = [:], tracked = 0
        let odometry = VisualOdometry()
        var scale = ScaleEstimator(), scales: [(world: Int, timestamp: Double, estimate: ScaleEstimator.Estimate)] = []
        while result.frames < limit, let frame = try source.next() {
            guard let k = frame.intrinsics ?? camera else { throw TrajectoryError(description: "\(source.name) has no camera intrinsics, which odometry needs") }
            let gray = frame.image.gray, start = DispatchTime.now().uptimeNanoseconds
            let position = odometry.update(gray, camera: k, motion: usesMotion ? frame.motion : nil)
            result.latency.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            result.frames += 1
            for a in frame.accelerations { scale.add(acceleration: a.value, at: a.time) }
            scale.update(position.pose, at: frame.timestamp)
            if let s = scale.estimate { scales.append((position.world, frame.timestamp, s)) }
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
        if let best = worlds.first(where: { $0.value.first == result.estimate.first })?.key {
            result.scales = scales.filter { $0.world == best }.map { ($0.timestamp, $0.estimate) }
        }
        if let first = result.estimate.first?.timestamp, let last = result.estimate.last?.timestamp {
            let path = result.reference.filter { $0.timestamp >= first && $0.timestamp <= last }
            result.length = zip(path, path.dropFirst()).reduce(0) { $0 + ($1.1.pose.t - $1.0.pose.t).length }
        }
        return result
    }
}
