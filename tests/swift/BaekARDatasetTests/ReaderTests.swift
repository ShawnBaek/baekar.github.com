import BaekARDataset
import XCTest

final class ReaderTests: XCTestCase {
    private var directory: URL!
    override func setUp() { directory = FileManager.default.temporaryDirectory.appendingPathComponent("baekar-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func write() throws {
        let writer = try DatasetWriter(directory: directory, device: "test \"phone\"", poseSource: "arkit")
        let k = Intrinsics(fx: 10, fy: 11, cx: 4, cy: 3, width: 8, height: 6)
        for i in 0..<3 {
            let png = PNGEncoder.encodeRGB8(width: 8, height: 6, pixels: [UInt8](repeating: UInt8(40 * i), count: 144))
            try writer.append(DatasetFrame(timestamp: Double(i) + 0.5, rgb: EncodedImage(data: png, fileExtension: "png"), intrinsics: k,
                                           depth: i == 1 ? DepthMillimetres(width: 2, height: 1, values: [1500, 0]) : nil,
                                           pose: i == 2 ? nil : Pose(.identity, Vec3(Double(i), 2, 3))))
        }
        try writer.append(imu: [ImuSample(timestamp: 0.6, gyro: (1, 2, 3), accel: (4, 5, 6))])
        try writer.finish()
    }

    func testReadsWhatTheWriterWrites() throws {
        try write()
        let reader = try DatasetReader(directory: directory)
        XCTAssertEqual(reader.device, "test \"phone\"")
        XCTAssertEqual(reader.count, 3)
        XCTAssertEqual(reader.imu.first?.accel.z, 6)
        var frames: [Frame] = []
        while let f = try reader.next() { frames.append(f) }
        XCTAssertEqual(frames.map(\.timestamp), [0.5, 1.5, 2.5])
        XCTAssertEqual(frames.map(\.sequence), [1, 2, 3])
        XCTAssertEqual(frames[2].image.pixels[0], 80)
        XCTAssertEqual(frames[1].referencePose?.t, Vec3(1, 2, 3))
        XCTAssertNil(frames[2].referencePose)
        XCTAssertEqual(frames[0].intrinsics?.fy, 11)
        XCTAssertNil(try reader.depth(at: 0))
        XCTAssertEqual(try reader.depth(at: 1)?.values, [1500, 0])
    }

    func testRejectsPathsOutsideTheDataset() throws {
        try write()
        let table = directory.appendingPathComponent("frames.csv")
        for path in ["../secret.png", "/etc/passwd", "rgb/../../x.png"] {
            try Data("timestamp,rgb,depth,tx,ty,tz,qx,qy,qz,qw\n1,\(path),,,,,,,,\n".utf8).write(to: table)
            XCTAssertThrowsError(try DatasetReader(directory: directory), path)
        }
    }
}
