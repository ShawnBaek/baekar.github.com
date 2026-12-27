import Foundation

public struct DatasetReaderError: Error, CustomStringConvertible {
    public var description: String
}

/// Reads a recording folder: the BaekAR format (docs/dataset-format.md, version 1), TUM RGB-D,
/// EuRoC MAV, or plain images in name order.
public final class DatasetReader: FrameSource {
    private struct Metadata: Decodable {
        struct Camera: Decodable {
            var fx, fy, cx, cy: Double
            var width, height: Int
            var distortion: [Double]?
        }
        var format: String
        var version: Int
        var device: String?
        var intrinsics: Camera?
    }

    private struct Row {
        var timestamp: Double
        var rgb: String
        var depth: String
        var pose: Pose?
    }

    public let name: String
    public let device: String
    public let intrinsics: Intrinsics?
    public let imu: [ImuSample]
    public var count: Int { rows.count }
    private let directory: URL
    private let rows: [Row]
    private let depthPerMillimetre: Double
    private let orientations: OrientationHistory
    private let cameraFromDevice: Mat3
    private var index = 0, imuIndex = 0

    /// Opens a folder and detects its layout from the files in it.
    public convenience init(directory: URL) throws {
        func has(_ path: String) -> Bool { FileManager.default.fileExists(atPath: directory.appendingPathComponent(path).path) }
        if has("baekar_dataset.json") {
            try self.init(baekar: directory)
        } else if has("rgb.txt") {
            try self.init(tum: directory)
        } else if has("mav0/cam0/data.csv") {
            try self.init(euroc: directory)
        } else {
            try self.init(images: directory)
        }
    }

    /// Plain images, taken as 30 frames per second.
    private init(images directory: URL) throws {
        self.directory = directory
        name = "images \(directory.lastPathComponent)"
        device = ""
        depthPerMillimetre = 1
        intrinsics = nil
        imu = []
        orientations = OrientationHistory()
        cameraFromDevice = .identity
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { ["png", "jpg", "jpeg"].contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }.sorted()
        guard !files.isEmpty else {
            throw DatasetReaderError(description: "\(directory.path) is not a recording. Expected baekar_dataset.json (BaekAR), rgb.txt (TUM RGB-D), mav0/cam0/data.csv (EuRoC), or PNG and JPEG images")
        }
        rows = files.enumerated().map { Row(timestamp: Double($0.offset) / 30, rgb: $0.element, depth: "", pose: nil) }
    }

    /// The BaekAR format.
    private init(baekar directory: URL) throws {
        self.directory = directory
        name = "dataset \(directory.lastPathComponent)"
        depthPerMillimetre = 1
        let metadata = try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: directory.appendingPathComponent("baekar_dataset.json")))
        guard metadata.format == "baekar-dataset", metadata.version == 1 else {
            throw DatasetReaderError(description: "unsupported dataset \(metadata.format) version \(metadata.version)")
        }
        device = metadata.device ?? ""
        intrinsics = metadata.intrinsics.map {
            Intrinsics(fx: $0.fx, fy: $0.fy, cx: $0.cx, cy: $0.cy, width: $0.width, height: $0.height,
                       distortion: $0.distortion ?? [0, 0, 0, 0, 0])
        }
        rows = try Self.table(directory.appendingPathComponent("frames.csv"), columns: 10).map { line, f in
            guard let timestamp = Double(f[0]), !f[1].isEmpty else { throw DatasetReaderError(description: "frames.csv:\(line): bad row") }
            for path in [f[1], f[2]] { try Self.checkInside(path, "frames.csv:\(line)") }
            let v = f[3...9].compactMap { Double($0) }
            guard v.count == 7 || f[3...9].allSatisfy(\.isEmpty) else { throw DatasetReaderError(description: "frames.csv:\(line): bad pose") }
            return Row(timestamp: timestamp, rgb: f[1], depth: f[2],
                       pose: v.count == 7 ? Pose(quaternion: (v[3], v[4], v[5], v[6]), translation: Vec3(v[0], v[1], v[2])) : nil)
        }
        let imuFile = directory.appendingPathComponent("imu.csv")
        imu = !FileManager.default.fileExists(atPath: imuFile.path) ? [] : try Self.table(imuFile, columns: 7).map { line, f in
            let v = f.compactMap { Double($0) }
            guard v.count == 7 else { throw DatasetReaderError(description: "imu.csv:\(line): bad row") }
            return ImuSample(timestamp: v[0], gyro: (v[1], v[2], v[3]), accel: (v[4], v[5], v[6]))
        }
        cameraFromDevice = .backCameraFromDevice()
        orientations = Self.integrate(imu, cameraFromDevice: cameraFromDevice)
    }

    /// TUM RGB-D: images, depth and poses have their own clocks and are paired by time.
    private init(tum directory: URL) throws {
        self.directory = directory
        name = "TUM RGB-D \(directory.lastPathComponent)"
        device = "Kinect"
        depthPerMillimetre = 5
        imu = []
        orientations = OrientationHistory()
        cameraFromDevice = .identity
        // Published calibration of each sequence family.
        func camera(_ fx: Double, _ fy: Double, _ cx: Double, _ cy: Double, _ distortion: [Double] = [0, 0, 0, 0, 0]) -> Intrinsics {
            Intrinsics(fx: fx, fy: fy, cx: cx, cy: cy, width: 640, height: 480, distortion: distortion)
        }
        let path = directory.path
        intrinsics = if path.contains("freiburg1") { camera(517.3, 516.5, 318.6, 255.3, [0.2624, -0.9531, -0.0054, 0.0026, 1.1633]) }
            else if path.contains("freiburg2") { camera(520.9, 521.0, 325.1, 249.7, [0.2312, -0.7849, -0.0033, -0.0001, 0.9172]) }
            else if path.contains("freiburg3") { camera(535.4, 539.2, 320.1, 247.6) }
            else { camera(525, 525, 319.5, 239.5) }

        func list(_ file: String) throws -> [(time: Double, value: String)] {
            try Self.lines(directory.appendingPathComponent(file), separator: " ", atLeast: 2).map { line, f in
                guard let t = Double(f[0]) else { throw DatasetReaderError(description: "\(file):\(line): bad row") }
                try Self.checkInside(f[1], "\(file):\(line)")
                return (t, f[1])
            }.sorted { $0.time < $1.time }
        }
        let depth = FileManager.default.fileExists(atPath: directory.appendingPathComponent("depth.txt").path) ? try list("depth.txt") : []
        let truth = try Self.poses(directory.appendingPathComponent("groundtruth.txt"), separator: " ", secondsPerUnit: 1, scalarFirst: false)
        rows = try list("rgb.txt").map { image in
            Row(timestamp: image.time, rgb: image.value, depth: Self.nearest(depth, to: image.time, within: 0.02) ?? "",
                pose: Self.nearest(truth, to: image.time, within: 0.02))
        }
    }

    /// EuRoC MAV: the left camera, with the body's pose moved to the camera.
    private init(euroc directory: URL) throws {
        self.directory = directory
        name = "EuRoC \(directory.lastPathComponent)"
        device = "EuRoC MAV"
        depthPerMillimetre = 1
        let mav = directory.appendingPathComponent("mav0")
        let calibration = try String(contentsOf: mav.appendingPathComponent("cam0/sensor.yaml"), encoding: .utf8)
        let k = Self.numbers(calibration, "intrinsics"), size = Self.numbers(calibration, "resolution")
        let distortion = Self.numbers(calibration, "distortion_coefficients"), m = Self.numbers(calibration, "T_BS")
        guard k.count == 4, size.count == 2, size.allSatisfy({ $0 >= 1 && $0 < 100_000 }), m.count == 16 else {
            throw DatasetReaderError(description: "cam0/sensor.yaml: intrinsics, resolution or T_BS is missing")
        }
        intrinsics = Intrinsics(fx: k[0], fy: k[1], cx: k[2], cy: k[3], width: Int(size[0]), height: Int(size[1]),
                                distortion: Array((distortion + [0, 0, 0, 0, 0]).prefix(5)))
        let bodyFromCamera = Pose(rotation: [m[0], m[1], m[2], m[4], m[5], m[6], m[8], m[9], m[10]], translation: [m[3], m[7], m[11]])
        let truth = try Self.poses(mav.appendingPathComponent("state_groundtruth_estimate0/data.csv"), separator: ",",
                                   secondsPerUnit: 1e-9, scalarFirst: true)
        rows = try Self.lines(mav.appendingPathComponent("cam0/data.csv"), separator: ",", atLeast: 2).map { line, f in
            guard let t = Double(f[0]) else { throw DatasetReaderError(description: "cam0/data.csv:\(line): bad row") }
            try Self.checkInside(f[1], "cam0/data.csv:\(line)")
            return Row(timestamp: t * 1e-9, rgb: "mav0/cam0/data/" + f[1], depth: "",
                       pose: Self.nearest(truth, to: t * 1e-9, within: 0.01).map { $0 * bodyFromCamera })
        }.sorted { $0.timestamp < $1.timestamp }
        let imuFile = mav.appendingPathComponent("imu0/data.csv")
        imu = !FileManager.default.fileExists(atPath: imuFile.path) ? [] : try Self.lines(imuFile, separator: ",", atLeast: 7).map { line, f in
            let v = f.prefix(7).compactMap { Double($0) }
            guard v.count == 7 else { throw DatasetReaderError(description: "imu0/data.csv:\(line): bad row") }
            return ImuSample(timestamp: v[0] * 1e-9, gyro: (v[1], v[2], v[3]), accel: (v[4], v[5], v[6]))
        }.sorted { $0.timestamp < $1.timestamp }
        cameraFromDevice = bodyFromCamera.r.transpose
        orientations = Self.integrate(imu, cameraFromDevice: cameraFromDevice)
    }

    public func next() throws -> Frame? {
        guard index < rows.count else { return nil }
        let row = rows[index]
        index += 1
        let image = try ImageFile.decode(Data(contentsOf: directory.appendingPathComponent(row.rgb)))
        // One reading past the frame, so that it lies between two.
        var accelerations: [AccelerationReading] = []
        while imuIndex < imu.count, imuIndex == 0 || imu[imuIndex - 1].timestamp < row.timestamp {
            let s = imu[imuIndex]
            accelerations.append(AccelerationReading(time: s.timestamp, value: cameraFromDevice * Vec3(s.accel.x, s.accel.y, s.accel.z)))
            imuIndex += 1
        }
        return Frame(image: image, sequence: UInt64(index), timestamp: row.timestamp, intrinsics: intrinsics,
                     motion: orientations.motion(at: row.timestamp), accelerations: accelerations, referencePose: row.pose)
    }

    /// Depth of a frame, if it was recorded.
    public func depth(at index: Int) throws -> DepthMillimetres? {
        guard !rows[index].depth.isEmpty else { return nil }
        let d = try PNGDecoder.decodeGray16(Data(contentsOf: directory.appendingPathComponent(rows[index].depth)))
        let values = depthPerMillimetre == 1 ? d.pixels : d.pixels.map { UInt16((Double($0) / depthPerMillimetre).rounded()) }
        return DepthMillimetres(width: d.width, height: d.height, values: values)
    }

    private static func integrate(_ imu: [ImuSample], cameraFromDevice: Mat3) -> OrientationHistory {
        var history = OrientationHistory(duration: .infinity)
        for s in imu { history.add(gyro: cameraFromDevice * Vec3(s.gyro.x, s.gyro.y, s.gyro.z), at: s.timestamp) }
        return history
    }

    /// A table comes with the dataset: it must not lead outside it.
    private static func checkInside(_ path: String, _ place: String) throws {
        if path.hasPrefix("/") || path.split(separator: "/").contains("..") {
            throw DatasetReaderError(description: "\(place): path \(path) leaves the dataset")
        }
    }

    /// Rows of a table whose comments start with #, with their line numbers.
    private static func lines(_ url: URL, separator: Character, atLeast columns: Int) throws -> [(Int, [String])] {
        try String(contentsOf: url, encoding: .utf8).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated()
            .compactMap { number, line in
                let line = line.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { return nil }
                let fields = line.split(separator: separator, omittingEmptySubsequences: separator == " ")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard fields.count >= columns else {
                    throw DatasetReaderError(description: "\(url.lastPathComponent):\(number + 1): expected \(columns) columns")
                }
                return (number + 1, fields)
            }
    }

    /// Time, position and quaternion per row; none if the recording has no ground truth.
    private static func poses(_ url: URL, separator: Character, secondsPerUnit: Double, scalarFirst: Bool) throws -> [(time: Double, value: Pose)] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try lines(url, separator: separator, atLeast: 8).map { line, f in
            let v = f.prefix(8).compactMap { Double($0) }
            guard v.count == 8 else { throw DatasetReaderError(description: "\(url.lastPathComponent):\(line): bad pose") }
            let q = scalarFirst ? (v[5], v[6], v[7], v[4]) : (v[4], v[5], v[6], v[7])
            return (v[0] * secondsPerUnit, Pose(quaternion: q, translation: Vec3(v[1], v[2], v[3])))
        }.sorted { $0.time < $1.time }
    }

    /// The entry closest in time. `items` is sorted by time.
    private static func nearest<T>(_ items: [(time: Double, value: T)], to time: Double, within limit: Double) -> T? {
        var low = 0, high = items.count
        while low < high {
            let middle = (low + high) / 2
            if items[middle].time < time { low = middle + 1 } else { high = middle }
        }
        let best = [low - 1, low].filter(items.indices.contains).min { abs(items[$0].time - time) < abs(items[$1].time - time) }
        return best.flatMap { abs(items[$0].time - time) <= limit ? items[$0].value : nil }
    }

    /// Numbers of the first list after `key:` in EuRoC's sensor.yaml.
    private static func numbers(_ yaml: String, _ key: String) -> [Double] {
        guard let start = yaml.range(of: key + ":"), let open = yaml[start.upperBound...].firstIndex(of: "["),
              let close = yaml[open...].firstIndex(of: "]") else { return [] }
        return yaml[yaml.index(after: open)..<close].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Rows after the header, with their line numbers.
    private static func table(_ url: URL, columns: Int) throws -> [(Int, [String])] {
        let text = try String(contentsOf: url, encoding: .utf8)
        return try text.split(whereSeparator: \.isNewline).enumerated().dropFirst().map { number, line in
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count == columns else {
                throw DatasetReaderError(description: "\(url.lastPathComponent):\(number + 1): expected \(columns) columns")
            }
            return (number + 1, fields)
        }
    }
}
