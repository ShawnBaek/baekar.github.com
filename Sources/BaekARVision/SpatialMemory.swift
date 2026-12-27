// Remembers places. `VisualOdometry` says how the camera moves; this keeps what it
// saw, recognizes it again, and corrects the map when a loop closes.

import BaekARCore

/// Finds the camera in a place it has seen before, now or on another day.
///
///     let memory = SpatialMemory()                       // or SpatialMemory(map: saved)
///     let place = memory.update(gray, camera: intrinsics, motion: motion)
///     if let pose = place.pose { ... }                   // map_from_camera
///     memory.setAnchor("recipe", at: pose)
///     let bytes = memory.map.encoded()                   // save; SpatialMap(encoded:) reads
///
/// Use an instance from one thread at a time.
public final class SpatialMemory {
    public struct Settings: Sendable {
        public var odometry = VisualOdometry.Settings()
        /// Points that must agree before a place counts as recognized.
        public var minimumMatches = 25
        /// Learn new places. When false the map stays as it is.
        public var isLearning = true
        public init() {}
    }

    public enum State: Sendable {
        /// The map is empty and the camera has not moved sideways enough yet.
        case starting
        /// There is a map, but this place has not been recognized yet.
        case searching
        /// The camera's place in the map is known.
        case tracking
    }

    public struct Place: Sendable {
        public var state: State
        /// map_from_camera; nil unless tracking.
        public var pose: Pose?
        /// The place was recognized in this very frame.
        public var isRecognized = false
        /// This frame closed a loop: the map and its anchors were corrected.
        public var isCorrected = false
    }

    public private(set) var map: SpatialMap
    /// What the last `update` returned.
    public private(set) var place: Place
    private let settings: Settings
    private let odometry: VisualOdometry
    private var recognizer = PlaceRecognizer()
    private let detector = FeatureDetector(maxFeatures: 1000)

    /// What the camera sees before it knows where in the map it is. Joins the
    /// map once that is known.
    private var sketch = SpatialMap()
    /// From the world of odometry to the map; nil while searching.
    private var correction: Similarity?
    /// Landmark numbers by odometry's point numbers, and keyframes likewise; in
    /// the sketch while searching, in the map otherwise.
    private var landmarkOf: [Int: Int] = [:]
    private var keyframeOf: [Int: Int] = [:]
    /// The keyframes stored in this stretch of tracking.
    private var firstStored: Int?, lastStored: Int?
    /// Keyframes stored since the map was last corrected.
    private var newKeyframes = 0
    /// A recognition that waits for the next one to confirm it.
    private var unconfirmed: Similarity?
    private var world = 0
    private var scale = ScaleEstimator()
    private var scaleUncertainty = Double.infinity

    public init(map: SpatialMap = SpatialMap(), settings: Settings = Settings()) {
        self.map = map
        place = Place(state: map.isEmpty ? .starting : .searching)
        self.settings = settings
        odometry = VisualOdometry(settings: settings.odometry)
        recognizer.settings.minimumInliers = settings.minimumMatches
        for (i, l) in map.landmarks.enumerated() { for d in l.descriptors { recognizer.add(d, landmark: i) } }
    }

    /// - Parameters:
    ///   - time: of the frame, on the clock of `accelerations`. Needed only with them.
    ///   - accelerations: readings since the last frame. With them the map gets
    ///     real sizes (`map.metresPerUnit`) and knows which way is down.
    public func update(_ gray: GrayImage, camera: Intrinsics, motion: CameraMotion? = nil,
                       time: Double = 0, accelerations: [AccelerationReading] = []) -> Place {
        place = follow(gray, camera, motion, time, accelerations)
        return place
    }

    private func follow(_ gray: GrayImage, _ camera: Intrinsics, _ motion: CameraMotion?, _ time: Double, _ accelerations: [AccelerationReading]) -> Place {
        let position = odometry.update(gray, camera: camera, motion: motion)
        for a in accelerations { scale.add(acceleration: a.value, at: a.time) }
        if !accelerations.isEmpty { scale.update(position.pose, at: time) }
        if position.world != world { startOver(position.world) }

        guard position.state == .tracking else {
            // Odometry cannot help yet, but the picture alone may do.
            if !map.isEmpty, let found = recognizer.find(detector.detect(in: gray), camera: camera, in: map) {
                return Place(state: .tracking, pose: found.view.pose, isRecognized: true)
            }
            return Place(state: map.isEmpty ? .starting : .searching)
        }
        var place = Place(state: .searching)
        if map.isEmpty, settings.isLearning { correction = Similarity() }
        if odometry.hasNewKeyframe { addKeyframe(gray, camera, &place) }
        if let correction {
            place.state = .tracking
            place.pose = correction.apply(odometry.currentView).pose
            learnScale(correction)
        }
        return place
    }

    /// Leaves something at a place; an anchor of the same name moves there, and
    /// keeps its note unless there is a new one.
    public func setAnchor(_ name: String, at pose: Pose, note: String? = nil) {
        guard !map.isEmpty else { return }
        let note = note ?? map.anchors.first { sameText($0.name, name) }?.note ?? ""
        removeAnchor(name)
        let k = map.keyframes.indices.min { (map.keyframes[$0].center - pose.t).length < (map.keyframes[$1].center - pose.t).length }!
        map.anchors.append(SpatialMap.Anchor(name: name, pose: pose, note: note, keyframe: k))
    }

    public func removeAnchor(_ name: String) { map.anchors.removeAll { sameText($0.name, name) } }

    // MARK: Learning

    private func startOver(_ world: Int) {
        self.world = world
        correction = nil
        sketch = SpatialMap()
        landmarkOf = [:]
        keyframeOf = [:]
        firstStored = nil
        lastStored = nil
        newKeyframes = 0
        unconfirmed = nil
    }

    private func addKeyframe(_ gray: GrayImage, _ camera: Intrinsics, _ place: inout Place) {
        let known = odometry.knownPoints, seen = known.filter { $0.pixel != nil }
        let pixels = seen.map { $0.pixel! }
        // How the corners look here and from farther away; and what else there is.
        let (looks, owner) = detector.describe(pixels, in: gray, levels: [0, 2, 4])
        var features = looks
        let others = detector.detect(in: gray)
        features.points += others.points
        features.descriptors += others.descriptors
        features.scales += others.scales

        // What was seen a moment ago proves nothing.
        let recent = correction == nil ? Int.max : max(firstStored ?? Int.max, (lastStored ?? 0) - 12)
        var isKnownPlace = false
        if !map.isEmpty, recent > 0, let found = recognizer.find(features, camera: camera, in: map, before: recent),
           let measured = compare(found, features, looks, owner, seen, camera) {
            isKnownPlace = use(measured, found, &place) && found.matches.count > 60 && found.foundRate > 0.3
        }
        guard settings.isLearning else { return }
        if correction != nil {
            store(into: &map, known, looks, owner, seen, correction!, adding: !isKnownPlace, indexing: true)
        } else {
            store(into: &sketch, known, looks, owner, seen, Similarity(), adding: true, indexing: false)
        }
    }

    /// map_from_odometry as this recognition tells it. The size comes from
    /// corners whose distance both the map and odometry know.
    private func compare(_ found: PlaceRecognizer.Place, _ features: Features, _ looks: Features, _ owner: [Int],
                         _ seen: [VisualOdometry.KnownPoint], _ camera: Intrinsics) -> Similarity? {
        let view = odometry.currentView
        var ratios: [Double] = []
        for m in found.matches {
            let there = found.view.apply(map.landmarks[m.landmark].position).z
            let point: Int?
            if m.feature < looks.count {
                point = owner[m.feature]
            } else {
                let p = features.points[m.feature]
                point = seen.indices.first { seen[$0].pixel!.distance(to: p) < 1.5 }
            }
            guard let point else { continue }
            let here = view.apply(seen[point].position).z
            if here > 1e-9, there > 1e-9 { ratios.append(there / here) }
        }
        guard ratios.count >= 8 else { return nil }
        ratios.sort()
        return Similarity(found.view, scale: ratios[ratios.count / 2]) * Similarity(view).inverse
    }

    /// True when the map and odometry now agree.
    private func use(_ measured: Similarity, _ found: PlaceRecognizer.Place, _ place: inout Place) -> Bool {
        let view = odometry.currentView
        // A single picture can mislead; two in a row that agree, or very many
        // points, hardly.
        if found.matches.count < 60 {
            guard let before = unconfirmed, agree(before, measured, view) else {
                unconfirmed = measured
                return false
            }
        }
        unconfirmed = measured
        place.isRecognized = true
        guard let correction else {
            join(measured, at: found.keyframe)
            return true
        }
        // Small differences are mostly noise and would make the picture shake;
        // large ones are drift, or odometry whose sizes still settle after a start.
        let gap = (correction.apply(view).center - measured.apply(view).center).length / correction.s
        let isDrift = gap > 0.015 || abs(measured.s / correction.s - 1) > 0.03
        guard isDrift, newKeyframes > 0, let last = lastStored else {
            self.correction = correction.mixed(with: measured, isDrift ? 1 : 0.3)
            return true
        }
        // This frame is the last camera of the loop.
        let here = correction * Similarity(view), there = measured * Similarity(view)
        var graph = PoseGraph(nodes: map.keyframes.map { Similarity($0) } + [here], edges: map.links)
        let new = map.keyframes.count, anchor = found.keyframe
        graph.edges.append(.init(from: last, to: new, relation: graph.nodes[last].inverse * here))
        let loop = Similarity(map.keyframes[anchor]).inverse * there
        graph.edges.append(.init(from: anchor, to: new, relation: loop))
        graph.optimize()
        // The loop stays in the map as a link between stored keyframes.
        map.links.append(.init(from: anchor, to: last, relation: loop * (graph.edges[graph.edges.count - 2].relation).inverse))
        let moved = graph.nodes[new]
        map.move(to: Array(graph.nodes[..<new]))
        self.correction = moved * here.inverse * correction
        newKeyframes = 0
        place.isCorrected = true
        return true
    }

    private func agree(_ a: Similarity, _ b: Similarity, _ view: CameraView) -> Bool {
        let p = a.apply(view), q = b.apply(view)
        return (p.r.transpose * q.r).rotationAngleDegrees < 3 && (p.center - q.center).length < 0.15 * a.s && abs(a.s / b.s - 1) < 0.15
    }

    /// The camera now knows where it is: what it saw while searching joins the map.
    private func join(_ measured: Similarity, at keyframe: Int) {
        correction = measured
        guard settings.isLearning else { return }
        let keyframes = map.keyframes.count, landmarks = map.landmarks.count
        map.append(sketch, moved: measured)
        sketch = SpatialMap()
        for i in landmarks..<map.landmarks.count { for d in map.landmarks[i].descriptors { recognizer.add(d, landmark: i) } }
        for (k, v) in landmarkOf { landmarkOf[k] = v + landmarks }
        for (k, v) in keyframeOf { keyframeOf[k] = v + keyframes }
        newKeyframes = 0
        if let last = lastStored {
            lastStored = last + keyframes
            firstStored = keyframes
            // Holds the new part to the old.
            map.links.append(.init(from: keyframe, to: last + keyframes, relation: Similarity(map.keyframes[keyframe]).inverse * Similarity(map.keyframes[last + keyframes])))
        }
    }

    /// Copies what odometry knows. It still improves its recent keyframes, so
    /// those are copied again.
    private func store(into target: inout SpatialMap, _ known: [VisualOdometry.KnownPoint], _ looks: Features, _ owner: [Int],
                       _ seen: [VisualOdometry.KnownPoint], _ correction: Similarity, adding: Bool, indexing: Bool) {
        let recent = odometry.recentKeyframes
        guard adding, let newest = recent.last else { return }
        for k in recent { if let i = keyframeOf[k.number] { target.keyframes[i] = correction.apply(k.view) } }
        for p in known { if let i = landmarkOf[p.id] { target.landmarks[i].position = correction.apply(p.position) } }

        let number = target.keyframes.count
        target.keyframes.append(correction.apply(newest.view))
        keyframeOf[newest.number] = number
        if let last = lastStored {
            target.links.append(.init(from: last, to: number,
                                      relation: Similarity(target.keyframes[last]).inverse * Similarity(target.keyframes[number])))
        }
        lastStored = number
        firstStored = firstStored ?? number
        newKeyframes += 1
        var descriptors = [[Descriptor]](repeating: [], count: seen.count)
        for (i, o) in owner.enumerated() { descriptors[o].append(looks.descriptors[i]) }
        for (o, p) in seen.enumerated() where !descriptors[o].isEmpty {
            var fresh = descriptors[o]
            let index: Int
            if let i = landmarkOf[p.id], target.landmarks[i].last == number - 1 {
                index = i
                target.landmarks[i].last = number
                // Only looks that the map does not have yet.
                let old = target.landmarks[i].descriptors
                fresh = old.count >= 9 ? [] : fresh.filter { d in old.allSatisfy { d.distance(to: $0) > 40 } }
                target.landmarks[i].descriptors += fresh
            } else {
                index = target.landmarks.count
                landmarkOf[p.id] = index
                target.landmarks.append(.init(position: correction.apply(p.position), first: number, last: number, descriptors: fresh))
            }
            if indexing { for d in fresh { recognizer.add(d, landmark: index) } }
        }
        // Odometry forgets; so must the numbers.
        if landmarkOf.count > 2 * known.count + 1000 {
            var still: [Int: Int] = [:]
            for p in known { still[p.id] = landmarkOf[p.id] }
            landmarkOf = still
            var numbers: [Int: Int] = [:]
            for k in recent { numbers[k.number] = keyframeOf[k.number] }
            keyframeOf = numbers
        }
    }

    private func learnScale(_ correction: Similarity) {
        guard settings.isLearning, let e = scale.estimate, e.uncertainty < scaleUncertainty, map.metresPerUnit == nil || scaleUncertainty.isFinite else { return }
        scaleUncertainty = e.uncertainty
        map.metresPerUnit = e.metresPerUnit / correction.s
        map.down = correction.r * e.down
    }
}
