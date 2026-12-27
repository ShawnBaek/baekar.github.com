// Which way the camera points, from a gyroscope or the system's own sensor
// fusion. The tracker only compares orientations of nearby frames, so slow
// drift and the choice of world axes do not matter.

/// What the motion sensors say about the camera while one frame was taken.
public struct CameraMotion: Equatable, Sendable {
    /// world_from_camera in the middle of the exposure. Its world is arbitrary
    /// and may drift.
    public var orientation: Mat3
    /// How the camera turned while the shutter was open, as axis times angle in
    /// camera axes. It tells how the picture is blurred.
    public var turnDuringExposure: Vec3

    public init(orientation: Mat3, turnDuringExposure: Vec3 = .zero) {
        self.orientation = orientation
        self.turnDuringExposure = turnDuringExposure
    }
}

/// One accelerometer reading in m/s² about the camera's axes, with gravity as
/// the sensor feels it: at rest it measures 9.8 upwards.
public struct AccelerationReading: Equatable, Sendable {
    /// Seconds, on the clock of the frames.
    public var time: Double
    public var value: Vec3
    public init(time: Double, value: Vec3) {
        self.time = time
        self.value = value
    }
}

/// Remembers recent camera orientations and answers for the time of a frame.
public struct OrientationHistory: Sendable {
    private var entries: [(time: Double, orientation: Mat3)] = []
    private let duration: Double

    /// - Parameter duration: seconds to remember.
    public init(duration: Double = 2) { self.duration = duration }

    /// Adds world_from_camera, for example from CMDeviceMotion.attitude or
    /// Android's game rotation vector. Older or repeated times are ignored.
    public mutating func add(orientation: Mat3, at time: Double) {
        if let last = entries.last, !(time > last.time) { return }
        entries.append((time, orientation))
        // Removing in batches keeps this cheap.
        if entries.count > 64, time - entries[entries.count / 2].time > duration { entries.removeFirst(entries.count / 2) }
    }

    /// Adds a gyroscope reading in rad/s about the camera's axes (x right,
    /// y down, z forward). The rate is taken to hold since the last reading.
    public mutating func add(gyro rate: Vec3, at time: Double) {
        guard let last = entries.last else { return add(orientation: .identity, at: time) }
        guard time > last.time else { return }
        add(orientation: last.orientation * Mat3(rotationVector: rate * (time - last.time)), at: time)
    }

    /// Interpolated between readings; nil before the first, after the last, or
    /// inside a gap of more than 0.1 s.
    public func orientation(at time: Double) -> Mat3? {
        var low = 0, high = entries.count
        while low < high {
            let middle = (low + high) / 2
            if entries[middle].time < time { low = middle + 1 } else { high = middle }
        }
        guard low < entries.count else { return nil }
        let after = entries[low]
        if after.time == time { return after.orientation }
        guard low > 0 else { return nil }
        let before = entries[low - 1]
        guard after.time - before.time <= 0.1 else { return nil }
        let turn = (before.orientation.transpose * after.orientation).rotationVector
        return before.orientation * Mat3(rotationVector: turn * ((time - before.time) / (after.time - before.time)))
    }
}

extension OrientationHistory {
    /// The motion for a frame.
    ///
    /// - Parameters:
    ///   - time: middle of the exposure, on the clock of the readings.
    ///   - exposure: seconds the shutter was open; 0 when unknown.
    public func motion(at time: Double, exposure: Double = 0) -> CameraMotion? {
        guard let middle = orientation(at: time) else { return nil }
        guard exposure > 0, let start = orientation(at: time - exposure / 2), let end = orientation(at: time + exposure / 2)
        else { return CameraMotion(orientation: middle) }
        return CameraMotion(orientation: middle, turnDuringExposure: (start.transpose * end).rotationVector)
    }
}

extension Mat3 {
    /// Axis times angle; the inverse of `init(rotationVector:)` for turns well
    /// below 180 degrees.
    public var rotationVector: Vec3 {
        let v = Vec3(r2.y - r1.z, r0.z - r2.x, r1.x - r0.y) * 0.5
        let sine = v.length
        return sine > 1e-12 ? v * (atan2(sine, (trace - 1) / 2) / sine) : v
    }

    /// camera_from_device for the back camera of a phone. Device axes, on iOS
    /// and Android: x right, y up, z out of the screen, in portrait.
    ///
    /// - Parameter sensorDegrees: how far images must be turned clockwise to be
    ///   upright in portrait: 90 on iPhones, SENSOR_ORIENTATION on Android.
    public static func backCameraFromDevice(sensorDegrees: Double = 90) -> Mat3 {
        let a = sensorDegrees * Double.pi / 180, c = cos(a), s = sin(a)
        return Mat3(rows: Vec3(c, -s, 0), Vec3(-s, -c, 0), Vec3(0, 0, -1))
    }
}

extension Intrinsics {
    /// How the pixels of far things move when the camera turns from `previous`
    /// to `current` (both world_from_camera).
    public func warp(from previous: Mat3, to current: Mat3) -> Mat3? {
        let k = Mat3(rows: Vec3(fx, 0, cx), Vec3(0, fy, cy), Vec3(0, 0, 1))
        return k.inverse.map { k * (current.transpose * previous) * $0 }
    }

    /// Where the middle picture was at evenly spaced moments of the exposure;
    /// empty when the blur is too short to matter.
    public func blur(_ turn: Vec3) -> [Mat3] {
        let length = (fx + fy) / 2 * turn.length
        guard length.isFinite, length >= 1.5 else { return [] }
        let moments = min(15, Int(length / 1.5) + 2)
        return (0..<moments).compactMap {
            let s = Double($0) / Double(moments - 1) - 0.5
            return warp(from: .identity, to: Mat3(rotationVector: turn * s))
        }
    }
}
