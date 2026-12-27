import BaekARCore

/// Numbers in rows, columns and channels; the channels of one position lie
/// next to each other.
public struct Tensor: Sendable {
    public var height: Int, width: Int, channels: Int
    public var values: [Float]

    public init(height: Int, width: Int, channels: Int, values: [Float]) {
        precondition(values.count == height * width * channels)
        self.height = height
        self.width = width
        self.channels = channels
        self.values = values
    }

    init(_ height: Int, _ width: Int, _ channels: Int, fill: (UnsafeMutablePointer<Float>) -> Void) {
        self.height = height
        self.width = width
        self.channels = channels
        let count = height * width * channels
        values = [Float](unsafeUninitializedCapacity: count) { buffer, initialized in
            if count > 0 { fill(buffer.baseAddress!) }
            initialized = count
        }
    }

    /// Grey values as they are, one channel.
    public init(_ image: GrayImage) {
        self.init(height: image.height, width: image.width, channels: 1, values: image.pixels.map { Float($0) })
    }
}

/// Runs a trained network on the CPU, without any framework, on every platform
/// of the engine. The network is a file of its own, never part of the library.
///
/// The file, all little endian: "BKNN", then 32-bit numbers: version 1, number of
/// layers, number of outputs, input channels, the outputs. A layer is its kind,
/// its number of inputs, of settings and of weights, the inputs, the settings, and
/// the weights as 16-bit floats, filled up to 4 bytes. Result 0 is the input of
/// the network, result n that of the n-th layer. `tools/models` writes such files.
public struct NeuralNetwork: Sendable {
    private enum Layer: Sendable {
        case convolution(Convolution)
        /// To mean 0 and variance 1 over the picture, each channel by itself.
        case normalize
        /// The mean of squares of n x n; of the whole picture when n is 0.
        case averagePool(Int)
        /// The largest of squares of n x n.
        case maximumPool(Int)
        case add
        /// Bilinear, to the size of the second input.
        case resizeLike
        case sigmoid
        /// Squares of n x n become channels.
        case unfold(Int)
        /// Negative values times a factor of their channel (PReLU).
        case leak([Float])
        /// Further channels of zeros, up to this many.
        case widen(Int)
        /// Bilinear, n times larger.
        case enlarge(Int)
    }

    private struct Node: Sendable {
        var layer: Layer
        var inputs: [Int]
    }

    private var nodes: [Node] = []
    private var outputs: [Int] = []
    public private(set) var inputChannels = 1

    /// Nil when the bytes are not a network this version can run.
    public init?(_ bytes: [UInt8]) {
        var end = 0
        self.init(bytes, at: &end)
        guard end == bytes.count else { return nil }
    }

    /// Reads one network of several in a row and moves `position` behind it.
    init?(_ bytes: [UInt8], at position: inout Int) {
        let begin = position
        var at = begin + 4
        func number() -> Int? {
            guard at + 4 <= bytes.count else { return nil }
            defer { at += 4 }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
        }
        func numbers(_ count: Int) -> [Int]? {
            guard count <= (bytes.count - at) / 4 else { return nil }
            return (0..<count).compactMap { _ in number() }
        }
        guard bytes.count >= begin + 20, bytes[begin] == 0x42, bytes[begin + 1] == 0x4B, bytes[begin + 2] == 0x4E, bytes[begin + 3] == 0x4E,
              let head = numbers(4), head[0] == 1, head[3] >= 1, head[3] <= 4096, let outputs = numbers(head[2]) else { return nil }
        guard !outputs.isEmpty, outputs.allSatisfy({ $0 <= head[1] }) else { return nil }
        self.outputs = outputs
        inputChannels = head[3]
        // Channels of every result, to refuse a file whose layers do not fit.
        var channels = [inputChannels]
        for index in 0..<head[1] {
            guard let sizes = numbers(4), let inputs = numbers(sizes[1]), let settings = numbers(sizes[2]),
                  sizes[3] <= (bytes.count - at) / 2, let first = inputs.first, inputs.allSatisfy({ $0 <= index }) else { return nil }
            let start = at, weights = (0..<sizes[3]).map { Self.float(UInt16(bytes[start + 2 * $0]) | UInt16(bytes[start + 2 * $0 + 1]) << 8) }
            at += (2 * sizes[3] + 3) / 4 * 4
            let size = settings.first ?? 0, layer: Layer, result: Int
            switch (sizes[0], inputs.count, settings.count) {
            case (0, 1, 9):
                guard let c = Convolution(settings: settings, weights: weights), c.inputs == channels[first] else { return nil }
                (layer, result) = (.convolution(c), c.outputs)
            case (1, 1, 0): (layer, result) = (.normalize, channels[first])
            case (2, 1, 1) where (0...64).contains(size): (layer, result) = (.averagePool(size), channels[first])
            case (3, 2, 0) where channels[first] == channels[inputs[1]]: (layer, result) = (.add, channels[first])
            case (4, 2, 0): (layer, result) = (.resizeLike, channels[first])
            case (5, 1, 0): (layer, result) = (.sigmoid, channels[first])
            case (6, 1, 1) where (1...64).contains(size): (layer, result) = (.unfold(size), channels[first] * size * size)
            case (7, 1, 0) where weights.count == channels[first]: (layer, result) = (.leak(weights), channels[first])
            case (8, 1, 1) where (1...64).contains(size): (layer, result) = (.maximumPool(size), channels[first])
            case (9, 1, 1) where (channels[first]...4096).contains(size): (layer, result) = (.widen(size), size)
            case (10, 1, 1) where (1...8).contains(size): (layer, result) = (.enlarge(size), channels[first])
            default: return nil
            }
            nodes.append(Node(layer: layer, inputs: inputs))
            channels.append(result)
        }
        position = at
    }

    /// Nil when the picture is too small or its size does not fit the network.
    public func run(_ input: Tensor) -> [Tensor]? {
        guard input.channels == inputChannels, input.height > 0, input.width > 0 else { return nil }
        // Which layer needs a result last; after it the memory is free again.
        var last = [Int](repeating: 0, count: nodes.count + 1)
        for (i, node) in nodes.enumerated() { for k in node.inputs { last[k] = i } }
        for k in outputs { last[k] = nodes.count }
        var results: [Tensor?] = [input]
        for (i, node) in nodes.enumerated() {
            guard let a = results[node.inputs[0]] else { return nil }
            let b = node.inputs.count > 1 ? results[node.inputs[1]] : nil, out: Tensor
            switch node.layer {
            case .convolution(let c): out = c.run(a)
            case .normalize: out = Self.normalized(a)
            case .averagePool(0): out = Self.averaged(a, a.height, a.width)
            case .averagePool(let n): out = Self.averaged(a, n, n)
            case .maximumPool(let n): out = Self.largest(a, n)
            case .leak(let factors): out = Self.leaking(a, factors)
            case .widen(let n): out = Self.widened(a, n)
            case .enlarge(let n): out = a.resized(height: n * a.height, width: n * a.width)
            case .add:
                guard let b, b.width == a.width, b.height == a.height else { return nil }
                let count = a.values.count
                out = Tensor(a.height, a.width, a.channels) { o in
                    a.values.withUnsafeBufferPointer { p in b.values.withUnsafeBufferPointer { q in for k in 0..<count { o[k] = p[k] + q[k] } } }
                }
            case .resizeLike:
                guard let b else { return nil }
                out = a.resized(height: b.height, width: b.width)
            case .sigmoid: out = Tensor(a.height, a.width, a.channels) { o in for k in a.values.indices { o[k] = 1 / (1 + exponential(-a.values[k])) } }
            case .unfold(let n): out = Self.unfolded(a, n)
            }
            guard out.height > 0, out.width > 0 else { return nil }
            results.append(out)
            for k in node.inputs where last[k] == i { results[k] = nil }
        }
        return outputs.compactMap { results[$0] }
    }

    /// From IEEE 754 half precision.
    private static func float(_ half: UInt16) -> Float {
        let sign = UInt32(half & 0x8000) << 16, exponent = UInt32(half >> 10 & 31), fraction = UInt32(half & 1023)
        if exponent == 0 {
            let value = Float(fraction) * 0x1p-24
            return sign == 0 ? value : -value
        }
        return Float(bitPattern: sign | (exponent == 31 ? 255 : exponent + 112) << 23 | fraction << 13)
    }

    private static func normalized(_ a: Tensor) -> Tensor {
        let n = a.channels, count = Double(a.width * a.height)
        var out = a
        for c in 0..<n {
            var sum = 0.0, squares = 0.0
            for i in stride(from: c, to: a.values.count, by: n) {
                let v = Double(a.values[i])
                sum += v
                squares += v * v
            }
            let mean = sum / count, scale = Float(1 / (max(0, squares / count - mean * mean) + 1e-5).squareRoot())
            for i in stride(from: c, to: a.values.count, by: n) { out.values[i] = (a.values[i] - Float(mean)) * scale }
        }
        return out
    }

    private static func averaged(_ a: Tensor, _ h: Int, _ w: Int) -> Tensor {
        var out = pooled(a, h, w, start: 0) { $0 + $1 }
        for k in out.values.indices { out.values[k] /= Float(h * w) }
        return out
    }

    private static func largest(_ a: Tensor, _ n: Int) -> Tensor { pooled(a, n, n, start: -.infinity) { max($0, $1) } }

    @inline(__always)
    private static func pooled(_ a: Tensor, _ h: Int, _ w: Int, start: Float, _ join: (Float, Float) -> Float) -> Tensor {
        let height = a.height / h, width = a.width / w, n = a.channels
        return Tensor(height, width, n) { o in
            o.initialize(repeating: start, count: height * width * n)
            a.values.withUnsafeBufferPointer { v in
                for y in 0..<height * h {
                    for x in 0..<width * w {
                        let from = (y * a.width + x) * n, to = (y / h * width + x / w) * n
                        for c in 0..<n { o[to + c] = join(o[to + c], v[from + c]) }
                    }
                }
            }
        }
    }

    private static func leaking(_ a: Tensor, _ factors: [Float]) -> Tensor {
        Tensor(a.height, a.width, a.channels) { o in
            a.values.withUnsafeBufferPointer { v in
                factors.withUnsafeBufferPointer { f in
                    for i in stride(from: 0, to: v.count, by: f.count) { for c in 0..<f.count { o[i + c] = v[i + c] < 0 ? v[i + c] * f[c] : v[i + c] } }
                }
            }
        }
    }

    private static func widened(_ a: Tensor, _ channels: Int) -> Tensor {
        Tensor(a.height, a.width, channels) { o in
            o.initialize(repeating: 0, count: a.height * a.width * channels)
            for i in 0..<a.height * a.width { for c in 0..<a.channels { o[i * channels + c] = a.values[i * a.channels + c] } }
        }
    }

    private static func unfolded(_ a: Tensor, _ n: Int) -> Tensor {
        Tensor(a.height / n, a.width / n, a.channels * n * n) { o in
            var k = 0
            for y in 0..<a.height / n {
                for x in 0..<a.width / n {
                    for c in 0..<a.channels {
                        for v in 0..<n {
                            for u in 0..<n {
                                o[k] = a.values[((y * n + v) * a.width + x * n + u) * a.channels + c]
                                k += 1
                            }
                        }
                    }
                }
            }
        }
    }
}

extension Tensor {
    /// Bilinear; the corners of the first and the last pixel stay where they are.
    public func resized(height: Int, width: Int) -> Tensor {
        let a = self
        func positions(_ from: Int, _ to: Int) -> [(Int, Int, Float)] {
            (0..<to).map {
                let p = max(0, min(Float(from - 1), (Float($0) + 0.5) * Float(from) / Float(to) - 0.5)), i = Int(p)
                return (i, min(from - 1, i + 1), p - Float(i))
            }
        }
        let rows = positions(a.height, height), columns = positions(a.width, width), n = a.channels
        return Tensor(height, width, n) { o in
            a.values.withUnsafeBufferPointer { v in
                var k = 0
                for (y0, y1, fy) in rows {
                    for (x0, x1, fx) in columns {
                        let p = (y0 * a.width + x0) * n, q = (y0 * a.width + x1) * n, r = (y1 * a.width + x0) * n, s = (y1 * a.width + x1) * n
                        for c in 0..<n {
                            let top = v[p + c] + (v[q + c] - v[p + c]) * fx, bottom = v[r + c] + (v[s + c] - v[r + c]) * fx
                            o[k] = top + (bottom - top) * fy
                            k += 1
                        }
                    }
                }
            }
        }
    }
}

/// e to the power of x.
@inline(__always)
func exponential(_ x: Float) -> Float { Float(pow(2.718281828459045, Double(max(-80, min(80, x))))) }

/// A convolution over all channels, or of each channel by itself.
struct Convolution: Sendable {
    let outputs: Int, inputs: Int
    private let kernelHeight: Int, kernelWidth: Int, stride: Int
    /// Rows and columns of zeros: above and left, below and right.
    private let before: Int, after: Int
    private let lowest: Float, highest: Float
    private let isSeparate: Bool
    /// For each group of 8 outputs: y, x, input, output.
    private var weights: [SIMD8<Float>]
    private var bias: [SIMD8<Float>]

    /// - Parameter s: outputs, inputs, height, width, stride, zeros before, zeros
    ///   after, limits (0 none, 1 at 0, 2 at 0 and 6), 1 when each channel is by itself.
    init?(settings s: [Int], weights w: [Float]) {
        guard s[0...4].allSatisfy({ (1...4096).contains($0) }), s[2] <= 15, s[3] <= 15, s[5] <= 15, s[6] <= 15, s[7] <= 2, s[8] <= 1,
              s[8] == 0 || s[0] == s[1] else { return nil }
        let each = (s[8] == 1 ? 1 : s[1]) * s[2] * s[3], groups = (s[0] + 7) / 8
        guard w.count == s[0] * (each + 1) else { return nil }
        (outputs, inputs, kernelHeight, kernelWidth, stride, before, after) = (s[0], s[1], s[2], s[3], s[4], s[5], s[6])
        (lowest, highest) = (s[7] == 0 ? -.infinity : 0, s[7] == 2 ? 6 : .infinity)
        isSeparate = s[8] == 1
        weights = [SIMD8<Float>](repeating: .zero, count: groups * each)
        bias = [SIMD8<Float>](repeating: .zero, count: groups)
        for o in 0..<s[0] {
            for k in 0..<each { weights[o / 8 * each + k][o % 8] = w[o * each + k] }
            bias[o / 8][o % 8] = w[s[0] * each + o]
        }
    }

    func run(_ input: Tensor) -> Tensor {
        let h = input.height + before + after, w = input.width + before + after
        guard h >= kernelHeight, w >= kernelWidth else { return Tensor(0, 0, outputs) { _ in } }
        let height = (h - kernelHeight) / stride + 1, width = (w - kernelWidth) / stride + 1
        let a = before + after == 0 ? input : bordered(input), outputs = outputs
        return Tensor(height, width, outputs) { out in
            // Every part writes its own rows.
            nonisolated(unsafe) let out = out
            let parts = min(height, height * width * weights.count > 40_000 ? 16 : 1)
            _ = parallelMap(parts) { part in
                a.values.withUnsafeBufferPointer { a_ in
                    weights.withUnsafeBufferPointer { w in
                        for y in part * height / parts..<(part + 1) * height / parts {
                            let from = a_.baseAddress! + y * stride * a.width * inputs, to = out + y * width * outputs
                            if isSeparate {
                                separateRow(from, a.width * inputs, w.baseAddress!, to, width)
                            } else {
                                row(from, a.width * inputs, w.baseAddress!, to, width)
                            }
                        }
                    }
                }
            }
        }
    }

    private func bordered(_ a: Tensor) -> Tensor {
        let w = a.width + before + after, n = a.channels
        var values = [Float](repeating: 0, count: (a.height + before + after) * w * n)
        values.withUnsafeMutableBufferPointer { out in
            a.values.withUnsafeBufferPointer { v in
                for y in 0..<a.height {
                    (out.baseAddress! + ((y + before) * w + before) * n).update(from: v.baseAddress! + y * a.width * n, count: a.width * n)
                }
            }
        }
        return Tensor(height: a.height + before + after, width: w, channels: n, values: values)
    }

    /// One row when each channel is by itself.
    @inline(__always)
    private func separateRow(_ a: UnsafePointer<Float>, _ rowLength: Int, _ weights: UnsafePointer<SIMD8<Float>>, _ out: UnsafeMutablePointer<Float>, _ width: Int) {
        let each = kernelWidth * kernelHeight
        for x in 0..<width {
            for group in 0..<bias.count {
                let lanes = min(8, outputs - group * 8), from = a + x * stride * inputs + group * 8
                var s = bias[group], w = weights + group * each
                for v in 0..<kernelHeight {
                    for u in 0..<kernelWidth {
                        let p = from + v * rowLength + u * inputs
                        if lanes == 8 {
                            s = Self.add(s, w[u], UnsafeRawPointer(p).loadUnaligned(as: SIMD8<Float>.self))
                        } else {
                            for k in 0..<lanes { s[k] += w[u][k] * p[k] }
                        }
                    }
                    w += kernelWidth
                }
                store(s, out + x * outputs + group * 8, lanes)
            }
        }
    }

    /// One row of the result: 8 outputs at a time, 4 positions at a time.
    @inline(__always)
    private func row(_ a: UnsafePointer<Float>, _ rowLength: Int, _ weights: UnsafePointer<SIMD8<Float>>, _ out: UnsafeMutablePointer<Float>, _ width: Int) {
        let run = kernelWidth * inputs, step = stride * inputs, each = run * kernelHeight
        for group in 0..<bias.count {
            let start = bias[group], w = weights + group * each, lanes = min(8, outputs - group * 8)
            var x = 0
            while x + 4 <= width {
                var s0 = start, s1 = start, s2 = start, s3 = start, w = w
                for v in 0..<kernelHeight {
                    let p0 = a + v * rowLength + x * step, p1 = p0 + step, p2 = p1 + step, p3 = p2 + step
                    for i in 0..<run {
                        let k = w[i]
                        s0 = Self.add(s0, k, SIMD8(repeating: p0[i]))
                        s1 = Self.add(s1, k, SIMD8(repeating: p1[i]))
                        s2 = Self.add(s2, k, SIMD8(repeating: p2[i]))
                        s3 = Self.add(s3, k, SIMD8(repeating: p3[i]))
                    }
                    w += run
                }
                store(s0, out + x * outputs + group * 8, lanes)
                store(s1, out + (x + 1) * outputs + group * 8, lanes)
                store(s2, out + (x + 2) * outputs + group * 8, lanes)
                store(s3, out + (x + 3) * outputs + group * 8, lanes)
                x += 4
            }
            while x < width {
                var s = start, w = w
                for v in 0..<kernelHeight {
                    let p = a + v * rowLength + x * step
                    for i in 0..<run { s = Self.add(s, w[i], SIMD8(repeating: p[i])) }
                    w += run
                }
                store(s, out + x * outputs + group * 8, lanes)
                x += 1
            }
        }
    }

    @inline(__always)
    private static func add(_ sum: SIMD8<Float>, _ a: SIMD8<Float>, _ b: SIMD8<Float>) -> SIMD8<Float> {
        #if arch(arm64)
        sum.addingProduct(a, b)
        #else
        // Without an instruction for it, a fused product is a slow function call.
        sum + a * b
        #endif
    }

    @inline(__always)
    private func store(_ value: SIMD8<Float>, _ out: UnsafeMutablePointer<Float>, _ lanes: Int) {
        let v = value.clamped(lowerBound: SIMD8(repeating: lowest), upperBound: SIMD8(repeating: highest))
        if lanes == 8 {
            UnsafeMutableRawPointer(out).storeBytes(of: v, as: SIMD8<Float>.self)
        } else {
            for k in 0..<lanes { out[k] = v[k] }
        }
    }
}
