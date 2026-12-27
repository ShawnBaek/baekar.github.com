#if os(macOS)
import BaekAR
import BaekARRendering
import MetalKit

/// Draws a frame and its draw commands. Everything is a triangle list in
/// frame pixels; content planes carry their depth, so the GPU interpolates
/// their texture with the right perspective.
@MainActor
final class MetalRenderer {
    private struct Vertex {
        var position: SIMD4<Float>
        /// Alpha 0 means: use the texture.
        var color: SIMD4<Float>
        var uv: SIMD2<Float>
    }

    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 position; float4 color; float2 uv; };
    struct Varying { float4 position [[position]]; float4 color; float2 uv; };
    vertex Varying vertexMain(const device Vertex *v [[buffer(0)]], uint i [[vertex_id]]) {
        return { v[i].position, v[i].color, v[i].uv };
    }
    fragment float4 fragmentMain(Varying in [[stage_in]], texture2d<float> image [[texture(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        return in.color.a > 0 ? in.color : float4(image.sample(s, in.uv).rgb, 1);
    }
    """

    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private var contents: [Int: (texture: any MTLTexture, version: Int)] = [:]

    init(pixelFormat: MTLPixelFormat) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw UsageError(description: "this Mac has no Metal device; use --headless")
        }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: Self.shaders, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vertexMain")
        descriptor.fragmentFunction = library.makeFunction(name: "fragmentMain")
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Changes the image of a content plane when `version` is new.
    func setContent(_ id: Int, _ image: RGBImage, version: Int) {
        if contents[id]?.version == version { return }
        if let texture = texture(image) { contents[id] = (texture, version) }
    }

    private func texture(_ image: RGBImage) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: image.width,
                                                                  height: image.height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let count = image.width * image.height
        let rgba = [UInt8](unsafeUninitializedCapacity: count * 4) { out, written in
            image.pixels.withUnsafeBufferPointer { p in
                for i in 0..<count {
                    out[4 * i] = p[3 * i]
                    out[4 * i + 1] = p[3 * i + 1]
                    out[4 * i + 2] = p[3 * i + 2]
                    out[4 * i + 3] = 255
                }
            }
            written = count * 4
        }
        texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
                        withBytes: rgba, bytesPerRow: image.width * 4)
        return texture
    }

    func draw(_ frame: RGBImage, _ commands: [DrawCommand], in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let background = texture(frame), let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        let size = SIMD2(Float(frame.width), Float(frame.height))

        func quad(_ corners: [Point2], depths: [Double] = [1, 1, 1, 1], color: SIMD4<Float> = .zero, texture: any MTLTexture) {
            let uv: [SIMD2<Float>] = [.init(0, 0), .init(1, 0), .init(1, 1), .init(0, 1)]
            let vertices = [0, 1, 2, 0, 2, 3].map { i -> Vertex in
                // Pixel centres are at whole numbers.
                let p = (SIMD2(Float(corners[i].x), Float(corners[i].y)) + 0.5) / size, w = Float(depths[i])
                return Vertex(position: SIMD4((2 * p.x - 1) * w, (1 - 2 * p.y) * w, 0, w), color: color, uv: uv[i])
            }
            encoder.setVertexBytes(vertices, length: MemoryLayout<Vertex>.stride * vertices.count, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }

        let w = Double(frame.width) - 0.5, h = Double(frame.height) - 0.5
        quad([Point2(-0.5, -0.5), Point2(w, -0.5), Point2(w, h), Point2(-0.5, h)], texture: background)
        for command in commands {
            switch command {
            case .line(let a, let b, let c, let width):
                let d = b - a, length = d.length
                guard length > 0, length.isFinite else { continue }
                let along = d * (Double(width) / 2 / length), side = Point2(-along.y, along.x)
                quad([a - along - side, b + along - side, b + along + side, a - along + side],
                     color: SIMD4(Float(c.r) / 255, Float(c.g) / 255, Float(c.b) / 255, 1), texture: background)
            case .image(let id, let corners, let depths):
                if let texture = contents[id]?.texture { quad(corners.points, depths: depths, texture: texture) }
            }
        }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
#endif
