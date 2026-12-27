#if os(macOS)
import CoreMotion
import Foundation

/// Direction of the head from AirPods and other headphones with motion sensors.
@MainActor
final class HeadphoneMotion {
    private let manager = CMHeadphoneMotionManager()
    private let onChange: @Sendable (HeadAttitude?) -> Void

    /// - Parameter onChange: called on a background queue; nil when the
    ///   headphones stop reporting.
    init(onChange: @escaping @Sendable (HeadAttitude?) -> Void) { self.onChange = onChange }

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    func start() {
        manager.startDeviceMotionUpdates(to: OperationQueue()) { @Sendable [onChange] motion, _ in
            onChange(motion.map { HeadAttitude(yaw: $0.attitude.yaw, pitch: $0.attitude.pitch) })
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }
}
#endif
