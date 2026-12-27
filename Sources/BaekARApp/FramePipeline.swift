import BaekAR
import BaekARDataset
import BaekAREvaluation
import BaekARRendering
import Foundation

/// The id of the plane that shows --content or --window.
let contentID = 1

/// Direction of the head in radians, as in CMAttitude.
struct HeadAttitude: Equatable, Sendable {
    var yaw: Double
    var pitch: Double
}

/// Input, session and recording: everything the window and the headless run share.
final class FramePipeline {
    private let session: BaekARSession
    private let recorder: DatasetWriter?
    let markerImages: [RGBImage]
    private var headPointer = HeadPointer()
    /// Only with --hand-model.
    private let handTracker: HandTracker?

    init(_ options: Options) throws {
        var markers: [BaekARSession.Marker] = [], images: [RGBImage] = []
        for path in options.markers {
            let image: RGBImage
            do {
                image = try ImageFile.load(path)
            } catch {
                throw UsageError(description: "--marker \(path): " + ((error as? ImageDecodingError).map { "\($0)" } ?? error.localizedDescription))
            }
            images.append(image)
            markers.append(.init(name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, image: image.gray))
        }
        markerImages = images
        session = try BaekARSession(markers: markers)
        handTracker = try options.handModel.map { path in
            guard let data = FileManager.default.contents(atPath: path), let tracker = HandTracker([UInt8](data)) else {
                throw UsageError(description: "--hand-model \(path): not a file of tools/models/convert_hand.py")
            }
            return tracker
        }
        recorder = try options.record.map {
            try DatasetWriter(directory: URL(fileURLWithPath: $0, isDirectory: true), device: "BaekARApp", poseSource: "none")
        }
    }

    /// Puts the content on the first marker, slightly in front of it.
    func addContent(aspect: Double) {
        guard session.scene.planes.isEmpty else { return }
        let height = min(1.2, 1.6 / aspect)
        session.scene.add(ContentPlane(id: contentID, center: Vec3(0, 0, -0.1), width: height * aspect, height: height))
    }

    func process(_ frame: Frame, hand: HandLandmarks? = nil, head: HeadAttitude? = nil, press: Point2? = nil) throws -> FrameResult {
        let gray = frame.image.gray
        if let recorder {
            let png = PNGEncoder.encodeRGB8(width: gray.width, height: gray.height, pixels: frame.image.pixels)
            try recorder.append(DatasetFrame(timestamp: frame.timestamp, rgb: EncodedImage(data: png, fileExtension: "png"),
                                             intrinsics: frame.intrinsics ?? .typical(width: gray.width, height: gray.height),
                                             depth: nil, pose: frame.referencePose))
        }
        let gaze = head.map { headPointer.update(yaw: $0.yaw, pitch: $0.pitch, width: gray.width, height: gray.height) }
        return session.update(gray, camera: frame.intrinsics, motion: frame.motion, hand: handTracker?.update(frame.image) ?? hand, gaze: gaze, press: press)
    }

    func finish() throws { try recorder?.finish() }

    /// nil when the input is a camera.
    func offlineSource(_ input: Options.Input) throws -> (any FrameSource)? {
        switch input {
        case .camera: nil
        case .simulation: SyntheticFrameSource(markers: markerImages)
        case .replay(let path): try DatasetReader(directory: URL(fileURLWithPath: path, isDirectory: true))
        }
    }
}

func writePNG(_ image: RGBImage, to path: String) throws {
    try PNGEncoder.encodeRGB8(width: image.width, height: image.height, pixels: image.pixels).write(to: URL(fileURLWithPath: path))
}

/// Runs without a window and prints one line per second of input.
func runHeadless(_ options: Options) throws {
    let pipeline = try FramePipeline(options)
    var contents: [Int: RGBImage] = [:]
    if let path = options.content {
        let image = try ImageFile.load(path)
        contents[contentID] = image
        pipeline.addContent(aspect: Double(image.width) / Double(image.height))
    }
    guard let source = try pipeline.offlineSource(options.input) else { return }
    // A simulation has no end of its own.
    let limit = options.frames ?? (options.input == .simulation ? 300 : Int.max)
    var frames = 0, withMarker = 0, last: (frame: Frame, result: FrameResult)?
    while frames < limit, let frame = try source.next() {
        let result = try pipeline.process(frame)
        frames += 1
        if !result.markers.isEmpty { withMarker += 1 }
        if frames % 30 == 1 {
            let places = result.markers.map { m in
                "\(m.name) at (" + [m.pose.t.x, m.pose.t.y, m.pose.t.z].map { String(format: "%.2f", $0) }.joined(separator: ", ") + ")"
            }
            print("frame \(frames): \(places.isEmpty ? "no marker" : places.joined(separator: "; "))")
        }
        last = (frame, result)
    }
    try pipeline.finish()
    print("\(frames) frames, marker found in \(withMarker)")
    if let path = options.screenshot, let last {
        try writePNG(SoftwareRenderer.draw(last.result.drawCommands(), contents: contents, on: last.frame.image), to: path)
        print("wrote \(path)")
    }
}
