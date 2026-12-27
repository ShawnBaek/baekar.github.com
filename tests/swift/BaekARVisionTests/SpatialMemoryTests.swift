import BaekARCore
import BaekAREvaluation
@testable import BaekARVision
import XCTest

final class SpatialMemoryTests: XCTestCase {
    /// 12 seconds are half a round through the room.
    private func learned(_ path: SyntheticRoomSource.Path, frames: Int = 360) throws -> (memory: SpatialMemory, run: MemoryBenchmark) {
        let memory = SpatialMemory()
        let run = try MemoryBenchmark.run(source: SyntheticRoomSource(path: path, noise: 4), memory: memory, frames: frames)
        XCTAssertLessThan(run.mapComparison.ate.rmse, 0.02)
        return (memory, run)
    }

    /// Another day: only the saved bytes, another way through the room, less light.
    func testRecognizesThePlaceOnReturn() throws {
        let (memory, run) = try learned(.orbit)
        memory.setAnchor("레시피", at: try XCTUnwrap(run.live.last).pose)
        let saved = memory.map.encoded()
        let again = SpatialMemory(map: try SpatialMap(encoded: saved))
        XCTAssertTrue(sameText(try XCTUnwrap(again.map.anchors.first).name, "레시피"))
        XCTAssertEqual(try XCTUnwrap(again.map.metresPerUnit), run.mapComparison.alignment.scale, accuracy: 0.05 * run.mapComparison.alignment.scale)
        let visit = try MemoryBenchmark.run(source: SyntheticRoomSource(path: .orbit, noise: 4, brightness: 0.6, start: 5), memory: again, frames: 90)
        XCTAssertLessThan(visit.framesToFirstPose, 5)
        XCTAssertGreaterThan(visit.trackedFrames, 80)
        XCTAssertLessThan(visit.errors(alignment: run.mapComparison.alignment).p95, 0.03)
        XCTAssertLessThan(again.map.cameraPoses.count, memory.map.cameraPoses.count + 4, "a known place is not learned twice")
    }

    /// A place that is not in the map must not be mistaken for one that is.
    func testDoesNotRecognizeAnotherPlace() throws {
        let (memory, _) = try learned(.wall)
        let before = memory.map.encoded(), again = SpatialMemory(map: memory.map)
        // The opposite side of the room.
        let visit = try MemoryBenchmark.run(source: SyntheticRoomSource(path: .orbit, noise: 4, start: 16), memory: again, frames: 90)
        XCTAssertEqual(visit.trackedFrames, 0)
        XCTAssertEqual(again.map.encoded(), before, "what is not connected stays out of the map")
        let gray = SyntheticRoomSource(path: .orbit, start: 16).next()!.image.gray
        XCTAssertEqual(again.update(gray, camera: visitCamera).state, .searching)
    }
    private let visitCamera = Intrinsics(fx: 576, fy: 576, cx: 320, cy: 240, width: 640, height: 480)

    /// Covered in one place, uncovered in another: the same map goes on.
    func testComesBackAfterItWasLost() throws {
        let (memory, run) = try learned(.orbit)
        let dark = GrayImage(width: 640, height: 480, fill: 20)
        XCTAssertEqual(memory.update(dark, camera: visitCamera).state, .searching)
        XCTAssertNil(memory.update(dark, camera: visitCamera).pose)
        let visit = try MemoryBenchmark.run(source: SyntheticRoomSource(path: .orbit, noise: 4, start: 3), memory: memory, frames: 60)
        XCTAssertLessThan(visit.framesToFirstPose, 5)
        XCTAssertLessThan(visit.errors(alignment: run.mapComparison.alignment).p95, 0.03)
    }

    func testLearningCanBeSwitchedOff() throws {
        let (memory, _) = try learned(.orbit)
        var settings = SpatialMemory.Settings()
        settings.isLearning = false
        let again = SpatialMemory(map: memory.map, settings: settings), bytes = memory.map.encoded()
        let visit = try MemoryBenchmark.run(source: SyntheticRoomSource(path: .walk, noise: 4, start: 3), memory: again, frames: 90)
        XCTAssertGreaterThan(visit.trackedFrames, 60)
        XCTAssertEqual(again.map.encoded(), bytes)
    }

    func testAnchors() throws {
        let empty = SpatialMemory()
        empty.setAnchor("a", at: Pose())
        XCTAssertTrue(empty.map.anchors.isEmpty, "there is no place yet")
        let (memory, _) = try learned(.wall, frames: 60)
        memory.setAnchor("a", at: Pose())
        memory.setAnchor("b", at: Pose())
        memory.setAnchor("a", at: Pose(.identity, Vec3(1, 2, 3)))
        XCTAssertEqual(memory.map.anchors.map { $0.name }, ["b", "a"])
        XCTAssertEqual(memory.map.anchors[1].pose.t, Vec3(1, 2, 3))
        memory.removeAnchor("b")
        XCTAssertEqual(memory.map.anchors.count, 1)
    }

    // MARK: Parts

    /// A round trip whose size shrinks a little with every step, as with one camera.
    func testPoseGraphClosesALoop() {
        let n = 60, step = 2 * Double.pi / Double(n)
        func truth(_ i: Int) -> Similarity {
            let a = Double(i) * step
            return Similarity(r: Mat3(rotationVector: Vec3(0, -a, 0)), t: Vec3(10 * cos(a), 0, 10 * sin(a)))
        }
        var nodes = [truth(0)], edges: [PoseGraph.Edge] = []
        for i in 1..<n {
            var relation = truth(i - 1).inverse * truth(i)
            relation = relation * Similarity(s: 0.996, r: Mat3(rotationVector: Vec3(0.0005, 0.001, 0)))
            edges.append(.init(from: i - 1, to: i, relation: relation))
            nodes.append(nodes[i - 1] * relation)
        }
        func error(_ g: [Similarity]) -> Double { (0..<n).map { (g[$0].t - truth($0).t).length }.max()! }
        let before = error(nodes)
        edges.append(.init(from: 0, to: n - 1, relation: truth(0).inverse * truth(n - 1)))
        var graph = PoseGraph(nodes: nodes, edges: edges)
        graph.optimize()
        XCTAssertGreaterThan(before, 1.5)
        XCTAssertLessThan(error(graph.nodes), 0.25 * before)
        XCTAssertEqual(graph.nodes[0].t, truth(0).t)
    }

    func testEnvelopeSystemMatchesTheDenseOne() {
        var random = SplitMix64(seed: 2)
        let n = 30, first = (0..<n).map { max(0, $0 == 25 ? 1 : $0 - random.below(6)) }
        var system = EnvelopeSystem(first: first), dense = [Double](repeating: 0, count: n * n)
        for i in 0..<n {
            system.b[i] = random.gaussian()
            for j in first[i]...i {
                let v = i == j ? 40 : random.gaussian()
                system.add(v, i, j)
                dense[i * n + j] = v
                dense[j * n + i] = v
            }
        }
        let b = system.b, x = system.solve(), y = solveLinearSystem(dense, b)
        for (p, q) in zip(x!, y!) { XCTAssertEqual(p, q, accuracy: 1e-9) }
    }

    private func checksum(_ bytes: [UInt8]) -> [UInt8] {
        var h: UInt32 = 2_166_136_261
        for v in bytes { h = (h ^ UInt32(v)) &* 16_777_619 }
        return ([0, 8, 16, 24] as [UInt32]).map { UInt8(truncatingIfNeeded: h >> $0) }
    }

    func testDamagedFilesAreRefused() throws {
        var (map, _) = (try learned(.wall, frames: 60).memory.map, 0)
        map.anchors = [.init(name: "x", pose: Pose(), note: "n", keyframe: 0)]
        let bytes = map.encoded()
        XCTAssertEqual(try SpatialMap(encoded: bytes).encoded().count, bytes.count)
        func reason(_ b: [UInt8]) -> SpatialMapError.Reason? {
            do throws(SpatialMapError) { _ = try SpatialMap(encoded: b); return nil } catch { return error.reason }
        }
        XCTAssertEqual(reason([]), .notAMap)
        XCTAssertEqual(reason([1, 2, 3, 4, 5, 6, 7, 8]), .notAMap)
        XCTAssertEqual(reason(Array(bytes.prefix(6))), .damaged)
        XCTAssertEqual(reason(Array(bytes.dropLast())), .damaged)
        // Version 1 had no notes: the last anchor ends without one.
        var older = Array(bytes.dropLast(4 + 5))
        older[5] = 1
        older += checksum(older)
        XCTAssertEqual(try SpatialMap(encoded: older).anchors.map { $0.note }, [""])
        var newer = bytes
        newer[5] = 9
        XCTAssertEqual(reason(newer), .unknownVersion)
        // With a right checksum, nonsense inside must still not crash.
        var random = SplitMix64(seed: 4)
        for _ in 0..<60 {
            var b = Array(bytes.dropLast(4))
            for _ in 0..<3 { b[random.below(2) == 0 ? 6 + random.below(60) : 6 + random.below(b.count - 6)] = UInt8(random.below(256)) }
            b += checksum(b)
            if let m = try? SpatialMap(encoded: b) {
                _ = SpatialMemory(map: m).update(SyntheticRoomSource(path: .wall).next()!.image.gray, camera: visitCamera)
            }
        }
    }

    func testRotationVectorNearHalfATurn() {
        for angle in [0.0, 1, 3, 3.1415, Double.pi] {
            for axis in [Vec3(1, 0, 0), Vec3(0, -1, 0), Vec3(1, -2, 3).normalized] {
                let r = Mat3(rotationVector: axis * angle)
                XCTAssertLessThan((r.transpose * Mat3(rotationVector: r.rotationVectorAnyAngle)).rotationAngleDegrees, 1e-4)
            }
        }
    }
}
