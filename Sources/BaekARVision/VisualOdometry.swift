// Camera motion without a marker. Corners are followed from frame to frame;
// their positions in space and the camera's path are worked out together from
// a few recent keyframes. Built from the ideas of PTAM (Klein and Murray 2007)
// and VINS-Mono's visual part (Qin et al. 2018), written from the papers.
//
// It remembers only what is still in view. Recognizing a place again is the
// next milestone (docs/roadmap.md, M3).

import BaekARCore

/// Follows a moving camera through an unknown place.
///
///     let odometry = VisualOdometry()
///     let position = odometry.update(gray, camera: intrinsics, motion: motion)
///     if let pose = position.pose { ... }   // world_from_camera
///
/// Move the camera sideways a little to start: turning on the spot shows no
/// depth. The world begins at the first camera position, with its axes. One
/// camera cannot tell sizes, so 1 unit is the typical distance of the scene
/// at the start.
public final class VisualOdometry {
    public struct Settings: Sendable {
        /// Corners followed at the same time.
        public var maxPoints = 220
        /// Recent keyframes that are improved with every new one.
        public var window = 7
        /// Movement in pixels that makes a new keyframe worthwhile.
        public var keyframeParallax = 18.0
        /// Movement in pixels needed to start.
        public var startParallax = 24.0
        /// With fewer known points in view, the camera counts as lost.
        public var minimumPoints = 12
        public init() {}
    }

    public enum State: Sendable {
        /// Waiting for enough sideways movement.
        case starting
        case tracking
        /// The view changed too much. The next frame starts a new world.
        case lost
    }

    public struct Position: Sendable {
        public var state: State
        /// world_from_camera; nil unless tracking.
        public var pose: Pose?
        /// Counts the worlds. Poses with different numbers are unrelated.
        public var world: Int
        /// Known points seen in this frame: where in the image, and where in
        /// the world.
        public var points: [(image: Point2, world: Vec3)]
    }

    /// What `SpatialMemory` copies after every keyframe.
    struct KnownPoint {
        /// The same for as long as the corner is followed; never used twice.
        var id: Int
        var position: Vec3
        /// nil when it is no longer in view.
        var pixel: Point2?
        var firstKeyframe: Int
    }

    private struct Track {
        var id: Int
        var pixel: Point2
        var isFollowed = true
        var position: Vec3?
        /// Keyframe number and direction (normalized image coordinates).
        var observations: [(keyframe: Int, ray: Point2)] = []
    }

    private struct Keyframe {
        var number: Int
        var view: CameraView
        /// From the motion sensors.
        var orientation: Mat3?
    }

    private let settings: Settings
    private let flow = OpticalFlow(radius: 7, iterations: 12, maxResidual: 20)
    private var tracks: [Track] = []
    private var keyframes: [Keyframe] = []
    private var nextKeyframe = 0, nextTrack = 0
    /// The last update ended with a new keyframe.
    private(set) var hasNewKeyframe = false
    private var isTracking = false
    private var world = 0
    private var previous: ImagePyramid?
    private var previousOrientation: Mat3?
    private var view = CameraView()
    /// Movement of the last frame, in camera axes.
    private var velocity = CameraView()
    private var pointsAtKeyframe = 0

    public init(settings: Settings = Settings()) { self.settings = settings }

    /// - Parameters:
    ///   - camera: intrinsics of `gray`. Unlike for markers, they must be right.
    ///   - motion: from `OrientationHistory`; helps through fast turns and at the start.
    public func update(_ gray: GrayImage, camera: Intrinsics, motion: CameraMotion? = nil) -> Position {
        hasNewKeyframe = false
        let pyramid = ImagePyramid(gray, levels: 4)
        let pixel = 2 / (camera.fx + camera.fy)  // in normalized coordinates
        if let previous, previous.levels[0].width != gray.width || previous.levels[0].height != gray.height { reset() }
        defer {
            previous = pyramid
            previousOrientation = motion?.orientation
        }
        guard let previous, !keyframes.isEmpty else {
            start(pyramid, camera, motion)
            return position(.starting)
        }

        let predicted = predict(motion)
        follow(from: previous, to: pyramid, camera, predicted, motion)

        guard isTracking else {
            initialize(pyramid, camera, motion, pixel)
            return position(isTracking ? .tracking : .starting)
        }
        guard locate(predicted, camera, pixel) else {
            reset()
            world += 1
            return position(.lost)
        }
        if needsKeyframe(camera) { addKeyframe(pyramid, camera, motion, pixel) }
        return position(.tracking)
    }

    /// Forgets everything; the next frame starts a new world.
    public func reset() {
        tracks = []
        keyframes = []
        previous = nil
        previousOrientation = nil
        isTracking = false
        view = CameraView()
        velocity = CameraView()
    }

    private func position(_ state: State) -> Position {
        guard state == .tracking else { return Position(state: state, pose: nil, world: world, points: []) }
        return Position(state: state, pose: view.pose, world: world,
                        points: tracks.compactMap { t in t.isFollowed ? t.position.map { (t.pixel, $0) } : nil })
    }

    // MARK: Following corners

    /// Where the camera probably is now: it goes on as before, turned as the
    /// sensors say.
    private func predict(_ motion: CameraMotion?) -> CameraView {
        var step = velocity
        if let now = motion?.orientation, let before = previousOrientation { step.r = now.transpose * before }
        return CameraView(r: step.r * view.r, t: step.r * view.t + step.t)
    }

    private func follow(from previous: ImagePyramid, to pyramid: ImagePyramid, _ camera: Intrinsics,
                        _ predicted: CameraView, _ motion: CameraMotion?) {
        let followed = tracks.indices.filter { tracks[$0].isFollowed }
        let from = followed.map { tracks[$0].pixel }
        var warp: Mat3?
        if let motion, let previousOrientation { warp = camera.warp(from: previousOrientation, to: motion.orientation) }
        let guesses = followed.map { i -> Point2 in
            if isTracking, let p = tracks[i].position {
                let c = predicted.apply(p)
                if c.z > 1e-6 {
                    let q = camera.project(c)
                    if q.distance(to: tracks[i].pixel) < Double(camera.width) / 4 { return q }
                }
            }
            return warp.map { $0.project(tracks[i].pixel) } ?? tracks[i].pixel
        }
        let found = flow.track(from, from: previous, to: pyramid, guesses: guesses)
        // Following a point back must lead to where it came from.
        let back = flow.track(found.map { $0 ?? Point2(-1, -1) }, from: pyramid, to: previous, guesses: from)
        for (k, i) in followed.enumerated() {
            if let p = found[k], let b = back[k], b.distance(to: from[k]) < 0.7 {
                tracks[i].pixel = p
            } else {
                tracks[i].isFollowed = false
            }
        }
    }

    /// Fills the gaps between the followed corners with new ones.
    private func addCorners(_ image: GrayImage, _ camera: Intrinsics, _ number: Int) {
        var count = tracks.count { $0.isFollowed }
        guard count < settings.maxPoints else { return }
        let cell = 12, columns = image.width / cell + 3
        var taken = [Bool](repeating: false, count: columns * (image.height / cell + 3))
        for t in tracks where t.isFollowed {
            let x = Int(t.pixel.x) / cell + 1, y = Int(t.pixel.y) / cell + 1
            for v in (y - 1)...(y + 1) { for u in (x - 1)...(x + 1) { taken[v * columns + u] = true } }
        }
        let corners = FeatureDetector.fastCorners(image, threshold: 12, border: 12)
            .filter { !taken[($0.y / cell + 1) * columns + $0.x / cell + 1] }
        // Spread keeps the strongest of each region; neighbours would be followed twice.
        for c in FeatureDetector.spread(corners, quota: 2 * settings.maxPoints, width: image.width, height: image.height) {
            let x = c.x / cell + 1, y = c.y / cell + 1
            guard !taken[y * columns + x] else { continue }
            for v in (y - 1)...(y + 1) { for u in (x - 1)...(x + 1) { taken[v * columns + u] = true } }
            let p = Point2(Double(c.x) + c.dx, Double(c.y) + c.dy)
            tracks.append(Track(id: nextTrack, pixel: p, observations: [(number, camera.normalized(p))]))
            nextTrack += 1
            count += 1
            if count >= settings.maxPoints { break }
        }
    }

    // MARK: Start

    private func start(_ pyramid: ImagePyramid, _ camera: Intrinsics, _ motion: CameraMotion?) {
        tracks = []
        keyframes = [Keyframe(number: nextKeyframe, view: CameraView(), orientation: motion?.orientation)]
        addCorners(pyramid.levels[0], camera, nextKeyframe)
        nextKeyframe += 1
    }

    /// Looks for a movement that explains how the corners moved since the first
    /// picture. Pictures on the way decide when there are several.
    private func initialize(_ pyramid: ImagePyramid, _ camera: Intrinsics, _ motion: CameraMotion?, _ pixel: Double) {
        let first = keyframes[0], seen = tracks.filter { $0.isFollowed }
        guard seen.count >= 60 else { return start(pyramid, camera, motion) }
        let a = seen.map { $0.observations[0].ray }, b = seen.map { camera.normalized($0.pixel) }
        var rotation: Mat3?
        if let now = motion?.orientation, let before = first.orientation { rotation = now.transpose * before }

        let sinceLast = median(zip(seen, b).map { $0.observations.last!.ray.distance(to: $1) })
        let since = median(zip(a, b).map { (rotation?.project($0) ?? $0).distance(to: $1) })
        guard since > settings.startParallax * pixel, keyframes.count >= 2 else {
            if sinceLast > settings.startParallax / 3 * pixel {
                keyframes.append(Keyframe(number: nextKeyframe, view: CameraView(), orientation: motion?.orientation))
                for i in tracks.indices where tracks[i].isFollowed { tracks[i].observations.append((nextKeyframe, camera.normalized(tracks[i].pixel))) }
                nextKeyframe += 1
            }
            return
        }
        // Checking against one picture in the middle is enough, and quick.
        let middle = keyframes.count / 2
        var guesses: [(views: [CameraView], points: [(index: Int, position: Vec3)], error: Double)] = []
        for s in RelativePoseEstimator.solve(a, b, rotation: rotation, threshold: 1.5 * pixel) where s.inliers.count * 10 >= seen.count * 7 {
            // Turning alone shows no depth.
            guard median(s.inliers.map { s.motion.r.project(a[$0]).distance(to: b[$0]) }) > settings.startParallax / 2 * pixel else { continue }
            let points = s.inliers.compactMap { k in
                triangulate([(CameraView(), a[k]), (s.motion, b[k])], minimumAngle: 0.01).map { (index: k, position: $0) }
            }
            guard points.count >= 40 else { continue }
            let rays = points.map { p in seen[p.index].observations.first { $0.keyframe == keyframes[middle].number }!.ray }
            let halfway = CameraView(r: Mat3(rotationVector: s.motion.r.rotationVector * 0.5), t: s.motion.t * 0.5)
            guard let view = BundleAdjuster.pose(halfway, points.map { $0.position }, rays, huberWidth: pixel, iterations: 20) else { continue }
            var adjuster = BundleAdjuster(views: [CameraView(), view, s.motion], firstFree: 1, points: points.map { $0.position },
                                          observations: points.indices.flatMap { k in
                                              [BundleAdjuster.Observation(point: k, view: 0, ray: a[points[k].index]), .init(point: k, view: 1, ray: rays[k]),
                                               .init(point: k, view: 2, ray: b[points[k].index])]
                                          }, huberWidth: pixel)
            adjuster.run(iterations: 15)
            guard zip(points, adjuster.points).allSatisfy({ $1.length.isFinite }) else { continue }
            guesses.append((adjuster.views, points.indices.map { (points[$0].index, adjuster.points[$0]) },
                            (adjuster.meanCost).squareRoot()))
        }
        guesses.sort { $0.error < $1.error }
        // Still undecided: more movement will tell.
        guard let best = guesses.first, best.error < 1.5 * pixel, guesses.count == 1 || guesses[1].error > 1.3 * best.error else { return }

        // Scaled so that the typical point is 1 away.
        let depths = best.points.map { $0.position.z }
        guard median(depths) > 0 else { return }
        let scale = 1 / median(depths)
        keyframes = [first, keyframes[middle]]
        keyframes[1].view = CameraView(r: best.views[1].r, t: best.views[1].t * scale)
        view = CameraView(r: best.views[2].r, t: best.views[2].t * scale)
        tracks = seen
        for i in tracks.indices { tracks[i].observations.removeAll { $0.keyframe != first.number && $0.keyframe != keyframes[1].number } }
        for (k, p) in best.points where p.z > 0 { tracks[k].position = p * scale }
        isTracking = true
        velocity = CameraView()
        addKeyframe(pyramid, camera, motion, pixel)
    }

    // MARK: Tracking

    /// The camera's place from the known points; false when there are too few.
    private func locate(_ predicted: CameraView, _ camera: Intrinsics, _ pixel: Double) -> Bool {
        let known = tracks.indices.filter { tracks[$0].isFollowed && tracks[$0].position != nil }
        guard known.count >= settings.minimumPoints else { return false }
        let points = known.map { tracks[$0].position! }, rays = known.map { camera.normalized(tracks[$0].pixel) }
        guard let rough = BundleAdjuster.pose(predicted, points, rays, huberWidth: 1.5 * pixel) else { return false }
        func error(_ v: CameraView, _ k: Int) -> Double {
            let p = v.apply(points[k])
            return p.z > 1e-9 ? Point2(p.x / p.z, p.y / p.z).distance(to: rays[k]) : .infinity
        }
        let good = known.indices.filter { error(rough, $0) < 3 * pixel }
        guard good.count >= settings.minimumPoints, good.count * 3 >= known.count,
              let exact = BundleAdjuster.pose(rough, good.map { points[$0] }, good.map { rays[$0] }, huberWidth: pixel) else { return false }
        for k in known.indices where error(exact, k) >= 3 * pixel { tracks[known[k]].isFollowed = false }

        let r = exact.r * view.r.transpose
        velocity = CameraView(r: r, t: exact.t - r * view.t)
        view = exact
        return true
    }

    private func needsKeyframe(_ camera: Intrinsics) -> Bool {
        guard let last = keyframes.last else { return true }
        let followed = tracks.filter { $0.isFollowed }
        let known = followed.count { $0.position != nil }
        if known * 10 < pointsAtKeyframe * 7 || followed.count * 2 < settings.maxPoints { return true }
        // Movement that is not explained by turning.
        let turn = view.r * last.view.r.transpose
        let moved = followed.compactMap { t -> Double? in
            guard let o = t.observations.last, o.keyframe == last.number else { return nil }
            return turn.project(o.ray).distance(to: camera.normalized(t.pixel)) * camera.fx
        }
        return moved.count < 20 || median(moved) > settings.keyframeParallax
    }

    private func addKeyframe(_ pyramid: ImagePyramid, _ camera: Intrinsics, _ motion: CameraMotion?, _ pixel: Double) {
        let number = nextKeyframe
        nextKeyframe += 1
        keyframes.append(Keyframe(number: number, view: view, orientation: motion?.orientation))
        for i in tracks.indices where tracks[i].isFollowed { tracks[i].observations.append((number, camera.normalized(tracks[i].pixel))) }

        placeNewPoints(pixel)
        adjust(pixel)
        view = keyframes[keyframes.count - 1].view
        dropOutliers(pixel)

        addCorners(pyramid.levels[0], camera, number)
        forget()
        pointsAtKeyframe = tracks.count { $0.isFollowed && $0.position != nil }
        hasNewKeyframe = true
    }

    /// The camera in the last frame, and the keyframes that may still change.
    var currentView: CameraView { view }
    var recentKeyframes: [(number: Int, view: CameraView)] { keyframes.map { ($0.number, $0.view) } }
    var knownPoints: [KnownPoint] {
        tracks.compactMap { t in
            t.position.map { KnownPoint(id: t.id, position: $0, pixel: t.isFollowed ? t.pixel : nil, firstKeyframe: t.observations.first?.keyframe ?? 0) }
        }
    }

    private func view(_ number: Int) -> CameraView? {
        // Numbers grow along the array.
        var low = 0, high = keyframes.count
        while low < high {
            let middle = (low + high) / 2
            if keyframes[middle].number < number { low = middle + 1 } else { high = middle }
        }
        return low < keyframes.count && keyframes[low].number == number ? keyframes[low].view : nil
    }

    private func placeNewPoints(_ pixel: Double) {
        // About one degree: with less, the distance is mostly noise. In a turn,
        // when the known points leave the view, a rough distance beats none.
        let known = tracks.count { $0.isFollowed && $0.position != nil }
        let minimumAngle = known * 8 < settings.maxPoints ? 0.01 : 0.02
        for i in tracks.indices where tracks[i].isFollowed && tracks[i].position == nil && tracks[i].observations.count >= 2 {
            let rays = tracks[i].observations.compactMap { o in view(o.keyframe).map { (view: $0, ray: o.ray) } }
            guard let p = triangulate(rays, minimumAngle: minimumAngle) else { continue }
            if error(p, tracks[i]) < 2 * pixel { tracks[i].position = p } else { tracks[i].isFollowed = false }
        }
    }

    /// Mean distance between where a point was seen and where it should be.
    private func error(_ p: Vec3, _ track: Track) -> Double {
        var sum = 0.0, count = 0.0
        for o in track.observations {
            guard let v = view(o.keyframe) else { continue }
            let c = v.apply(p)
            guard c.z > 1e-9 else { return .infinity }
            sum += Point2(c.x / c.z, c.y / c.z).distance(to: o.ray)
            count += 1
        }
        return count > 0 ? sum / count : 0
    }

    /// Improves the newest keyframes and all points they see. Older keyframes
    /// that saw the same points hold the rest in place.
    private func adjust(_ pixel: Double) {
        let firstFree = max(1, keyframes.count - settings.window), oldestFree = keyframes[firstFree].number
        let used = tracks.indices.filter { i in
            tracks[i].position != nil && tracks[i].observations.count >= 2 && tracks[i].observations.last!.keyframe >= oldestFree
        }
        var observations: [BundleAdjuster.Observation] = []
        for (k, i) in used.enumerated() {
            for o in tracks[i].observations {
                if let v = keyframes.firstIndex(where: { $0.number == o.keyframe }) {
                    observations.append(.init(point: k, view: v, ray: o.ray))
                }
            }
        }
        var adjuster = BundleAdjuster(views: keyframes.map { $0.view }, firstFree: firstFree, points: used.map { tracks[$0].position! },
                                      observations: observations, huberWidth: pixel)
        adjuster.run(iterations: 6)
        for v in firstFree..<keyframes.count { keyframes[v].view = adjuster.views[v] }
        for (k, i) in used.enumerated() { tracks[i].position = adjuster.points[k] }
    }

    private func dropOutliers(_ pixel: Double) {
        for i in tracks.indices {
            if let p = tracks[i].position, error(p, tracks[i]) > 2 * pixel {
                tracks[i].position = nil
                tracks[i].isFollowed = false
            }
        }
    }

    /// Drops points that left the window, and keyframes that no point needs.
    private func forget() {
        let oldest = keyframes[max(0, keyframes.count - settings.window)].number
        tracks.removeAll { t in !t.isFollowed && (t.position == nil || (t.observations.last?.keyframe ?? -1) < oldest) }
        let needed = Set(tracks.flatMap { $0.observations.map { $0.keyframe } })
        keyframes.removeAll { $0.number < oldest && !needed.contains($0.number) }
    }

    private func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.sorted()[values.count / 2]
    }
}
