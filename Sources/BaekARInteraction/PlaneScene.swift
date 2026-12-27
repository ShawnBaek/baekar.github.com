import BaekARCore

/// A flat piece of content (for example a captured window) that lies in the
/// marker's plane or parallel to it. Units are marker heights; x runs right,
/// y down and z into the marker, the axes of the marker image.
public struct ContentPlane: Equatable, Sendable, Identifiable {
    public var id: Int
    public var center: Vec3
    public var width: Double
    public var height: Double

    public init(id: Int, center: Vec3, width: Double, height: Double) {
        self.id = id
        self.center = center
        self.width = width
        self.height = height
    }
}

/// Content attached to a marker, with picking and dragging. A dragged plane
/// stays under the pointer: the pointer is intersected with the plane itself,
/// so the movement is right at any distance and tilt.
public struct PlaneScene: Sendable {
    public private(set) var planes: [ContentPlane] = []
    public private(set) var selected: Int?
    /// Pointer position on the plane minus the plane centre, when dragging.
    private var grip: Vec3?

    public init() {}

    public mutating func add(_ plane: ContentPlane) { planes.append(plane) }

    /// The nearest plane under `pixel` and the point hit, in marker space.
    /// `ray` is the direction through the pixel in camera space.
    public func hit(ray: Vec3, cameraFromMarker pose: Pose) -> (id: Int, point: Vec3)? {
        var best: (id: Int, point: Vec3, distance: Double)?
        for plane in planes {
            guard let (point, distance) = intersect(ray, pose, z: plane.center.z) else { continue }
            guard abs(point.x - plane.center.x) <= plane.width / 2, abs(point.y - plane.center.y) <= plane.height / 2 else { continue }
            if distance < best?.distance ?? .infinity { best = (plane.id, point, distance) }
        }
        return best.map { ($0.id, $0.point) }
    }

    /// Selects and grabs what is under the pointer, or clears the selection.
    @discardableResult
    public mutating func press(ray: Vec3, cameraFromMarker pose: Pose) -> Int? {
        guard let hit = hit(ray: ray, cameraFromMarker: pose), let plane = planes.first(where: { $0.id == hit.id }) else {
            selected = nil
            grip = nil
            return nil
        }
        selected = hit.id
        grip = hit.point - plane.center
        return hit.id
    }

    public mutating func drag(ray: Vec3, cameraFromMarker pose: Pose) {
        guard let grip, let index = planes.firstIndex(where: { $0.id == selected }),
              let (point, _) = intersect(ray, pose, z: planes[index].center.z) else { return }
        let target = point - grip
        planes[index].center.x = target.x
        planes[index].center.y = target.y
    }

    /// Lets go; the plane stays selected.
    public mutating func release() { grip = nil }

    private func intersect(_ ray: Vec3, _ pose: Pose, z: Double) -> (Vec3, Double)? {
        let markerFromCamera = pose.inverse
        let origin = markerFromCamera.t, direction = markerFromCamera.r * ray.normalized
        guard abs(direction.z) > 1e-6 else { return nil }
        let distance = (z - origin.z) / direction.z
        return distance > 0 ? (origin + direction * distance, distance) : nil
    }
}

/// Turns a pointer that is held or not (mouse button, pinch) into press, drag
/// and release. Without a pose nothing moves.
public struct PointerInteraction: Sendable {
    private var held = false
    public init() {}

    public mutating func update(scene: inout PlaneScene, isDown: Bool, ray: Vec3?, cameraFromMarker pose: Pose?) {
        guard isDown else {
            if held { scene.release() }
            held = false
            return
        }
        guard let ray, let pose else { return }
        if held {
            scene.drag(ray: ray, cameraFromMarker: pose)
        } else {
            held = true
            scene.press(ray: ray, cameraFromMarker: pose)
        }
    }
}
