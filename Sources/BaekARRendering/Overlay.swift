import BaekAR

public struct Color: Equatable, Sendable {
    public var r: UInt8, g: UInt8, b: UInt8
    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }
    public static let yellow = Color(255, 214, 10), white = Color(255, 255, 255), gray = Color(142, 142, 147)
    /// One per marker.
    public static let palette = [Color(0, 229, 160), Color(255, 99, 132), Color(64, 156, 255), Color(255, 159, 10),
                                 Color(191, 90, 242), Color(100, 210, 255), Color(255, 69, 58), Color(48, 209, 88)]
}

/// What to draw over a frame, in frame pixels, back to front. The Metal and
/// the software renderer draw the same list, so a screenshot from Linux shows
/// what the Mac window shows.
public enum DrawCommand: Sendable {
    case line(Point2, Point2, Color, width: Int)
    /// The image with id `content` on a plane. Corners clockwise from the
    /// image's top left; `depths` are their distances along the camera axis.
    case image(content: Int, corners: Quad, depths: [Double])
}

extension FrameResult {
    /// Marker outlines, axes, content planes and the hand.
    public func drawCommands() -> [DrawCommand] {
        var out: [DrawCommand] = []
        func outline(_ q: Quad, _ color: Color, _ width: Int) {
            let p = q.points
            for i in 0..<4 { out.append(.line(p[i], p[(i + 1) % 4], color, width: width)) }
        }
        for marker in markers { outline(marker.corners, marker.isPredicted ? .gray : Color.palette[marker.index % Color.palette.count], 2) }

        if let first = markers.first(where: { $0.index == 0 }) {
            for plane in scene.planes.sorted(by: { $0.center.z > $1.center.z }) {
                let corners = plane.corners.map(first.pose.apply)
                guard corners.allSatisfy({ $0.z > 0.05 }) else { continue }
                let p = corners.map(camera.project), quad = Quad(p[0], p[1], p[2], p[3])
                out.append(.image(content: plane.id, corners: quad, depths: corners.map(\.z)))
                if plane.id == scene.selected { outline(quad, .yellow, 3) }
            }
            axes(first, into: &out)
        }

        if let hand {
            for (a, b) in HandLandmarks.bones {
                if let p = hand.joints[a], let q = hand.joints[b], p.confidence > 0.3, q.confidence > 0.3 {
                    out.append(.line(p.position, q.position, .white, width: 2))
                }
            }
        }
        if let pointer {
            let r = isPressed ? 5.0 : 9.0, color = isPressed ? Color.yellow : .white
            outline(Quad(pointer + Point2(-r, -r), pointer + Point2(r, -r), pointer + Point2(r, r), pointer + Point2(-r, r)), color, 2)
        }
        return out
    }

    /// Red x, green y and blue z arrows; z points out of the marker.
    private func axes(_ marker: TrackedMarker, into out: inout [DrawCommand]) {
        let tips: [(Vec3, Vec3, Color)] = [(Vec3(0.3, 0, 0), Vec3(0, 0.05, 0), Color(255, 69, 58)),
                                           (Vec3(0, 0.3, 0), Vec3(0.05, 0, 0), Color(48, 209, 88)),
                                           (Vec3(0, 0, -0.3), Vec3(0.05, 0, 0), Color(64, 156, 255))]
        func pixel(_ p: Vec3) -> Point2? {
            let q = marker.pose.apply(p)
            return q.z > 0.05 ? camera.project(q) : nil
        }
        guard let origin = pixel(.zero) else { return }
        for (tip, side, color) in tips {
            guard let end = pixel(tip), let a = pixel(tip * 0.8 + side), let b = pixel(tip * 0.8 - side) else { continue }
            out.append(.line(origin, end, color, width: 3))
            out.append(.line(end, a, color, width: 3))
            out.append(.line(end, b, color, width: 3))
        }
    }
}

extension ContentPlane {
    /// Clockwise from the top left, in marker space.
    public var corners: [Vec3] {
        let w = width / 2, h = height / 2
        return [Vec3(-w, -h, 0), Vec3(w, -h, 0), Vec3(w, h, 0), Vec3(-w, h, 0)].map { center + $0 }
    }
}
