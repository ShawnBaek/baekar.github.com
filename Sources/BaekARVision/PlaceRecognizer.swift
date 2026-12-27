import BaekARCore

/// Finds the place of a single picture in a map. Keyframes that look alike are
/// found through an index of the descriptors, without going through the whole map;
/// geometry then decides (compare ORB-SLAM, Mur-Artal et al. 2015). The index
/// needs no trained vocabulary.
struct PlaceRecognizer: Sendable {
    struct Settings: Sendable {
        /// Points that must agree on one camera position.
        var minimumInliers = 25
        /// Pixels between where a point is seen and where it should be.
        var tolerance = 3.0
        /// Differing bits (of 256) up to which two looks can be the same point.
        var maximumDistance = 64
    }

    struct Place: Sendable {
        /// camera_from_map.
        var view: CameraView
        /// Pairs of a feature and a landmark that agree with it.
        var matches: [(feature: Int, landmark: Int)]
        /// The keyframe that looked most alike.
        var keyframe: Int
        /// Of the points that should be in view, how many were found.
        var foundRate: Double
    }

    var settings = Settings()

    // Every descriptor is filed under each of its 16 words of 16 bits. Two looks
    // of one point mostly share at least one word.
    private var heads = [Int32](repeating: -1, count: 16 << 16)
    private var next: [Int32] = []
    private var descriptors: [Descriptor] = []
    private var owners: [Int32] = []

    @inline(__always)
    private static func word(_ d: Descriptor, _ k: Int) -> Int {
        let part = k < 4 ? d.a : k < 8 ? d.b : k < 12 ? d.c : d.d
        return Int(truncatingIfNeeded: (part >> UInt64((k & 3) * 16)) & 0xFFFF)
    }

    /// Files a look of a landmark.
    mutating func add(_ d: Descriptor, landmark: Int) {
        let entry = Int32(descriptors.count)
        descriptors.append(d)
        owners.append(Int32(landmark))
        for k in 0..<16 {
            let slot = k << 16 | Self.word(d, k)
            next.append(heads[slot])
            heads[slot] = entry
        }
    }

    /// - Parameter before: only landmarks last seen before this keyframe count.
    func find(_ features: Features, camera: Intrinsics, in map: SpatialMap, before: Int = .max) -> Place? {
        guard features.count >= settings.minimumInliers, !descriptors.isEmpty else { return nil }
        var best: Place?
        let candidates = lookAlikes(features, map, before)
        let found = parallelMap(candidates.count) { locate(features, camera, map, near: candidates[$0], before) }
        for place in found { if let place, place.matches.count > best?.matches.count ?? 0 { best = place } }
        return best
    }

    /// The keyframes that share the most points with the picture, best first.
    private func lookAlikes(_ features: Features, _ map: SpatialMap, _ before: Int) -> [Int] {
        // Landmarks are seen in one run of keyframes, so a vote is a step up and down.
        var steps = [Int32](repeating: 0, count: map.keyframes.count + 1)
        heads.withUnsafeBufferPointer { heads in
            next.withUnsafeBufferPointer { next in
                descriptors.withUnsafeBufferPointer { descriptors in
                    map.landmarks.withUnsafeBufferPointer { landmarks in
                        for d in features.descriptors {
                            var best = 52, landmark = -1
                            for k in 0..<16 {
                                var entry = heads[k << 16 | Self.word(d, k)], tries = 0
                                // Very common words tell nothing.
                                while entry >= 0, tries < 60 {
                                    let e = Int(entry), distance = d.distance(to: descriptors[e])
                                    if distance < best, landmarks[Int(owners[e])].last < before {
                                        best = distance
                                        landmark = Int(owners[e])
                                    }
                                    entry = next[e * 16 + k]
                                    tries += 1
                                }
                            }
                            guard landmark >= 0 else { continue }
                            steps[landmarks[landmark].first] += 1
                            steps[landmarks[landmark].last + 1] -= 1
                        }
                    }
                }
            }
        }
        var votes = [Int](repeating: 0, count: map.keyframes.count), sum = 0
        for i in votes.indices {
            sum += Int(steps[i])
            votes[i] = sum
        }
        var out: [Int] = []
        while out.count < 3 {
            guard let top = votes.indices.max(by: { votes[$0] < votes[$1] }), votes[top] >= 8 else { break }
            out.append(top)
            for i in max(0, top - 5)...min(votes.count - 1, top + 5) { votes[i] = 0 }
        }
        return out
    }

    private func locate(_ features: Features, _ camera: Intrinsics, _ map: SpatialMap, near k: Int, _ before: Int) -> Place? {
        let pixel = 2 / (camera.fx + camera.fy), n = features.count
        let nearby = map.landmarks.indices.filter { map.landmarks[$0].last >= k - 2 && map.landmarks[$0].first <= k + 2 && map.landmarks[$0].last < before }
        // For each feature the landmark that looks most alike. One corner may be
        // in the map twice, close together; that is no competitor.
        var looks: [Descriptor] = [], ends: [Int] = [], spots: [Point2] = []
        for l in nearby {
            looks += map.landmarks[l].descriptors
            ends.append(looks.count)
            let p = map.keyframes[k].apply(map.landmarks[l].position)
            spots.append(p.z > 1e-9 ? Point2(p.x / p.z, p.y / p.z) : Point2(1e9, 1e9))
        }
        var pairs: [(feature: Int, landmark: Int, distance: Int)] = []
        looks.withUnsafeBufferPointer { looks in
            ends.withUnsafeBufferPointer { ends in
                for i in 0..<n {
                    let look = features.descriptors[i]
                    var best = settings.maximumDistance + 1, second = 257, found = -1, e = 0
                    for l in 0..<ends.count {
                        var d = 257
                        while e < ends[l] {
                            d = min(d, look.distance(to: looks[e]))
                            e += 1
                        }
                        guard d < second else { continue }
                        let isOther = found < 0 || spots[l].distance(to: spots[found]) >= 5 * pixel
                        if d < best {
                            if isOther { second = best }
                            best = d
                            found = l
                        } else if isOther {
                            second = d
                        }
                    }
                    if found >= 0, best * 10 <= second * 9 { pairs.append((i, nearby[found], best)) }
                }
            }
        }
        guard pairs.count >= 12 else { return nil }

        let rays = features.points.map { camera.normalized($0) }
        func error(_ v: CameraView, _ i: Int, _ l: Int) -> Double {
            let p = v.apply(map.landmarks[l].position)
            return p.z > 1e-9 ? Point2(p.x / p.z, p.y / p.z).distance(to: rays[i]) : .infinity
        }
        func tolerance(_ i: Int) -> Double { settings.tolerance * pixel * max(1, features.scales[i]) }

        // RANSAC. The keyframe saw the same things, so its position, rolled as
        // the pairs say, is a good start for the camera's.
        let start = map.keyframes[k]
        var random = SplitMix64(seed: 7), view = start, agreeing = 0
        for round in 0..<150 {
            if round > 30, agreeing * 2 > pairs.count { break }
            var sample: [Int] = []
            while sample.count < 4 {
                let i = random.below(pairs.count)
                if !sample.contains(i) { sample.append(i) }
            }
            let points = sample.map { map.landmarks[pairs[$0].landmark].position }, seen = sample.map { rays[pairs[$0].feature] }
            guard let guess = BundleAdjuster.pose(rolled(start, points, seen), points, seen, huberWidth: 1, iterations: 8),
                  sample.allSatisfy({ error(guess, pairs[$0].feature, pairs[$0].landmark) < tolerance(pairs[$0].feature) }) else { continue }
            let count = pairs.count { error(guess, $0.feature, $0.landmark) < 2 * tolerance($0.feature) }
            if count > agreeing { (view, agreeing) = (guess, count) }
        }
        guard agreeing >= 10 else { return nil }

        func refine(_ list: [(feature: Int, landmark: Int)]) -> [(feature: Int, landmark: Int)] {
            var kept = list
            for _ in 0..<3 {
                guard kept.count >= 6, let better = BundleAdjuster.pose(view, kept.map { map.landmarks[$0.landmark].position }, kept.map { rays[$0.feature] },
                                                                        huberWidth: pixel) else { return [] }
                view = better
                kept = list.filter { error(view, $0.feature, $0.landmark) < tolerance($0.feature) }
            }
            return kept
        }
        guard refine(pairs.filter { error(view, $0.feature, $0.landmark) < 2 * tolerance($0.feature) }.map { ($0.feature, $0.landmark) }).count >= 8 else { return nil }

        // Now that the place is roughly known, look for every point where it should be.
        let cell = 16.0, columns = Int(Double(camera.width) / cell) + 1, rows = Int(Double(camera.height) / cell) + 1
        var cells = [[Int]](repeating: [], count: columns * rows)
        for i in 0..<n {
            let x = Int(features.points[i].x / cell), y = Int(features.points[i].y / cell)
            if x >= 0, y >= 0, x < columns, y < rows { cells[y * columns + x].append(i) }
        }
        var matches: [(feature: Int, landmark: Int)] = [], visible = 0
        for l in map.landmarks.indices where map.landmarks[l].last >= k - 6 && map.landmarks[l].first <= k + 6 && map.landmarks[l].last < before {
            let c = view.apply(map.landmarks[l].position)
            guard c.z > 1e-9 else { continue }
            let p = camera.project(c)
            guard p.x >= 16, p.y >= 16, p.x < Double(camera.width) - 16, p.y < Double(camera.height) - 16 else { continue }
            visible += 1
            var best = settings.maximumDistance + 1, feature = -1
            let x = Int(p.x / cell), y = Int(p.y / cell)
            for v in max(0, y - 1)...min(rows - 1, y + 1) {
                for u in max(0, x - 1)...min(columns - 1, x + 1) {
                    for i in cells[v * columns + u] where features.points[i].distance(to: p) < 3 * settings.tolerance * features.scales[i] {
                        let d = distance(features.descriptors[i], map.landmarks[l])
                        if d < best { (best, feature) = (d, i) }
                    }
                }
            }
            if feature >= 0 { matches.append((feature, l)) }
        }
        matches = refine(matches)
        guard matches.count >= settings.minimumInliers else { return nil }
        // A corner of the image can agree by chance; most of the picture cannot.
        let x = matches.map { features.points[$0.feature].x }.sorted(), y = matches.map { features.points[$0.feature].y }.sorted()
        let m = matches.count
        guard x[m * 9 / 10] - x[m / 10] > Double(camera.width) / 8, y[m * 9 / 10] - y[m / 10] > Double(camera.height) / 12 else { return nil }
        return Place(view: view, matches: matches, keyframe: k, foundRate: Double(m) / Double(max(1, visible)))
    }

    @inline(__always)
    private func distance(_ d: Descriptor, _ l: SpatialMap.Landmark) -> Int {
        var best = 257
        for e in l.descriptors { best = min(best, d.distance(to: e)) }
        return best
    }

    /// `start` turned about its viewing direction so that the points lie to each
    /// other as they are seen.
    private func rolled(_ start: CameraView, _ points: [Vec3], _ seen: [Point2]) -> CameraView {
        let from = points.map { p -> Point2 in
            let c = start.apply(p)
            return c.z > 1e-9 ? Point2(c.x / c.z, c.y / c.z) : Point2(0, 0)
        }
        let a = from.reduce(Point2(0, 0), +) * (1 / Double(from.count)), b = seen.reduce(Point2(0, 0), +) * (1 / Double(seen.count))
        var along = 0.0, across = 0.0
        for (p, q) in zip(from, seen) {
            let u = p - a, v = q - b
            along += u.x * v.x + u.y * v.y
            across += u.x * v.y - u.y * v.x
        }
        let roll = Mat3(rotationVector: Vec3(0, 0, atan2(across, along)))
        return CameraView(r: roll * start.r, t: roll * start.t)
    }
}
