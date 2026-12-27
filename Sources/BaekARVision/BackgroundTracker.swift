import BaekARCore
import Foundation

/// Runs a tracker on its own queue for live video. When frames arrive faster
/// than it can work, it takes the newest and skips the rest.
public final class BackgroundTracker: @unchecked Sendable {
    private let tracker: any MarkerTracking
    private let queue = DispatchQueue(label: "baekar.tracker", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: Frame?
    private var busy = false
    private var stopped = false
    private var results: [MarkerObservation] = []

    public init(_ tracker: sending any MarkerTracking) { self.tracker = tracker }

    public func submit(_ frame: Frame) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        pending = frame
        guard !busy else { return }
        busy = true
        queue.async { [weak self] in self?.drain() }
    }

    /// The most recent results. All markers belong to the same frame.
    public var latest: [MarkerObservation] {
        lock.lock()
        defer { lock.unlock() }
        return results
    }

    /// Waits for the frame being processed; later frames are ignored.
    public func stop() {
        lock.lock()
        stopped = true
        pending = nil
        lock.unlock()
        queue.sync {}
    }

    private func drain() {
        while true {
            lock.lock()
            guard let frame = pending else {
                busy = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            let observations = tracker.process(frame)
            lock.lock()
            results = observations
            lock.unlock()
        }
    }
}
