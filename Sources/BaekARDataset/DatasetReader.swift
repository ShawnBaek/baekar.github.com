import Foundation

public struct DatasetReaderError: Error, CustomStringConvertible {
    public var description: String
}

/// Reads a BaekAR dataset folder (docs/dataset-format.md, version 1).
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
    private var index = 0

    public init(directory: URL) throws {
        self.directory = directory
        name = "dataset \(directory.lastPathComponent)"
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
            // The table comes with the dataset: it must not lead outside it.
            for path in [f[1], f[2]] where path.hasPrefix("/") || path.split(separator: "/").contains("..") {
                throw DatasetReaderError(description: "frames.csv:\(line): path \(path) leaves the dataset")
            }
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
    }

    public func next() throws -> Frame? {
        guard index < rows.count else { return nil }
        let row = rows[index]
        index += 1
        let image = try ImageFile.decode(Data(contentsOf: directory.appendingPathComponent(row.rgb)))
        return Frame(image: image, sequence: UInt64(index), timestamp: row.timestamp, intrinsics: intrinsics, referencePose: row.pose)
    }

    /// Depth of a frame, if it was recorded.
    public func depth(at index: Int) throws -> DepthMillimetres? {
        guard !rows[index].depth.isEmpty else { return nil }
        let d = try PNGDecoder.decodeGray16(Data(contentsOf: directory.appendingPathComponent(rows[index].depth)))
        return DepthMillimetres(width: d.width, height: d.height, values: d.pixels)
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
