#if DEBUG && targetEnvironment(simulator)
import Foundation
import UIKit

/// Only this simulator build uses this adapter. All paths are per-test. Its
/// image fixtures are generated in this session's temporary folder.
extension InterfaceDemo {
    static var simulatorPaths: MediaPaths? {
        guard let key=ProcessInfo.processInfo.environment["FAIRIES_SIMULATOR_PROFILE"],
              let token=UUID(uuidString:key) else { preconditionFailure("Expected an isolated profile") }
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(token.uuidString,isDirectory:true)
        return MediaPaths(documents:root.appendingPathComponent("Documents"),
                          packaged:root.appendingPathComponent("Empty"),
                          storage:root.appendingPathComponent("State"))
    }

    @MainActor
    static func atlas(movie:URL?=nil) -> ClassicSkin {
        precondition(movie == nil)
        do { return ClassicSkin(theme:try sample().story.theme,media:simulatorPaths) }
        catch { preconditionFailure("Invalid text-only sample") }
    }

    /// Only record the hit path and geometry of the neutral caption. Never
    /// change a gesture, insert another overlay or call a button's action.
    @MainActor static func captionHitProbe() {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.45) {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where:{ $0.activationState == .foregroundActive }),
                  let window = scene.windows.first(where:{ $0.isKeyWindow }) else { return }
            var views:[UIView] = [window]
            while let view=views.popLast() {
                if let button=view as? UIButton,
                   let id=button.accessibilityIdentifier, id == "history" || id == "subtitle-text" {
                    let box=button.convert(button.bounds,to:window)
                    var marks=[String]()
                    for x in [CGFloat(0.22),0.5,0.8] {
                        let p=CGPoint(x:box.minX+box.width*x,y:box.midY)
                        let hit=window.hitTest(p,with:nil)
                        let result=hit.map { $0 === button || $0.isDescendant(of:button) ? "+" : String(describing:type(of:$0)) } ?? "nil"
                        var parent=button.superview
                        var depth=0
                        while let check=parent {
                            depth+=1
                            if !check.isUserInteractionEnabled || check.isHidden || check.alpha<0.01 ||
                                !check.point(inside:check.convert(p,from:window),with:nil) { break }
                            parent=check.superview
                        }
                        marks.append(result + (parent == nil ? "" : "@\(depth)"))
                    }
                    button.accessibilityValue = "hit=\(marks.joined(separator:",")) area=\(Int(box.minX)),\(Int(box.minY)),\(Int(box.width)),\(Int(box.height))"
                } else { views.append(contentsOf:view.subviews) }
            }
        }
    }

    @MainActor static var counterObserver: ((Bool)->Void)?
    @MainActor static var speechObserver: ((String)->Void)?
    @MainActor static func recordSpeechProof(_ value:String) { preconditionFailure("Media probe forbidden") }
    static func prepareSpeechProof(in paths:MediaPaths) throws { preconditionFailure("Media probe forbidden") }
    static func movieFixture() async throws -> URL { preconditionFailure("Media probe forbidden") }
    static func simulatorPack(in location:MediaPaths) throws -> URL { preconditionFailure("Import probe forbidden") }
}
#endif

// Included only in the disposable simulator adapter, with the reviewed
// SyntheticRenderCheck generator and its independent integer-coordinate oracle.
#if DEBUG && targetEnvironment(simulator)
import ImageIO

enum SyntheticRenderCheck {
    private struct Mismatch: LocalizedError, CustomStringConvertible {
        let description:String
        init(_ key:String) { description = "synthetic-render-" + key }
        var errorDescription:String? { description }
    }
    private static let w=257, h=149
    private static let pixels=w*h

    // Straight components for a file sample. An expected destination instead
    // carries premultiplied sRGB, so transparent hidden RGB never leaks out.
    private struct Ink: Equatable {
        let r:Int, g:Int, b:Int, a:Int
        init(_ r:Int,_ g:Int,_ b:Int,_ a:Int=255) {
            self.r=r; self.g=g; self.b=b; self.a=a
        }
        static let clear=Ink(0,0,0,0)
        func over(_ dst:Ink) -> Ink {
            func mix(_ source:Int,_ lower:Int)->Int {
                (source*a + lower*(255-a) + 127)/255
            }
            return Ink(mix(r,dst.r),mix(g,dst.g),mix(b,dst.b),mix(255,dst.a))
        }
        func distance(_ rhs:Ink) -> Int {
            max(abs(r-rhs.r),abs(g-rhs.g),abs(b-rhs.b),abs(a-rhs.a))
        }
        func channel(_ plane:Int) -> Int {
            switch plane { case 0:return a; case 1:return r; case 2:return g; default:return b }
        }
    }

    private enum Tile:String,CaseIterable {
        case field, glass, badge, banner
        var file:String { "Art/"+rawValue+".grd" }
        var layout:(width:Int,height:Int,left:Int,top:Int,right:Int,bottom:Int) {
            switch self {
            case .field:  return (w,h,0,0,w,h)
            case .glass:  return (113,95,7,5,104,82)
            case .badge:  return (74,68,10,8,61,63)
            case .banner: return (w,85,0,0,w,85)
            }
        }
        func sample(_ x:Int,_ y:Int,alternate:Bool=false) -> Ink {
            let d=layout
            guard x>=d.left,x<d.right,y>=d.top,y<d.bottom else { return .clear }
            switch self {
            case .field,.banner:
                if x==0 && y==0 { return Ink(0,255,255) }
                if x==0 && y==d.height-1 { return Ink(255,0,255) }
                if x==w-1 && y==0 { return Ink(255,255,0) }
                if x==w-1 && y==d.height-1 { return Ink(0,0,0) }
                if alternate { return Ink(17,94,176) }
                if y<d.height/2 { return x<w/2 ? Ink(255,0,0) : Ink(0,255,0) }
                return x<w/2 ? Ink(0,0,255) : Ink(255,255,255)
            case .glass:
                let alpha:Int
                switch (x-7)%5 {
                case 0:alpha=0
                case 1:alpha=64
                case 2:alpha=128
                case 3:alpha=192
                default:alpha=255
                }
                return y<40 ? Ink(0,255,255,alpha) : Ink(255,255,0,alpha)
            case .badge: return y<27 ? Ink(0,0,0) : Ink(255,0,255)
            }
        }
        // Standard A,R,G,B plane packets, bottom-first rows, bounded to the
        // stored rectangle. This is exclusively a generator for these 4 tiles.
        func bytes(alternate:Bool=false) -> Data {
            let d=layout
            var stream=Data([self == .glass ? 2:1,1])
            func u16(_ n:Int) {
                stream.append(UInt8(n&255))
                stream.append(UInt8(n>>8))
            }
            for value in [d.width,d.height,self == .glass ? 32:24,
                          d.left,d.right,d.height-d.bottom,d.height-d.top] { u16(value) }
            var payload=Data()
            for plane in 0..<4 {
                var packed=Data()
                if plane != 0 || self == .glass {
                    for y in (d.top..<d.bottom).reversed() {
                        for start in stride(from:d.left,to:d.right,by:127) {
                            let end=min(start+127,d.right)
                            let bytes=(start..<end).map { UInt8(sample($0,y,alternate:alternate).channel(plane)) }
                            if let head=bytes.first, bytes.allSatisfy({$0==head}) {
                                packed.append(128 | UInt8(bytes.count))
                                packed.append(head)
                            } else {
                                packed.append(UInt8(bytes.count))
                                packed.append(contentsOf:bytes)
                            }
                        }
                    }
                }
                u16(packed.count&65535)
                u16(packed.count>>16)
                payload.append(packed)
            }
            stream.append(payload)
            return stream
        }
    }

    // This oracle uses integer pixel coordinates, independent of RenderPlan,
    // CanvasItem.destination, UIKit, Core Graphics and shader transforms.
    private enum Scene:String,CaseIterable {
        case plain, fit, alpha, overlap, reverse, middle, last, swapped
        func pixel(_ x:Int,_ y:Int) -> Ink {
            let base=Tile.field.sample(x,y,alternate:self == .swapped)
            if self == .plain { return base }
            if self == .fit { return Tile.banner.sample(x,y-32) }
            let glass=Tile.glass.sample(x+19,y-11)
            if self == .alpha { return glass.over(.clear) }
            let badge=Tile.badge.sample(x-33,y-45)
            let edge=Tile.glass.sample(x-229,y-122)
            let stack:Ink
            if self == .reverse {
                stack=glass.over(badge.over(base))
            } else if self == .middle {
                stack=badge.over(Ink(0,0,0,128).over(glass.over(base)))
            } else {
                stack=badge.over(glass.over(base))
            }
            let result=edge.over(stack)
            return self == .last ? Ink(0,0,0,127).over(result) : result
        }
    }


    private static var canvas: CanvasSpec { CanvasSpec(width:w,height:h) }

    private static func read(_ png:Data) throws -> CGImage {
        guard png.starts(with:[137,80,78,71,13,10,26,10]),
              let source=CGImageSourceCreateWithData(png as CFData,nil),
              CGImageSourceGetCount(source)==1,
              let image=CGImageSourceCreateImageAtIndex(source,0,nil),
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              image.width==w,image.height==h else { throw Mismatch("png-header") }
        return image
    }

    // Read top-to-bottom premultiplied sRGB with explicit byte order, including
    // alpha. A black matte is a presentation-only property of the Metal pass.
    private static func components(_ image:CGImage) throws -> [UInt8] {
        try components(image,expected:canvas)
    }

    private static func components(_ image:CGImage,expected:CanvasSpec) throws -> [UInt8] {
        let w=expected.width, h=expected.height
        let info=CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard image.width==w,image.height==h,
              let space=CGColorSpace(name:CGColorSpace.sRGB),
              let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                               space:space,bitmapInfo:info),let memory=ctx.data else {
            throw Mismatch("srgb-readback")
        }
        ctx.setBlendMode(.copy)
        ctx.interpolationQuality = .none
        ctx.draw(image,in:expected.bounds)
        return withExtendedLifetime(ctx) {
            Array(UnsafeBufferPointer(start:memory.assumingMemoryBound(to:UInt8.self),count:w*h*4))
        }
    }
    private static func compare(_ values:[UInt8],scene:Scene,metal:Bool) throws -> Int {
        guard values.count==pixels*4 else { throw Mismatch("short-readback") }
        var peak=0
        for y in 0..<h {
            for x in 0..<w {
                let index=(w*y+x)*4
                let pixel=Ink(Int(values[index+(metal ? 2:0)]),Int(values[index+1]),
                              Int(values[index+(metal ? 0:2)]),Int(values[index+3]))
                let src=scene.pixel(x,y)
                let target=metal ? Ink(src.r,src.g,src.b) : src
                let delta=pixel.distance(target)
                if delta>2 || (!metal && pixel.a != target.a) {
                    let expected="\(target.r),\(target.g),\(target.b),\(target.a)"
                    let received="\(pixel.r),\(pixel.g),\(pixel.b),\(pixel.a)"
                    throw Mismatch("\(scene.rawValue)-\(metal ? "metal":"png")-\(x)x\(y)-delta\(delta)-exp\(expected)-got\(received)")
                }
                peak=max(peak,delta)
            }
        }
        return peak
    }


}

extension SyntheticRenderCheck {
    private static var sixteen:UInt32 {
        CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
    }
    private static func precisionPlate() throws -> Data {
        guard let p3=CGColorSpace(name:CGColorSpace.displayP3),
              let context=CGContext(data:nil,width:514,height:298,bitsPerComponent:16,
                                    bytesPerRow:0,space:p3,bitmapInfo:sixteen),
              let ink=CGColor(colorSpace:p3,components:[0.125,0.875,0.25,0.5]) else { throw ArtworkError.render }
        context.clear(CGRect(x:0,y:0,width:514,height:298))
        context.setFillColor(ink)
        context.fill(CGRect(x:12,y:12,width:490,height:274))
        guard let image=context.makeImage(),let bytes=CFDataCreateMutable(nil,0),
              let output=CGImageDestinationCreateWithData(bytes,"public.png" as CFString,1,nil)
        else { throw ArtworkError.render }
        CGImageDestinationAddImage(output,image,nil)
        guard CGImageDestinationFinalize(output) else { throw ArtworkError.render }
        return bytes as Data
    }

    private static func checkPrecision(_ png:Data) throws {
        guard ExportGrid.pngSize(png)==CanvasSpec(width:514,height:298),png.count>25,
              png[24]==16,png[25]==6,
              let p3=CGColorSpace(name:CGColorSpace.displayP3),
              let source=CGImageSourceCreateWithData(png as CFData,nil),
              let decoded=CGImageSourceCreateImageAtIndex(source,0,nil),decoded.bitsPerComponent==16,
              let space=decoded.colorSpace,CFEqual(space,p3) || space.name.map({ CFEqual($0,CGColorSpace.displayP3) })==true,
              let center=decoded.cropping(to:CGRect(x:257,y:149,width:1,height:1)),
              let buffer=CGContext(data:nil,width:1,height:1,bitsPerComponent:16,
                                   bytesPerRow:0,space:p3,bitmapInfo:sixteen),
              let address=buffer.data else { throw ArtworkError.render }
        buffer.setBlendMode(.copy)
        buffer.draw(center,in:CGRect(x:0,y:0,width:1,height:1))
        let channels=address.bindMemory(to:UInt16.self,capacity:4)
        // RGBA16, premultiplied. 50% alpha cannot survive an 8-bit roundtrip
        // within this tolerance even when the final PNG claims sixteen bits.
        for (slot,value) in [4096,28672,8192,32768].enumerated() {
            guard abs(Int(channels[slot])-value)<=4 else { throw ArtworkError.render }
        }
    }

    static func precisionProof(in paths:MediaPaths) async throws {
        let source="Art/UI/Pages/page10.png"
        let bytes=try precisionPlate()
        try bytes.write(to:paths.packaged.appendingPathComponent(source),options:.atomic)
        try checkPrecision(bytes)
        let canvas=CanvasSpec(width:257,height:149)
        let original=RenderPlan(FrameSpec(background:source),canvas:canvas)
        let expected=try Compositor.originalPNG(source,media:paths)
        guard expected==bytes else { throw ArtworkError.render }
        // An 8-bit sRGB layer overlaps the P3 source at the upper left. The
        // centre sample is untouched but went through real composition.
        let overlay=ArtLayer(path:Tile.badge.file,x:0,y:0)
        let plan=RenderPlan(FrameSpec(base:source,art:[overlay]),canvas:canvas)
        for fresh in [true,false] {
            let direct=try await Compositor.export.png(original,media:paths,freshCapture:fresh)
            guard direct==bytes else { throw ArtworkError.render }
            let combined=try await Compositor.export.png(plan,media:paths,freshCapture:fresh)
            try checkPrecision(combined)
        }
        // Over 260 million source pixels on one axis must fail before allocation.
        let dense=ArtLayer(path:source,x:1,y:1,width:0.0005,height:0.0005)
        let beyond=RenderPlan(FrameSpec(base:nil,art:[dense]),canvas:canvas)
        do {
            _=try await Compositor.export.png(beyond,media:paths)
            throw ArtworkError.render
        } catch ArtworkError.tooLarge { }
    }

    static func installTiles(in paths:MediaPaths) throws {
        let directory=paths.packaged.appendingPathComponent("Art",isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        for tile in [Tile.field,.glass,.badge] {
            let raw=tile.bytes(alternate:false)
            try raw.write(to:paths.packaged.appendingPathComponent(tile.file),options:.atomic)
        }
        let pages=directory.appendingPathComponent("UI/Pages",isDirectory:true)
        try FileManager.default.createDirectory(at:pages,withIntermediateDirectories:true)
        for index in [2,10] {
            for source in [false,true] {
                let file=(source ? "page":"plate_page")+"\(index).png"
                let size=source ? CGSize(width:514,height:298):CGSize(width:257,height:149)
                let format=UIGraphicsImageRendererFormat()
                format.scale=1
                format.opaque=false
                format.preferredRange = .standard
                let bytes=UIGraphicsImageRenderer(size:size,format:format).pngData { renderer in
                    let canvas=renderer.cgContext
                    canvas.setFillColor(red:0.1,green:0.2,blue:index==2 ? 0.5:0.8,alpha:0.66)
                    canvas.fill(CGRect(origin:.zero,size:size).insetBy(dx:9,dy:7))
                    if source {
                        canvas.setFillColor(red:0.9,green:0.45,blue:0.15,alpha:1)
                        canvas.fill(CGRect(x:12,y:32,width:157,height:31))
                    }
                }
                try bytes.write(to:pages.appendingPathComponent(file),options:.atomic)
            }
        }
    }

    static func matchesExport(_ png:Data) throws -> Bool {
        // Validate all pixels against geometry, without reading the photo
        // library or rendering a second reference with the engine under test.
        let image=try read(png)
        let peak=try compare(components(image),scene:.overlap,metal:false)
        return peak <= 2
    }
}

extension InterfaceDemo {
    static func editionProof(_ bytes:Data) throws -> String {
        guard let root=simulatorPaths?.packaged else { throw ArtworkError.render }
        for name in ["page2","page10","plate_page2","plate_page10"] {
            let file=root.appendingPathComponent("Art/UI/Pages/"+name+".png")
            if try Data(contentsOf:file)==bytes,let size=ExportGrid.pngSize(bytes) {
                return name+"-\(size.width)x\(size.height)"
            }
        }
        throw ArtworkError.render
    }

    static func renderProof() async throws -> MediaPaths {
        guard let paths=simulatorPaths else { throw ArtworkError.render }
        try SyntheticRenderCheck.installTiles(in:paths)
        if ProcessInfo.processInfo.arguments.contains("-EditionProof") {
            try await SyntheticRenderCheck.precisionProof(in:paths)
        }
        return paths
    }

    static func samePixels(_ png:Data,reference:URL) throws -> Bool {
        guard let paths=simulatorPaths,
              reference == paths.packaged.appendingPathComponent("reference.png") else {
            throw ArtworkError.render
        }
        return try SyntheticRenderCheck.matchesExport(png)
    }
}
#endif
