#if os(macOS)
import AVFoundation
import AppKit
import BaekAR
import BaekARDataset
import BaekARRendering
import MetalKit
import ScreenCaptureKit
import Synchronization

/// Opens the window and returns when the app quits.
@MainActor
func runWindow(_ options: Options) throws {
    let app = NSApplication.shared
    let delegate = try WindowApp(options)
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}

/// What the user interface tells the tracking thread.
private struct UserInput: Sendable {
    /// Held mouse button, in frame pixels.
    var press: Point2?
    var contentAspect: Double?
    /// From the headphones.
    var head: HeadAttitude?
}

private struct ProcessedFrame: Sendable {
    var frame: Frame
    var result: FrameResult
}

@MainActor
private final class WindowApp: NSObject, NSApplicationDelegate, MTKViewDelegate {
    private let options: Options
    private let pipeline: FramePipeline
    private let worker: LatestFrameWorker<CapturedFrame, ProcessedFrame>
    private let controls: LockedValue<UserInput>
    private let renderer: MetalRenderer
    private let view: PointerView
    private var window: NSWindow?
    private var camera: CameraCapture?
    private var offline: (any FrameSource)?
    private var content: RGBImage?
    private let windowStream = WindowCapture()
    private var stream: SCStream?
    private var headphones: HeadphoneMotion?
    private var shown: (sequence: UInt64, count: Int) = (0, 0)

    init(_ options: Options) throws {
        self.options = options
        let pipeline = try FramePipeline(options), controls = LockedValue(UserInput())
        self.pipeline = pipeline
        self.controls = controls
        offline = try pipeline.offlineSource(options.input)

        // The pipeline belongs to the worker until the worker has stopped.
        nonisolated(unsafe) let tracking = pipeline
        let usesHand = options.hand && options.handModel == nil
        worker = LatestFrameWorker { input in
            let c = controls.value, image = input.frame.image
            if let aspect = c.contentAspect { tracking.addContent(aspect: aspect) }
            let hand = usesHand ? input.buffer.flatMap { VisionHandDetector().detect($0, width: image.width, height: image.height) } : nil
            do {
                return ProcessedFrame(frame: input.frame, result: try tracking.process(input.frame, hand: hand, head: c.head, press: c.press))
            } catch {
                fatalError("BaekARApp: cannot record: \(error)")
            }
        }

        renderer = try MetalRenderer(pixelFormat: .bgra8Unorm)
        view = PointerView(frame: NSRect(x: 0, y: 0, width: 960, height: 720), device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = offline == nil ? 60 : 30
        super.init()
        view.delegate = self
        view.onPointer = { [weak self] in self?.point($0) }
        if let path = options.content {
            let image = try ImageFile.load(path)
            content = image
            renderer.setContent(contentID, image, version: 0)
            controls.update { $0.contentAspect = Double(image.width) / Double(image.height) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "BaekAR"
        window.contentView = view
        window.contentAspectRatio = NSSize(width: 4, height: 3)
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        makeMenu()
        NSApplication.shared.activate()
        if offline == nil { Task { await startCamera() } }
        if options.head { startHeadphones() }
        if let text = options.window { Task { await startWindowCapture(text) } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        camera?.stop()
        headphones?.stop()
        worker.stop()
        do {
            try pipeline.finish()
            if let path = options.screenshot, let last = worker.latest {
                var images: [Int: RGBImage] = [:]
                images[contentID] = windowStream.latest.image ?? content
                try writePNG(SoftwareRenderer.draw(last.result.drawCommands(), contents: images, on: last.frame.image), to: path)
            }
        } catch {
            report("\(error)")
        }
    }

    // MARK: Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        do {
            if let source = offline {
                guard let frame = try source.next() else { return NSApplication.shared.terminate(nil) }
                worker.submit(CapturedFrame(frame: frame, buffer: nil))
            }
        } catch {
            report("\(error)")
            return NSApplication.shared.terminate(nil)
        }
        if let image = windowStream.latest.image {
            renderer.setContent(contentID, image, version: windowStream.latest.version)
            controls.update { $0.contentAspect = Double(image.width) / Double(image.height) }
        }
        guard let latest = worker.latest else { return }
        let image = latest.frame.image
        if shown.count == 0 { window?.contentAspectRatio = NSSize(width: image.width, height: image.height) }
        renderer.draw(image, latest.result.drawCommands(), in: view)
        if latest.result.frameSequence != shown.sequence {
            shown = (latest.result.frameSequence, shown.count + 1)
            if let limit = options.frames, shown.count >= limit { NSApplication.shared.terminate(nil) }
        }
    }

    /// `p` is a position in the view from 0 to 1, top left first; nil when released.
    private func point(_ p: Point2?) {
        guard let image = worker.latest?.frame.image else { return }
        let press = p.map { Point2($0.x * Double(image.width) - 0.5, $0.y * Double(image.height) - 0.5) }
        controls.update { $0.press = press }
    }

    // MARK: Camera and window capture

    private func startCamera() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            return alert("BaekAR may not use the camera",
                         "Allow it in System Settings > Privacy & Security > Camera, then open BaekAR again.")
        }
        let devices = CameraCapture.devices
        var device = AVCaptureDevice.default(for: .video)
        if case .camera(let number?) = options.input { device = number < devices.count ? devices[number] : nil }
        guard let device else {
            return alert("No camera", "Connect a camera or an iPhone, or run with --simulate. Cameras found: "
                + (devices.isEmpty ? "none" : devices.enumerated().map { "\($0) \($1.localizedName)" }.joined(separator: ", ")))
        }
        camera = CameraCapture { [worker] in worker.submit($0) }
        use(device.uniqueID)
    }

    private func use(_ id: String) {
        camera?.use(id) { [weak self] message in
            Task { @MainActor in self?.alert("The camera could not be started", message) }
        }
    }

    private func startHeadphones() {
        let motion = HeadphoneMotion { [controls] head in controls.update { $0.head = head } }
        guard motion.isAvailable else {
            return alert("No head tracking", "Connect AirPods or other headphones with motion sensors and allow it in "
                + "System Settings > Privacy & Security > Motion & Fitness.")
        }
        headphones = motion
        motion.start()
    }

    private func startWindowCapture(_ text: String) async {
        do {
            if text.isEmpty {
                print("Windows that can be shown, for --window TEXT:")
                for name in try await WindowCapture.list() { print("  \(name)") }
            } else {
                stream = try await windowStream.start(matching: text)
            }
        } catch let error as UsageError {
            alert("No window to show", error.description)
        } catch {
            alert("The window could not be captured", error.localizedDescription
                + "\nBaekAR needs System Settings > Privacy & Security > Screen Recording.")
        }
    }

    // MARK: Menu and messages

    private func makeMenu() {
        let bar = NSMenu(), appItem = NSMenuItem(), appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit BaekAR", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        bar.addItem(appItem)
        if offline == nil {
            let item = NSMenuItem(), menu = NSMenu(title: "Camera")
            for device in CameraCapture.devices {
                let entry = menu.addItem(withTitle: device.localizedName, action: #selector(selectCamera(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = device.uniqueID
            }
            item.submenu = menu
            bar.addItem(item)
        }
        NSApplication.shared.mainMenu = bar
    }

    @objc private func selectCamera(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { use(id) }
    }

    private func alert(_ title: String, _ text: String) {
        report("\(title). \(text)")
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    private func report(_ text: String) { FileHandle.standardError.write(Data("BaekARApp: \(text)\n".utf8)) }
}

/// A value shared between threads.
private final class LockedValue<Value: Sendable>: Sendable {
    private let storage: Mutex<Value>
    init(_ value: Value) { storage = Mutex(value) }
    var value: Value { storage.withLock { $0 } }
    func update(_ body: (inout Value) -> Void) { storage.withLock { body(&$0) } }
}

/// Reports where the mouse button is held.
private final class PointerView: MTKView {
    var onPointer: ((Point2?) -> Void)?

    private func position(_ event: NSEvent) -> Point2 {
        let p = convert(event.locationInWindow, from: nil)
        return Point2(p.x / max(1, bounds.width), 1 - p.y / max(1, bounds.height))
    }

    override func mouseDown(with event: NSEvent) { onPointer?(position(event)) }
    override func mouseDragged(with event: NSEvent) { onPointer?(position(event)) }
    override func mouseUp(with event: NSEvent) { onPointer?(nil) }
}
#endif
