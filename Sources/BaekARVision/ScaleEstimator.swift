// How many metres one unit of a camera path is. The accelerometer measures
// movement in metres, the camera the same movement in its own units. Over two
// short stretches in a row the unknown speed cancels out, which leaves linear
// equations, as in the start of VINS-Mono (Qin et al. 2018). Here they are
// solved for 1 / scale: then the noisy camera positions are what is explained,
// not what explains, and noise does not pull the scale to one side.

import BaekARCore

/// Finds real sizes for `VisualOdometry` from an accelerometer.
///
///     var scale = ScaleEstimator()
///     scale.add(acceleration: a, at: time)          // for every reading
///     scale.update(position.pose, at: frameTime)    // for every frame
///     if let s = scale.estimate { metres = units * s.metresPerUnit }
///
/// It needs changes of speed: steps, a hand that starts and stops. While the
/// camera stands still or moves evenly, no scale can be told and `estimate`
/// stays nil.
public struct ScaleEstimator: Sendable {
    public struct Settings: Sendable {
        /// Seconds of one stretch; two of them make an equation.
        public var stretch = 0.5
        /// Seconds after which old movement counts only a third.
        public var memory = 20.0
        /// Relative error (one standard deviation) an estimate may have.
        public var maximumUncertainty = 0.05
        /// Typical constant error of the accelerometer, m/s².
        public var bias = 0.1
        /// Typical distance between accelerometer and camera, metres.
        public var distanceToCamera = 0.1
        public init() {}
    }

    public struct Estimate: Equatable, Sendable {
        public var metresPerUnit: Double
        /// Relative error to expect, one standard deviation.
        public var uncertainty: Double
        /// Which way things fall, in the world of the camera path. Length 1.
        public var down: Vec3
    }

    public var settings: Settings
    /// nil until the movement so far tells the scale well enough.
    public private(set) var estimate: Estimate?

    private struct Reading {
        var time: Double
        var value: Vec3
    }

    /// What the accelerometer says about the time between two frames, turned
    /// into world axes: integrated once (speed) and twice (way). The same for
    /// the camera's orientation, which is how a constant error adds up.
    private struct Stretch {
        var duration = 0.0
        var speed = Vec3.zero, way = Vec3.zero
        var turnedSpeed = Mat3(rows: .zero, .zero, .zero), turnedWay = Mat3(rows: .zero, .zero, .zero)

        mutating func append(_ next: Stretch) {
            way = way + speed * next.duration + next.way
            turnedWay = sum(turnedWay, sum(turnedSpeed * next.duration, next.turnedWay))
            speed = speed + next.speed
            turnedSpeed = sum(turnedSpeed, next.turnedSpeed)
            duration += next.duration
        }
    }

    private struct Moment {
        var time: Double
        var r: Mat3
        var t: Vec3
        /// Since the moment before.
        var stretch = Stretch()
    }

    private static let gravity = 9.80665
    /// Unknowns, all divided by the scale: 1, gravity, constant error,
    /// position of the accelerometer in the camera.
    private static let unknowns = 10

    private var readings: [Reading] = []
    private var waiting: [Moment] = []
    private var moments: [Moment] = []
    private var ata = [Double](repeating: 0, count: 100), atb = [Double](repeating: 0, count: 10)
    private var btb = 0.0, count = 0.0

    public init(settings: Settings = Settings()) { self.settings = settings }

    /// Adds an accelerometer reading in m/s² about the camera's axes (x right,
    /// y down, z forward), with gravity as the sensor feels it: a phone at rest
    /// measures 9.8 upwards. Android reports it like this. For Apple's
    /// CMDeviceMotion it is -9.81 * (gravity + userAcceleration).
    public mutating func add(acceleration: Vec3, at time: Double) {
        if let last = readings.last, !(time > last.time) { return }
        guard acceleration.length < 1000 else { return }
        readings.append(Reading(time: time, value: acceleration))
        // Without frames nothing uses the readings up.
        if readings.count > 4000 { readings.removeFirst(2000) }
        advance()
    }

    /// Adds a frame: world_from_camera, or nil when the camera is not tracked,
    /// which starts over. `time` is on the clock of the readings.
    public mutating func update(_ pose: Pose?, at time: Double) {
        guard let pose else { return reset() }
        if let last = waiting.last ?? moments.last, !(time > last.time) { return }
        waiting.append(Moment(time: time, r: pose.r, t: pose.t))
        if waiting.count > 120 { waiting.removeFirst(60) }
        advance()
    }

    /// Forgets everything. The next world has another scale.
    public mutating func reset() {
        estimate = nil
        waiting.removeAll(keepingCapacity: true)
        moments.removeAll(keepingCapacity: true)
        for i in ata.indices { ata[i] = 0 }
        for i in atb.indices { atb[i] = 0 }
        btb = 0
        count = 0
    }

    /// Uses the frames for which all readings have arrived.
    private mutating func advance() {
        var used = 0
        while used < waiting.count, let last = readings.last, last.time >= waiting[used].time {
            var moment = waiting[used]
            used += 1
            if let before = moments.last {
                if let stretch = integrate(from: before, to: moment) {
                    moment.stretch = stretch
                } else {
                    moments.removeAll(keepingCapacity: true)
                }
            }
            moments.append(moment)
            addEquations()
        }
        guard used > 0 else { return }
        waiting.removeFirst(used)
        if let first = moments.last, let keep = readings.lastIndex(where: { $0.time <= first.time }) { readings.removeFirst(keep) }
        solve()
    }

    /// nil when readings are missing.
    private func integrate(from a: Moment, to b: Moment) -> Stretch? {
        guard let first = readings.lastIndex(where: { $0.time <= a.time }), b.time - a.time < 0.5 else { return nil }
        let turn = (a.r.transpose * b.r).rotationVector
        func orientation(_ time: Double) -> Mat3 { a.r * Mat3(rotationVector: turn * ((time - a.time) / (b.time - a.time))) }
        var result = Stretch(), time = a.time
        var r = a.r, value = Vec3.zero
        for i in first..<readings.count - 1 {
            let p = readings[i], q = readings[i + 1]
            guard q.time - p.time < 0.1 else { return nil }
            func reading(_ time: Double) -> Vec3 { p.value + (q.value - p.value) * ((time - p.time) / (q.time - p.time)) }
            if i == first { value = r * reading(a.time) }
            let end = min(q.time, b.time), h = end - time
            guard h > 0 else { continue }
            let nextR = orientation(end), next = nextR * reading(end)
            var step = Stretch(duration: h)
            step.speed = (value + next) * (h / 2)
            step.way = (value * 2 + next) * (h * h / 6)
            step.turnedSpeed = sum(r, nextR) * (h / 2)
            step.turnedWay = sum(r * 2, nextR) * (h * h / 6)
            result.append(step)
            (r, value, time) = (nextR, next, end)
            if end >= b.time { return result }
        }
        return nil
    }

    /// The last frame, one a stretch before and one two stretches before.
    private mutating func addEquations() {
        let last = moments.count - 1
        func before(_ index: Int) -> Int? {
            var i = index
            while i > 0, moments[index].time - moments[i].time < settings.stretch - 1e-6 { i -= 1 }
            return moments[index].time - moments[i].time < settings.stretch - 1e-6 ? nil : i
        }
        guard let middle = before(last), let first = before(middle) else { return }
        func joined(_ a: Int, _ b: Int) -> Stretch {
            var s = Stretch()
            for i in a + 1...b { s.append(moments[i].stretch) }
            return s
        }
        let one = joined(first, middle), two = joined(middle, last), a = 1 / one.duration, b = 1 / two.duration
        let (p, q, r) = (moments[first], moments[middle], moments[last])
        // Change of the mean speed from one stretch to the next.
        let seen = (r.t - q.t) * b - (q.t - p.t) * a
        let felt = two.way * b - one.way * a + one.speed
        let turned = sum(sum(two.turnedWay * b, one.turnedWay * -a), one.turnedSpeed)
        let arm = sum(sum(r.r, q.r * -1) * b, sum(q.r, p.r * -1) * -a)
        let fall = (one.duration + two.duration) / 2

        let n = Self.unknowns, fade = 1 / (1 + (moments[last].time - moments[last - 1].time) / settings.memory)
        for i in ata.indices { ata[i] *= fade }
        for i in atb.indices { atb[i] *= fade }
        btb = btb * fade + seen.dot(seen)
        count = count * fade + 1
        func row(_ f: Double, _ g: Vec3, _ m: Vec3, _ l: Vec3, _ y: Double) {
            let v = [f, g.x, g.y, g.z, -m.x, -m.y, -m.z, -l.x, -l.y, -l.z]
            for i in 0..<n {
                for j in 0..<n { ata[i * n + j] += v[i] * v[j] }
                atb[i] += v[i] * y
            }
        }
        row(felt.x, Vec3(fall, 0, 0), turned.r0, arm.r0, seen.x)
        row(felt.y, Vec3(0, fall, 0), turned.r1, arm.r1, seen.y)
        row(felt.z, Vec3(0, 0, fall), turned.r2, arm.r2, seen.z)
        if first > 0 { moments.removeFirst(first) }
    }

    /// Least squares with what is known beforehand: gravity's strength, and the
    /// usual size of the constant error and of the distance to the camera.
    private mutating func solve() {
        let n = Self.unknowns
        estimate = nil
        guard count > 10 else { return }
        var x = [Double](repeating: 0, count: n)
        // Start: gravity balances the mean reading.
        guard ata[0] > 0 else { return }
        x[0] = 1
        for i in 1...3 { x[i] = ata[i] / ata[i * n + i] * -1 }
        var variance = 0.0, h = ata
        for round in 0..<8 {
            // The mean square error the current answer leaves.
            if round > 1 {
                var error = btb
                for i in 0..<n {
                    error -= 2 * x[i] * atb[i]
                    for j in 0..<n { error += x[i] * ata[i * n + j] * x[j] }
                }
                variance = max(error / (3 * count), 1e-12)
            } else {
                variance = max(btb / (3 * count), 1e-12) * 0.01
            }
            // Equations share frames, so they count for fewer than there are.
            let weight = 1 / (variance * max(1, count(perStretch: settings.stretch)))
            h = ata
            var b = atb
            for i in h.indices { h[i] *= weight }
            for i in b.indices { b[i] *= weight }
            let k = max(abs(x[0]), 1e-6)
            for i in 4..<7 { h[i * n + i] += 1 / (k * k * settings.bias * settings.bias) }
            for i in 7..<10 { h[i * n + i] += 1 / (k * k * settings.distanceToCamera * settings.distanceToCamera) }
            let g = Vec3(x[1], x[2], x[3]).normalized, sigma = 0.003 * Self.gravity * k
            let row = [-Self.gravity, g.x, g.y, g.z]
            for i in 0..<4 { for j in 0..<4 { h[i * n + j] += row[i] * row[j] / (sigma * sigma) } }
            guard let next = solveLinearSystem(h, b) else { return }
            x = next
        }
        var unit = [Double](repeating: 0, count: n)
        unit[0] = 1
        guard x[0] > 0, let column = solveLinearSystem(h, unit), column[0] > 0 else { return }
        // Equations cannot see that the camera path itself changes its scale a little.
        let uncertainty = (column[0] / (x[0] * x[0]) + 1e-4).squareRoot()
        guard uncertainty < settings.maximumUncertainty else { return }
        estimate = Estimate(metresPerUnit: 1 / x[0], uncertainty: uncertainty, down: Vec3(x[1], x[2], x[3]).normalized)
    }

    /// Frames in a stretch.
    private func count(perStretch seconds: Double) -> Double {
        guard let a = moments.first, let b = moments.last, b.time > a.time else { return 1 }
        return Double(moments.count - 1) / (b.time - a.time) * seconds
    }
}

private func sum(_ a: Mat3, _ b: Mat3) -> Mat3 { Mat3(rows: a.r0 + b.r0, a.r1 + b.r1, a.r2 + b.r2) }
