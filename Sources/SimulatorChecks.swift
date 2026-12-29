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
// Only the two synthetic plates have this size and a single clipped white
// label in this rectangle. Compare premultiplied sRGB, including alpha.
// Re-encoded direct copies, extra controls and text on a wrong page all fail.
enum PrintedOracle {
    static func matches(_ actual:[UInt8],plate:[UInt8]) -> Bool {
        guard actual.count==257*149*4,plate.count==actual.count else { return false }
        var marks=0,white=0
        for y in 0..<149 {
            for x in 0..<257 {
                let i=(y*257+x)*4
                let inText=(8..<158).contains(x) && (9..<41).contains(y)
                let da=Int(actual[i+3])-Int(plate[i+3])
                var peak=0
                for channel in 0..<4 {
                    peak=max(peak,abs(Int(actual[i+channel])-Int(plate[i+channel])))
                }
                if !inText {
                    // PNG straight-alpha storage can round by one on readback.
                    guard da==0 && peak<=1 else { return false }
                    continue
                }
                guard da>=0 else { return false }
                if peak>=12 { marks+=1 }
                if da>=12 && min(actual[i],actual[i+1],actual[i+2])>=200 { white+=1 }
            }
        }
        return marks>=16 && white>=4
    }
}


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
    // All error text entering XCTest is generated here, with no filesystem
    // paths, arbitrary NSError messages or user identifiers.
    static func failure(_ error:Error) -> String {
        if let issue=error as? Mismatch {
            return String(issue.description.prefix(90).filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0=="-") })
        }
        if error is CancellationError { return "cancelled" }
        if let issue=error as? ArtworkError {
            switch issue {
            case .empty: return "empty"
            case .render: return "render"
            case .denied: return "denied"
            case .tooLarge: return "too-large"
            }
        }
        return "validation-failed"
    }

    static func printedEdition(_ data:Data,in root:URL) throws -> String {
        let pixels=try components(read(data))
        var found=[String]()
        for name in ["page2","page10"] {
            let file=root.appendingPathComponent("Art/UI/Pages/plate_"+name+".png")
            let plate=try components(read(Data(contentsOf:file)))
            if PrintedOracle.matches(pixels,plate:plate) { found.append(name) }
        }
        guard found.count==1 else { throw Mismatch("edition-ink") }
        return "printed-"+found[0]+"-257x149"
    }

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

    // Read every pixel in its own colour space. At 2x output the badge is
    // placed at native density so no interpolation kernel enters the oracle.
    static func verifyPlate(_ pixels:[UInt16],badge:Bool,magenta:[Int],before:[UInt16]?=nil,phase:String="base") throws {
        guard pixels.count==514*298*4,magenta.count==4 else { throw ArtworkError.render }
        if let before,before.count != pixels.count { throw Mismatch("p3-boundary-size") }
        let ink=[4096,28672,8192,32768],clear=[0,0,0,0],black=[0,0,0,65535]
        for y in 0..<298 {
            for x in 0..<514 {
                let expected:[Int]
                if badge && x>=10 && x<61 && y>=8 && y<63 {
                    expected=y<27 ? black:magenta
                } else {
                    expected=(x>=12 && x<502 && y>=12 && y<286) ? ink:clear
                }
                let offset=(y*514+x)*4
                for c in 0..<4 {
                    // Premultiplied half alpha cannot survive an 8-bit
                    // roundtrip within four units at 16-bit precision.
                    let a=Int(pixels[offset+c])
                    let b=before.map { Int($0[offset+c]) }
                    let e=expected[c]
                    guard abs(a-e)<=4,b.map({ abs($0-e)<=4 }) ?? true else {
                        let prior=b.map { String($0) } ?? "none"
                        throw Mismatch("p3-\(x)x\(y)-c\(c)-e\(e)-b\(prior)-a\(a)-\(phase)")
                    }
                }
            }
        }
    }

    private static func checkPrecision(_ png:Data,badge:Bool,before:[UInt16]?=nil,phase:String="base") throws -> [UInt16] {
        guard ExportGrid.pngSize(png)==CanvasSpec(width:514,height:298),png.count>25,
              png[24]==16,png[25]==6,
              let p3=CGColorSpace(name:CGColorSpace.displayP3),
              let srgb=CGColorSpace(name:CGColorSpace.sRGB),
              let rgb=CGColor(colorSpace:srgb,components:[1,0,1,1]),
              let wide=rgb.converted(to:p3,intent:.defaultIntent,options:nil)?.components,
              let source=CGImageSourceCreateWithData(png as CFData,nil),
              CGImageSourceGetCount(source)==1,
              let decoded=CGImageSourceCreateImageAtIndex(source,0,nil),decoded.bitsPerComponent==16,
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              decoded.width==514,decoded.height==298,
              let space=decoded.colorSpace,CFEqual(space,p3) || space.name.map({ CFEqual($0,CGColorSpace.displayP3) })==true,
              let buffer=CGContext(data:nil,width:514,height:298,bitsPerComponent:16,
                                   bytesPerRow:514*8,space:p3,bitmapInfo:sixteen),
              buffer.bytesPerRow==514*8,
              let address=buffer.data else { throw ArtworkError.render }
        buffer.setBlendMode(.copy)
        buffer.interpolationQuality = .none
        buffer.draw(decoded,in:CGRect(x:0,y:0,width:514,height:298))
        let samples=withExtendedLifetime(buffer) {
            Array(UnsafeBufferPointer(start:address.assumingMemoryBound(to:UInt16.self),count:514*298*4))
        }
        try verifyPlate(samples,badge:badge,magenta:wide.map { Int(($0*65535).rounded()) },
                        before:before,phase:phase)
        return samples
    }

    static func precisionProof(in paths:MediaPaths) async throws {
        let source="Art/UI/Pages/page10.png"
        let bytes=try precisionPlate()
        try bytes.write(to:paths.packaged.appendingPathComponent(source),options:.atomic)
        _=try checkPrecision(bytes,badge:false)
        let canvas=CanvasSpec(width:257,height:149)
        let original=RenderPlan(FrameSpec(background:source),canvas:canvas)
        let expected=try Compositor.originalPNG(source,media:paths)
        guard expected==bytes else { throw ArtworkError.render }
        // 74 x 68 sRGB pixels cover 37 x 34 authored units at this density.
        let overlay=ArtLayer(path:Tile.badge.file,x:0,y:0,width:37,height:34)
        let plan=RenderPlan(FrameSpec(base:source,art:[overlay]),canvas:canvas)
        var reference:[UInt16]?
        for fresh in [true,false] {
            let direct=try await Compositor.export.png(original,media:paths,freshCapture:fresh)
            guard direct==bytes else { throw ArtworkError.render }
            let combined=try await Compositor.export.png(plan,media:paths,freshCapture:fresh)
            let samples=try checkPrecision(combined,badge:true)
            if let reference,reference != samples { throw Mismatch("p3-capture-modes") }
            reference=samples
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
    @MainActor static var editionChecks="not-run"

    static func verifiedArtwork(_ bytes:Data) throws -> String {
        if let direct=try? editionProof(bytes) { return direct }
        guard let root=simulatorPaths?.packaged else { throw ArtworkError.render }
        return try SyntheticRenderCheck.printedEdition(bytes,in:root)
    }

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
        try await DeskSeed.install(in:paths.packaged)
        if ProcessInfo.processInfo.arguments.contains("-EditionProof") {
            // A faulty preflight used to hide the entire title with no
            // evidence of which stage failed. Preserve each failed check,
            // then independently exercise the controls and Photos writes.
            var checks=[String]()
            do {
                try await SyntheticRenderCheck.precisionProof(in:paths)
                checks.append("p3-ok")
            } catch { checks.append("p3-"+SyntheticRenderCheck.failure(error)) }
            do {
                try await SyntheticRenderCheck.orientationProof(in:paths)
                checks.append("axis-ok")
            } catch { checks.append("axis-"+SyntheticRenderCheck.failure(error)) }
            do {
                try await SyntheticRenderCheck.grdProof(in:paths)
                checks.append("grd-ok")
            } catch { checks.append("grd-"+SyntheticRenderCheck.failure(error)) }
            do {
                try await SyntheticRenderCheck.ornamentProof(in:paths)
                checks.append("ornament-ok")
            } catch { checks.append("ornament-"+SyntheticRenderCheck.failure(error)) }
            try Task.checkCancellation()
            let outcome=checks.joined(separator:" ")
            await MainActor.run { editionChecks=outcome }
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
// Disposable simulator fixture only. No mutations of the renderer or pixels.
extension SyntheticRenderCheck {
    static func unpackP3(_ bytes:[UInt8],stride:Int) throws -> [UInt16] {
        guard stride>=514*8,stride<=bytes.count/298 else { throw Mismatch("p3-stride") }
        var result=[UInt16](repeating:0,count:514*298*4)
        for row in 0..<298 {
            let start=row*stride
            for index in 0..<(514*4) {
                let i=start+index*2
                result[row*514*4+index]=UInt16(bytes[i]) | (UInt16(bytes[i+1])<<8)
            }
        }
        return result
    }

    static func compareP3(_ image:CGImage,png:Data,fresh:Bool) throws {
        guard image.width==514,image.height==298,image.bitsPerComponent==16,image.bitsPerPixel==64,
              image.alphaInfo == .premultipliedLast,
              image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Little,
              let space=image.colorSpace,let p3=CGColorSpace(name:CGColorSpace.displayP3),
              CFEqual(space,p3) || space.name.map({ CFEqual($0,CGColorSpace.displayP3) })==true,
              let data=image.dataProvider?.data else { throw Mismatch("p3-preencode-format") }
        // The image backing store can have padded rows. Read the bytes of the
        // actual rendered bitmap, without drawing it into another context.
        let original=try unpackP3(Array(data as Data),stride:image.bytesPerRow)
        _=try checkPrecision(png,badge:true,before:original,phase:fresh ? "fresh":"mapped")
    }
}

#endif

// Dedicated simulator test. Draw a unique small pattern and encode it to a
// JPEG with an EXIF direction. Compare to the *decoded* samples of that JPEG,
// never to the pre-compression drawing, so codec rounding isn't mistaken for
// an image transformation. No photo-library read or non-fixture path.
#if DEBUG && targetEnvironment(simulator)
import ImageIO

extension SyntheticRenderCheck {
    private static func asymmetricJPEG(_ direction:Int,raw:CanvasSpec) throws -> Data {
        let flags=CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let space=CGColorSpace(name:CGColorSpace.sRGB),
              let context=CGContext(data:nil,width:raw.width,height:raw.height,bitsPerComponent:8,
                                    bytesPerRow:raw.width*4,space:space,bitmapInfo:flags),
              let pointer=context.data else { throw Mismatch("fixture-bitmap") }
        let bytes=pointer.assumingMemoryBound(to:UInt8.self)
        for y in 0..<raw.height {
            for x in 0..<raw.width {
                let offset=(y*raw.width+x)*4
                bytes[offset]=UInt8(3+x*5+y*2)
                bytes[offset+1]=UInt8(7+x*2+y*9)
                bytes[offset+2]=UInt8(x<11 && y>6 ? 239:13)
                bytes[offset+3]=255
            }
        }
        guard let bitmap=context.makeImage(),
              let result=CFDataCreateMutable(nil,0),
              let stream=CGImageDestinationCreateWithData(result,"public.jpeg" as CFString,1,nil)
        else { throw Mismatch("fixture-jpeg") }
        let tags:[CFString:Any]=[
            kCGImagePropertyOrientation:direction,
            kCGImagePropertyTIFFDictionary:[kCGImagePropertyTIFFOrientation:direction],
            kCGImageDestinationLossyCompressionQuality:1.0,
        ]
        CGImageDestinationAddImage(stream,bitmap,tags as CFDictionary)
        guard CGImageDestinationFinalize(stream) else { throw Mismatch("fixture-compress") }
        return result as Data
    }

    // Independent inverse lookup. Production RasterOrientation sends each
    // source sample to its destination; this oracle works backwards.
    private static func upright(_ input:[UInt8],direction:Int,raw:CanvasSpec,output:CanvasSpec) -> [UInt8] {
        let w=raw.width,h=raw.height
        var result=[UInt8](repeating:0,count:input.count)
        for y in 0..<output.height {
            for x in 0..<output.width {
                let point:(Int,Int)
                switch direction {
                case 1: point=(x,y)
                case 2: point=(w-1-x,y)
                case 3: point=(w-1-x,h-1-y)
                case 4: point=(x,h-1-y)
                case 5: point=(y,x)
                case 6: point=(y,h-1-x)
                case 7: point=(w-1-y,h-1-x)
                default:point=(w-1-y,x)
                }
                let dst=(y*output.width+x)*4
                let src=(point.1*w+point.0)*4
                for c in 0..<4 { result[dst+c]=input[src+c] }
            }
        }
        return result
    }

    private static func uprightPNG(_ data:Data,expected:CanvasSpec,samples:[UInt8],phase:String) throws {
        guard ExportGrid.pngSize(data)==expected,
              let source=CGImageSourceCreateWithData(data as CFData,nil),
              let meta=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              (meta[kCGImagePropertyOrientation] as? Int ?? 1)==1,
              let image=CGImageSourceCreateImageAtIndex(source,0,nil),
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              try components(image,expected:expected)==samples
        else { throw Mismatch(phase) }
    }

    static func orientationProof(in paths:MediaPaths) async throws {
        let raw=CanvasSpec(width:37,height:19)
        for code in 1...8 {
            let size=code<5 ? raw:CanvasSpec(width:raw.height,height:raw.width)
            let encoded=try asymmetricJPEG(code,raw:raw)
            guard let source=CGImageSourceCreateWithData(encoded as CFData,nil),
                  let meta=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
                  (meta[kCGImagePropertyOrientation] as? Int ?? 1)==code,
                  let stored=CGImageSourceCreateImageAtIndex(source,0,nil),
                  CGImageSourceGetStatusAtIndex(source,0) == .statusComplete
            else { throw Mismatch("fixture-tags-\(code)") }
            let expected=upright(try components(stored,expected:raw),direction:code,raw:raw,output:size)
            let path="Art/axis-\(code).jpg"
            let file=paths.packaged.appendingPathComponent(path)
            try encoded.write(to:file,options:.atomic)
            let theme=try JSONDecoder().decode(ThemeSpec.self,from:JSONEncoder().encode(["sprites":["axis":path]]))
            let skin=ClassicSkin(theme:theme,media:paths)
            guard try Compositor.dimensions(file)==size,
                  let fitted=await skin.originalCanvas(path),fitted==size,
                  let view=skin.image("axis")?.cgImage,
                  try components(view,expected:size)==expected
            else { throw Mismatch("fixture-preview-\(code)") }
            let layer=FrameSpec(base:nil,art:[ArtLayer(path:path,x:0,y:0)])
            guard let display=await Compositor.shared.frame(layer,media:paths,canvas:size),
                  let frame=display.cgImage,try components(frame,expected:size)==expected
            else { throw Mismatch("fixture-frame-\(code)") }
            try uprightPNG(skin.pagePNG("axis"),expected:size,samples:expected,phase:"fixture-original-\(code)")
            let background=RenderPlan(FrameSpec(background:path),canvas:size)
            let overlay=RenderPlan(layer,canvas:size)
            for fresh in [true,false] {
                let direct=try await Compositor.export.png(background,media:paths,freshCapture:fresh)
                try uprightPNG(direct,expected:size,samples:expected,phase:"fixture-background-\(code)")
                let painted=try await Compositor.export.png(overlay,media:paths,freshCapture:fresh)
                try uprightPNG(painted,expected:size,samples:expected,phase:"fixture-layer-\(code)")
            }
        }
    }
}
#endif

// Dedicated simulator fixture. Reading the PNG scanlines avoids the loss of
// RGB at low alpha inherent in drawing into a premultiplied bitmap context.
#if DEBUG && targetEnvironment(simulator)
import Foundation

extension SyntheticRenderCheck {
    static func grdProof(in paths:MediaPaths) async throws {
        let key="Art/alpha-ramp.grd"
        let url=paths.packaged.appendingPathComponent(key)
        let size=CanvasSpec(width:32,height:32)
        let rgba=GRDRamp.samples()
        let bytes=GRDRamp.planar(rgba)
        let source=PacGraphicSource(data:bytes)
        let span=PacGraphicSlice(offset:0,length:source.length)
        let pixels=try source.decode(span,order:.rgba,storage:.canvas)
        guard pixels.width==32,pixels.height==32,pixels.bytesPerRow==128,
              pixels.bytes.elementsEqual(rgba) else { throw Mismatch("grd-planes") }
        try bytes.write(to:url,options:.atomic)
        guard let image=Compositor.originalLayer(url),image.alphaInfo == .last,
              image.bitsPerComponent==8,image.bitsPerPixel==32,
              image.width==32,image.height==32 else { throw Mismatch("grd-provider") }

        func verify(_ png:Data,route:String) throws {
            guard ExportGrid.pngSize(png)==size else { throw Mismatch("grd-size-\(route)") }
            let decoded=try GRDRamp.samplesInPNG(png)
            if let i=rgba.indices.first(where:{ decoded[$0] != rgba[$0] }) {
                let a=rgba[(i/4)*4+3],channel=i%4
                throw Mismatch("grd-\(route)-alpha-\(a)-channel-\(channel)")
            }
        }
        try verify(Compositor.originalPNG(key,media:paths),route:"original")
        let plan=RenderPlan(FrameSpec(background:key),canvas:size)
        for fresh in [true,false] {
            let encoded=try await Compositor.export.png(plan,media:paths,freshCapture:fresh)
            try verify(encoded,route:fresh ? "fresh":"mapped")
        }
    }
}

private enum GRDRamp {
    enum Invalid:Error { case header, block, codes, size, checksum, scanline }

    // Four independent colours per alpha value, including nonzero RGB at 0.
    static func samples() -> [UInt8] {
        var out=[UInt8]()
        for index in 0..<1024 {
            let band=index/256
            out.append(UInt8(truncatingIfNeeded:index*17+band*23+55))
            out.append(UInt8(truncatingIfNeeded:index*3+band*41+127))
            out.append(UInt8(truncatingIfNeeded:index*11+band*53+191))
            out.append(UInt8(truncatingIfNeeded:index))
        }
        return out
    }

    static func planar(_ rgba:[UInt8]) -> Data {
        var data=Data([2,1,32,0,32,0,32,0,0,0,32,0,0,0,32,0])
        for _ in 0..<4 { data.append(contentsOf:[32,4,0,0]) } // 32 * 33 bytes per plane
        for channel in [3,0,1,2] {
            for row in (0..<32).reversed() {
                data.append(32)
                for x in 0..<32 { data.append(rgba[(row*32+x)*4+channel]) }
            }
        }
        return data
    }

    private static func predict(_ mode:Int,_ a:Int,_ b:Int,_ c:Int) throws -> Int {
        switch mode {
        case 0: return 0
        case 1: return a
        case 2: return b
        case 3: return (a+b)/2
        case 4:
            let da=abs(b-c),db=abs(a-c),dc=abs(a+b-c-c)
            if da<=db && da<=dc { return a }
            return db<=dc ? b:c
        default: throw Invalid.scanline
        }
    }

    static func samplesInPNG(_ png:Data) throws -> [UInt8] {
        guard png.count>45,png.count<=1_048_576,
              png[24]==8,png[25]==6,png[26]==0,png[27]==0,png[28]==0 else { throw Invalid.header }
        var stream=[UInt8](),offset=8
        while offset+12<=png.count {
            let length=png[offset..<(offset+4)].reduce(0) { $0*256+Int($1) }
            let end=offset+12+length
            guard end<=png.count else { throw Invalid.header }
            if png[(offset+4)..<(offset+8)].elementsEqual("IDAT".utf8) {
                stream.append(contentsOf:png[(offset+8)..<(end-4)])
            }
            offset=end
        }
        guard offset==png.count else { throw Invalid.header }
        var inflater=Deflate(bytes:stream)
        let encoded=try inflater.rows()
        var out=[UInt8]()
        for y in 0..<32 {
            let start=y*129
            for x in 0..<128 {
                let i=out.count
                let left=x<4 ? 0:Int(out[i-4])
                let top=y==0 ? 0:Int(out[i-128])
                let corner=(x<4 || y==0) ? 0:Int(out[i-132])
                let p=try predict(Int(encoded[start]),left,top,corner)
                out.append(encoded[start+x+1] &+ UInt8(p))
            }
        }
        return out
    }

    // A bounded, portable oracle for the one 4,128-byte zlib stream. No
    // transcode, colour conversion, device-specific decoder or linked library.
    private struct Deflate {
        let bytes:[UInt8]
        var bit=16
        private static let limit=32*129

        private mutating func read(_ count:Int) throws -> Int {
            guard bit+count<=(bytes.count-4)*8 else { throw Invalid.size }
            var value=0
            for i in 0..<count {
                value |= (Int(bytes[bit/8]) >> (bit%8) & 1) << i
                bit+=1
            }
            return value
        }

        // Canonical codes, keyed by a leading one followed by the code bits.
        private func table(_ lengths:[Int]) throws -> [Int:Int] {
            var result=[Int:Int](),next=0
            for width in 1...15 {
                next*=2
                let prefix=1<<width
                for index in lengths.indices where lengths[index]==width {
                    guard next<prefix else { throw Invalid.codes }
                    result[prefix+next]=index
                    next+=1
                }
            }
            return result
        }

        private mutating func symbol(_ table:[Int:Int]) throws -> Int {
            var code=1
            for _ in 0..<15 {
                code=try 2*code+read(1)
                if let value=table[code] { return value }
            }
            throw Invalid.codes
        }

        private mutating func trees(_ kind:Int) throws -> ([Int:Int],[Int:Int]) {
            if kind==1 {
                let fixed=(0..<288).map { $0<144 ? 8:($0<256 ? 9:($0<280 ? 7:8)) }
                return try (table(fixed),table([Int](repeating:5,count:32)))
            }
            guard kind==2 else { throw Invalid.block }
            let literals=try read(5)+257,distances=try read(5)+1,active=try read(4)+4
            let sequence=[16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15]
            var order=[Int](repeating:0,count:19)
            for i in 0..<active { order[sequence[i]]=try read(3) }
            let codes=try table(order)
            var all=[Int]()
            while all.count<literals+distances {
                let value=try symbol(codes)
                switch value {
                case 16:
                    guard let previous=all.last else { throw Invalid.codes }
                    all.append(contentsOf:repeatElement(previous,count:try read(2)+3))
                case 17: all.append(contentsOf:repeatElement(0,count:try read(3)+3))
                case 18: all.append(contentsOf:repeatElement(0,count:try read(7)+11))
                default: all.append(value)
                }
            }
            guard literals<=286,all.count==literals+distances,all[256]>0 else { throw Invalid.codes }
            return try (table(Array(all.prefix(literals))),table(Array(all.suffix(distances))))
        }

        mutating func rows() throws -> [UInt8] {
            guard bytes.count>=8,bytes[0]&15==8,bytes[0]>>4<=7,bytes[1]&32==0,
                  (Int(bytes[0])*256+Int(bytes[1]))%31==0 else { throw Invalid.header }
            let base=[3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258]
            var out=[UInt8](),last=false
            repeat {
                last=try read(1)==1
                let kind=try read(2)
                if kind==0 {
                    bit=(bit+7)/8*8
                    let length=try read(16),inverse=try read(16)
                    guard length+inverse==65535,out.count+length<=Self.limit else { throw Invalid.block }
                    for _ in 0..<length { out.append(try UInt8(read(8))) }
                    continue
                }
                let (literal,distance)=try trees(kind)
                while true {
                    let token=try symbol(literal)
                    if token==256 { break }
                    guard token<286,out.count<Self.limit else { throw Invalid.size }
                    if token<256 { out.append(UInt8(token)); continue }
                    let k=token-257
                    let length=try base[k]+read(k==28 ? 0:max(0,k/4-1))
                    let d=try symbol(distance)
                    guard d<30 else { throw Invalid.codes }
                    let extra=max(0,d/2-1)
                    let start=d<4 ? d+1:1+((2+d%2)<<extra)
                    let back=try start+read(extra)
                    guard back<=out.count,out.count+length<=Self.limit else { throw Invalid.size }
                    for _ in 0..<length { out.append(out[out.count-back]) }
                }
            } while !last
            guard out.count==Self.limit,(bit+7)/8==bytes.count-4 else { throw Invalid.size }
            var a=1,b=0
            for byte in out { a=(a+Int(byte))%65521; b=(b+a)%65521 }
            let expected=bytes.suffix(4).reduce(0) { $0*256+Int($1) }
            guard b*65536+a==expected else { throw Invalid.checksum }
            return out
        }
    }
}
#endif

// Generated geometry only. This extension is linked into the disposable simulator target.
#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// Pixel oracle independent of PictureMarkup's layout. Three shared edges,
/// one 1pt gap, and a first label starting 1pt from the upper border.
enum OrnamentPixels {
    static func error(actual:[UInt8],reference:[UInt8],scale:Int,dual:Bool) -> String? {
        guard scale==1 || scale==2 else { return "scale" }
        let w=240*scale,h=156*scale
        guard actual.count==w*h*4,reference.count==actual.count else { return "length" }
        var marks=[Int](repeating:0,count:6)
        var signatures=[Int](repeating:0,count:2)
        for y in 0..<h {
            let dy=y/scale
            let row:Int
            switch dy {
            case 1..<41: row=0
            case 53..<93: row=1
            case 106..<146: row=2
            default: row = -1
            }
            for x in 0..<w {
                let i=(y*w+x)*4
                let inColumn=(8..<232).contains(x/scale)
                if inColumn && row>=0 {
                    guard reference[i+3]==0 else { return "signature-over-text" }
                    if actual[i+3]>=48 && max(actual[i],actual[i+1],actual[i+2])>=48 {
                        let lower=dy >= (row==0 ? 21 : (row==1 ? 73 : 126))
                        marks[row*2+(lower ? 1:0)]+=1
                    }
                    continue
                }
                for k in 0..<4 where actual[i+k] != reference[i+k] {
                    return "outside-x\(x)-y\(y)-c\(k)"
                }
                if inColumn && ((41..<53).contains(dy) || (94..<106).contains(dy)) {
                    guard reference[i+3]>=254 && reference[i+1]>=225 else { return "signature-lost" }
                    signatures[dy<53 ? 0:1]+=1
                } else if reference[i+3] != 0 { return "signature-outside" }
            }
        }
        let minimum=8*scale*scale
        for i in 0..<3 {
            guard marks[i*2]+marks[i*2+1]>=minimum else { return "missing-line-\(i)" }
            if dual && min(marks[i*2],marks[i*2+1])<minimum { return "missing-half-\(i)" }
        }
        guard signatures==[Int](repeating:224*12*scale*scale,count:2) else { return "signature-count" }
        return nil
    }
}

extension SyntheticRenderCheck {
    @MainActor static func ornamentProof(in _:MediaPaths) throws {
        let lines=[
            PictureText.Line(box:[8,1,224,40],zh:"水 A1",ja:"空 B1",size:30,ink:.glow),
            PictureText.Line(box:[8,53,224,40],zh:"水 A2",ja:"空 B2",size:30,ink:.magenta,centered:true),
            PictureText.Line(box:[8,106,224,40],zh:"水 A3",ja:"空 B3",size:30,ink:.rose,slanted:true)
        ]
        for scale in [1,2] {
            let target=CanvasSpec(width:240*scale,height:156*scale)
            let size=target.size
            let solid=ImageRenderer(content:Color(.sRGB,red:0,green:1,blue:0,opacity:1)
                .frame(width:size.width,height:size.height))
            solid.scale=1
            guard let source=solid.cgImage else { throw Mismatch("ornament-badge") }
            @MainActor func draw(_ contents:[PictureText.Line],_ language:SubtitleLanguage) throws -> [UInt8] {
                let page=PictureText(background:"plate_sample",width:240,height:156,lines:contents,
                                     signatures:[[8,41,224,12],[8,94,224,12]])
                let view=PictureMarkup(page:page,language:language,source:UIImage(cgImage:source))
                    .frame(width:size.width,height:size.height)
                    .environment(\.displayScale,1)
                let renderer=ImageRenderer(content:view)
                renderer.proposedSize=ProposedViewSize(size)
                renderer.scale=1
                renderer.isOpaque=false
                guard let image=renderer.cgImage else { throw Mismatch("ornament-lettering") }
                return try components(image,expected:target)
            }
            let control=try draw([],.zh)
            for (index,language) in [SubtitleLanguage.zh,.ja,.both].enumerated() {
                let actual=try draw(lines,language)
                if let issue=OrnamentPixels.error(actual:actual,reference:control,scale:scale,dual:language == .both) {
                    throw Mismatch("ornament-s\(scale)-l\(index)-\(issue)")
                }
            }
        }
    }
}
#endif

#if DEBUG && targetEnvironment(simulator)
import CryptoKit
extension DeskSeed {
    static func hash(_ raw:Data)->String {SHA256.hash(data:raw).map{String(format:"%02x",$0)}.joined()}
    static let originPNG="0648a516555e731d75566472d12e163209b033267caba45a75a71636837bacb7",emptyPNG="72b74a03686757d2a420772627e9fc67b12ffdd85a232911b1ffc308a03409bd"
    static let endpoints=["431ed984f207348fe03a73bb71ef3e71a2a416ea61a60e1f4a3cc0d8575e3a11","f9098d3362546bf8781961f12604c8cf0837ccae22528c8dd5477cf77c2b3349"]
    static func install(in root:URL) async throws {
        guard enabled else {return}
        try await Task.detached(priority:.utility) {
            let pair=try images()
            _=try measure(pair.source,pair.plate,pair.zones)
            for src in [false,true] {
                let file=root.appendingPathComponent(path(src))
                let bytes=png(src ? pair.source:pair.plate)
                guard hash(bytes)==(src ? originPNG:emptyPNG) else {throw Fault.bytes}
                try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                try bytes.write(to:file,options:.atomic)
            }
        }.value
    }
    static func inspect(_ bytes:Data,original:Bool)throws {
        guard hash(bytes)==(original ? originPNG:emptyPNG) else {throw Fault.bytes}
        guard let input=CGImageSourceCreateWithData(bytes as CFData,nil),
              CGImageSourceGetStatus(input) == .statusComplete,CGImageSourceGetCount(input)==1,
              let bitmap=CGImageSourceCreateImageAtIndex(input,0,nil),
              bitmap.width==w,bitmap.height==h,bitmap.bitsPerComponent==8,bitmap.bitsPerPixel==32,
              let space=bitmap.colorSpace,space.model == .rgb,let rgb=CGColorSpace(name:CGColorSpace.sRGB),
              CFEqual(space,rgb) || space.name.map({CFEqual($0,CGColorSpace.sRGB)}) == true ||
                space.copyICCData().flatMap({ a in rgb.copyICCData().map{CFEqual(a,$0)} }) == true
        else {throw Fault.header}
        if original {return}
        let pair=try images()
        _=try measure(pair.source,pair.plate,pair.zones)
        var baseline=[[Int]]()
        for bg in [0,255] {
            var pixels=[UInt8](repeating:UInt8(bg),count:w*h*4)
            if bg==0 {for i in 0..<(w*h) {pixels[i*4+3]=255}}
            try pixels.withUnsafeMutableBytes { memory in
                guard let canvas=CGContext(data:memory.baseAddress,width:w,height:h,bitsPerComponent:8,
                                          bytesPerRow:w*4,space:space,
                                          bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
                else {throw Fault.header}
                canvas.setBlendMode(.normal)
                canvas.interpolationQuality = .none
                canvas.draw(bitmap,in:CGRect(x:0,y:0,width:w,height:h))
                canvas.flush()
            }
            try matte(pixels,pair.plate,bg:bg)
            let actual=try difference(pixels,pair.zones)
            guard actual.count==19,(bg==0 || actual==baseline),
                  hash(Data(pixels))==endpoints[bg==0 ? 0:1] else {throw Fault.matte}
            baseline=actual
        }
    }
}

@MainActor enum DeskLatch {
    struct Token:Sendable {
        let n:Int,original:Bool,version:UInt64,sheet:UInt64,surface:ObjectIdentifier
    }
    private static var pending:Token?
    private static var previous:Token?
    private static var completed=0
    static func arm(_ owner:PhotoSurface,page:String,file:String,hidden:Bool,comparing:Bool,
                    ready:Bool,revision:UInt64,sheet:UInt64) {
        pending=nil
        let original=completed==1
        if let previous {
            guard previous.sheet==sheet,previous.surface==ObjectIdentifier(owner),previous.version < revision else {return}
        }
        guard (0..<3).contains(completed),page=="deskHelp",ready,comparing==original,
              file==(original ? "deskHelp":"plate_deskHelp"),hidden else {return}
        pending=Token(n:completed+1,original:original,version:revision,sheet:sheet,surface:ObjectIdentifier(owner))
    }
    static func begin(_ surface:PhotoSurface?,sheet:UInt64)->Token? {
        defer {pending=nil}
        guard let token=pending,let surface,token.surface==ObjectIdentifier(surface),
              token.sheet==sheet,completed+1==token.n else {return nil}
        return token
    }
    static func finish(_ check:Token,sheet:UInt64)->String {
        guard check.sheet==sheet,check.n==completed+1 else {return "matte-fail-1"}
        previous=check
        completed+=1
        return "matte-\(completed)-"+(check.original ? "original":"19-9476-72779-12631-209-0-255")
    }
}
#endif
