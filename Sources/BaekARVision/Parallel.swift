import Foundation

/// Calls `body` for 0..<count on all cores and returns the results in order.
func parallelMap<T: Sendable>(_ count: Int, _ body: @Sendable (Int) -> T) -> [T] {
    if count <= 1 { return (0..<count).map(body) }
    return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
        let slots = Slots(base: buffer.baseAddress!)
        DispatchQueue.concurrentPerform(iterations: count) { i in
            (slots.base + i).initialize(to: body(i))
        }
        initialized = count
    }
}

/// Unchecked because every iteration writes to its own element.
private struct Slots<T>: @unchecked Sendable {
    let base: UnsafeMutablePointer<T>
}
