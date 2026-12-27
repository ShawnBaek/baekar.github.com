import BaekARCore
import BaekARImageIO
@testable import BaekARVision
import XCTest

final class NeuralNetworkTests: XCTestCase {
    private struct Layer { var kind: UInt32, inputs: [UInt32] = [0], settings: [UInt32] = [], weights: [Float] = [] }

    /// Writes a file as described at `NeuralNetwork`. The last layer is the output.
    private func file(_ layers: [Layer], channels: UInt32) -> [UInt8] {
        var out = Array("BKNN".utf8)
        func add(_ v: UInt32) { for k in 0..<4 { out.append(UInt8(truncatingIfNeeded: v >> UInt32(8 * k))) } }
        [1, UInt32(layers.count), 1, channels, UInt32(layers.count)].forEach(add)
        for l in layers {
            ([l.kind, UInt32(l.inputs.count), UInt32(l.settings.count), UInt32(l.weights.count)] + l.inputs + l.settings).forEach(add)
            for w in l.weights {
                // To half precision; the tests use values it holds exactly.
                let bits = w.bitPattern, half = w == 0 ? 0 : UInt16(bits >> 16 & 0x8000) | UInt16(Int(bits >> 23 & 255) - 112) << 10 | UInt16(bits >> 13 & 1023)
                out += [UInt8(half & 255), UInt8(half >> 8)]
            }
            if l.weights.count % 2 == 1 { out += [0, 0] }
        }
        return out
    }

    private func values(_ count: Int, _ random: inout SplitMix64) -> [Float] { (0..<count).map { _ in Float(random.below(65) - 32) / 16 } }

    func testConvolutionsMatchTheirDefinition() throws {
        var random = SplitMix64(seed: 3)
        // outputs, inputs, height, width, stride, before, after, limits, separate
        for s in [[9, 3, 3, 3, 1, 1, 1, 0, 0], [16, 5, 3, 3, 2, 0, 1, 1, 0], [65, 8, 1, 1, 1, 0, 0, 2, 0], [2, 4, 5, 3, 2, 1, 2, 0, 0],
                  [12, 12, 5, 5, 2, 1, 2, 0, 1], [8, 8, 3, 3, 1, 1, 1, 2, 1]] {
            let (outputs, inputs, h, w, stride, before, after) = (s[0], s[1], s[2], s[3], s[4], s[5], s[6]), isSeparate = s[8] == 1
            let each = h * w * (isSeparate ? 1 : inputs), weights = values(outputs * (each + 1), &random)
            let network = try XCTUnwrap(NeuralNetwork(file([Layer(kind: 0, settings: s.map { UInt32($0) }, weights: weights)], channels: UInt32(inputs))))
            let input = Tensor(height: 11, width: 14, channels: inputs, values: values(11 * 14 * inputs, &random))
            let out = try XCTUnwrap(network.run(input)?.first)
            XCTAssertEqual([out.height, out.width, out.channels], [(11 + before + after - h) / stride + 1, (14 + before + after - w) / stride + 1, outputs])
            var worst: Float = 0
            for y in 0..<out.height { for x in 0..<out.width { for o in 0..<outputs {
                var sum = weights[outputs * each + o], k = o * each
                for v in 0..<h { for u in 0..<w { for i in 0..<(isSeparate ? 1 : inputs) {
                    let row = y * stride + v - before, column = x * stride + u - before
                    if row >= 0, column >= 0, row < 11, column < 14 { sum += weights[k] * input.values[(row * 14 + column) * inputs + (isSeparate ? o : i)] }
                    k += 1
                } } }
                if s[7] > 0 { sum = max(0, sum) }
                if s[7] == 2 { sum = min(6, sum) }
                worst = max(worst, abs(sum - out.values[(y * out.width + x) * outputs + o]))
            } } }
            XCTAssertLessThan(worst, 1e-3, "\(s)")
        }
    }

    private func run(_ layers: [Layer], _ input: Tensor) throws -> Tensor {
        try XCTUnwrap(NeuralNetwork(file(layers, channels: UInt32(input.channels)))?.run(input)?.first)
    }

    func testOtherLayers() throws {
        let a = Tensor(height: 2, width: 2, channels: 2, values: [1, -1, 2, -2, 3, -3, 6, -6])
        XCTAssertEqual(try run([Layer(kind: 2, settings: [2])], a).values, [3, -3])
        XCTAssertEqual(try run([Layer(kind: 2, settings: [0])], a).values, [3, -3])
        XCTAssertEqual(try run([Layer(kind: 8, settings: [2])], a).values, [6, -1])
        XCTAssertEqual(try run([Layer(kind: 3, inputs: [0, 0])], a).values, a.values.map { 2 * $0 })
        XCTAssertEqual(try run([Layer(kind: 6, settings: [2])], a).values, [1, 2, 3, 6, -1, -2, -3, -6])
        XCTAssertEqual(try run([Layer(kind: 7, weights: [0.5, 0.25])], a).values, [1, -0.25, 2, -0.5, 3, -0.75, 6, -1.5])
        XCTAssertEqual(try run([Layer(kind: 9, settings: [3])], a).values, [1, -1, 0, 2, -2, 0, 3, -3, 0, 6, -6, 0])
        let line = Tensor(height: 1, width: 2, channels: 1, values: [0, 4])
        XCTAssertEqual(try run([Layer(kind: 10, settings: [2])], line).values, [0, 1, 3, 4, 0, 1, 3, 4])
        XCTAssertEqual(try run([Layer(kind: 5)], line).values[0], 0.5, accuracy: 1e-6)
        XCTAssertEqual(try run([Layer(kind: 5)], line).values[1], 0.98201, accuracy: 1e-4)
        let normal = try run([Layer(kind: 1)], line).values
        XCTAssertEqual(normal[0], -1, accuracy: 1e-4)
        XCTAssertEqual(normal[1], 1, accuracy: 1e-4)
    }

    func testDamagedFilesAreRefused() {
        let good = file([Layer(kind: 0, settings: [4, 1, 3, 3, 1, 1, 1, 0, 0], weights: [Float](repeating: 1, count: 40)), Layer(kind: 3, inputs: [1, 1])], channels: 1)
        XCTAssertNotNil(NeuralNetwork(good))
        for n in 0..<good.count { XCTAssertNil(NeuralNetwork(Array(good[..<n]))) }
        XCTAssertNil(NeuralNetwork(good + [0]))
        // A changed file must not crash, whatever it says.
        var random = SplitMix64(seed: 9)
        let input = Tensor(height: 8, width: 8, channels: 1, values: [Float](repeating: 1, count: 64))
        for _ in 0..<3000 {
            var bad = good
            for _ in 0..<1 + random.below(3) { bad[random.below(bad.count)] = UInt8(random.below(256)) }
            _ = NeuralNetwork(bad)?.run(input)
        }
        XCTAssertNil(HandTracker(good))
        XCTAssertNil(HandTracker(good + good))
    }

    func testNextHandAreaTurnsWithTheHand() {
        // An upright hand: wrist below, fingers above.
        var p = [Point2](repeating: Point2(0, 0), count: 21)
        for f in 0..<5 { for j in 0..<4 { p[1 + 4 * f + j] = Point2(Double(f) * 20 - 40, -50 - Double(j) * 20) } }
        let upright = HandTracker.next(p)
        XCTAssertEqual(upright.angle, 0, accuracy: 0.1)
        let right = HandTracker.next(p.map { Point2(-$0.y + 300, $0.x + 200) })
        XCTAssertEqual(right.angle - upright.angle, Double.pi / 2, accuracy: 1e-9)
        XCTAssertEqual(right.size, upright.size, accuracy: 1e-9)
        XCTAssertEqual(right.centre.distance(to: Point2(-upright.centre.y + 300, upright.centre.x + 200)), 0, accuracy: 1e-9)
    }

    /// Needs the model, which is not in the repository: BAEKAR_HAND_MODEL=hand.baekarnet
    func testFindsAHandHoweverItIsTurned() throws {
        guard let path = ProcessInfo.processInfo.environment["BAEKAR_HAND_MODEL"] else { throw XCTSkip("BAEKAR_HAND_MODEL is not set") }
        let tracker = try XCTUnwrap(HandTracker([UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))))
        var image = try ImageFile.load("assets/image/hand.JPG")
        // Read off the photo.
        var places: [HandJoint: Point2] = [.wrist: Point2(131, 333), .thumbTip: Point2(249, 170), .indexTip: Point2(224, 62),
                                           .middleTip: Point2(158, 33), .ringTip: Point2(104, 47), .littleTip: Point2(23, 113)]
        for turn in 0..<4 {
            tracker.reset()
            for picture in 0..<3 {
                let hand = try XCTUnwrap(tracker.update(image), "turn \(turn), picture \(picture)")
                for (joint, place) in places { XCTAssertLessThan(hand.joints[joint]!.position.distance(to: place), 10, "\(joint), turn \(turn), picture \(picture)") }
            }
            // A quarter turn clockwise.
            let (w, h) = (image.width, image.height)
            var next = RGBImage(width: h, height: w)
            for y in 0..<h { for x in 0..<w { for c in 0..<3 { next.pixels[3 * (x * h + h - 1 - y) + c] = image.pixels[3 * (y * w + x) + c] } } }
            image = next
            places = places.mapValues { Point2(Double(h - 1) - $0.y, $0.x) }
        }
        tracker.reset()
        XCTAssertNil(tracker.update(RGBImage(width: 640, height: 480, gray: 120)))
    }
}
