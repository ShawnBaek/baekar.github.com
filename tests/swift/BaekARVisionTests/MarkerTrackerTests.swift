import BaekARCore
import BaekAREvaluation
import BaekARImageIO
import BaekARVision
import XCTest

final class MarkerTrackerTests: XCTestCase {
    static let ten = ["yejin", "fish", "cola", "grafi", "suji", "hyojoo", "iu1", "mina1", "minjung1", "minjung4"]

    private func load(_ names: [String]) throws -> [(name: String, image: RGBImage)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try names.map { ($0, try ImageFile.load(root.appendingPathComponent("assets/image/\($0).jpg").path)) }
    }

    private func tracker(_ m: [(name: String, image: RGBImage)]) throws -> sending MarkerTracker {
        try MarkerTracker(markers: m.map { .init(name: $0.name, image: $0.image.gray) })
    }

    private func benchmark(_ names: [String], frames: Int, noise: Double = 0) throws -> MarkerBenchmark {
        let m = try load(names)
        return try MarkerBenchmark.run(source: SyntheticFrameSource(markers: m.map(\.image), noise: noise), tracker: tracker(m),
                                       markers: m.map { ($0.name, $0.image.width, $0.image.height) },
                                       options: .init(frames: frames, warmupFrames: 20))
    }

    func testOneMarker() throws {
        let b = try benchmark(["yejin"], frames: 120, noise: 4)
        XCTAssertEqual(b.foundRate, 1)
        XCTAssertLessThan(b.cornerError.p95, 0.5)
        let path = TrajectoryComparison(estimate: b.estimate, reference: b.reference, withScale: true)
        XCTAssertEqual(path.matchedPoses, 120)
        XCTAssertLessThan(path.ate.rmse, 0.05)
    }

    func testTenMarkers() throws {
        let b = try benchmark(Self.ten, frames: 60, noise: 4)
        XCTAssertGreaterThanOrEqual(b.foundRate, 0.95)
        XCTAssertLessThan(b.cornerError.median, 0.5)
        XCTAssertLessThan(b.cornerError.p95, 2)
    }

    /// A camera swung by 12 degrees twice a second, with 10 ms of motion blur.
    /// Too much for pictures alone; the motion sensors must carry it.
    func testMotionSensorsCarryFastTurns() throws {
        let m = try load(["yejin"])
        func run(_ usesMotion: Bool) throws -> MarkerBenchmark {
            try MarkerBenchmark.run(source: SyntheticFrameSource(markers: m.map(\.image), noise: 4, shake: 12, exposure: 0.01),
                                    tracker: tracker(m), markers: m.map { ($0.name, $0.image.width, $0.image.height) },
                                    options: .init(frames: 60, warmupFrames: 20, usesMotion: usesMotion))
        }
        let with = try run(true), without = try run(false)
        XCTAssertGreaterThanOrEqual(with.seenRate, 0.95)
        XCTAssertLessThan(with.cornerError.p95, 0.6)
        XCTAssertLessThan(without.seenRate, 0.5)
    }

    /// Half a second behind a hand: the marker keeps its place, then is given up.
    func testMotionSensorsBridgeOcclusion() throws {
        let m = try load(["yejin"])
        let source = SyntheticFrameSource(markers: m.map(\.image), shake: 6), t = try tracker(m)
        for _ in 0..<15 { _ = t.process(source.next()!) }
        XCTAssertTrue(t.process(source.next()!)[0].mode == .tracked)
        for i in 0..<20 {
            var frame = source.next()!
            frame.image = RGBImage(width: 640, height: 480, gray: 24)
            let o = t.process(frame)[0]
            XCTAssertEqual(o.mode, i < 15 ? .predicted : .lost, "frame \(i)")
            // The marker itself moves too, which no sensor in the camera can know.
            if i < 5 { XCTAssertLessThan(o.corners.meanDistance(to: frame.referenceMarkers[0]), 25) }
        }
        var recovered = false
        for _ in 0..<10 { recovered = recovered || t.process(source.next()!)[0].mode == .tracked }
        XCTAssertTrue(recovered)
    }

    func testOcclusionAndRecovery() throws {
        let m = try load(["yejin", "cola", "grafi"])
        let source = SyntheticFrameSource(markers: m.map(\.image)), t = try tracker(m)
        for _ in 0..<15 { _ = t.process(source.next()!) }
        XCTAssertTrue(t.process(source.next()!).allSatisfy(\.found))
        let dark = GrayImage(width: 640, height: 480, fill: 24)
        XCTAssertTrue(t.process(gray: dark, sequence: 100).allSatisfy { !$0.found })
        var recovered = false
        for _ in 0..<10 { recovered = recovered || t.process(source.next()!).allSatisfy(\.found) }
        XCTAssertTrue(recovered)
    }

    /// The scene without the marker, and other pictures, must not be taken for it.
    func testNoFalseDetections() throws {
        let t = try tracker(load(["yejin"]))
        let other = SyntheticFrameSource(markers: try load(["cola", "grafi", "mina1", "minjung1"]).map(\.image), noise: 4)
        for _ in 0..<40 { XCTAssertFalse(t.process(other.next()!)[0].found) }
        var random = SplitMix64(seed: 9)
        for i in 0..<5 {
            let noise = GrayImage(width: 640, height: 480, pixels: (0..<(640 * 480)).map { _ in UInt8(random.below(256)) })
            XCTAssertFalse(t.process(gray: noise, sequence: UInt64(i + 1))[0].found)
        }
    }

    /// Exposure changes between and within frames must not break tracking.
    func testBrightnessChange() throws {
        let m = try load(["yejin"])
        let source = SyntheticFrameSource(markers: m.map(\.image)), t = try tracker(m)
        var found = 0
        for i in 0..<40 {
            let frame = source.next()!, gain = 0.75 + 0.25 * sin(Double(i) * 0.4)
            var gray = frame.image.gray
            for p in gray.pixels.indices { gray.pixels[p] = UInt8(Double(gray.pixels[p]) * gain) }
            let o = t.process(gray: gray, sequence: frame.sequence)[0]
            if o.found, o.corners.meanDistance(to: frame.referenceMarkers[0]) < 1 { found += 1 }
        }
        XCTAssertGreaterThanOrEqual(found, 36)
    }

    func testRejectsUnusableMarkers() throws {
        XCTAssertThrowsError(try tracker(load(["iu1", "iumarker"]))) { XCTAssertEqual($0 as? MarkerTrackerError, .ambiguous("iu1", "iumarker")) }
        XCTAssertThrowsError(try MarkerTracker(markers: []))
        XCTAssertThrowsError(try MarkerTracker(markers: [.init(name: "flat", image: GrayImage(width: 300, height: 300, fill: 90))])) {
            XCTAssertEqual($0 as? MarkerTrackerError, .tooFewFeatures("flat"))
        }
        XCTAssertThrowsError(try MarkerTracker(markers: [.init(name: "tiny", image: GrayImage(width: 3, height: 3))]))
    }

    /// Live video: skipped frames are fine, mixed results are not.
    func testBackgroundTracker() throws {
        let m = try load(["yejin", "cola"])
        let source = SyntheticFrameSource(markers: m.map(\.image)), live = try tracker(m)
        let background = LatestFrameWorker<Frame, [MarkerObservation]> { live.process($0) }
        for _ in 0..<60 {
            background.submit(source.next()!)
            let latest = background.latest ?? []
            XCTAssertLessThanOrEqual(Set(latest.map(\.frameSequence)).count, 1)
        }
        background.stop()
        XCTAssertEqual(background.latest?.count, 2)
        let last = background.latest
        background.submit(source.next()!)
        XCTAssertEqual(background.latest, last)
    }
}
