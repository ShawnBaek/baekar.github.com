// Finds and follows flat image markers.
//
// Detection matches features against each marker. Between detections, points
// are followed with optical flow, and the result is then aligned with the
// marker image itself: the marker is drawn as it should look under the current
// estimate and compared with the frame. Errors therefore do not add up from
// frame to frame, which is what made the C++ multi-marker outlines drift.
//
// With the camera's orientation from motion sensors, the search starts where
// the turn of the camera has moved the marker, and a marker that is covered or
// blurred for a moment keeps its place.

import BaekARCore

public enum MarkerTrackerError: Error, Equatable, CustomStringConvertible {
    case noMarkers
    case tooFewFeatures(String)
    case ambiguous(String, String)

    public var description: String {
        switch self {
        case .noMarkers: return "no marker images were given; pass at least one"
        case .tooFewFeatures(let name): return "\(name) has too little texture to track; use a sharp picture with many corners, at least 200 pixels on each side"
        case .ambiguous(let a, let b): return "\(a) and \(b) look too similar to tell apart; choose distinct images"
        }
    }
}

public final class MarkerTracker: MarkerTracking {
    public struct Marker: Sendable {
        public var name: String
        public var image: GrayImage
        public init(name: String, image: GrayImage) {
            self.name = name
            self.image = image
        }
    }

    public struct Settings: Sendable {
        public var minimumMatches = 8
        public var minimumInliers = 10
        /// While a marker is lost, frames between detection attempts.
        public var recoveryInterval = 3
        /// Frames for which motion sensors may place a marker that is not seen.
        public var maximumPredictedFrames = 15
        /// With motion sensors, a marker of which less than this part is in view
        /// keeps its expected shape and is only moved.
        public var minimumCoverage = 0.4
        public var featureDetector = FeatureDetector()
        public init() {}
    }

    public let name = "Swift marker tracker (features + optical flow + marker alignment)"
    public let settings: Settings
    private var references: [ReferenceMarker] = []
    private var states: [TrackState?]
    private var previous: ImagePyramid?
    private var previousOrientation: Mat3?
    private var framesUntilDetection = 0
    private var attempts = -1
    private let flow = OpticalFlow()
    private let markerDetector: MarkerDetector

    public init(markers: [Marker], settings: Settings = Settings()) throws(MarkerTrackerError) {
        guard !markers.isEmpty else { throw MarkerTrackerError.noMarkers }
        self.settings = settings
        markerDetector = MarkerDetector(minimumMatches: settings.minimumMatches, minimumInliers: settings.minimumInliers)
        states = [TrackState?](repeating: nil, count: markers.count)
        // A marker is usually seen much smaller than its image, so the image is
        // described down to the smallest size that still holds a feature.
        var detector = settings.featureDetector
        detector.levels = 16
        for marker in markers {
            let features = detector.detect(in: marker.image)
            let corners = FeatureDetector.fastCorners(marker.image, threshold: 8, border: 8)
            let points = FeatureDetector.spread(corners, quota: 120, width: marker.image.width, height: marker.image.height)
            guard features.count >= 40, points.count >= 16 else { throw MarkerTrackerError.tooFewFeatures(marker.name) }
            references.append(ReferenceMarker(name: marker.name, outline: Quad(imageWidth: marker.image.width, height: marker.image.height),
                                  features: features, pyramid: ImagePyramid(marker.image, levels: 5),
                                  points: points.map { Point2(Double($0.x), Double($0.y)) }))
        }
        for i in references.indices {
            for j in references.indices where j > i && Self.similar(references[i].features, references[j].features) {
                throw MarkerTrackerError.ambiguous(references[i].name, references[j].name)
            }
        }
    }

    private static func similar(_ a: Features, _ b: Features) -> Bool {
        let matches = matchFeatures(a, b)
        guard matches.count >= 12,
              let fit = Homography.fit(from: matches.map { a.points[$0.query] }, to: matches.map { b.points[$0.train] }, threshold: 3)
        else { return false }
        return fit.inliers.count >= 10 && Double(fit.inliers.count) >= 0.6 * Double(matches.count)
    }

    public func process(_ frame: Frame) -> [MarkerObservation] {
        process(gray: frame.image.gray, sequence: frame.sequence, camera: frame.intrinsics, motion: frame.motion)
    }

    /// - Parameters:
    ///   - camera: needed to use `motion`.
    ///   - motion: from `OrientationHistory`. It places markers after fast
    ///     turns and lets them be recognized through motion blur.
    public func process(gray: GrayImage, sequence: UInt64, camera: Intrinsics? = nil, motion: CameraMotion? = nil) -> [MarkerObservation] {
        var warp: Mat3?
        if let camera, let motion, let previousOrientation { warp = camera.warp(from: previousOrientation, to: motion.orientation) }
        previousOrientation = motion?.orientation
        let blur = camera.flatMap { c in motion.map { c.blur($0.turnDuringExposure) } } ?? []
        let pyramid = ImagePyramid(gray, levels: 4)
        var next = [TrackState?](repeating: nil, count: references.count)

        if let previous, previous.levels[0].width == gray.width, previous.levels[0].height == gray.height {
            follow(from: previous, to: pyramid, warp: warp, blur: blur, into: &next)
        }
        var modes = next.map { $0.map { $0.unseen == 0 ? MarkerObservation.Mode.tracked : .predicted } ?? .lost }

        let lost = next.indices.filter { modes[$0] != .tracked }
        framesUntilDetection -= 1
        // A marker lost in this very frame is searched for at once.
        let justLost = lost.contains { states[$0]?.unseen == 0 }
        if !lost.isEmpty, framesUntilDetection <= 0 || justLost {
            framesUntilDetection = settings.recoveryInterval
            // Every second attempt in a row looks for small markers.
            attempts = justLost ? 0 : attempts + 1
            let features = attempts % 2 == 0 ? settings.featureDetector.detect(in: gray) : settings.featureDetector.detectSmall(in: gray)
            let found = parallelMap(lost.count) { [references, markerDetector] in markerDetector.detect(references[lost[$0]], features, gray, blur: blur) }
            for (i, state) in zip(lost, found) where state != nil {
                next[i] = state
                modes[i] = .detected
            }
        }

        states = next
        previous = pyramid
        return references.indices.map { i in
            guard let state = next[i] else {
                return MarkerObservation(markerIndex: i, name: references[i].name, frameSequence: sequence)
            }
            return MarkerObservation(markerIndex: i, name: references[i].name, mode: modes[i], homography: state.homography,
                                     corners: references[i].outline.map(state.homography.project), inliers: state.inliers,
                                     frameSequence: sequence)
        }
    }

    private func follow(from previous: ImagePyramid, to pyramid: ImagePyramid, warp: Mat3?, blur: [Mat3], into next: inout [TrackState?]) {
        for i in references.indices {
            guard let state = states[i] else { continue }
            let gray = pyramid.levels[0]
            if state.unseen == 0, let seen = follow(references[i], state, from: previous, to: pyramid, warp: warp, blur: blur) {
                next[i] = steadied(seen, expected: warp.map { $0 * state.homography })
            } else if let warp {
                // Look where the sensors say the marker is, else keep it there.
                let expected = warp * state.homography
                guard markerDetector.isPlausible(references[i].outline.map(expected.project), gray) else { continue }
                if let seen = markerDetector.align(references[i], expected, gray, blur: blur, passes: 3, levels: 3) {
                    next[i] = steadied(seen, expected: expected)
                } else if state.unseen < settings.maximumPredictedFrames {
                    next[i] = TrackState(homography: expected, inliers: 0, unseen: state.unseen + 1)
                }
            }
        }
    }

    /// A narrow strip at the edge of the frame says where a marker is, but not
    /// where its far corners are. Those are better known from the last frame.
    private func steadied(_ seen: TrackState, expected: Mat3?) -> TrackState {
        guard let expected, seen.coverage < settings.minimumCoverage else { return seen }
        let shift = seen.homography.project(seen.center) - expected.project(seen.center)
        var out = seen
        out.homography = Mat3(rows: Vec3(1, 0, shift.x), Vec3(0, 1, shift.y), Vec3(0, 0, 1)) * expected
        return out
    }

    private func follow(_ reference: ReferenceMarker, _ state: TrackState, from previous: ImagePyramid, to pyramid: ImagePyramid,
                        warp: Mat3?, blur: [Mat3]) -> TrackState? {
        let gray = pyramid.levels[0]
        let points = markerDetector.visible(reference, state.homography, gray, limit: 60, margin: 9)
        guard points.count >= settings.minimumMatches else { return nil }
        let positions = points.map(state.homography.project)
        let moved = flow.track(positions, from: previous, to: pyramid, guesses: warp.map { positions.map($0.project) })
        var source: [Point2] = [], found: [Point2] = []
        for (point, position) in zip(points, moved) {
            if let position { source.append(point); found.append(position) }
        }
        guard source.count >= settings.minimumMatches,
              let fit = Homography.fit(from: source, to: found, threshold: 2, maxIterations: 300),
              fit.inliers.count >= max(settings.minimumMatches, source.count / 2),
              markerDetector.isPlausible(reference.outline.map(fit.homography.project), gray) else { return nil }
        return markerDetector.align(reference, fit.homography, gray, blur: blur, passes: 1)
    }
}
