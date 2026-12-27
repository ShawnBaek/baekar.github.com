import BaekARCore
import BaekARVision
import Foundation

public struct MarkerBenchmark: Sendable {
    public struct Options: Sendable {
        public var frames = 300
        /// Not scored: the tracker finds the markers first.
        public var warmupFrames = 30
        /// Whether the tracker may use the frames' orientation.
        public var usesMotion = true
        public init(frames: Int = 300, warmupFrames: Int = 30, usesMotion: Bool = true) {
            self.usesMotion = usesMotion
            self.frames = frames
            self.warmupFrames = warmupFrames
        }
    }

    public struct Sample: Sendable {
        public var frame: UInt64
        public var marker: Int
        public var mode: MarkerObservation.Mode
        /// Mean corner distance to the truth in pixels; nil when not found.
        public var error: Double?
    }

    public var tracker = ""
    public var options = Options()
    public var markerNames: [String] = []
    public var scoredFrames = 0
    public var samples: [Sample] = []
    public var latency: [Double] = []
    /// Camera path from the first marker (marker heights, so compare it with
    /// Sim(3) alignment) and the true path.
    public var estimate: [TimedPose] = []
    public var reference: [TimedPose] = []

    /// Of markers that were seen, not only placed by motion sensors.
    public var cornerError: ErrorStats { ErrorStats(samples.filter { $0.mode != .predicted }.compactMap(\.error)) }
    public var predictedError: ErrorStats { ErrorStats(samples.filter { $0.mode == .predicted }.compactMap(\.error)) }
    public var seenRate: Double {
        samples.isEmpty ? 0 : Double(samples.filter { $0.mode == .detected || $0.mode == .tracked }.count) / Double(samples.count)
    }
    public var foundRate: Double { samples.isEmpty ? 0 : Double(samples.filter { $0.error != nil }.count) / Double(samples.count) }
    public func samples(marker: Int) -> [Sample] { samples.filter { $0.marker == marker } }

    /// Feeds every frame of `source` to `tracker` and scores its outlines.
    public static func run(source: FrameSource, tracker: MarkerTracking, markers: [(name: String, width: Int, height: Int)],
                           options: Options = Options()) throws -> MarkerBenchmark {
        var result = MarkerBenchmark()
        result.tracker = tracker.name
        result.options = options
        result.markerNames = markers.map(\.name)
        let aspect = markers.first.map { Double($0.width) / Double($0.height) } ?? 1
        let target = [Point2(-aspect / 2, -0.5), Point2(aspect / 2, -0.5), Point2(aspect / 2, 0.5), Point2(-aspect / 2, 0.5)]
        var lastPose: Pose?
        for index in 0..<(options.warmupFrames + options.frames) {
            guard var frame = try source.next() else { break }
            if !options.usesMotion { frame.motion = nil }
            let start = DispatchTime.now().uptimeNanoseconds
            let observations = tracker.process(frame)
            let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6

            var pose: Pose?
            if let first = observations.first, first.found, let k = frame.intrinsics {
                pose = PlanarPoseEstimator.solve(target: target, image: first.corners.points, intrinsics: k, previous: lastPose)?.pose
            }
            lastPose = pose
            guard index >= options.warmupFrames else { continue }
            result.scoredFrames += 1
            result.latency.append(milliseconds)
            if let r = frame.referencePose { result.reference.append(TimedPose(timestamp: frame.timestamp, pose: r)) }
            if let pose { result.estimate.append(TimedPose(timestamp: frame.timestamp, pose: pose.inverse)) }
            for o in observations where o.markerIndex < frame.referenceMarkers.count {
                result.samples.append(Sample(frame: frame.sequence, marker: o.markerIndex, mode: o.mode,
                                             error: o.found ? o.corners.meanDistance(to: frame.referenceMarkers[o.markerIndex]) : nil))
            }
        }
        return result
    }
}
