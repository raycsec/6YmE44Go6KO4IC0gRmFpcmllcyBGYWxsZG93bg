import SwiftUI
import MetalKit

/// Immutable after construction. Resources stay alive through the command buffer.
/// Source textures are premultiplied RGBA8, drawn back-to-front in a single render pass.
final class MetalPipeline: @unchecked Sendable {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "canvasQuad"),
              let fragment = library.makeFunction(name: "canvasInk") else { return nil }
        let setup = MTLRenderPipelineDescriptor()
        setup.vertexFunction = vertex
        setup.fragmentFunction = fragment
        guard let target = setup.colorAttachments[0] else { return nil }
        target.pixelFormat = .bgra8Unorm
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .one
        target.sourceAlphaBlendFactor = .one
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let state = try? device.makeRenderPipelineState(descriptor: setup) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = state
    }

    func makeTexture(_ image: CGImage) -> MTLTexture? {
        let w = image.width
        let h = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let pixels = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: w * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        pixels.setBlendMode(.copy)
        pixels.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                             width: w, height: h, mipmapped: false)
        spec.usage = .shaderRead
        spec.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: spec), let data = pixels.data else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: data, bytesPerRow: pixels.bytesPerRow)
        return texture
    }

    @discardableResult
    func submit(_ layers: [MetalPlane], pass: MTLRenderPassDescriptor,
                drawable: CAMetalDrawable? = nil, onError: (@Sendable () -> Void)? = nil) -> MTLCommandBuffer? {
        guard let buffer = queue.makeCommandBuffer(),
              let draw = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        draw.setRenderPipelineState(pipeline)
        for plane in layers {
            var rect = plane.rect
            draw.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            draw.setFragmentTexture(plane.texture, index: 0)
            draw.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        draw.endEncoding()
        if let onError {
            buffer.addCompletedHandler { result in if result.status == .error { onError() } }
        }
        if let drawable { buffer.present(drawable) }
        buffer.commit()
        return buffer
    }
}

struct MetalPlane: @unchecked Sendable {
    let texture: MTLTexture
    let rect: SIMD4<Float>
    init(texture: MTLTexture, target: CGRect, canvas: CGSize) {
        self.texture = texture
        rect = SIMD4(Float(target.minX / canvas.width), Float(target.minY / canvas.height),
                     Float(target.width / canvas.width), Float(target.height / canvas.height))
    }
}

final class MetalPicture: @unchecked Sendable {
    let pipeline: MetalPipeline
    let planes: [MetalPlane]
    init(_ pipeline: MetalPipeline, planes: [MetalPlane]) {
        self.pipeline = pipeline
        self.planes = planes
    }
}

/// Small, cost-bounded cache. A scene change normally replaces only the expression texture.
final class PlaneStore {
    private let textures = NSCache<NSURL, AnyObject>()
    private lazy var pipeline = MetalPipeline()
    init() {
        textures.countLimit = 50
        textures.totalCostLimit = 96 * 1024 * 1024
    }
    func clear() { textures.removeAllObjects() }

    func prepare(_ plan: RenderPlan, media: MediaPaths,
                 read: (URL) -> CGImage?) -> MetalPicture? {
        guard let pipeline else { return nil }
        var planes: [MetalPlane] = []
        var bytes = 0
        for item in plan.items {
            guard !Task.isCancelled, let url = media.graphic(item.path) else { return nil }
            let texture: MTLTexture
            if let hit = textures.object(forKey: url as NSURL) as? MTLTexture {
                texture = hit
            } else {
                guard let bitmap = read(url),
                      bytes + bitmap.width * bitmap.height * 4 <= 160 * 1024 * 1024,
                      let value = pipeline.makeTexture(bitmap) else { return nil }
                texture = value
                textures.setObject(value, forKey: url as NSURL, cost: value.width * value.height * 4)
            }
            bytes += texture.width * texture.height * 4
            let size = CGSize(width: texture.width, height: texture.height)
            let target = item.destination(size, on: plan.canvas)
            if target.intersects(plan.canvas.bounds) {
                planes.append(MetalPlane(texture: texture, target: target, canvas: plan.canvas.size))
            }
        }
        return planes.isEmpty ? nil : MetalPicture(pipeline, planes: planes)
    }
}

/// The display runs on demand. An idle novel scene never needs a 60/120 Hz render loop.
@MainActor
struct MetalStage: UIViewRepresentable {
    let picture: MetalPicture
    let failed: () -> Void

    func makeUIView(context: Context) -> FieldView {
        let view = FieldView(frame: .zero, device: picture.pipeline.device)
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = true
        view.isUserInteractionEnabled = false
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: FieldView, context: Context) {
        view.didFail = failed
        if view.picture !== picture {
            view.picture = picture
            view.setNeedsDisplay()
        }
    }

    final class FieldView: MTKView {
        var picture: MetalPicture?
        var didFail: (() -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            setNeedsDisplay()
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { setNeedsDisplay() }
        }
        override func draw(_ rect: CGRect) {
            guard let picture, window != nil, bounds.width > 0, bounds.height > 0 else { return }
            guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
                  picture.pipeline.submit(picture.planes, pass: pass, drawable: drawable, onError: { [weak self] in
                    DispatchQueue.main.async { [weak self] in self?.didFail?() }
                  }) != nil else {
                DispatchQueue.main.async { [weak self] in self?.didFail?() }
                return
            }

        }
    }
}
