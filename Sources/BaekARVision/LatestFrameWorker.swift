#if !hasFeature(Embedded)
import Dispatch
import Synchronization

/// Runs `work` on its own queue for live video. When inputs arrive faster than
/// it can work, it takes the newest and skips the rest.
public final class LatestFrameWorker<Input: Sendable, Output: Sendable>: Sendable {
    private struct State: Sendable {
        var pending: Input?
        var busy = false
        var stopped = false
        var latest: Output?
    }

    /// `work` is only called on `queue`, one call at a time.
    private struct Work: @unchecked Sendable { let run: (Input) -> Output }

    private let queue = DispatchQueue(label: "baekar.worker", qos: .userInteractive)
    private let state = Mutex(State())
    private let work: Work

    public init(_ work: sending @escaping (Input) -> Output) { self.work = Work(run: work) }

    public func submit(_ input: Input) {
        let start = state.withLock { s in
            guard !s.stopped else { return false }
            s.pending = input
            if s.busy { return false }
            s.busy = true
            return true
        }
        if start { queue.async { self.drain() } }
    }

    /// The newest result.
    public var latest: Output? { state.withLock { $0.latest } }

    /// Waits for the input being processed; later ones are ignored.
    public func stop() {
        state.withLock {
            $0.stopped = true
            $0.pending = nil
        }
        queue.sync {}
    }

    private func drain() {
        while let input = state.withLock({ s -> Input? in
            defer { s.pending = nil }
            s.busy = s.pending != nil
            return s.pending
        }) {
            let output = work.run(input)
            state.withLock { $0.latest = output }
        }
    }
}
#endif
