import BaekARCore
import BaekARVision
import Foundation

/// `SpatialMemory` on one recording, against the true camera path.
public struct MemoryBenchmark: Sendable {
    public var frames = 0
    public var trackedFrames = 0
    /// Frames before the camera's place in the map was first known.
    public var framesToFirstPose = 0
    public var recognitions = 0
    public var corrections = 0
    public var latency: [Double] = []
    /// As reported while running, in map units.
    public var live: [TimedPose] = []
    /// The keyframes learned in this run, as the finished map has them.
    public var learned: [TimedPose] = []
    public var reference: [TimedPose] = []

    /// The learned path, after fitting the unknown scale and place.
    public var mapComparison: TrajectoryComparison { TrajectoryComparison(estimate: learned, reference: reference, withScale: true, step: 10) }

    /// Distances in metres between reported and true places when the map lies in
    /// the world as `alignment` says, for example from the run that made the map.
    public func errors(alignment: Alignment) -> ErrorStats {
        let truth = Dictionary(reference.map { ($0.timestamp, $0.pose) }) { a, _ in a }
        return ErrorStats(live.compactMap { p in truth[p.timestamp].map { (alignment.apply(p.pose.t) - $0.t).length } })
    }

    public static func run(source: any FrameSource, memory: SpatialMemory, frames limit: Int = .max, usesMotion: Bool = true) throws -> MemoryBenchmark {
        var result = MemoryBenchmark(), times: [Double] = []
        let known = memory.map.cameraPoses.count
        while result.frames < limit, let frame = try source.next() {
            guard let k = frame.intrinsics else { throw TrajectoryError(description: "\(source.name) has no camera intrinsics, which a map needs") }
            let gray = frame.image.gray, start = DispatchTime.now().uptimeNanoseconds
            let place = memory.update(gray, camera: k, motion: usesMotion ? frame.motion : nil, time: frame.timestamp,
                                      accelerations: usesMotion ? frame.accelerations : [])
            result.latency.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            result.frames += 1
            if let pose = place.pose {
                result.trackedFrames += 1
                result.live.append(TimedPose(timestamp: frame.timestamp, pose: pose))
            } else if result.trackedFrames == 0 {
                result.framesToFirstPose += 1
            }
            if place.isRecognized { result.recognitions += 1 }
            if place.isCorrected { result.corrections += 1 }
            // Keyframes that were learned while searching get the time they joined.
            while times.count + known < memory.map.cameraPoses.count { times.append(frame.timestamp) }
            if let pose = frame.referencePose { result.reference.append(TimedPose(timestamp: frame.timestamp, pose: pose)) }
        }
        result.learned = zip(times, memory.map.cameraPoses.dropFirst(known)).map { TimedPose(timestamp: $0, pose: $1) }
        return result
    }
}
