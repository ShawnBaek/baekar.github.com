import BaekARCore

/// What is remembered of a place: points with their looks, the cameras that saw
/// them, and what people left there. A value; save it with `encoded()`.
public struct SpatialMap: Sendable {
    /// Something left at a place. It moves along when the map is corrected.
    public struct Anchor: Equatable, Sendable {
        public var name: String
        /// map_from_anchor.
        public var pose: Pose
        /// Whatever people want to remember about it. May be empty.
        public var note: String
        /// The camera position it belongs to.
        var keyframe: Int

        public init(name: String, pose: Pose, note: String = "") { self.init(name: name, pose: pose, note: note, keyframe: 0) }
        init(name: String, pose: Pose, note: String, keyframe: Int) {
            self.name = name
            self.pose = pose
            self.note = note
            self.keyframe = keyframe
        }

        public static func == (a: Anchor, b: Anchor) -> Bool { sameText(a.name, b.name) && sameText(a.note, b.note) && a.pose == b.pose && a.keyframe == b.keyframe }
    }

    struct Landmark: Sendable {
        var position: Vec3
        /// The keyframes that saw it: all from `first` to `last`.
        var first: Int
        var last: Int
        var descriptors: [Descriptor]
    }

    var landmarks: [Landmark] = []
    var keyframes: [CameraView] = []
    /// Which keyframes hold each other in place.
    var links: [PoseGraph.Edge] = []
    public internal(set) var anchors: [Anchor] = []
    /// nil until the accelerometer has told.
    public internal(set) var metresPerUnit: Double?
    /// Which way things fall, if known. Length 1.
    public internal(set) var down: Vec3?

    public init() {}

    public var isEmpty: Bool { keyframes.isEmpty }
    /// The point cloud, in map units.
    public var points: [Vec3] { landmarks.map { $0.position } }
    /// Where the camera was (map_from_camera), in the order of recording.
    public var cameraPoses: [Pose] { keyframes.map { $0.pose } }

    /// Adds a map of the same place, or of its surroundings.
    mutating func append(_ other: SpatialMap, moved by: Similarity) {
        let base = keyframes.count
        keyframes += other.keyframes.map { by.apply($0) }
        landmarks += other.landmarks.map {
            Landmark(position: by.apply($0.position), first: $0.first + base, last: $0.last + base, descriptors: $0.descriptors)
        }
        // Relations are in units of the map, sizes and all.
        links += other.links.map { l in
            PoseGraph.Edge(from: l.from + base, to: l.to + base, relation: Similarity(s: l.relation.s, r: l.relation.r, t: l.relation.t * by.s))
        }
        anchors += other.anchors.map {
            Anchor(name: $0.name, pose: Pose(by.r * $0.pose.r, by.apply($0.pose.t)), note: $0.note, keyframe: $0.keyframe + base)
        }
        if metresPerUnit == nil { metresPerUnit = other.metresPerUnit.map { $0 / by.s } }
        if down == nil { down = other.down.map { by.r * $0 } }
    }

    /// Puts the keyframes where `nodes` says; points and anchors follow the
    /// keyframe that saw them.
    mutating func move(to nodes: [Similarity]) {
        let change = keyframes.indices.map { nodes[$0] * Similarity(keyframes[$0]).inverse }
        for i in landmarks.indices {
            landmarks[i].position = change[(landmarks[i].first + landmarks[i].last) / 2].apply(landmarks[i].position)
        }
        for i in anchors.indices {
            let c = change[anchors[i].keyframe]
            anchors[i].pose = Pose(c.r * anchors[i].pose.r, c.apply(anchors[i].pose.t))
        }
        for i in keyframes.indices {
            let r = nodes[i].r.transpose
            keyframes[i] = CameraView(r: r, t: -(r * nodes[i].t))
        }
        // Every camera now measures in map units again.
        for i in links.indices {
            let a = nodes[links[i].from].s, b = nodes[links[i].to].s, l = links[i].relation
            links[i].relation = Similarity(s: a * l.s / b, r: l.r, t: l.t * a)
        }
    }
}

/// Without Unicode tables, which the small Android library does not have.
func sameText(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

// MARK: File format

public struct SpatialMapError: Error, Sendable {
    public enum Reason: Sendable {
        case notAMap
        /// Written by a newer version of BaekAR.
        case unknownVersion
        /// Cut off or changed.
        case damaged
    }
    public var reason: Reason
}

extension SpatialMap {
    private static let magic: [UInt8] = [0x42, 0x4B, 0x4D, 0x41, 0x50, 0x02]  // "BKMAP", version 2: anchors have notes

    /// The map as bytes, about 0.1 KB per point. Little-endian: magic, sizes,
    /// keyframes, landmarks, links, anchors, then a checksum.
    public func encoded() -> [UInt8] {
        var out = ByteWriter(bytes: Self.magic)
        for n in [keyframes.count, landmarks.count, links.count, anchors.count] { out.add(UInt32(n)) }
        out.add(metresPerUnit ?? 0)
        out.add(down ?? .zero)
        for k in keyframes { out.add(k.r.rotationVectorAnyAngle); out.add(k.t) }
        for l in landmarks {
            out.add(l.position)
            out.add(UInt32(l.first))
            out.add(UInt32(l.last))
            out.bytes.append(UInt8(l.descriptors.count))
            for d in l.descriptors { for w in [d.a, d.b, d.c, d.d] { out.add(UInt32(truncatingIfNeeded: w)); out.add(UInt32(w >> 32)) } }
        }
        for l in links {
            out.add(UInt32(l.from))
            out.add(UInt32(l.to))
            out.add(l.relation.r.rotationVectorAnyAngle)
            out.add(l.relation.t)
            out.add(l.relation.s)
        }
        for a in anchors {
            let name = [UInt8](a.name.utf8)
            out.add(UInt32(name.count))
            out.bytes += name
            out.add(a.pose.r.rotationVectorAnyAngle)
            out.add(a.pose.t)
            out.add(UInt32(a.keyframe))
            let note = [UInt8](a.note.utf8)
            out.add(UInt32(note.count))
            out.bytes += note
        }
        out.add(checksum(out.bytes[...]))
        return out.bytes
    }

    /// Reads what `encoded()` wrote. Damaged files are refused, never trusted.
    public init(encoded bytes: [UInt8]) throws(SpatialMapError) {
        guard bytes.count >= 6, bytes[..<5].elementsEqual(Self.magic[..<5]) else { throw SpatialMapError(reason: .notAMap) }
        guard bytes[5] == 1 || bytes[5] == Self.magic[5] else { throw SpatialMapError(reason: .unknownVersion) }
        var tail = ByteReader(bytes: bytes, position: max(6, bytes.count - 4))
        guard bytes.count >= 42, tail.word() == checksum(bytes[..<(bytes.count - 4)]) else { throw SpatialMapError(reason: .damaged) }
        var data = ByteReader(bytes: bytes, position: 6)
        guard let map = SpatialMap(&data, hasNotes: bytes[5] > 1) else { throw SpatialMapError(reason: .damaged) }
        self = map
    }

    private init?(_ data: inout ByteReader, hasNotes: Bool) {
        guard let keyframes = data.count(24), let landmarks = data.count(21), let links = data.count(36), let anchors = data.count(32),
              let metres = data.number(), let down = data.vector() else { return nil }
        metresPerUnit = metres > 0 ? metres : nil
        self.down = down.length > 0.5 ? down.normalized : nil
        for _ in 0..<keyframes {
            guard let r = data.vector(), let t = data.vector() else { return nil }
            self.keyframes.append(CameraView(r: Mat3(rotationVector: r), t: t))
        }
        for _ in 0..<landmarks {
            guard let p = data.vector(), let first = data.word(), let last = data.word(), first <= last, last < UInt32(keyframes),
                  let n = data.byte(), Int(n) * 32 <= data.left else { return nil }
            var descriptors: [Descriptor] = []
            for _ in 0..<n {
                var w: [UInt64] = []
                for _ in 0..<4 { w.append(UInt64(data.word() ?? 0) | UInt64(data.word() ?? 0) << 32) }
                descriptors.append(Descriptor(a: w[0], b: w[1], c: w[2], d: w[3]))
            }
            self.landmarks.append(Landmark(position: p, first: Int(first), last: Int(last), descriptors: descriptors))
        }
        for _ in 0..<links {
            guard let a = data.word(), let b = data.word(), a < UInt32(keyframes), b < UInt32(keyframes), a != b,
                  let r = data.vector(), let t = data.vector(), let s = data.number(), s > 0 else { return nil }
            self.links.append(PoseGraph.Edge(from: Int(a), to: Int(b), relation: Similarity(s: s, r: Mat3(rotationVector: r), t: t)))
        }
        for _ in 0..<anchors {
            guard let length = data.word(), let name = data.text(Int(length)), let r = data.vector(), let t = data.vector(),
                  let k = data.word(), k < UInt32(keyframes) else { return nil }
            var note = ""
            if hasNotes {
                guard let length = data.word(), let text = data.text(Int(length)) else { return nil }
                note = text
            }
            self.anchors.append(Anchor(name: name, pose: Pose(Mat3(rotationVector: r), t), note: note, keyframe: Int(k)))
        }
        guard data.left == 4 else { return nil }
    }
}

private struct ByteWriter {
    var bytes: [UInt8]
    mutating func add(_ v: UInt32) { for shift in [0, 8, 16, 24] as [UInt32] { bytes.append(UInt8(truncatingIfNeeded: v >> shift)) } }
    mutating func add(_ v: Double) { add(Float(v).bitPattern) }
    mutating func add(_ v: Vec3) { add(v.x); add(v.y); add(v.z) }
}

private struct ByteReader {
    let bytes: [UInt8]
    var position: Int
    var left: Int { bytes.count - position }

    mutating func byte() -> UInt8? {
        guard left >= 1 else { return nil }
        position += 1
        return bytes[position - 1]
    }
    mutating func word() -> UInt32? {
        guard left >= 4 else { return nil }
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(bytes[position + i]) << UInt32(8 * i) }
        position += 4
        return v
    }
    /// How many entries follow, each of at least `size` bytes.
    mutating func count(_ size: Int) -> Int? {
        guard let n = word(), Int(n) <= left / size else { return nil }
        return Int(n)
    }
    mutating func number() -> Double? {
        guard let w = word() else { return nil }
        let v = Double(Float(bitPattern: w))
        return v.isFinite ? v : nil
    }
    mutating func vector() -> Vec3? {
        guard let x = number(), let y = number(), let z = number() else { return nil }
        return Vec3(x, y, z)
    }
    mutating func text(_ length: Int) -> String? {
        guard length <= left else { return nil }
        position += length
        return String(decoding: bytes[position - length..<position], as: UTF8.self)
    }
}

/// FNV-1a.
private func checksum(_ bytes: ArraySlice<UInt8>) -> UInt32 {
    var h: UInt32 = 2_166_136_261
    for b in bytes { h = (h ^ UInt32(b)) &* 16_777_619 }
    return h
}

extension Mat3 {
    /// Like `rotationVector`, also right near half a turn.
    var rotationVectorAnyAngle: Vec3 {
        let v = rotationVector
        guard trace < -0.9 else { return v }
        // The part that does not depend on the direction of the turn is
        // cos + (1 - cos) * axis * axis^T, whose columns all lie along the axis.
        let c0 = (trace - 1) / 2, b0 = transpose
        let (a, b, c) = Mat3(rows: (r0 + b0.r0) * 0.5 - Vec3(c0, 0, 0), (r1 + b0.r1) * 0.5 - Vec3(0, c0, 0),
                             (r2 + b0.r2) * 0.5 - Vec3(0, 0, c0)).columns
        let longest = a.length >= b.length && a.length >= c.length ? a : b.length >= c.length ? b : c
        let axis = longest.normalized * (longest.dot(v) < 0 ? -1 : 1)
        return axis * (rotationAngleDegrees * Double.pi / 180)
    }
}
