#if os(macOS)
import AVFoundation
import BaekAR
import Synchronization

/// A camera frame with the buffer it came from, which Vision reads directly.
/// Unchecked because nobody writes to a delivered buffer.
struct CapturedFrame: @unchecked Sendable {
    var frame: Frame
    var buffer: CVPixelBuffer?
}

/// Any camera macOS offers, an iPhone (Continuity Camera) included.
/// Unchecked: `capture` is configured on `queue` only.
final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let capture = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "baekar.camera", qos: .userInteractive)
    private let sequence = Mutex<UInt64>(0)
    private let deliver: @Sendable (CapturedFrame) -> Void

    init(deliver: @escaping @Sendable (CapturedFrame) -> Void) {
        self.deliver = deliver
        super.init()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
    }

    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
                                         mediaType: .video, position: .unspecified).devices
    }

    /// Switches to the camera with this id and starts it.
    func use(_ id: String, failed: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            guard let device = AVCaptureDevice(uniqueID: id) else { return failed("the camera is no longer connected") }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                capture.beginConfiguration()
                capture.inputs.forEach(capture.removeInput)
                guard capture.canAddInput(input) else {
                    capture.commitConfiguration()
                    return failed("\(device.localizedName) cannot be used")
                }
                capture.addInput(input)
                if capture.outputs.isEmpty, capture.canAddOutput(output) { capture.addOutput(output) }
                capture.sessionPreset = capture.canSetSessionPreset(.vga640x480) ? .vga640x480 : .high
                capture.commitConfiguration()
                if !capture.isRunning { capture.startRunning() }
            } catch {
                failed(error.localizedDescription)
            }
        }
    }

    func stop() { queue.sync { capture.stopRunning() } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer), var image = RGBImage(bgra: buffer) else { return }
        // Tracking gains nothing from more pixels.
        if image.width > 960 {
            image = image.resized(width: 640, height: Int((640 * Double(image.height) / Double(image.width)).rounded()))
        }
        let number = sequence.withLock { s -> UInt64 in
            s += 1
            return s
        }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        deliver(CapturedFrame(frame: Frame(image: image, sequence: number, timestamp: time), buffer: buffer))
    }
}
#endif
