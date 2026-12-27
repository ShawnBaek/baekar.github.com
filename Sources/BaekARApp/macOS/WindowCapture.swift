#if os(macOS)
import BaekAR
import ScreenCaptureKit
import Synchronization

/// The live pixels of another app's window: the thesis's window-as-3D.
final class WindowCapture: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    /// The newest image and how many came before it.
    private let newest = Mutex<(image: RGBImage?, version: Int)>((nil, 0))
    private let queue = DispatchQueue(label: "baekar.window")

    var latest: (image: RGBImage?, version: Int) { newest.withLock { $0 } }

    private static func windows() async throws -> [SCWindow] {
        try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true).windows.filter {
            $0.frame.width >= 100 && $0.frame.height >= 100 && $0.owningApplication?.processID != getpid()
        }
    }

    private static func label(_ w: SCWindow) -> String {
        "\(w.owningApplication?.applicationName ?? "?"): \(w.title ?? "(no title)")"
    }

    static func list() async throws -> [String] { try await windows().map(label) }

    /// Starts showing the first window whose app or title contains `text`.
    @MainActor
    func start(matching text: String) async throws -> SCStream {
        guard let window = try await Self.windows().first(where: { Self.label($0).localizedCaseInsensitiveContains(text) }) else {
            throw UsageError(description: "--window \(text): no open window matches; run with --window alone to list them")
        }
        let configuration = SCStreamConfiguration()
        let scale = min(1, 1280 / max(window.frame.width, window.frame.height))
        configuration.width = Int(window.frame.width * scale)
        configuration.height = Int(window.frame.height * scale)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.queueDepth = 3
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        return stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer), let image = RGBImage(bgra: buffer) else { return }
        newest.withLock { $0 = (image, $0.version + 1) }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        FileHandle.standardError.write(Data("BaekARApp: window capture stopped: \(error.localizedDescription)\n".utf8))
    }
}
#endif
