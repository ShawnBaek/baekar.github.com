#if hasFeature(Embedded)
// No Dispatch without the Swift runtime: POSIX threads, one per extra core.
@_extern(c) func pthread_create(_ thread: UnsafeMutablePointer<UInt>, _ attributes: UnsafeRawPointer?,
                                _ start: @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?,
                                _ argument: UnsafeMutableRawPointer?) -> Int32
@_extern(c) func pthread_join(_ thread: UInt, _ result: UnsafeMutableRawPointer?) -> Int32

private let threads = 4

private final class Job {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
}

private func concurrentPerform(iterations: Int, _ body: @Sendable (Int) -> Void) {
    withoutActuallyEscaping(body) { body in
        let lanes = min(threads, iterations)
        var started: [UInt] = []
        func lane(_ first: Int) { for i in stride(from: first, to: iterations, by: lanes) { body(i) } }
        for first in 1..<lanes {
            let job = Unmanaged.passRetained(Job { lane(first) }).toOpaque()
            var thread: UInt = 0
            if pthread_create(&thread, nil, { Unmanaged<Job>.fromOpaque($0!).takeRetainedValue().run(); return nil }, job) == 0 {
                started.append(thread)
            } else {
                Unmanaged<Job>.fromOpaque(job).takeRetainedValue().run()
            }
        }
        lane(0)
        for thread in started { _ = pthread_join(thread, nil) }
    }
}
#else
import Dispatch

private func concurrentPerform(iterations: Int, _ body: @Sendable (Int) -> Void) {
    DispatchQueue.concurrentPerform(iterations: iterations, execute: body)
}
#endif

/// Calls `body` for 0..<count on several cores and returns the results in order.
func parallelMap<T: Sendable>(_ count: Int, _ body: @Sendable (Int) -> T) -> [T] {
    if count <= 1 { return (0..<count).map(body) }
    return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
        // Every iteration writes to its own element.
        nonisolated(unsafe) let slots = buffer.baseAddress!
        concurrentPerform(iterations: count) { (slots + $0).initialize(to: body($0)) }
        initialized = count
    }
}
