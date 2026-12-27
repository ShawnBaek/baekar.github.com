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

    /// The phone turns about the axis out of its screen; the camera looks the
    /// other way, so for it the turn has the opposite sign.
    func testMotionFromIMU() throws {
        let writer = try DatasetWriter(directory: directory, device: "phone", poseSource: "none")
        let k = Intrinsics(fx: 10, fy: 10, cx: 4, cy: 3, width: 8, height: 6)
        let png = PNGEncoder.encodeRGB8(width: 8, height: 6, pixels: [UInt8](repeating: 9, count: 144))
        for time in [1.0, 1.1, 3.0] {
            try writer.append(DatasetFrame(timestamp: time, rgb: EncodedImage(data: png, fileExtension: "png"), intrinsics: k, depth: nil, pose: nil))
        }
        try writer.append(imu: (0..<60).map { ImuSample(timestamp: 0.9 + Double($0) * 0.005, gyro: (0, 0, 2), accel: (0, 0, 0)) })
        try writer.finish()
        let reader = try DatasetReader(directory: directory)
        let a = try XCTUnwrap(reader.next()?.motion).orientation, b = try XCTUnwrap(reader.next()?.motion).orientation
        XCTAssertLessThan(((a.transpose * b).rotationVector - Vec3(0, 0, -0.2)).length, 1e-6)
        XCTAssertNil(try reader.next()?.motion, "no readings at that time")
    }

    /// Every reading comes with exactly one frame, in the camera's axes.
    func testAccelerationsFromIMU() throws {
        let writer = try DatasetWriter(directory: directory, device: "phone", poseSource: "none")
        let k = Intrinsics(fx: 10, fy: 10, cx: 4, cy: 3, width: 8, height: 6)
        let png = PNGEncoder.encodeRGB8(width: 8, height: 6, pixels: [UInt8](repeating: 9, count: 144))
        for time in [1.0, 1.1, 1.2] {
            try writer.append(DatasetFrame(timestamp: time, rgb: EncodedImage(data: png, fileExtension: "png"), intrinsics: k, depth: nil, pose: nil))
        }
        // Upright in portrait: gravity is felt along the phone's y axis.
        try writer.append(imu: [0.9, 0.98, 1.03, 1.08, 1.13, 1.18].map { ImuSample(timestamp: $0, gyro: (0, 0, 0), accel: (0, 9.8, 0)) })
        try writer.finish()
        let reader = try DatasetReader(directory: directory)
        var frames: [[AccelerationReading]] = []
        while let frame = try reader.next() { frames.append(frame.accelerations) }
        XCTAssertEqual(frames.map { $0.map(\.time) }, [[0.9, 0.98, 1.03], [1.08, 1.13], [1.18]])
        XCTAssertLessThan((frames[0][0].value - Vec3(-9.8, 0, 0)).length, 1e-9)
    }

    func testRejectsPathsOutsideTheDataset() throws {
        try write()
        let table = directory.appendingPathComponent("frames.csv")
        for path in ["../secret.png", "/etc/passwd", "rgb/../../x.png"] {
            try Data("timestamp,rgb,depth,tx,ty,tz,qx,qy,qz,qw\n1,\(path),,,,,,,,\n".utf8).write(to: table)
            XCTAssertThrowsError(try DatasetReader(directory: directory), path)
        }
    }

    private func write(_ files: [String: String]) throws {
        for (path, text) in files { try write(path, Data(text.utf8)) }
    }

    private func write(_ path: String, _ data: Data) throws {
        let url = directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func testReadsTUM() throws {
        directory.appendPathComponent("rgbd_dataset_freiburg1_test")
        for (i, name) in ["1.0", "1.1", "2.0"].enumerated() {
            try write("rgb/\(name).png", PNGEncoder.encodeRGB8(width: 2, height: 1, pixels: [UInt8](repeating: UInt8(i), count: 6)))
        }
        try write("depth/1.01.png", PNGEncoder.encodeGray16(width: 2, height: 1, pixels: [5000, 0]))
        // Out of order, with comments, and the last image without partners.
        try write(["rgb.txt": "# color images\n1.1 rgb/1.1.png\n1.0 rgb/1.0.png\n2.0 rgb/2.0.png\n",
                   "depth.txt": "# depth maps\n1.01 depth/1.01.png\n",
                   "groundtruth.txt": "# timestamp tx ty tz qx qy qz qw\n0.995 1 2 3 0 0 0 1\n1.105 4 5 6 0 0 1 0\n1.5 9 9 9 0 0 0 1\n"])
        let reader = try DatasetReader(directory: directory)
        var frames: [Frame] = []
        while let f = try reader.next() { frames.append(f) }
        XCTAssertEqual(frames.map(\.timestamp), [1.0, 1.1, 2.0])
        XCTAssertEqual(frames.map { $0.image.pixels[0] }, [0, 1, 2])
        XCTAssertEqual(frames.map(\.referencePose?.t), [Vec3(1, 2, 3), Vec3(4, 5, 6), nil])
        XCTAssertEqual(try XCTUnwrap(frames[1].referencePose).rotation, [-1, 0, 0, 0, -1, 0, 0, 0, 1])
        XCTAssertEqual(try reader.depth(at: 0)?.values, [1000, 0])
        XCTAssertNil(try reader.depth(at: 1))
        XCTAssertEqual(reader.intrinsics?.fx, 517.3)

        try write(["rgb.txt": "1.0 ../../secret.png\n"])
        XCTAssertThrowsError(try DatasetReader(directory: directory))
    }

    func testReadsEuRoC() throws {
        try write("mav0/cam0/data/1000000000.png", PNGEncoder.encodeRGB8(width: 4, height: 2, pixels: [UInt8](repeating: 7, count: 24)))
        try write([
            "mav0/cam0/data.csv": "#timestamp [ns],filename\r\n1000000000,1000000000.png\r\n",
            "mav0/cam0/sensor.yaml": """
                T_BS:
                  cols: 4
                  rows: 4
                  data: [0.0, -1.0, 0.0, 0.5,
                         1.0, 0.0, 0.0, 0.0,
                         0.0, 0.0, 1.0, 0.0,
                         0.0, 0.0, 0.0, 1.0]
                resolution: [4, 2]
                intrinsics: [458.654, 457.296, 367.215, 248.375] #fu, fv, cu, cv
                distortion_coefficients: [-0.28, 0.07, 0.0002, 0.00002]
                """,
            // The body is turned 180 degrees about z; the quaternion starts with w.
            "mav0/state_groundtruth_estimate0/data.csv": "#t,p,q,v\n1004000000,1,2,3,0,0,0,1,0,0,0\n",
            "mav0/imu0/data.csv": "#t,w,a\n1005000000,1,2,3,4,5,6\n1000000000,0,0,0,0,0,9.81\n",
        ])
        let reader = try DatasetReader(directory: directory)
        let frame = try XCTUnwrap(reader.next())
        XCTAssertEqual(frame.timestamp, 1, accuracy: 1e-9)
        XCTAssertEqual(frame.image.width, 4)
        XCTAssertEqual(frame.referencePose?.t, Vec3(0.5, 2, 3))  // body position plus the turned camera offset
        XCTAssertEqual(try XCTUnwrap(frame.referencePose).rotation, [0, 1, 0, -1, 0, 0, 0, 0, 1])
        XCTAssertEqual(reader.intrinsics?.distortion, [-0.28, 0.07, 0.0002, 0.00002, 0])
        XCTAssertEqual(reader.imu.map(\.accel.z), [9.81, 6])
        XCTAssertNil(try reader.next())
    }

    func testReadsPlainImagesInNameOrder() throws {
        for (name, value) in [("b.png", 2), ("a.PNG", 1)] {
            try write(name, PNGEncoder.encodeRGB8(width: 1, height: 1, pixels: [UInt8](repeating: UInt8(value), count: 3)))
        }
        try write(["notes.txt": "x"])
        let reader = try DatasetReader(directory: directory)
        XCTAssertEqual(try reader.next()?.image.pixels, [1, 1, 1])
        XCTAssertEqual(try reader.next()?.image.pixels, [2, 2, 2])
        XCTAssertNil(try reader.next())
    }

    func testUnknownFolderSaysWhatIsExpected() throws {
        try write(["readme.txt": "x"])
        XCTAssertThrowsError(try DatasetReader(directory: directory)) { XCTAssertTrue("\($0)".contains("rgb.txt"), "\($0)") }
    }
}
