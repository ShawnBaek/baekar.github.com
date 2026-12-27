import BaekARCore
import BaekAREvaluation
@testable import BaekARVision
import XCTest

final class ScaleEstimatorTests: XCTestCase {
    /// A hand-held camera with steps, one unit being `scale` metres, and what
    /// its accelerometer measures. `movement` scales everything but the noise.
    private func estimates(seed: UInt64, scale: Double, movement: Double = 1, seconds: Double = 10,
                           each: (Double, ScaleEstimator.Estimate?) -> Void) {
        var random = SplitMix64(seed: seed)
        func vector(_ size: Double) -> Vec3 { Vec3(random.gaussian(), random.gaussian(), random.gaussian()) * size }
        let waves = [(0.1, 0.5, 0.3), (0.3, 0.15, 0.02), (0.7, 0.03, 0.02), (1.8, 0.015, 0.02)].map {
            (frequency: $0.0 * 2 * Double.pi, way: vector($0.1 * movement), turn: vector($0.2 * movement), phase: Double(random.below(628)) / 100)
        }
        let speed = vector(0.3), bias = vector(0.05), beside = vector(0.04), world = Mat3(rotationVector: vector(0.5))
        func pose(_ t: Double) -> Pose {
            var way = speed * t, turn = Vec3.zero
            for w in waves {
                way = way + w.way * sin(w.frequency * t + w.phase)
                turn = turn + w.turn * sin(w.frequency * t + w.phase)
            }
            return Pose(Mat3(rotationVector: turn), way)
        }
        var estimator = ScaleEstimator(), reading = 0
        for frame in 0..<Int(seconds * 30) {
            let time = Double(frame) / 30 + 0.004, p = pose(time)
            // The frame comes first here: readings may be late.
            estimator.update(Pose(world * p.r, world * (p.t + vector(0.001)) * (1 / scale)), at: time)
            while Double(reading) / 100 < time + 0.02 {
                let t = Double(reading) / 100, h = 1e-3
                let change = (pose(t + h).apply(beside) + pose(t - h).apply(beside) - pose(t).apply(beside) * 2) * (1 / (h * h))
                estimator.add(acceleration: pose(t).r.transpose * (change + Vec3(0, -9.80665, 0)) + bias + vector(0.03), at: t)
                reading += 1
            }
            if let e = estimator.estimate { XCTAssertGreaterThan(e.down.dot(world * Vec3(0, 1, 0)), 0.99) }
            each(time, estimator.estimate)
        }
    }

    func testFindsTheScale() {
        var first: [Double] = []
        for seed in 1...12 {
            let truth = 0.4 * Double(seed)
            var errors: [(error: Double, expected: Double)] = []
            estimates(seed: UInt64(seed), scale: truth) { _, e in
                if let e { errors.append((e.metresPerUnit / truth - 1, e.uncertainty)) }
            }
            guard let start = errors.first, let end = errors.last else { XCTFail("seed \(seed): no scale"); continue }
            first.append(start.error / start.expected)
            XCTAssertLessThan(abs(end.error), 0.02, "seed \(seed)")
            XCTAssertLessThan(end.expected, 0.03, "seed \(seed)")
        }
        // The expected error is honest from the first answer on.
        XCTAssertLessThan((first.reduce(0) { $0 + $1 * $1 } / Double(first.count)).squareRoot(), 1.2)
    }

    /// Even movement feels like none, so there must be no answer.
    func testSaysNothingWithoutChangesOfSpeed() {
        for seed in 1...6 {
            estimates(seed: UInt64(seed), scale: 2, movement: 0.01) { t, e in XCTAssertNil(e, "seed \(seed), \(t) s") }
        }
    }

    func testStartsOverWhenTheCameraIsLost() {
        var estimator = ScaleEstimator()
        let room = SyntheticRoomSource(path: .walk, width: 32, height: 24)
        func run(_ unitsPerMetre: Double, _ frames: Int) {
            for _ in 0..<frames {
                let f = room.next()!, p = f.referencePose!
                for a in f.accelerations { estimator.add(acceleration: a.value, at: a.time) }
                estimator.update(Pose(p.r, p.t * unitsPerMetre), at: f.timestamp)
            }
        }
        run(1, 150)
        XCTAssertEqual(estimator.estimate?.metresPerUnit ?? 0, 1, accuracy: 0.03)
        estimator.update(nil, at: 5)
        XCTAssertNil(estimator.estimate)
        run(4, 5)
        XCTAssertNil(estimator.estimate)
        run(4, 145)
        XCTAssertEqual(estimator.estimate?.metresPerUnit ?? 0, 0.25, accuracy: 0.01)
    }

    func testBadInput() {
        var estimator = ScaleEstimator()
        for i in 0..<300 { estimator.update(Pose(), at: Double(i) / 30) }
        XCTAssertNil(estimator.estimate, "no readings at all")
        for i in 0..<9000 { estimator.add(acceleration: Vec3(0, -9.8, 0), at: Double(i) / 100) }
        estimator.add(acceleration: Vec3(.nan, 0, 0), at: 100)
        estimator.add(acceleration: Vec3(0, -9.8, 0), at: .nan)
        estimator.add(acceleration: Vec3(0, -9.8, 0), at: 3)
        for i in 0..<300 { estimator.update(Pose(), at: 80 + Double(i) / 30) }
        XCTAssertNil(estimator.estimate, "standing still")
    }

    func testOdometryInMetres() throws {
        let b = try OdometryBenchmark.run(source: SyntheticRoomSource(path: .walk, noise: 4), frames: 180)
        let metric = try XCTUnwrap(b.metricComparison)
        XCTAssertEqual(metric.alignment.scale, 1)
        XCTAssertLessThan(metric.ate.rmse, 0.03 * b.length)
    }
}
