import SwiftUI
import MetalKit
import Darwin
#if canImport(MetalFX)
import MetalFX
#endif

/// A process footprint is billed to this task, including compressed pages.
/// Metal allocations overlap it on unified memory. Never add the two numbers.
enum ProcessUsage {
    static func footprint() -> UInt64? {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to:&info) { pointer in
            pointer.withMemoryRebound(to:integer_t.self,capacity:capacity) {
                task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count)
            }
        }
        guard result == KERN_SUCCESS, info.phys_footprint > 0 else { return nil }
        return UInt64(info.phys_footprint)
    }
}

/// Immutable after construction. Resources stay alive through the command buffer.
/// Source textures are premultiplied RGBA8, drawn back-to-front in a single render pass.
final class MetalPipeline: @unchecked Sendable {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let edr: MTLRenderPipelineState?
    private let linearSampler: MTLSamplerState
    private let nearestSampler: MTLSamplerState
    var supportsEDR: Bool { edr != nil }

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "canvasQuad"),
              let fragment = library.makeFunction(name: "canvasInk") else { return nil }
        // One binding per render pass, shared by standard and EDR pipelines.
        let sampler = MTLSamplerDescriptor()
        sampler.sAddressMode = .clampToEdge
        sampler.tAddressMode = .clampToEdge
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        guard let smooth = device.makeSamplerState(descriptor:sampler) else { return nil }
        sampler.minFilter = .nearest
        sampler.magFilter = .nearest
        guard let sharp = device.makeSamplerState(descriptor:sampler) else { return nil }
        linearSampler = smooth
        nearestSampler = sharp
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
        target.pixelFormat = .rgba16Float
        if let display = library.makeFunction(name:"canvasEDR") {
            setup.fragmentFunction = display
            self.edr = try? device.makeRenderPipelineState(descriptor:setup)
        } else { self.edr = nil }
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
                drawable: CAMetalDrawable? = nil, headroom: Float? = nil, nearest: Bool = false,
                extra: ((MTLCommandBuffer) -> Bool)? = nil,
                completed: (@Sendable (Bool) -> Void)? = nil) -> MTLCommandBuffer? {
        guard let buffer = queue.makeCommandBuffer(),
              let draw = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        if let headroom, let edr {
            var peak = min(max(headroom, 1), 1.6)
            draw.setRenderPipelineState(edr)
            draw.setFragmentBytes(&peak,length:MemoryLayout<Float>.size,index:0)
        } else {
            draw.setRenderPipelineState(pipeline)
        }
        draw.setFragmentSamplerState(nearest ? nearestSampler : linearSampler, index:0)
        for plane in layers {
            var rect = plane.rect
            draw.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            draw.setFragmentTexture(plane.texture, index: 0)
            draw.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        draw.endEncoding()
        if let extra, !extra(buffer) { return nil }
        if let completed {
            buffer.addCompletedHandler { result in completed(result.status == .completed) }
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
    let fxSize: CanvasSpec?
    var residentBytes:Int {
        var total=0
        for plane in planes {
            let texture=plane.texture
            let bytes=max(texture.allocatedSize,texture.width * texture.height * 4)
            guard bytes <= Int.max-total else { return Int.max }
            total += bytes
        }
        return total
    }

    init(_ pipeline: MetalPipeline, planes: [MetalPlane], fxSize: CanvasSpec? = nil) {
        self.pipeline = pipeline
        self.planes = planes
        self.fxSize = fxSize
    }
}

private func surface(_ size: CanvasSpec, usage: MTLTextureUsage, format: MTLPixelFormat = .bgra8Unorm,
                     on device: MTLDevice) -> MTLTexture? {
    guard size.valid else { return nil }
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.width,
                                                        height: size.height, mipmapped: false)
    desc.storageMode = .private
    desc.usage = usage
    return device.makeTexture(descriptor: desc)
}

/// Two conversion passes are encoded only when the spatial effect needs
/// floating-point textures. They run once per scene, outside the refresh loop.
final class MetalColorBridge {
    let linear: MTLTexture
    let scaled: MTLTexture
    let decode: MTLComputePipelineState
    let encode: MTLComputePipelineState
    init?(device: MTLDevice, source: CanvasSpec, output: CanvasSpec,
          inputUsage: MTLTextureUsage, outputUsage: MTLTextureUsage) {
        let cost = source.width * source.height * 12 + output.width * output.height * 12
        guard cost <= 132 * 1024 * 1024, let library = device.makeDefaultLibrary(),
              let linearize = library.makeFunction(name:"canvasLinearize"),
              let finish = library.makeFunction(name:"canvasEncode"),
              let decode = try? device.makeComputePipelineState(function:linearize),
              let encode = try? device.makeComputePipelineState(function:finish),
              let from = surface(source,usage:inputUsage.union([.shaderWrite,.shaderRead]),
                                 format:.rgba16Float,on:device),
              let to = surface(output,usage:outputUsage.union(.shaderRead),format:.rgba16Float,
                               on:device) else { return nil }
        self.linear = from
        self.scaled = to
        self.decode = decode
        self.encode = encode
    }

    func convert(_ input: MTLTexture, to output: MTLTexture, using state: MTLComputePipelineState,
                 command: MTLCommandBuffer) -> Bool {
        guard input.width == output.width, input.height == output.height,
              let worker = command.makeComputeCommandEncoder() else { return false }
        worker.setComputePipelineState(state)
        worker.setTexture(input, index:0)
        worker.setTexture(output, index:1)
        let x = state.threadExecutionWidth
        let y = max(1,min(8,state.maxTotalThreadsPerThreadgroup / x))
        worker.dispatchThreadgroups(MTLSize(width:(output.width+x-1)/x,
                                            height:(output.height+y-1)/y,depth:1),
                                    threadsPerThreadgroup:MTLSize(width:x,height:y,depth:1))
        worker.endEncoding()
        return true
    }
}

#if canImport(MetalFX)
private extension SpatialColor {
    var metal: MTLFXSpatialScalerColorProcessingMode {
        switch self {
        case .perceptual: return .perceptual
        case .linear: return .linear
        case .hdr: return .hdr
        }
    }
}

/// Only the compositor actor encodes work on these private surfaces. A new
/// output is allocated for each distinct scene so crossfades remain immutable.
private final class SpatialPass {
    let source: CanvasSpec
    let extent: CanvasSpec
    let effect: MTLFXSpatialScaler
    let input: MTLTexture
    let mode: SpatialColor
    let bridge: MetalColorBridge?

    init?(_ source: CanvasSpec, _ extent: CanvasSpec, mode: SpatialColor, device: MTLDevice) {
        guard PresentationSize.canScale(from: source, to: extent),
              MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return nil }
        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.colorTextureFormat = mode == .perceptual ? .bgra8Unorm : .rgba16Float
        descriptor.outputTextureFormat = descriptor.colorTextureFormat
        descriptor.colorProcessingMode = mode.metal
        descriptor.inputWidth = source.width
        descriptor.inputHeight = source.height
        descriptor.outputWidth = extent.width
        descriptor.outputHeight = extent.height
        guard let fx = descriptor.makeSpatialScaler(device: device) else { return nil }
        let usage: MTLTextureUsage
        if mode == .perceptual {
            bridge = nil
            usage = fx.colorTextureUsage.union(.renderTarget)
        } else {
            guard let converter = MetalColorBridge(device:device,source:source,output:extent,
                inputUsage:fx.colorTextureUsage,outputUsage:fx.outputTextureUsage) else { return nil }
            bridge = converter
            usage = [.renderTarget,.shaderRead]
        }
        guard let pixels = surface(source,usage:usage,on:device) else { return nil }
        self.mode = mode
        self.source = source
        self.extent = extent
        self.effect = fx
        self.input = pixels
    }

    func newResult(device: MTLDevice) -> MTLTexture? {
        if bridge != nil {
            return surface(extent,usage:[.shaderRead,.shaderWrite],format:.rgba8Unorm,on:device)
        }
        return surface(extent,usage:effect.outputTextureUsage.union(.shaderRead),on:device)
    }

    func encode(buffer: MTLCommandBuffer, into target: MTLTexture) -> Bool {
        if let bridge, !bridge.convert(input,to:bridge.linear,using:bridge.decode,command:buffer) { return false }
        effect.inputContentWidth = source.width
        effect.inputContentHeight = source.height
        effect.colorTexture = bridge?.linear ?? input
        effect.outputTexture = bridge?.scaled ?? target
        effect.encode(commandBuffer: buffer)
        if let bridge {
            return bridge.convert(bridge.scaled,to:target,using:bridge.encode,command:buffer)
        }
        return true
    }
}
#endif

/// Small, cost-bounded cache. A scene change normally replaces only the expression texture.
final class PlaneStore {
    private final class CachedPlane {
        let texture:MTLTexture
        let revision:Compositor.OriginalSet.Revision?
        var visit:UInt64
        init(_ texture:MTLTexture,_ revision:Compositor.OriginalSet.Revision?,_ visit:UInt64) {
            self.texture=texture; self.revision=revision; self.visit=visit
        }
    }
    private let textures = VoiceCacheRelief.track(NSCache<NSURL, CachedPlane>())
    private static let residentLimit = RenderBudget().planeLimit
    private var visit:UInt64=0
    func revisit() { visit &+= 1 }

    private func cached(_ url:URL)->MTLTexture? {
        guard let hit=textures.object(forKey:url as NSURL) else { return nil }
        if hit.visit != visit {
            guard hit.revision?.current != false else {
                textures.removeObject(forKey:url as NSURL)
                return nil
            }
            hit.visit=visit
        }
        return hit.texture
    }
    private lazy var pipeline = MetalPipeline()
    private var shades: [UInt8:MTLTexture] = [:]

    private func shadeTexture(on device: MTLDevice, opacity:UInt8) -> MTLTexture? {
        if let shade=shades[opacity] { return shade }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat:.bgra8Unorm, width:1, height:1, mipmapped:false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor:descriptor) else { return nil }
        var pixel: UInt32 = UInt32(opacity) << 24
        texture.replace(region:MTLRegionMake2D(0,0,1,1), mipmapLevel:0, withBytes:&pixel, bytesPerRow:4)
        shades[opacity] = texture
        return texture
    }
    #if canImport(MetalFX)
    private var scaler: SpatialPass?
    #endif
    init() {
        textures.countLimit = 50
        textures.totalCostLimit = 96 * 1024 * 1024
    }
    func clear() {
        textures.removeAllObjects()
        shades.removeAll(keepingCapacity:true)
        discardScaleBuffers()
    }
    func discardScaleBuffers() {
        #if canImport(MetalFX)
        scaler = nil
        #endif
    }

    /// Flatten ordinary multilayer scenes once. During continuous presentation
    /// the GPU only samples one retained image. Unsupported scaling uses the
    /// ordinary Metal path. If encoding fails, original planes remain drawable.
    func bake(_ scene: MetalPicture, canvas: CanvasSpec, output: CanvasSpec?,
              mode: SpatialColor, completion: @escaping @Sendable (MetalPicture) -> Void) {
        guard !Task.isCancelled else { completion(scene); return }
        let device = scene.pipeline.device
        var target: MTLTexture?
        var input: MTLTexture?
        var process: ((MTLCommandBuffer) -> Bool)?
        var fxSize: CanvasSpec?
        #if canImport(MetalFX)
        if let output, PresentationSize.canScale(from: canvas, to: output) {
            if scaler?.source != canvas || scaler?.extent != output || scaler?.mode != mode {
                scaler = nil
                scaler = SpatialPass(canvas, output, mode:mode, device:device)
            }
            if let pass = scaler,
               let result = pass.newResult(device:device) {
                input = pass.input
                target = result
                fxSize = output
                process = { buffer in pass.encode(buffer: buffer, into: result) }
            }
        } else {
            scaler = nil
        }
        #endif
        if target == nil && scene.planes.count > 1 {
            target = surface(canvas, usage: [.shaderRead, .renderTarget], on: device)
            input = target
        }
        guard let target, let input, !Task.isCancelled else { completion(scene); return }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = input
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,1)
        let plane = MetalPlane(texture: target, target: canvas.bounds, canvas: canvas.size)
        let result = MetalPicture(scene.pipeline, planes: [plane], fxSize: fxSize)
        let command = scene.pipeline.submit(scene.planes, pass: descriptor, extra: process, completed: {
            completion($0 ? result : scene)
        })
        if command == nil { completion(scene) }
    }

    func prepare(_ plan: RenderPlan, media: MediaPaths,
                 read: (URL) -> CGImage?) -> MetalPicture? {
        guard let pipeline else { return nil }
        let budget=RenderBudget.current
        var planes: [MetalPlane] = []
        var bytes = 0
        // Available memory already excludes resident textures. An entirely
        // cached, unmasked frame can be presented without uploading pixels.
        var residentOnly = plan.shadeBefore == nil
        for (number,item) in plan.items.enumerated() {
            if number == plan.shadeBefore {
                guard let mask = shadeTexture(on:pipeline.device,opacity:plan.shadeOpacity) else { return nil }
                planes.append(MetalPlane(texture:mask,target:plan.canvas.bounds,canvas:plan.canvas.size))
            }
            guard !Task.isCancelled, let url = media.graphic(item.path) else { return nil }
            let texture: MTLTexture
            if let hit=cached(url) {
                texture = hit
            } else {
                residentOnly=false
                guard bytes <= budget.planeLimit else { return nil }
                let track=Compositor.tracksChanges(url,media:media)
                let revision=track ? Compositor.OriginalSet.Revision(url):nil
                guard !track || revision != nil,
                      let hint = try? Compositor.dimensions(url), budget.permitsUpload(hint,resident:bytes),
                      !Task.isCancelled, let bitmap = read(url), bitmap.width==hint.width, bitmap.height==hint.height,
                      // Memory may have fallen during decoding or a bitmap
                      // cache hit. Recheck both remaining RGBA8 surfaces.
                      !Task.isCancelled, let surface=RenderBudget.surface(hint),
                      surface <= RenderBudget.current.bytes/2,
                      let value = pipeline.makeTexture(bitmap), !Task.isCancelled, revision?.current != false else { return nil }
                texture = value
                textures.setObject(CachedPlane(value,revision,visit), forKey: url as NSURL, cost:max(value.allocatedSize,value.width * value.height * 4))
            }
            let cost=max(texture.allocatedSize,texture.width * texture.height * 4)
            if cost > budget.planeLimit - bytes {
                guard residentOnly, cost <= Self.residentLimit - bytes else { return nil }
            }
            bytes += cost
            let size = CGSize(width: texture.width, height: texture.height)
            let target = item.destination(size, on: plan.canvas)
            if target.intersects(plan.canvas.bounds) {
                planes.append(MetalPlane(texture: texture, target: target, canvas: plan.canvas.size))
            }
        }
        if plan.shadeBefore == plan.items.count, !planes.isEmpty {
            guard let mask=shadeTexture(on:pipeline.device,opacity:plan.shadeOpacity) else { return nil }
            planes.append(MetalPlane(texture:mask,target:plan.canvas.bounds,canvas:plan.canvas.size))
        }
        return planes.isEmpty ? nil : MetalPicture(pipeline, planes: planes)
    }
}

/// Core Animation delivers presentation events on a system thread. Only the
/// low-frequency aggregate reaches UIKit. No frame counter runs when disabled.
private final class PresentationMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var meter = FrameMeter()
    func observe(_ time: Double) -> (Int, Double)? {
        lock.lock()
        defer { lock.unlock() }
        return meter.present(time)
    }
}

/// A single snapshot crosses the renderer boundary. Updating it invalidates
/// only the readout, never the Metal view, the story or its controls.
@MainActor
final class ReaderCounterFeed: ObservableObject {
    @Published private(set) var caption: CounterPlacement.Caption?
    private weak var writer:AnyObject?
    private var revision:UInt64=0

    func connect(_ view:AnyObject) {
        guard writer !== view else { return }
        revision &+= 1
        writer=view
    }

    func disconnect(_ view:AnyObject) {
        guard writer === view else { return }
        revision &+= 1
        writer=nil
        let ticket=revision
        Task { @MainActor [weak self] in
            guard let self, self.revision == ticket, self.writer == nil else { return }
            self.caption=nil
        }
    }

    func post(_ value:CounterPlacement.Caption, from view:AnyObject) {
        guard writer === view else { return }
        let ticket=revision
        // configure() is also called from updateUIView. A SwiftUI mutation
        // must not run in that pass or outlive its presenting field.
        Task { @MainActor [weak self,weak view] in
            guard let self, let view, self.revision==ticket, self.writer === view,
                  self.caption != value else { return }
            self.caption=value
        }
    }
}

enum CounterPlacement {
    // Keep measured values intact until the label is formatted. Both widths
    // use the same rounded interval and can change without another GPU sample.
    struct Surface: Equatable, Sendable {
        let width, height:Int
        let metalFX, edr:Bool
        var source:String? = nil
        var mode:String { source ?? ((metalFX ? "MetalFX":"Metal") + (edr ? " EDR":"")) }
    }

    enum Timing: Equatable, Sendable {
        case waiting, onDemand, simulator
        case presented(fps:Int, maximumMS:Double)
    }

    struct Caption: Equatable {
        let readout:Readout
        let resolution:Surface?
        let frame:Timing

        /// Full and condensed labels always describe the same enabled fields.
        /// Pagination is reserved for exceptionally narrow viewing areas.
        func parts(_ items:ReaderHUDOptions, short:Bool) -> [String] {
            var words=[String]()
            if let surface=resolution {
                if items.backend { words.append(surface.mode) }
                if items.resolution { words.append("\(surface.width)×\(surface.height)") }
            }
            if items.needsFrames {
                switch frame {
                case .waiting: break
                case .onDemand: words.append(readout.demand)
                case .simulator: words.append(readout.simulator)
                case let .presented(fps,maximumMS):
                    if items.fps { words.append("\(fps) FPS") }
                    if items.worst { words.append(String(format:"max %.1fms",maximumMS)) }
                }
            }
            func bytes(_ value: UInt64?, _ name: String, _ brief: String) {
                guard let value else { return }
                let m=String(value >> 20)
                words.append(short ? brief+" "+m+"M" : name+" "+m+" MiB")
            }
            if items.memory { bytes(readout.memory,readout.memoryName,"RAM") }
            if items.available { bytes(readout.available,readout.headroomName,"Free") }
            if items.metal { bytes(readout.allocated,"Metal","MTL") }
            if items.voiceCache,let n=readout.hit {
                words.append((short ? readout.hitName : readout.cacheName)+" \(n)%")
            }
            if items.inference,let ms=readout.milliseconds {
                let str=ms<1000 ? String(format:"%.1fms",ms):String(format:"%.2fs",ms/1000)
                words.append((short ? "TTS" : readout.inferenceName)+" "+str)
            }
            return words
        }

        /// At most nine fields, recalculated only when the sample or geometry
        /// changes. Never substitute FPS when the player only wants memory.
        func lines(_ items:ReaderHUDOptions, width:CGFloat) -> [String] {
            let cells=Int(max(1,(min(width,2048)-12)/(items.size.points*0.63)))
            func count(_ s:String) -> Int {
                s.unicodeScalars.reduce(0) { $0+($1.isASCII ? 1:2) }
            }
            let full=parts(items,short:false).joined(separator:" · ")
            if full.isEmpty { return [] }
            if count(full)<=cells { return [full] }
            let brief=parts(items,short:true)
            let together=brief.joined(separator:"  ")
            if count(together)*4<=cells*5 { return [together] }
            var pages=[String]()
            var line=""
            for part in brief {
                let next=line.isEmpty ? part : line+"  "+part
                if !line.isEmpty && count(next)>cells {
                    pages.append(line)
                    line=part
                } else { line=next }
            }
            if !line.isEmpty { pages.append(line) }
            return pages
        }
    }

    struct Readout: Equatable {
        var width:CGFloat=297
        var memoryName="内存", cacheName="语音命中率", inferenceName="推理", hitName="命中"
        var demand="按需绘制", simulator="模拟器"
        var headroomName="可用余量"
        var available:UInt64?
        var memory:UInt64?
        var allocated:UInt64?
        var hit:Int?
        var milliseconds:Double?

        mutating func localize(_ language:SubtitleLanguage) {
            func word(_ zh:String,_ ja:String)->String {
                language.ui(zh,ja).replacingOccurrences(of:"\n",with:"/")
            }
            self.memoryName=word("内存","メモリ")
            self.headroomName=word("可用余量","空きメモリ")
            self.hitName=word("命中","ヒット率")
            self.cacheName=word("语音命中率","音声ヒット率")
            self.inferenceName=word("推理","推論")
            self.demand=word("按需绘制","必要時のみ描画")
            self.simulator=word("模拟器","シミュレータ")
        }

        // At 11 pt, reserve one monospace cell per ASCII glyph, two for
        // ideographs. Do not ask UIKit to lay out text for every GPU draw.
        private func pick(_ variants:[String]) -> String {
            let cells=Int(max(0,min(297,width)-3)/7)
            for text in variants where !text.isEmpty {
                let count=text.unicodeScalars.reduce(0) { $0+($1.isASCII ? 1:2) }
                if count<=cells { return text }
            }
            return ""
        }

        func timing(resolution:Surface?, frame:Timing) -> String {
            let size=resolution.map { "\($0.width)×\($0.height)" } ?? ""
            let full=resolution.map { $0.mode+" "+size } ?? ""
            let status, pace, compact:String
            switch frame {
            case .waiting:
                return pick([full,size])
            case .onDemand:
                status=pick([demand,"Demand"])
                pace=status
                compact=""
            case .simulator:
                status=pick([simulator,"SIM"])
                pace=status
                compact=""
            case let .presented(fps,maximumMS):
                pace="\(fps) FPS"
                let ms=String(format:"%.1f",maximumMS)
                status=pace+" · max "+ms+" ms"
                compact=full.isEmpty ? "" : full+" "+pace+" max "+ms+"ms"
            }
            func pair(_ a:String,_ b:String) -> String { a.isEmpty ? b:a+" · "+b }
            return pick([pair(full,status),compact,pair(size,status),pair(size,pace),status,pace])
        }

        var resources:String {
            var rows=[String]()
            let m=memory.map { String($0 >> 20) }, g=allocated.flatMap { $0>0 ? String($0 >> 20):nil }
            if m != nil || g != nil {
                let full=[m.map { memoryName+" "+$0+" MiB" },g.map { "Metal "+$0+" MiB" }].compactMap{$0}.joined(separator:" · ")
                let compact=[m.map { "RAM "+$0 },g.map { "Metal "+$0 }].compactMap{$0}.joined(separator:" ")
                let shortest=m.map { "RAM "+$0 } ?? g.map { "Metal "+$0 } ?? ""
                rows.append(pick([full,compact+" MiB",shortest+" MiB",shortest+"M"]))
            }
            let rate=hit.map { String($0)+"%" }
            let time=milliseconds.map { $0<1000 ? String(format:"%.1f ms",$0):String(format:"%.2f s",$0/1000) }
            if rate != nil || time != nil {
                let full=[rate.map { cacheName+" "+$0 },time.map { inferenceName+" "+$0 }].compactMap{$0}.joined(separator:" · ")
                let fast=time.map { $0.replacingOccurrences(of:" ",with:"") }
                let spoken=[rate.map { hitName+" "+$0 },fast.map { inferenceName+" "+$0 }].compactMap{$0}.joined(separator:" ")
                let compact=[rate.map { "Cache "+$0 },fast.map { "Infer "+$0 }].compactMap{$0}.joined(separator:" ")
                let brief=[rate,fast].compactMap{$0}.joined(separator:" ")
                let short=milliseconds.map { $0<1000 ? String(format:"%.0fms",$0):String(format:"%.1fs",$0/1000) }
                let tiny=[rate,short].compactMap{$0}.joined(separator:" ")
                rows.append(pick([full,spoken,compact,brief,tiny,fast ?? "",rate ?? ""]))
            }
            return rows.filter{!$0.isEmpty}.joined(separator:"\n")
        }
    }

    /// Prefer the picture's upper right, then a free segment of the same
    /// row, then the first row below an obstacle. There is no per-pixel scan.
    /// A nil result asks the host for a dedicated row, never a hidden meter.
    static func placedFrame(in safe:CGRect, picture:CGRect, excluding controls:[CGRect],
                            lineHeight h:CGFloat) -> CGRect? {
        guard h.isFinite, h >= 15, h <= 22, !safe.isEmpty, safe.height >= h else { return nil }
        let visible = safe.intersection(picture)
        let stage = visible.isEmpty ? safe : visible
        if let top = topFrame(in:safe,picture:stage,excluding:controls,lineHeight:h) {
            return top
        }
        // Do not slide into the bottom dialogue to seek extra width. The
        // next usable row can only begin at an obstacle's lower boundary.
        let last = min(safe.maxY-h, stage.minY+max(44, h*2))
        let edges = controls.compactMap { rect -> CGFloat? in
            guard !rect.isEmpty, rect.maxY >= safe.minY, rect.maxY+1 <= last else { return nil }
            return rect.maxY + 1
        }
        for y in [safe.minY] + Set(edges).sorted() {
            let row = CGRect(x:safe.minX,y:y,width:safe.width,height:h)
            if y != safe.minY {
                let aligned = CGRect(x:stage.minX,y:y,width:stage.width,height:h)
                if let slot = topFrame(in:row,picture:aligned,excluding:controls,lineHeight:h) {
                    return slot
                }
            }
            if let slot = topFrame(in:row,picture:row,excluding:controls,lineHeight:h) {
                return slot
            }
            if row.width < 90, !controls.contains(where:{ !$0.isEmpty && $0.intersects(row) }) {
                return row
            }
        }
        return nil
    }

    /// Use the existing upper gutter and a small part of the picture when
    /// needed. Control rectangles and unsafe areas always win.
    static func topFrame(in safe:CGRect, picture:CGRect, excluding controls:[CGRect],
                         lineHeight h:CGFloat = 18) -> CGRect? {
        guard h.isFinite, h>=15, h<=22, !safe.isEmpty, !picture.isEmpty,
              safe.height>=h, !safe.intersection(picture).isEmpty else { return nil }
        let available=safe.intersection(CGRect(x:picture.minX,y:safe.minY,width:picture.width,height:h))
        guard !available.isNull, available.width >= 90 else { return nil }
        let band=CGRect(x:available.minX,y:available.minY,width:available.width,height:h)
        let obstacles=controls.compactMap { rect -> CGRect? in
            guard !rect.isEmpty,rect.intersects(band) else { return nil }
            return rect.insetBy(dx:-3,dy:0).intersection(band)
        }.sorted { $0.maxX>$1.maxX }
        var edge=band.maxX
        var best:CGRect?
        func candidate(_ start:CGFloat,_ end:CGFloat) -> CGRect? {
            let w=min(832,floor(end-start))
            return w>=90 ? CGRect(x:end-w,y:band.minY,width:w,height:h) : nil
        }
        for r in obstacles {
            if let slot=candidate(r.maxX,edge) {
                if slot.width>=280 { return slot }
                if slot.width > (best?.width ?? 0) { best=slot }
            }
            edge=min(edge,r.minX)
        }
        if let slot=candidate(band.minX,edge),slot.width > (best?.width ?? 0) { return slot }
        return best
    }

}

@MainActor
struct MetalStage: UIViewRepresentable {
    let picture: MetalPicture
    let output: CanvasSpec?
    let options: RendererOptions
    let active: Bool
    let reading: Bool
    let constrained: Bool
    let diagnostics: Bool
    let page: UUID
    let subpage: Int
    let speechWindow: VoiceWindow
    let counterFeed: ReaderCounterFeed
    var counterLanguage:SubtitleLanguage = .zh
    var filter: DisplayFilter = .auto
    let failed: () -> Void

    func makeUIView(context: Context) -> FieldView {
        let view = FieldView(frame: .zero, device: picture.pipeline.device)
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = false
        view.isUserInteractionEnabled = false
        view.colorPixelFormat = .bgra8Unorm
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: FieldView, context: Context) {
        view.setCounterLanguage(counterLanguage)
        view.attachCounter(counterFeed)
        view.configure(self)
    }

    static func dismantleUIView(_ view: FieldView, coordinator: ()) {
        view.shutdown()
    }

    final class FieldView: MTKView {
        private var picture: MetalPicture?
        private var output: CanvasSpec?
        private var didFail: (() -> Void)?
        private var mode: DisplayPace = .demand
        private var active = false
        private var constrained = false
        private var page: UUID?
        private var subpage = 0
        private var cooldown: Task<Void, Never>?
        private var monitor: PresentationMonitor?
        private var hud: Bool?
        private var nearest = false
        private var hdrRequested = false
        private var usesEDR = false
        private var wakeDisplay: Task<Void, Never>?
        private var retryQueued = false
        private let permits = DispatchSemaphore(value: 3)
        private var misses = 0
        private var drawVisit:UInt64 = 0
        #if targetEnvironment(simulator)
        private var needsProof = ProcessInfo.processInfo.arguments.contains("-RenderProof")
        #endif
        private var resourceTask: Task<Void,Never>?
        private var measuredFootprint: UInt64?
        private var resourceText = ""
        private var measurement=CounterPlacement.Timing.waiting
        private weak var counterFeed:ReaderCounterFeed?
        private var measuredTarget: Int?
        private weak var speechWindow: VoiceWindow?
        private var readout=CounterPlacement.Readout()
        private var lastCaption:CounterPlacement.Caption?
        private func showTiming(_ frame:CounterPlacement.Timing) {
            measurement=frame
            let key=CounterPlacement.Caption(readout:readout,resolution:resolution,frame:frame)
            guard key != lastCaption else { return }
            lastCaption=key
            counterFeed?.post(key,from:self)
        }
        func attachCounter(_ stream:ReaderCounterFeed) {
            guard stream !== counterFeed else { return }
            counterFeed?.disconnect(self)
            lastCaption=nil
            counterFeed=stream
            stream.connect(self)
        }
        private var stripOptions:ReaderHUDOptions?
        private func sampleResources() {
            guard let items=stripOptions else { return }
            measuredFootprint = items.memory ? ProcessUsage.footprint() : nil
            readout.memory=measuredFootprint
            readout.available=items.available ? VoiceMemory.available.map { UInt64(clamping:$0) } : nil
            readout.allocated=items.metal ? device.flatMap { UInt64(exactly:$0.currentAllocatedSize) } : nil
            readout.hit=items.voiceCache ? speechWindow?.hitPercent : nil
            readout.milliseconds=items.inference ? speechWindow?.inferenceMilliseconds : nil
            resourceText=readout.resources
            showTiming(measurement)
        }
        private func updateSampling() {
            guard monitor != nil, stripOptions?.needsResources == true, window != nil, active else {
                resourceTask?.cancel()
                resourceTask = nil
                return
            }
            guard resourceTask == nil else { return }
            sampleResources()
            resourceTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds:1_000_000_000) } catch { return }
                    guard let self, self.monitor != nil, self.active, self.window != nil,
                          !Task.isCancelled else { return }
                    self.sampleResources()
                }
            }
        }
        func configure(_ settings: MetalStage) {
            speechWindow = settings.speechWindow
            let options = settings.options
            let pace = settings.reading ? options.pace : DisplayPace.demand
            let show = settings.diagnostics && settings.active
            let needHUD = show && options.appleHUD
            let measure = show && options.counter
            let nextStrip = measure ? options.hudOptions : nil
            if stripOptions != nextStrip {
                stripOptions = nextStrip
                resourceTask?.cancel()
                resourceTask = nil
                lastCaption = nil
                if monitor != nil, measure { sampleResources() }
            }
            let newContent = picture !== settings.picture || output != settings.output
            let useNearest = settings.filter == .nearest
            let update = newContent || nearest != useNearest || page != settings.page || subpage != settings.subpage ||
                active != settings.active || constrained != settings.constrained || mode != pace ||
                hud != needHUD || measure != (monitor != nil) || hdrRequested != options.hdrDisplay
            // Adjacent pages can share a MetalPicture. Retire failures from
            // the prior presentation even when the cached texture is reused.
            if newContent || page != settings.page || subpage != settings.subpage ||
                active != settings.active || nearest != useNearest {
                drawVisit &+= 1
                misses = 0
            }
            picture = settings.picture
            output = settings.output
            didFail = settings.failed
            active = settings.active
            constrained = settings.constrained
            mode = pace
            page = settings.page
            subpage = settings.subpage
            guard update else { return }
            nearest = useNearest
            hdrRequested = options.hdrDisplay
            updateDisplayRange()
            if hud != needHUD, let metalLayer = layer as? CAMetalLayer {
                metalLayer.developerHUDProperties = ["mode": needHUD ? "main" : "disabled",
                                                     "logging": "disabled", "positionX": 10, "positionY": 12]
                hud = needHUD
            }
            if measure {
                if monitor == nil {
                    monitor = PresentationMonitor()
                    measuredTarget = nil
                    measurement = .waiting
                }
                counterFeed?.connect(self)
            } else if monitor != nil {
                monitor = nil
                counterFeed?.disconnect(self)
                lastCaption=nil
            }
            updateSize()
            scheduleBurst()
        }

        /// This affects the presentation drawable only. The engine and photo
        /// writer continue to reference the original scene textures.
        private func updateDisplayRange() {
            guard let metal = layer as? CAMetalLayer else { return }
            let capable = (window?.windowScene?.screen.potentialEDRHeadroom ?? 1) > 1
            // EDR is a final display transform. When a multi-plane bake fails,
            // retain SDR source-over blending until a composited scene is ready.
            let next = hdrRequested && capable && picture?.pipeline.supportsEDR == true
                && picture?.planes.count == 1 && active
            guard next != usesEDR else { return }
            drawVisit &+= 1
            misses = 0
            usesEDR = next
            wakeDisplay?.cancel()
            releaseDrawables()
            colorPixelFormat = next ? .rgba16Float : .bgra8Unorm
            metal.colorspace = CGColorSpace(name: next ? CGColorSpace.extendedLinearSRGB : CGColorSpace.sRGB)
            metal.wantsExtendedDynamicRangeContent = next
            if next {
                // A paused display may gain headroom a little after EDR is
                // requested. Allow it to settle without a permanent polling loop.
                wakeDisplay = Task { @MainActor [weak self] in
                    for delay: UInt64 in [300_000_000, 700_000_000, 1_200_000_000] {
                        do { try await Task.sleep(nanoseconds:delay) } catch { return }
                        if self?.usesEDR == true && self?.isPaused == true { self?.setNeedsDisplay() }
                    }
                }
            }
        }

        @objc private func brightnessChanged() {
            updateDisplayRange()
            if active && isPaused && hdrRequested { setNeedsDisplay() }
        }

        private func updateSize() {
            guard let output else { return }
            if drawableSize != output.size { drawableSize = output.size }
        }

        // A change of caption size or location must be applied even on the
        // same page and must not restart the pacing loop or re-bake a texture.
        private var counterLanguage:SubtitleLanguage = .zh
        func setCounterLanguage(_ language:SubtitleLanguage) {
            guard language != counterLanguage else { return }
            counterLanguage=language
            readout.localize(language)
            resourceText=readout.resources
            if monitor != nil { showTiming(measurement) }
        }

        private func scheduleBurst() {
            cooldown?.cancel()
            cooldown = nil
            updateSampling()
            applyPacing(moving: true)
            guard active, window != nil, constrained || mode == .adaptive, mode != .demand else { return }
            cooldown = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 1_300_000_000) } catch { return }
                self?.applyPacing(moving: false)
            }
        }

        private var resolution: CounterPlacement.Surface? {
            guard let output else { return nil }
            return .init(width:output.width,height:output.height,metalFX:picture?.fxSize != nil,edr:usesEDR)
        }

        private func applyPacing(moving: Bool) {
            let limit = window?.windowScene?.screen.maximumFramesPerSecond ?? 0
            let fps = mode.target(limit: limit, active: active && window != nil, moving: moving,
                                  constrained: constrained)
            if fps > 0 {
                if preferredFramesPerSecond != fps { preferredFramesPerSecond = fps }
                if enableSetNeedsDisplay { enableSetNeedsDisplay = false }
                if isPaused { isPaused = false }
            } else {
                if !isPaused { isPaused = true }
                if !enableSetNeedsDisplay { enableSetNeedsDisplay = true }
                if window != nil && active { setNeedsDisplay() }
            }
            if monitor != nil {
                if measuredTarget != fps {
                    // Reject late presentation callbacks from the previous cadence.
                    if measuredTarget != nil { monitor = PresentationMonitor() }
                    measuredTarget = fps
                    measurement = fps == 0 ? .onDemand : .waiting
                }
                showTiming(measurement)
            }
        }

        func shutdown() {
            active = false
            isPaused = true
            wakeDisplay?.cancel()
            NotificationCenter.default.removeObserver(self, name:UIScreen.brightnessDidChangeNotification,object:nil)
            cooldown?.cancel()
            cooldown = nil
            monitor = nil
            counterFeed?.disconnect(self)
            counterFeed=nil
            updateSampling()
            picture = nil
            didFail = nil
            releaseDrawables()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateSize()
            if active && isPaused { setNeedsDisplay() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            drawVisit &+= 1
            misses = 0
            NotificationCenter.default.removeObserver(self, name:UIScreen.brightnessDidChangeNotification,object:nil)
            if window != nil {
                NotificationCenter.default.addObserver(self, selector:#selector(brightnessChanged),
                    name:UIScreen.brightnessDidChangeNotification,object:nil)
            }
            updateDisplayRange()
            updateSize()
            scheduleBurst()
        }

        // A missing drawable during rotation or foregrounding is transient. Retry
        // on the next display opportunity without blocking the reader or main queue.
        private func retry() {
            guard active, window != nil, !retryQueued else { return }
            misses += 1
            if misses > 12 { reportFailure(picture, visit:drawVisit); return }
            if !isPaused { return }
            retryQueued = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                guard let self else { return }
                self.retryQueued = false
                if self.active && self.isPaused { self.setNeedsDisplay() }
            }
        }

        private func reportFailure(_ failed: MetalPicture?, visit:UInt64) {
            guard drawVisit == visit, picture === failed, active else { return }
            isPaused = true
            DispatchQueue.main.async { [weak self] in
                if self?.drawVisit == visit, self?.picture === failed, self?.active == true { self?.didFail?() }
            }
        }

        override func draw(_ rect: CGRect) {
            guard active, let picture, output != nil, window != nil,
                  bounds.width > 0, bounds.height > 0 else { return }
            let gate = permits
            guard gate.wait(timeout: .now()) == .success else {
                if isPaused { retry() }
                return
            }
            guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable else {
                gate.signal()
                retry()
                return
            }
            misses = 0
            #if targetEnvironment(simulator)
            // Simulator does not expose MTLDrawable presentation callbacks. Test the
            // drawable and GPU completion separately. Never claim display FPS here.
            let capture = needsProof
            needsProof = false
            let size = [drawable.texture.width, drawable.texture.height]
            let options = [preferredFramesPerSecond, isPaused ? 0 : 1, monitor == nil ? 0 : 1]
            if monitor != nil && !isPaused && capture { showTiming(.simulator) }
            let footprint = measuredFootprint ?? 0
            let metrics = resourceText
            #else
            if let monitor, !isPaused, stripOptions?.needsFrames == true {
                drawable.addPresentedHandler { [weak self] frame in
                    guard let (fps,interval) = monitor.observe(frame.presentedTime) else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.monitor === monitor, !self.isPaused else { return }
                        self.showTiming(.presented(fps:fps,maximumMS:interval))
                    }
                }
            }
            #endif
            let light: Float? = usesEDR ? Float(window?.windowScene?.screen.currentEDRHeadroom ?? 1) : nil
            let visit = drawVisit
            let buffer = picture.pipeline.submit(picture.planes, pass: pass, drawable: drawable,
                                                  headroom: light, nearest: nearest, completed: { [weak self] ok in
                gate.signal()
                #if targetEnvironment(simulator)
                if capture, let docs = FileManager.default.urls(for: .documentDirectory, in:.userDomainMask).first {
                    let info: [String:Any] = ["pixels": size, "options": options, "completed":ok,
                                              "footprint":footprint, "metrics":metrics]
                    if let json = try? JSONSerialization.data(withJSONObject:info) {
                        try? json.write(to:docs.appendingPathComponent("display-proof.json"), options:.atomic)
                    }
                }
                #endif
                if !ok {
                    DispatchQueue.main.async { [weak self] in self?.reportFailure(picture, visit:visit) }
                }
            })
            if buffer == nil { gate.signal(); reportFailure(picture, visit:visit) }
        }
    }
}
