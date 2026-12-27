// Finds and follows flat image markers.
//
// Detection matches features against each marker. Between detections, points
// are followed with optical flow, and the result is then aligned with the
// marker image itself: the marker is drawn as it should look under the current
// estimate and compared with the frame. Errors therefore do not add up from
// frame to frame, which is what made the C++ multi-marker outlines drift.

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
        public var detector = FeatureDetector()
        public init() {}
    }

    public let name = "Swift marker tracker (features + optical flow + marker alignment)"
    public let settings: Settings
    private var targets: [MarkerTarget] = []
    private var states: [MarkerState?]
    private var previous: ImagePyramid?
    private var framesUntilDetection = 0
    private var attempts = -1
    private let flow = OpticalFlow()
    private let matcher: MarkerMatcher

    public init(markers: [Marker], settings: Settings = Settings()) throws(MarkerTrackerError) {
        guard !markers.isEmpty else { throw MarkerTrackerError.noMarkers }
        self.settings = settings
        matcher = MarkerMatcher(minimumMatches: settings.minimumMatches, minimumInliers: settings.minimumInliers)
        states = [MarkerState?](repeating: nil, count: markers.count)
        // A marker is usually seen much smaller than its image, so the image is
        // described down to the smallest size that still holds a feature.
        var detector = settings.detector
        detector.levels = 16
        for marker in markers {
            let features = detector.detect(in: marker.image)
            let corners = FeatureDetector.fastCorners(marker.image, threshold: 8, border: 8)
            let points = FeatureDetector.spread(corners, quota: 120, width: marker.image.width, height: marker.image.height)
            guard features.count >= 40, points.count >= 16 else { throw MarkerTrackerError.tooFewFeatures(marker.name) }
            targets.append(MarkerTarget(name: marker.name, outline: Quad(imageWidth: marker.image.width, height: marker.image.height),
                                  features: features, pyramid: ImagePyramid(marker.image, levels: 5),
                                  points: points.map { Point2(Double($0.x), Double($0.y)) }))
        }
        for i in targets.indices {
            for j in targets.indices where j > i && Self.similar(targets[i].features, targets[j].features) {
                throw MarkerTrackerError.ambiguous(targets[i].name, targets[j].name)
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
        process(gray: frame.image.gray, sequence: frame.sequence)
    }

    public func process(gray: GrayImage, sequence: UInt64) -> [MarkerObservation] {
        let pyramid = ImagePyramid(gray, levels: 4)
        var next = [MarkerState?](repeating: nil, count: targets.count)

        if let previous, previous.levels[0].width == gray.width, previous.levels[0].height == gray.height {
            follow(from: previous, to: pyramid, into: &next)
        }
        var modes = next.map { $0 == nil ? MarkerObservation.Mode.lost : .tracked }

        let lost = next.indices.filter { next[$0] == nil }
        framesUntilDetection -= 1
        // A marker lost in this very frame is searched for at once.
        let justLost = lost.contains { states[$0] != nil }
        if !lost.isEmpty, framesUntilDetection <= 0 || justLost {
            framesUntilDetection = settings.recoveryInterval
            // Every second attempt in a row looks for small markers.
            attempts = justLost ? 0 : attempts + 1
            let features = attempts % 2 == 0 ? settings.detector.detect(in: gray) : settings.detector.detectSmall(in: gray)
            let found = parallelMap(lost.count) { [targets, matcher] in matcher.detect(targets[lost[$0]], features, gray) }
            for (i, state) in zip(lost, found) where state != nil {
                next[i] = state
                modes[i] = .detected
            }
        }

        states = next
        previous = pyramid
        return targets.indices.map { i in
            guard let state = next[i] else {
                return MarkerObservation(markerIndex: i, name: targets[i].name, frameSequence: sequence)
            }
            return MarkerObservation(markerIndex: i, name: targets[i].name, mode: modes[i], homography: state.homography,
                                     corners: targets[i].outline.map(state.homography.project), inliers: state.inliers,
                                     frameSequence: sequence)
        }
    }

    private func follow(from previous: ImagePyramid, to pyramid: ImagePyramid, into next: inout [MarkerState?]) {
        for i in targets.indices {
            guard let state = states[i] else { continue }
            let target = targets[i], gray = pyramid.levels[0]
            let points = matcher.visible(target, state.homography, gray, limit: 60, margin: 9)
            guard points.count >= settings.minimumMatches else { continue }
            let moved = flow.track(points.map(state.homography.project), from: previous, to: pyramid)
            var source: [Point2] = [], found: [Point2] = []
            for (point, position) in zip(points, moved) {
                if let position { source.append(point); found.append(position) }
            }
            guard source.count >= settings.minimumMatches,
                  let fit = Homography.fit(from: source, to: found, threshold: 2, maxIterations: 300),
                  fit.inliers.count >= max(settings.minimumMatches, source.count / 2),
                  matcher.usable(target.outline.map(fit.homography.project), gray) else { continue }
            next[i] = matcher.align(target, fit.homography, gray, passes: 1)
        }
    }
}
