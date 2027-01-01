import SwiftUI
import UIKit
import ImageIO

enum StagePicture {
    case metal(MetalPicture)
    case raster(UIImage)
    case transitionColor(Int)
}

/// Straight sRGBA, checked against the original control layers at build time.
/// Transparent planes retain their source RGB but require no texture or draw.
enum ReaderLayerPalette {
    // reader_effects.py checks every source pixel before accepting these constants.
    static let ruleBlack: UInt32 = 0x000000FF
    static let ruleWhite: UInt32 = 0xFFFFFFFF
    static let ruleClear: UInt32 = 0x448EFF00
    static let messageFrame: UInt32 = 0x448EFF00

    static func authored(_ rgb: Int) -> UInt32 {
        switch rgb {
        case 0: return ruleBlack
        case 0xffffff: return ruleWhite
        default: return (UInt32(truncatingIfNeeded: rgb) << 8) | 0xff
        }
    }

    static func color(_ rgba: UInt32, opacity: Double = 1) -> Color {
        Color(.sRGB, red: Double(rgba >> 24) / 255,
              green: Double((rgba >> 16) & 255) / 255,
              blue: Double((rgba >> 8) & 255) / 255,
              opacity: opacity * (Double(rgba & 255) / 255))
    }

    @ViewBuilder static func plane(_ rgba: UInt32) -> some View {
        if (rgba & 255) != 0 {
            color(rgba).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

#if canImport(Darwin)
import Darwin
#endif

/// An indexed PNG and a grayscale PNG of the same depth have identical
/// packed samples, scanline filters and Adam7 passes. Decode the indices
/// without tRNS, then attach the original straight palette exactly once.
/// The short-lived gray stream is never displayed or exported.
enum IndexedAlphaPNG {
    private static let crcTable:[UInt32] = (0..<256).map { index in
        var n=UInt32(index)
        for _ in 0..<8 { n = (n >> 1) ^ (n & 1 == 0 ? 0 : 0xedb88320) }
        return n
    }

    private static func crc(_ data:Data,_ range:Range<Int>) -> UInt32 {
        data.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
            var n=UInt32.max
            for i in range { n = (n >> 8) ^ crcTable[Int(UInt8(truncatingIfNeeded:n) ^ bytes[i])] }
            return ~n
        }
    }

    private static func word(_ data:Data,_ p:Int) -> UInt32 {
        UInt32(data[p])<<24 | UInt32(data[p+1])<<16 | UInt32(data[p+2])<<8 | UInt32(data[p+3])
    }

    static func isIndexed(_ data:Data) -> Bool {
        data.startIndex == 0 && data.count>=33 && data[25]==3 &&
        data.starts(with:[137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82])
    }

    struct Plane {
        let width:Int, height:Int, depth:Int
        let palette:[UInt32]
        let gray:Data

        /// ImageIO can unpack a 1/2/4-bit source to an 8-bit gray plane.
        /// Accept only exact multiples, never quantize a transformed sample.
        func expand(_ pixels:Data, bits:Int, row:Int) -> Data? {
            guard bits==depth || bits==8, row>0, row>=((width*bits+7)/8),
                  row<=pixels.count/height else { return nil }
            let mask=(1<<bits)-1, multiplier=mask/((1<<depth)-1)
            var result=Data(count:width*height*4)
            let ok=result.withUnsafeMutableBytes { (dst:UnsafeMutableRawBufferPointer) in
                pixels.withUnsafeBytes { (src:UnsafeRawBufferPointer) in
                    for y in 0..<height {
                        guard !Task.isCancelled else { return false }
                        for x in 0..<width {
                            let bit=x*bits
                            let sample=Int(src[y*row+bit/8] >> (8-bits-(bit&7))) & mask
                            let index=sample/multiplier
                            guard index<palette.count, index*multiplier==sample else { return false }
                            dst.storeBytes(of:palette[index],toByteOffset:(y*width+x)*4,as:UInt32.self)
                        }
                    }
                    return true
                }
            }
            return ok ? result:nil
        }
    }

    enum Source { case standard, indexed(Plane) }
    static func inspect(_ data:Data,width:Int,height:Int,limit:Int) -> Source? {
        guard isIndexed(data) else { return .standard }
        let depth=Int(data[24])
        guard (1...16_384).contains(width),(1...16_384).contains(height),
              width*height<=67_108_864, Int(word(data,16))==width, Int(word(data,20))==height,
              [1,2,4,8].contains(depth), data[26]==0, data[27]==0, data[28]<=1,
              crc(data,12..<29)==word(data,29) else { return nil }
        var p=33, colors=0..<0, alpha=0..<0, gray=Data()
        var started=false, ended=false
        while data.count-p>=12 {
            guard !Task.isCancelled else { return nil }
            let length=Int(word(data,p)), name=word(data,p+4)
            guard length<=data.count-p-12 else { return nil }
            let start=p+8, end=start+length
            guard crc(data,p+4..<end)==word(data,end) else { return nil }
            let chunk=p..<(end+4)
            p=end+4
            switch name {
            case 0x504c5445: // PLTE
                guard !started, colors.isEmpty, length>0,length%3==0,length/3<=1<<depth else { return nil }
                colors=start..<end
            case 0x74524e53: // tRNS
                guard !started,alpha.isEmpty,length>0,length<=colors.count/3 else { return nil }
                alpha=start..<end
            case 0x49444154: // IDAT
                guard !ended,!colors.isEmpty else { return nil }
                if !started {
                    guard alpha.contains(where:{ data[$0]>0 && data[$0]<255 }) else { return .standard }
                    // Original + gray compressed buffers, gray decode and
                    // provider, straight RGBA and its immutable bridge.
                    let pitch=((width*4+255)/256)*256
                    guard data.count<=(limit-3*pitch*height)/2 else { return nil }
                    gray.reserveCapacity(data.count)
                    gray.append(data.prefix(33))
                    gray[25]=0
                    var value=crc(gray,12..<29).bigEndian
                    withUnsafeBytes(of:&value) { gray.replaceSubrange(29..<33,with:$0) }
                    started=true
                }
                gray.append(data[chunk])
            case 0x49454e44: // IEND
                guard length==0,started,p==data.count else { return nil }
                gray.append(data[chunk])
                var palette=[UInt32]()
                for i in 0..<(colors.count/3) {
                    let offset=colors.lowerBound+3*i
                    let a=i<alpha.count ? data[alpha.lowerBound+i]:255
                    let rgb=word(data,offset) & 0xffffff00
                    palette.append((rgb | UInt32(a)).bigEndian)
                }
                return .indexed(Plane(width:width,height:height,depth:depth,palette:palette,gray:gray))
            default:
                guard name & 0x20000000 != 0 else { return nil } // unknown critical chunk
                if started { ended=true }
            }
        }
        return nil
    }

    static func corrected(_ image:CGImage,data:Data,limit:Int) -> CGImage? {
        guard let source=inspect(data,width:image.width,height:image.height,limit:limit) else { return nil }
        guard case let .indexed(plane)=source else { return image }
        guard !Task.isCancelled,let original=image.colorSpace,
              let space=(original.model == .indexed ? original.baseColorSpace:original),space.model == .rgb,
              let stream=CGImageSourceCreateWithData(plane.gray as CFData,nil),
              let gray=CGImageSourceCreateImageAtIndex(stream,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(stream,0) == .statusComplete,
              gray.width==plane.width,gray.height==plane.height,gray.colorSpace?.model == .monochrome,
              gray.bitsPerComponent==gray.bitsPerPixel,let raw=gray.dataProvider?.data,
              let pixels=plane.expand(raw as Data,bits:gray.bitsPerPixel,row:gray.bytesPerRow),
              let provider=CGDataProvider(data:pixels as CFData),!Task.isCancelled else { return nil }
        let flags=CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue))
        return CGImage(width:plane.width,height:plane.height,bitsPerComponent:8,bitsPerPixel:32,
                       bytesPerRow:plane.width*4,space:space,bitmapInfo:flags,provider:provider,
                       decode:nil,shouldInterpolate:image.shouldInterpolate,intent:image.renderingIntent)
    }
}

/// Image decoding, blending and PNG encoding run away from the main actor. All render
/// paths consume the same source-space plan, including the choices affecting this frame.
actor Compositor {
    static let shared = Compositor()
    static let thumbnails = Compositor(memoryMB: 16)
    static let picker = Compositor(memoryMB: 8)
    static let gallery = Compositor(memoryMB: 24)
    static let export = Compositor(memoryMB: 8)
    // An effective content folder can be edited in Files. Sealed packages
    // do not need a revision lookup. Metal's unscoped bitmap reader keeps
    // a revision conservatively when it cannot classify the URL.
    private final class Bitmap {
        let image:UIImage
        let revision:OriginalSet.Revision?
        // A GPU read can race a file edit before Metal rejects that upload.
        // Recheck the source once when software next uses those pixels.
        var visit:UInt64?
        init(_ image:UIImage,_ revision:OriginalSet.Revision?,_ visit:UInt64?) {
            self.image=image; self.revision=revision; self.visit=visit
        }
    }
    private let bitmaps = VoiceCacheRelief.track(NSCache<NSURL, Bitmap>())
    private var visit:UInt64=0

    static func revisitDocuments() async {
        await gallery.revisit()
        await thumbnails.revisit()
        await picker.revisit()
        await shared.revisit()
    }
    private func revisit() {
        visit &+= 1
        // A cached composite bypasses the per-file revision checks. No
        // pre-return bake may publish it again or warm old textures.
        flushEpoch &+= 1
        flights.cancelQueued()
        queuedKeys.removeAll()
        previous=nil
        latestKey=nil
        gpu.revisit()
    }

    private func cached(_ url:URL, verify:Bool=false)->UIImage? {
        guard let hit=bitmaps.object(forKey:url as NSURL) else { return nil }
        if verify || hit.visit != visit {
            guard hit.revision?.current != false else {
                bitmaps.removeObject(forKey:url as NSURL)
                return nil
            }
            hit.visit=verify ? nil:visit
        }
        return hit.image
    }

    static func tracksChanges(_ url:URL,media:MediaPaths?)->Bool {
        guard let media else { return true }
        guard media.usesFolder else { return false }
        let path=url.path
        return !path.hasPrefix(media.packaged.path+"/") &&
               !media.installed.contains(where:{ path.hasPrefix($0.path+"/") })
    }
    private let gpu = PlaneStore()
    private struct CacheKey: Equatable {
        let plan: RenderPlan
        let roots: [URL]
        let scaleTo: CanvasSpec?
        let colorMode: SpatialColor
    }
    private var previous: (CacheKey, MetalPicture)?
    private var latestKey:CacheKey?
    private var queuedKeys:[UInt64:CacheKey]=[:]
    private var generation: UInt64 = 0
    private var flights=RenderFlight()
    private var flushEpoch:UInt64=0
    private var clearAfterBake=false
    var preloadEpoch:UInt64 { flushEpoch }
    var bakeMetrics:RenderFlight.Metrics { flights.metrics }

    /// One call owns a revision list, never a second copy of every layer.
    /// Checking the selected roots again also detects an edited override that
    /// appeared while a lower-priority source was being decoded.
    struct OriginalSet: Sendable {
        struct Revision: Equatable, Sendable {
            let url: URL
            let length: Int
            let inode: UInt64
            #if canImport(Darwin)
            let device: Int64
            let changeSeconds, changeNanos: Int64
            let writeSeconds, writeNanos: Int64
            #else
            let modified: Date
            #endif

            init?(_ url:URL) {
                guard url.isFileURL, !Task.isCancelled else { return nil }
                self.url = url
                #if canImport(Darwin)
                var info = stat()
                let valid = url.withUnsafeFileSystemRepresentation { path in
                    guard let path else { return false }
                    return lstat(path, &info) == 0
                }
                guard valid, UInt32(info.st_mode) & UInt32(S_IFMT) == UInt32(S_IFREG), info.st_size > 0,
                      let count = Int(exactly:info.st_size) else { return nil }
                length = count
                inode = UInt64(info.st_ino)
                device = Int64(info.st_dev)
                changeSeconds = Int64(info.st_ctimespec.tv_sec)
                changeNanos = Int64(info.st_ctimespec.tv_nsec)
                writeSeconds = Int64(info.st_mtimespec.tv_sec)
                writeNanos = Int64(info.st_mtimespec.tv_nsec)
                #else
                guard let attrs = try? FileManager.default.attributesOfItem(atPath:url.path),
                      attrs[.type] as? FileAttributeType == .typeRegular,
                      let size = attrs[.size] as? NSNumber, size.intValue > 0,
                      let file = attrs[.systemFileNumber] as? NSNumber,
                      let date = attrs[.modificationDate] as? Date else { return nil }
                length = size.intValue
                inode = file.uint64Value
                modified = date
                #endif
            }

            var current: Bool { Self(url) == self }

            /// This is the same per-file bound as the installer. An in-place
            /// write after validation must not mutate the bytes sent to Photos.
            func copyBytes() -> Data? {
                guard length <= 512 * 1024 * 1024, current,
                      let file = try? FileHandle(forReadingFrom:url) else { return nil }
                defer { try? file.close() }
                #if canImport(Darwin)
                var info = stat()
                guard fstat(file.fileDescriptor, &info) == 0,
                      UInt64(info.st_ino) == inode, Int64(info.st_dev) == device else { return nil }
                #endif
                var result = Data()
                result.reserveCapacity(length)
                while result.count < length {
                    guard !Task.isCancelled,
                          let part = try? file.read(upToCount:min(1 << 20,length-result.count)),
                          !part.isEmpty else { return nil }
                    result.append(part)
                }
                return current && result.count == length ? result : nil
            }
        }

        let layers: [String:Revision]
        private let film: Revision?

        init(_ plan:RenderPlan, media:MediaPaths, film:URL? = nil) throws {
            var table = [String:Revision]()
            for item in plan.items where table[item.path] == nil {
                try Task.checkCancellation()
                guard let url = media.graphic(item.path), let stamp = Revision(url) else { throw ArtworkError.render }
                table[item.path] = stamp
            }
            layers = table
            if let film {
                guard let stamp = Revision(film) else { throw ArtworkError.render }
                self.film = stamp
            } else { self.film = nil }
            try check(media)
        }

        func check(_ media: MediaPaths) throws {
            try Task.checkCancellation()
            guard film?.current != false else { throw ArtworkError.render }
            for (path, stamp) in layers {
                try Task.checkCancellation()
                guard media.graphic(path) == stamp.url, stamp.current else { throw ArtworkError.render }
            }
        }
    }

    init(memoryMB: Int = 40) {
        bitmaps.totalCostLimit = memoryMB * 1024 * 1024
        bitmaps.countLimit = 40
    }

    static func flushAll() async {
        await shared.flush()
        await thumbnails.flush()
        await picker.flush()
        await gallery.flush()
        await export.flush()
    }

    func flush() {
        generation &+= 1
        flushEpoch &+= 1
        flights.cancelQueued()
        queuedKeys.removeAll()
        previous = nil
        latestKey = nil
        bitmaps.removeAllObjects()
        // The command buffer owns its inputs until completion. Keep the
        // active MetalFX bridge alive and disallow speculative preparation.
        if flights.metrics.inFlight != 0 { clearAfterBake=true }
        else { gpu.clear() }
    }

    /// Decode at the authored canvas size. The source is straight RGBA in
    /// top-down order. CoreGraphics converts alpha only at compositing time.
    /// A missing or malformed source never produces a cached partial frame.
    static func originalLayer(_ url: URL) -> CGImage? {
        guard !Task.isCancelled, let source = try? PacGraphicSource(url:url) else { return nil }
        return originalLayer(source)
    }

    // GRD stores straight 8-bit sRGB. For a wide composite, transform the
    // unassociated channels in linear light with the D65 sRGB-to-Display-P3
    // primary matrix. Round only once, after encoding and premultiplication.
    private static let linearGRD:[Double]=(0...255).map { value in
        let t=Double(value)/255
        return t<=0.04045 ? t/12.92:pow((t+0.055)/1.055,2.4)
    }

    // Segment spacing keeps the interpolation error below 0.005 of a 16-bit
    // level. For f(x)=1.055*x^(1/2.4)-0.055 the bound is max|f''|*h*h/8.
    // The two intervals have |f''| < 2367 and 21 respectively. Always use
    // the original transfer function around half-levels and at the knee.
    private static let encodedGRD:[Double]=(0...11776).map { i in
        let x=i<=4096 ? Double(i)/65536:Double(i-3584)/8192
        return x<=0.0031308 ? 12.92*x:1.055*pow(x,1/2.4)-0.055
    }

    private static func displayP3GRD(_ pixels:Data) -> Data? {
        guard !Task.isCancelled, !pixels.isEmpty, pixels.count%4==0,
              pixels.count<=Int.max/2 else { return nil }
        var output=Data(count:pixels.count*2)
        let table=linearGRD,curve=encodedGRD
        let complete=pixels.withUnsafeBytes { (input:UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (target:UnsafeMutableRawBufferPointer) -> Bool in
                @inline(__always) func code(_ value:Double,_ alpha:Double)->UInt16 {
                    if value>=1 { return UInt16(alpha) }
                    if value>=206.0/65536.0 {
                        let position=value<=0.0625 ? value*65536:3584+value*8192
                        let index=min(11775,Int(position))
                        let low=curve[index]
                        let scaled=alpha*(low+(curve[index+1]-low)*(position-Double(index)))
                        let level=scaled.rounded()
                        if abs(scaled-level)<0.495 { return UInt16(level) }
                    }
                    let c=value<=0.0031308 ? 12.92*value:1.055*pow(value,1/2.4)-0.055
                    return UInt16((alpha*min(1,max(0,c))).rounded())
                }
                var last:UInt32=0
                var packed:UInt64=0
                for i in stride(from:0,to:input.count,by:4) {
                    if i%16384==0 && Task.isCancelled { return false }
                    let pixel=input.loadUnaligned(fromByteOffset:i,as:UInt32.self)
                    if pixel != last {
                        last=pixel
                        let alpha=UInt16(input[i+3])*257
                        if alpha==0 { packed=0 }
                        else {
                            let r=table[Int(input[i])],g=table[Int(input[i+1])],b=table[Int(input[i+2])]
                            let a=Double(alpha)
                            let red=code(0.8224619687143623*r+0.1775380312856377*g,a)
                            let green=code(0.03319419885096162*r+0.9668058011490384*g,a)
                            let blue=code(0.01708263072112004*r+0.07239744066396342*g+0.9105199286149165*b,a)
                            packed=UInt64(red) | (UInt64(green)<<16) | (UInt64(blue)<<32) | (UInt64(alpha)<<48)
                        }
                    }
                    target.storeBytes(of:packed.littleEndian,toByteOffset:i*2,as:UInt64.self)
                }
                return true
            }
        }
        return complete && !Task.isCancelled ? output:nil
    }

    private static func originalLayer(_ source: PacGraphicSource, interpolate: Bool = false, displayP3:Bool=false) -> CGImage? {
        let slice = PacGraphicSlice(offset:0, length:source.length)
        guard let bitmap = try? source.decode(slice, order:.rgba, storage:.canvas),
              !Task.isCancelled, CanvasSpec(width:bitmap.width,height:bitmap.height).valid else { return nil }
        if displayP3 {
            guard let bytes=displayP3GRD(bitmap.bytes),
                  let provider=CGDataProvider(data:bytes as CFData),
                  let space=CGColorSpace(name:CGColorSpace.displayP3) else { return nil }
            let bits=CGBitmapInfo.byteOrder16Little.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue))
            return CGImage(width:bitmap.width,height:bitmap.height,bitsPerComponent:16,bitsPerPixel:64,
                           bytesPerRow:bitmap.width*8,space:space,bitmapInfo:bits,provider:provider,
                           decode:nil,shouldInterpolate:interpolate,intent:.defaultIntent)
        }
        guard let provider = CGDataProvider(data:bitmap.bytes as CFData),
              let space = CGColorSpace(name:CGColorSpace.sRGB) else { return nil }
        let attributes = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue))
        return CGImage(width:bitmap.width, height:bitmap.height, bitsPerComponent:8, bitsPerPixel:32,
                       bytesPerRow:bitmap.bytesPerRow, space:space, bitmapInfo:attributes,
                       provider:provider, decode:nil, shouldInterpolate:interpolate, intent:.defaultIntent)
    }

    private func read(_ url: URL) -> CGImage? {
        var budget=RenderBudget.Raster()
        return readForDisplay(url,budget:&budget)
    }

    private func readForDisplay(_ url:URL,budget:inout RenderBudget.Raster,media:MediaPaths?=nil,
                                retrying:Bool=false) -> CGImage? {
        // A cold GPU upload captures a fresh file revision even within a visit.
        // Never associate it with a stale software bitmap from the same visit.
        if let hit=cached(url,verify:media == nil) { return hit.cgImage }
        let track=Self.tracksChanges(url,media:media)
        let revision=track ? OriginalSet.Revision(url):nil
        guard !track || revision != nil else { return nil }
        func permits(_ size:CanvasSpec,oriented:Bool=false) -> Bool {
            budget.permits(size,oriented:oriented) &&
                (!retrying || RenderBudget.Raster().permits(size,oriented:oriented))
        }
        let native:CGImage
        if url.pathExtension.lowercased() == "grd" {
            guard !Task.isCancelled,let source=try? PacGraphicSource(url:url),
                  let info=try? source.descriptor(for:PacGraphicSlice(offset:0,length:source.length)),
                  permits(CanvasSpec(width:info.canvasWidth,height:info.canvasHeight)),
                  let bitmap=Self.originalLayer(source) else { return nil }
            native=bitmap
        } else {
            guard !Task.isCancelled,let source=CGImageSourceCreateWithURL(url as CFURL,nil),
                  let metadata=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
                  let transform=Self.orientation(metadata),
                  permits(transform.raw,oriented:transform.number != 1),
                  let bitmap=Self.decodedSource(source,expected:transform.displayed,header:metadata,url:url) else { return nil }
            native=bitmap
        }
        guard !Task.isCancelled else { return nil }
        if revision?.current == false {
            // A visible thumbnail has no interactive retry. Check both the
            // original frame budget and current headroom on its one reread.
            guard !retrying, let media, self === Self.thumbnails else { return nil }
            return readForDisplay(url,budget:&budget,media:media,retrying:true)
        }
        let cost=native.bytesPerRow*native.height
        if cost<=bitmaps.totalCostLimit,budget.retain(cost) {
            bitmaps.setObject(Bitmap(UIImage(cgImage:native),revision,media == nil ? nil:visit),forKey:url as NSURL,cost:cost)
        }
        return native
    }

    func display(_ plan: RenderPlan, media: MediaPaths, useMetal: Bool,
                 scaleTo: CanvasSpec? = nil, colorMode: SpatialColor = .perceptual) async -> StagePicture? {
        guard !plan.items.isEmpty, plan.canvas.valid, !Task.isCancelled else { return nil }
        if useMetal {
            let output = PresentationSize.canScale(from: plan.canvas, to: scaleTo) ? scaleTo : nil
            let key = CacheKey(plan:plan, roots:media.contentRoots, scaleTo:output,
                               colorMode:output == nil ? .perceptual : colorMode)
            generation &+= 1
            let request = generation
            latestKey=key
            if let old = previous, old.0 == key { return .metal(old.1) }
            let epoch=flushEpoch
            if flights.busy { queuedKeys[request]=key }
            let admitted:Bool = await withTaskCancellationHandler(operation:{
                await withCheckedContinuation { flights.enter(request,$0) }
            }, onCancel:{
                Task { await self.cancelWaitingBake(request) }
            })
            queuedKeys[request]=nil
            guard admitted else { return nil }
            defer {
                if clearAfterBake { gpu.clear(); clearAfterBake=false }
                flights.leave(request,cancelled:Task.isCancelled || flushEpoch != epoch)
            }
            guard !Task.isCancelled, flushEpoch == epoch else { return nil }
            if let old=previous, old.0==key { return .metal(old.1) }
            if let picture = gpu.prepare(plan, media: media, read: read) {
                guard !Task.isCancelled else { return nil }
                let budget=RenderBudget.current, resident=picture.residentBytes
                guard let work=budget.bake(planes:resident,count:picture.planes.count,
                                           canvas:plan.canvas,output:output,wide:key.colorMode != .perceptual) else {
                    gpu.discardScaleBuffers()
                    if output == nil, resident<=budget.planeLimit, reusable(key) { previous=(key,picture) }
                    return .metal(picture)
                }
                flights.submit(request,bytes:work.bytes)
                let ready = await withCheckedContinuation { continuation in
                    gpu.bake(picture, canvas: plan.canvas, output: work.scaled ? output:nil, mode:key.colorMode) {
                        continuation.resume(returning: $0)
                    }
                }
                guard !Task.isCancelled, flushEpoch == epoch else { return nil }
                // A newer caller may be waiting for precisely this image.
                // Never publish until the cancellation and flush barriers
                // above have passed.
                if reusable(key) { previous = (key, ready) }
                return .metal(ready)
            }
        }
        // The owner may have switched to software while the previous
        // composite and upscaler input remain strongly held. Retire only
        // those surfaces when another canvas-size decode no longer fits.
        if latestKey != nil, !flights.busy,
           RenderBudget.Raster(output:plan.canvas)?.permits(plan.canvas) != true {
            previous=nil
            latestKey=nil
            gpu.discardScaleBuffers()
        }
        if let bitmap = screenRaster(plan,media:media,thumbnail:false) { return .raster(bitmap) }
        return nil
    }

    private func reusable(_ key:CacheKey) -> Bool {
        if latestKey==key { return true }
        // A,A,B can also reuse the first A. Keep just one retained result
        // and never displace the latest request's already-cached picture.
        guard previous?.0 != latestKey, let next=flights.nextWaiting else { return false }
        return queuedKeys[next]==key
    }
    private func cancelWaitingBake(_ request: UInt64) {
        queuedKeys[request]=nil
        flights.cancelWaiting(request)
    }

    func preload(_ plan: RenderPlan, media: MediaPaths, epoch:UInt64) async {
        guard plan.canvas.valid, plan.items.count <= 12 else { return }
        // Yield between textures so foreground work can preempt speculative decoding.
        for item in plan.items {
            guard !Task.isCancelled, !flights.busy, flushEpoch==epoch else { return }
            let fragment = RenderPlan(FrameSpec(background:item.path), canvas:plan.canvas)
            _ = gpu.prepare(fragment, media:media, read:read)
            await Task.yield()
        }
    }

    /// Decode author-supplied small thumbnails directly, without building a full canvas.
    func pickerArt(_ path: String, media: MediaPaths, retryAfterEdit: Bool = true) -> UIImage? {
        guard !Task.isCancelled, let file = media.graphic(path) else { return nil }
        if let hit=cached(file) { return hit }
        let track=Self.tracksChanges(file,media:media)
        let revision=track ? OriginalSet.Revision(file):nil
        guard !track || revision != nil else { return nil }
        // Present the requested thumbnail even under pressure, but do not
        // refill the picker cache when its bitmap no longer fits the budget.
        func remember(_ image:UIImage) {
            guard let decoded=image.cgImage else { return }
            let cost=decoded.bytesPerRow * decoded.height
            var budget=RenderBudget.Raster()
            guard cost<=bitmaps.totalCostLimit, budget.retain(cost) else { return }
            bitmaps.setObject(Bitmap(image,revision,visit),forKey:file as NSURL,cost:cost)
        }
        if file.pathExtension.lowercased() == "grd" {
            guard let cg = Self.originalLayer(file), !Task.isCancelled else { return nil }
            let original = UIImage(cgImage:cg)
            let small = original.preparingThumbnail(of:CGSize(width:384, height:384)) ?? original
            guard !Task.isCancelled,revision?.current != false else { return nil }
            remember(small)
            return small
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let image: CGImage
        do {
            if let palette = try Self.paletteBytes(file, source: source) {
                // Resolve alpha before resampling. Keep only the small image.
                guard let native = Self.decodeBytes(palette), !Task.isCancelled else { return nil }
                if max(native.width,native.height) <= 384 {
                    image = native
                } else {
                    guard let small = UIImage(cgImage:native)
                        .preparingThumbnail(of: CGSize(width:384, height:384))?.cgImage else { return nil }
                    image = small
                }
            } else {
                guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 384
                ] as CFDictionary) else { return nil }
                image = small
            }
        } catch { return nil }
        guard !Task.isCancelled else { return nil }
        guard revision?.current != false else {
            // A replacement during downsampling can leave the fallback pointing
            // at older art. Resolve just this preview again, at most once.
            guard retryAfterEdit, RenderBudget.Raster().permits(CanvasSpec(width:384,height:384)) else { return nil }
            return pickerArt(path,media:media,retryAfterEdit:false)
        }
        let result = UIImage(cgImage:image)
        remember(result)
        return result
    }

    func frame(_ specification: FrameSpec, media: MediaPaths, canvas: CanvasSpec = .standard,
               thumbnail: Bool = false, nativeThumbnails: Bool = false,
               originals: OriginalSet? = nil) -> UIImage? {
        guard !Task.isCancelled, canvas.valid else { return nil }
        let plan = RenderPlan(specification, canvas:canvas)
        guard thumbnail && nativeThumbnails else {
            return screenRaster(plan,media:media,thumbnail:thumbnail,originals:originals)
        }
        // This synchronous pass is serialized by the thumbnail actor. One
        // native surface (<= 16,777,216 standard-range pixels) is temporary.
        // No full-size composite is retained after the 320 by 180 result.
        return autoreleasepool { () -> UIImage? in
            guard let full = screenRaster(plan,media:media,thumbnail:false,originals:originals),
                  !Task.isCancelled else { return nil }
            let target = Self.thumbnailSize(canvas)
            guard target != canvas.size else { return full }
            let result = Self.surface(target).image { context in
                context.cgContext.interpolationQuality = .high
                full.draw(in:CGRect(origin:.zero,size:target))
            }
            return Task.isCancelled ? nil : result
        }
    }

    private func screenRaster(_ plan:RenderPlan,media:MediaPaths,thumbnail:Bool,
                              originals:OriginalSet?=nil) -> UIImage? {
        let size=thumbnail ? Self.thumbnailSize(plan.canvas):plan.canvas.size
        let output=CanvasSpec(width:Int(size.width.rounded(.up)),height:Int(size.height.rounded(.up)))
        let limit=RenderBudget.current
        guard !Task.isCancelled,var budget=RenderBudget.Raster(output:output,budget:limit) else { return nil }
        if let originals {
            var estimate=RenderBudget.Export(limit)
            for layer in plan.items {
                guard let stamp=originals.layers[layer.path], stamp.current,estimate.permitsFile(stamp.length),
                      let pixels=try? Self.dimensions(stamp.url),
                      estimate.include(pixels,length:stamp.length,fresh:true) else { return nil }
            }
            guard estimate.permits(output) else { return nil }
        }
        return raster(plan,media:media,thumbnail:thumbnail,originals:originals,readScreen:{ url in
            self.readForDisplay(url,budget:&budget,media:media)
        })
    }

    static func thumbnailSize(_ canvas: CanvasSpec) -> CGSize {
        let size = canvas.size
        let scale: CGFloat = min(1,min(320/size.width,180/size.height))
        return CGSize(width:max(1,(size.width*scale).rounded()),height:max(1,(size.height*scale).rounded()))
    }

    private func raster(_ plan: RenderPlan, media: MediaPaths, thumbnail: Bool,
                        originals: OriginalSet? = nil, target: CanvasSpec? = nil,
                        film: CGImage? = nil, copySource: Bool = true,
                        sizes:[String:CanvasSpec]? = nil, profile:ExportColor? = nil,
                        readScreen:((URL)->CGImage?)?=nil) -> UIImage? {
        guard film != nil || !plan.items.isEmpty, plan.canvas.valid, !Task.isCancelled else { return nil }
        let native = plan.canvas.size
        let output = target?.size ?? (thumbnail ? Self.thumbnailSize(plan.canvas) : native)
        let scale = output.width / native.width
        var complete = true
        func draw(_ context:CGContext) {
            context.scaleBy(x:scale, y:output.height / native.height)
            if let film {
                let raw = CGSize(width:film.width, height:film.height)
                context.interpolationQuality = raw == output ? .none : .high
                UIImage(cgImage:film).draw(in:plan.canvas.bounds)
            }
            func shade() {
                context.setFillColor(UIColor.black.withAlphaComponent(CGFloat(plan.shadeOpacity)/255).cgColor)
                context.fill(plan.canvas.bounds)
            }
            for (number, item) in plan.items.enumerated() {
                if number == plan.shadeBefore { shade() }
                let drawn = autoreleasepool { () -> Bool in
                    guard !Task.isCancelled, let url = media.graphic(item.path) else { return false }
                    let decoded: CGImage?
                    if let originals {
                        guard let stamp = originals.layers[item.path], stamp.url == url,
                              stamp.current else { return false }
                        let grd = url.pathExtension.lowercased() == "grd"
                        if grd && UInt64(stamp.length) > PacGraphicLimits().maxPackedBytes + 32 { return false }
                        guard let data = copySource ? stamp.copyBytes() : try? Data(contentsOf:url, options:.mappedIfSafe),
                              data.count == stamp.length, stamp.current else { return false }
                        let expected = sizes?[item.path]
                        if grd {
                            let source = PacGraphicSource(data:data)
                            if let expected {
                                let slice = PacGraphicSlice(offset:0,length:source.length)
                                guard let info = try? source.descriptor(for:slice),
                                      info.canvasWidth == expected.width,
                                      info.canvasHeight == expected.height else { return false }
                            }
                            decoded = Self.originalLayer(source, interpolate:target != nil, displayP3:profile?.wideGRD == true)
                        } else {
                            decoded = Self.decodeBytes(data,expected:expected,strictDepth:target != nil)
                        }
                        guard stamp.current else { return false }
                    } else {
                        decoded = readScreen?(url)
                    }
                    guard !Task.isCancelled, let image = decoded else { return false }
                    let size = CGSize(width:image.width,height:image.height)
                    let rect = item.destination(size,on:plan.canvas)
                    guard rect.intersects(plan.canvas.bounds) else { return true }
                    let exact = target == nil ? (!thumbnail && size == rect.size)
                        : ExportGrid.exactPixels(size, in:rect, scale:scale)
                    context.interpolationQuality = exact ? .none : .high
                    UIImage(cgImage:image).draw(in:rect)
                    return true
                }
                guard drawn else { complete = false; return }
            }
            if plan.shadeBefore == plan.items.count { shade() }
        }
        let bitmap:UIImage?
        if let profile {
            bitmap=profile.render(output,draw:draw)
        } else {
            bitmap=Self.surface(output).image { draw($0.cgContext) }
        }
        return complete && !Task.isCancelled ? bitmap : nil
    }

    private static func surface(_ size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size:size,format:format)
    }

    /// Use the bytes just read, without touching the display or export caches.
    private static func decodeBytes(_ data:Data, expected:CanvasSpec? = nil, strictDepth:Bool=false,
                                    validatingOriginal:Bool=false) -> CGImage? {
        guard !Task.isCancelled,let source=CGImageSourceCreateWithData(data as CFData,nil) else { return nil }
        let indexed = !validatingOriginal && IndexedAlphaPNG.isIndexed(data) ? data:nil
        return decodedSource(source,expected:expected,strictDepth:strictDepth,indexed:indexed)
    }

    private static func orientation(_ metadata:[CFString:Any]) -> RasterOrientation? {
        guard let width=metadata[kCGImagePropertyPixelWidth] as? Int,
              let height=metadata[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let encoded=metadata[kCGImagePropertyOrientation]
        guard encoded == nil || encoded is Int else { return nil }
        return RasterOrientation(encoded as? Int ?? 1,raw:CanvasSpec(width:width,height:height))
    }

    /// Only the immutable Content snapshot can be mapped during decoding.
    /// A file opened through Files may be truncated in place. Read its tiny
    /// header first, then take a bounded snapshot only for indexed input.
    private static func paletteBytes(_ url: URL, source: CGImageSource) throws -> Data? {
        guard let type = CGImageSourceGetType(source), CFEqual(type,"public.png" as CFString) else { return nil }
        try Task.checkCancellation()
        let content = AssetDepot.resources.appendingPathComponent("Content",isDirectory:true)
        if url.isFileURL, url.path.hasPrefix(content.path + "/"),
           url.resolvingSymlinksInPath().path.hasPrefix(content.resolvingSymlinksInPath().path + "/") {
            let data = try Data(contentsOf:url, options:.mappedIfSafe)
            return IndexedAlphaPNG.isIndexed(data) ? data : nil
        }
        guard let stamp = OriginalSet.Revision(url) else { throw ArtworkError.render }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let header = try file.read(upToCount:33), header.count == 33 else { throw ArtworkError.render }
        guard IndexedAlphaPNG.isIndexed(header) else { return nil }
        guard RenderBudget.Export().permitsFile(stamp.length) else { throw ArtworkError.tooLarge }
        guard let data = stamp.copyBytes(), IndexedAlphaPNG.isIndexed(data) else { throw ArtworkError.render }
        return data
    }

    /// CGImageSource delivers stored samples; UIKit's bare cgImage initializer
    /// does not apply the file's EXIF orientation. Use identical axes for
    /// display, layout, composite, and conversion to an upright PNG.
    static func decodedSource(_ source:CGImageSource,expected:CanvasSpec?=nil,strictDepth:Bool=false,
                              header:[CFString:Any]?=nil,url:URL?=nil,indexed:Data?=nil) -> CGImage? {
        do {
            if let url, let bytes = try paletteBytes(url, source: source) {
                return decodeBytes(bytes, expected:expected, strictDepth:strictDepth)
            }
        } catch { return nil }
        let options = indexed == nil ? [kCGImageSourceShouldCacheImmediately:true] as CFDictionary
                                     : [kCGImageSourceShouldCache:false] as CFDictionary
        guard !Task.isCancelled,
              let properties = header ?? (CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any]),
              let transform=orientation(properties),expected==nil || expected==transform.displayed,
              let original = CGImageSourceCreateImageAtIndex(source,0,options),
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              !strictDepth || (properties[kCGImagePropertyDepth] as? Int ?? 0)<=original.bitsPerComponent,
              original.width==transform.raw.width,original.height==transform.raw.height,!Task.isCancelled else { return nil }
        let image:CGImage
        if let indexed {
            guard let corrected=IndexedAlphaPNG.corrected(original,data:indexed,limit:RenderBudget.current.bytes)
            else { return nil }
            image=corrected
        } else { image=original }
        guard transform.number != 1 else { return image }
        let pixel=image.bitsPerPixel/8
        let limit=RenderBudget.current.bytes/2
        guard image.bitsPerPixel%8==0,transform.permits(row:image.bytesPerRow,pixel:pixel,limit:limit),
              let space=image.colorSpace,let raw=image.dataProvider?.data,
              let mapped=transform.remap(raw as Data,row:image.bytesPerRow,pixel:pixel,limit:limit),
              let provider=CGDataProvider(data:mapped as CFData),!Task.isCancelled else { return nil }
        return CGImage(width:transform.displayed.width,height:transform.displayed.height,
                       bitsPerComponent:image.bitsPerComponent,bitsPerPixel:image.bitsPerPixel,
                       bytesPerRow:transform.displayed.width*pixel,space:space,
                       bitmapInfo:image.bitmapInfo,provider:provider,decode:image.decode,
                       shouldInterpolate:image.shouldInterpolate,intent:image.renderingIntent)
    }

    /// Inspect headers first. A 20-layer scene should not need 20 decoded
    /// bitmaps in memory just to determine its output resolution.
    static func dimensions(_ url: URL) throws -> CanvasSpec {
        if url.pathExtension.lowercased() == "grd" {
            do {
                let source = try PacGraphicSource(url: url)
                let info = try source.descriptor(for: PacGraphicSlice(offset: 0, length: source.length))
                return CanvasSpec(width: info.canvasWidth, height: info.canvasHeight)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Keep the export API consistent with decode failures in raster().
                // A damaged layer must never be silently omitted from the result.
                throw ArtworkError.render
            }
        }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let transform=orientation(properties) else { throw ArtworkError.render }
        return transform.displayed
    }

    /// Read from the media root every time. Native PNGs never pass through a
    /// bitmap renderer. This preserves even RGB values under fully clear alpha,
    /// the original profile, high component precision and ancillary chunks.
    static func originalPNG(_ path:String,media:MediaPaths) throws -> Data {
        try Task.checkCancellation()
        guard let url=media.graphic(path),let stamp=OriginalSet.Revision(url) else { throw ArtworkError.render }
        guard RenderBudget.Export().permitsFile(stamp.length) else { throw ArtworkError.tooLarge }
        let size=try dimensions(url)
        let result=try nativePNG(stamp,size:size)
        guard media.graphic(path)==url, stamp.current else { throw ArtworkError.render }
        return result
    }

    /// Preserve the plate's RGB space when adding localized lettering. Source
    /// and text-free exports bypass this compositor and retain the source PNG.
    static func printedPNG(_ base:CGImage,lettering:CGImage,size:CanvasSpec) throws -> Data {
        try Task.checkCancellation()
        guard size.valid,base.width<=size.width,base.height<=size.height,
              lettering.width==size.width,lettering.height==size.height,
              base.bitsPerComponent<=16,!base.bitmapInfo.contains(.floatComponents)
        else { throw ArtworkError.render }
        let deep=base.bitsPerComponent>8
        let bits=deep ? 16:8
        let order:CGBitmapInfo=deep ? .byteOrder16Little : .byteOrder32Big
        guard RenderBudget.Export().permits(size,pixel:8) else { throw ArtworkError.tooLarge }
        let inputSpace=base.colorSpace
        let resolved=inputSpace?.model == .indexed ? inputSpace?.baseColorSpace : inputSpace
        let space=resolved.flatMap { $0.model == .rgb ? $0:nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let surface=CGContext(data:nil,width:size.width,height:size.height,
                                    bitsPerComponent:bits,bytesPerRow:0,space:space,
                                    bitmapInfo:order.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ArtworkError.render }
        surface.setBlendMode(.copy)
        surface.interpolationQuality=base.width==size.width && base.height==size.height ? .none:.high
        surface.draw(base,in:size.bounds)
        surface.setBlendMode(.normal)
        surface.interpolationQuality = .none
        surface.draw(lettering,in:size.bounds)
        guard let output=surface.makeImage() else { throw ArtworkError.render }
        return try checkedPNG(output,expected:size)
    }

    private static func nativePNG(_ stamp:OriginalSet.Revision,size:CanvasSpec) throws -> Data {
        try Task.checkCancellation()
        var estimate=RenderBudget.Export()
        guard size.valid,stamp.current else { throw ArtworkError.render }
        guard estimate.include(size,length:stamp.length,fresh:true) else { throw ArtworkError.tooLarge }
        guard let data=stamp.copyBytes(),data.count==stamp.length,stamp.current else { throw ArtworkError.render }
        if ExportGrid.pngSize(data) != nil {
            guard Self.decodeBytes(data,expected:size,validatingOriginal:true) != nil,stamp.current else { throw ArtworkError.render }
            return data
        }
        let image:CGImage?
        if stamp.url.pathExtension.lowercased()=="grd" {
            image=Self.originalLayer(PacGraphicSource(data:data))
        } else {
            image=Self.decodeBytes(data,expected:size,strictDepth:true)
        }
        guard let image,image.width==size.width,image.height==size.height,stamp.current else {
            throw ArtworkError.render
        }
        guard estimate.permits(size,pixel:image.bitsPerComponent>8 ? 8:4) else { throw ArtworkError.tooLarge }
        let result=try checkedPNG(image,expected:size)
        guard stamp.current else { throw ArtworkError.render }
        return result
    }

    /// Use ImageIO directly. UIImage.pngData() and a standard-range renderer
    /// need not retain the precision or profile of a 16-bit source.
    static func checkedPNG(_ image:CGImage,expected:CanvasSpec) throws -> Data {
        try Task.checkCancellation()
        guard image.width==expected.width,image.height==expected.height,image.bitsPerComponent<=16,
              !image.bitmapInfo.contains(.floatComponents),
              let output=CFDataCreateMutable(nil,0),
              let destination=CGImageDestinationCreateWithData(output,"public.png" as CFString,1,nil)
        else { throw ArtworkError.render }
        CGImageDestinationAddImage(destination,image,nil)
        guard CGImageDestinationFinalize(destination) else { throw ArtworkError.render }
        try Task.checkCancellation()
        let data=output as Data
        let noCache=[kCGImageSourceShouldCache:false] as CFDictionary
        guard ExportGrid.pngSize(data)==expected,data.count>25,Int(data[24])>=image.bitsPerComponent,
              let source=CGImageSourceCreateWithData(output,noCache),
              let check=CGImageSourceCreateImageAtIndex(source,0,noCache),
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              check.width==image.width,check.height==image.height,
              ExportColor.preserves(image,in:check) else { throw ArtworkError.render }
        return data
    }

    /// Composites use a declared RGB surface independent of the device and
    /// window. Prefer the common source space, promoting sRGB to Display P3
    /// when both appear. An unsupported mix fails instead of clipping silently.
    private struct ExportColor {
        private var rgb:CGColorSpace?
        private var depth=8
        var pixel:Int { depth>8 ? 8:4 }
        var wideGRD:Bool { depth==16 && rgb.map { Self.named($0,CGColorSpace.displayP3) } == true }
        private static func alpha(_ info:CGImageAlphaInfo) -> Bool {
            switch info {
            case .first,.last,.premultipliedFirst,.premultipliedLast,.alphaOnly: return true
            default: return false
            }
        }
        private static func named(_ space:CGColorSpace,_ name:CFString) -> Bool {
            guard let value=space.name else { return false }
            return CFEqual(value,name)
        }
        private static func compatible(_ a:CGColorSpace,_ b:CGColorSpace) -> Bool {
            CFEqual(a,b) || [CGColorSpace.sRGB,CGColorSpace.displayP3].contains {
                named(a,$0) && named(b,$0)
            }
        }
        static func preserves(_ image:CGImage,in output:CGImage) -> Bool {
            guard !alpha(image.alphaInfo) || alpha(output.alphaInfo),
                  output.bitsPerComponent >= image.bitsPerComponent else { return false }
            guard let source=image.colorSpace,let target=output.colorSpace,
                  source.model==target.model,source.model == .rgb || source.model == .monochrome else { return false }
            if compatible(source,target) { return true }
            // Do not assume that untagged pixels are Display P3.
            return source.model == .rgb && compatible(source,CGColorSpaceCreateDeviceRGB()) &&
                named(target,CGColorSpace.sRGB)
        }

        private var unnamedMovie=false
        // AVFoundation may deliver an unnamed RGB space with an embedded
        // profile. Keep that tag on the source. Only promote the destination
        // for a supported sRGB foreground, never infer a transfer function.
        private mutating func mixMovie(_ space:CGColorSpace,with overlay:CGColorSpace) -> Bool {
            guard unnamedMovie, Self.named(overlay,CGColorSpace.sRGB),
                  space.name == nil, space.model == .rgb,
                  !space.isWideGamutRGB, !CGColorSpaceUsesExtendedRange(space),
                  !CGColorSpaceUsesITUR_2100TF(space),
                  let icc=space.copyICCData(),
                  let check=CGColorSpace(iccData:icc), check.model == .rgb,
                  !check.isWideGamutRGB, !CGColorSpaceUsesExtendedRange(check),
                  !CGColorSpaceUsesITUR_2100TF(check),
                  let verified=check.copyICCData(), CFEqual(icc,verified) || CFEqual(space,check),
                  let output=CGColorSpace(name:CGColorSpace.displayP3) else { return false }
            rgb=output
            depth=16
            unnamedMovie=false
            return true
        }

        mutating func include(_ image:CGImage,movie:Bool=false) throws {
            guard image.bitsPerComponent<=16, !image.bitmapInfo.contains(.floatComponents) else {
                throw ArtworkError.render
            }
            if image.bitsPerComponent>8 { depth=16 }
            guard let source=image.colorSpace else { throw ArtworkError.render }
            if source.model == .monochrome { return }
            let base=source.model == .indexed ? source.baseColorSpace : source
            guard let base,base.model == .rgb else { throw ArtworkError.render }
            let tagged=Self.compatible(base,CGColorSpaceCreateDeviceRGB()) ? CGColorSpace(name:CGColorSpace.sRGB):base
            guard let tagged else { throw ArtworkError.render }
            guard let previous=rgb else {
                rgb=tagged
                unnamedMovie=movie && source.model == .rgb && source.name == nil
                return
            }
            if Self.compatible(previous,tagged) { return }
            if mixMovie(previous,with:base) { return }
            guard (Self.named(previous,CGColorSpace.sRGB) && Self.named(tagged,CGColorSpace.displayP3)) ||
                  (Self.named(tagged,CGColorSpace.sRGB) && Self.named(previous,CGColorSpace.displayP3)),
                  let wide=CGColorSpace(name:CGColorSpace.displayP3) else { throw ArtworkError.render }
            rgb=wide
            depth=16
        }

        mutating func include(_ url:URL) throws {
            if url.pathExtension.lowercased()=="grd" {
                guard let srgb=CGColorSpace(name:CGColorSpace.sRGB) else { throw ArtworkError.render }
                if rgb == nil { rgb=srgb }
                if let rgb,!Self.compatible(rgb,srgb) {
                    if mixMovie(rgb,with:srgb) { return }
                    guard Self.named(rgb,CGColorSpace.displayP3) else { throw ArtworkError.render }
                    depth=16
                }
                return
            }
            let options=[kCGImageSourceShouldCache:false] as CFDictionary
            guard let source=CGImageSourceCreateWithURL(url as CFURL,options),
                  let image=CGImageSourceCreateImageAtIndex(source,0,options),
                  let metadata=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
                  (metadata[kCGImagePropertyDepth] as? Int ?? 0)<=image.bitsPerComponent
            else { throw ArtworkError.render }
            try include(image)
        }

        func render(_ output:CGSize,draw:(CGContext)->Void) -> UIImage? {
            let bits=CGImageAlphaInfo.premultipliedLast.rawValue |
                (depth==16 ? CGBitmapInfo.byteOrder16Little.rawValue : CGBitmapInfo.byteOrder32Big.rawValue)
            guard !Task.isCancelled, let space=rgb ?? CGColorSpace(name:CGColorSpace.sRGB),
                  let context=CGContext(data:nil,width:Int(output.width),height:Int(output.height),
                                        bitsPerComponent:depth,bytesPerRow:0,space:space,bitmapInfo:bits),
                  context.bitsPerComponent==depth else { return nil }
            context.clear(CGRect(origin:.zero,size:output))
            context.translateBy(x:0,y:output.height)
            context.scaleBy(x:1,y:-1)
            UIGraphicsPushContext(context)
            draw(context)
            UIGraphicsPopContext()
            guard !Task.isCancelled,let bitmap=context.makeImage(),bitmap.bitsPerComponent==depth else { return nil }
            return UIImage(cgImage:bitmap)
        }
    }

    /// A film still and the scene share one render pass. Original pixel
    /// density is calculated from the actual draw rectangle of each item.
    func exportPNG(_ plan: RenderPlan, media: MediaPaths, originals: OriginalSet,
                   freshCapture: Bool, film: CGImage? = nil) throws -> Data {
        var grid = ExportGrid(plan.canvas)
        var estimate = RenderBudget.Export()
        var profile=ExportColor()
        if let film {
            let size = CanvasSpec(width: film.width, height: film.height)
            guard size.valid, size.width * plan.canvas.height == size.height * plan.canvas.width,
                  grid.include(size, in: plan.canvas.bounds) else { throw ArtworkError.render }
            guard estimate.includeFilm(size,rowBytes:film.bytesPerRow) else { throw ArtworkError.tooLarge }
            try profile.include(film,movie:true)
        }
        var sizes = [String:CanvasSpec]()
        var wideLayerPeak=0
        for item in plan.items {
            try Task.checkCancellation()
            guard let stamp = originals.layers[item.path], stamp.current else { throw ArtworkError.render }
            let size: CanvasSpec
            if let cached = sizes[item.path] { size = cached }
            else {
                guard estimate.permitsFile(stamp.length) else { throw ArtworkError.tooLarge }
                size = try Self.dimensions(stamp.url)
                guard size.valid else { throw ArtworkError.render }
                guard estimate.include(size,length:stamp.length,fresh:freshCapture) else {
                    throw ArtworkError.tooLarge
                }
                if stamp.url.pathExtension.lowercased()=="grd" {
                    // A promoted layer may coexist with its straight-alpha
                    // decoder storage and the provider's immutable copy.
                    var layer=RenderBudget.Export(estimate.budget)
                    guard layer.include(size,length:stamp.length,fresh:freshCapture),
                          let wide=RenderBudget.surface(size,pixel:8),
                          let raw=RenderBudget.surface(size) else { throw ArtworkError.tooLarge }
                    // Reserve both process-wide Double tables once per peak.
                    wideLayerPeak=max(wideLayerPeak,layer.layerPeak+raw+wide+96*1024)
                }
                try profile.include(stamp.url)
                sizes[item.path] = size
            }
            guard grid.include(size, in:item.destination(size.size, on:plan.canvas)) else {
                throw ArtworkError.render
            }
        }
        guard let output = grid.pixels, estimate.permits(output,pixel:profile.pixel) else { throw ArtworkError.tooLarge }
        if profile.wideGRD && wideLayerPeak>estimate.layerPeak {
            guard let frame=RenderBudget.surface(output,pixel:profile.pixel),
                  estimate.filmBytes+2*frame+wideLayerPeak<=estimate.budget.bytes else { throw ArtworkError.tooLarge }
        }
        try Task.checkCancellation()
        try originals.check(media)
        guard let bitmap = raster(plan, media:media, thumbnail:false, originals:originals,
                                  target:output, film:film, copySource:freshCapture,sizes:sizes,profile:profile),
              bitmap.cgImage?.width == output.width, bitmap.cgImage?.height == output.height else {
            throw ArtworkError.render
        }
        try Task.checkCancellation()
        guard let image=bitmap.cgImage else { throw ArtworkError.render }
        let data=try Self.checkedPNG(image,expected:output)
        try originals.check(media)
        return data
    }

    func png(_ plan: RenderPlan, media: MediaPaths, freshCapture: Bool = false) throws -> Data {
        try Task.checkCancellation()
        guard !plan.items.isEmpty, plan.canvas.valid else { throw ArtworkError.empty }
        let originals = try OriginalSet(plan, media:media)
        // Some catalogue pages consist of a single full-canvas layer
        // without a background. Keep its straight alpha and source profile.
        if plan.shadeBefore == nil, plan.items.count == 1, let only = plan.items.first,
           let stamp = originals.layers[only.path] {
            let estimate = RenderBudget.Export()
            guard estimate.permitsFile(stamp.length) else { throw ArtworkError.tooLarge }
            let size = try Self.dimensions(stamp.url)
            guard size.valid, stamp.current else { throw ArtworkError.render }
            if only.layer == nil || only.destination(size.size, on:plan.canvas) == plan.canvas.bounds,
               size.width >= plan.canvas.width, size.height >= plan.canvas.height,
               size.width * plan.canvas.height == size.height * plan.canvas.width {
                let data=try Self.nativePNG(stamp,size:size)
                try Task.checkCancellation()
                try originals.check(media)
                return data
            }
        }
        return try exportPNG(plan, media:media, originals:originals, freshCapture:freshCapture)
    }
}

/// Apply authored motion only to the fitted scene. Captions and controls
/// stay outside this pass, and it never alters the exported render plan.
@MainActor
private struct AuthoredMotion: ViewModifier {
    let entrance: Shelf.Entrance?
    let scale: CGFloat
    let minimumInterval: TimeInterval?
    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval:minimumInterval,
                                paused:entrance?.sequence.hasOverlay != true || entrance?.pausedAt != nil)) { _ in
            let sample = entrance?.sample() ?? StageSequence.Sample()
            let rgb = sample.rgb
            content
                .offset(x:CGFloat(sample.dx) * scale,y:CGFloat(sample.dy) * scale)
                .overlay {
                    if sample.opacity > 0 {
                        ReaderLayerPalette.color(ReaderLayerPalette.authored(rgb), opacity:sample.opacity)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}

/// A dialogue may be drawn on top of a full-size scene. Give assistive
/// technology only the unobstructed frame, leaving texture and gestures intact.
private struct SceneReadingShape: Shape {
    let exposed:CGRect?
    func path(in rect:CGRect) -> Path {
        guard let exposed else { return Path(rect) }
        let region=exposed.offsetBy(dx:rect.minX,dy:rect.minY).intersection(rect)
        return region.isEmpty ? Path() : Path(region)
    }
}

private struct SceneReadingFocus: ViewModifier {
    let area:CGRect?
    @ViewBuilder func body(content:Content) -> some View {
        if #available(iOS 17.0, *) {
            content.contentShape(.accessibility, SceneReadingShape(exposed:area))
        } else {
            content
        }
    }
}

/// The original full-size and inset views can use different filters.
/// The fallback is sticky for the life of a failed drawable. A user preference
/// can be switched back without resetting that safety net.
struct PicturePresentation: Equatable, Sendable {
    let filter: DisplayFilter
    let software: Bool
    let useMetalFX: Bool
    let prefetch: Bool

    init(_ options: RendererOptions, fullscreen: Bool, failed: Bool) {
        filter = options.displayFilter(fullscreen: fullscreen)
        software = failed || options.software
        useMetalFX = !software && filter == .auto && options.metalFX
        prefetch = !software && options.prefetch
    }
}

@MainActor
struct PictureStage: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    var swipeRegion: SwipeRegion? = nil
    var readingArea: CGRect? = nil
    var stageScale: CGFloat = 1
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    // The renderer publishes its own samples. This view holds only the
    // feed identity so counter updates cannot recreate the picture.
    @State private var counterFeed=ReaderCounterFeed()
    @State private var frame: StagePicture?
    @State private var presented:DrawingRequest?
    @State private var rejected:DrawingRequest?
    @State private var retry:UInt64=0
    @State private var drawVisit:UInt64=0
    @State private var softwareOnly = false
    @State private var transitionKey = UUID()
    @State private var zoom: CGFloat = 1
    @State private var shift = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero
    @State private var holding = false
    @State private var touchSkipOwner: UUID?
    @GestureState private var pressActive = false
    @State private var pressedScene: (owner:PressedScene,initial:Date?)?
    @State private var blockInputUntil = 0.0
    @State private var glow = 0.0
    @State private var shiftX: CGFloat = 0
    @State private var lastGlow = Date.distantPast

    private struct DrawingRequest: Hashable {
        let specification: FrameSpec
        let software: Bool
        let canvas: CanvasSpec
        let scaleTo: CanvasSpec?
        let colorMode: SpatialColor
        let roots: [URL]
        let attempt:UInt64

        // Quality and display changes may reuse the existing image while
        // retrying. An older script frame or another book must not leak in.
        func depicts(_ other:Self) -> Bool {
            specification==other.specification && canvas==other.canvas && roots==other.roots
        }
    }

    private struct PreloadRequest: Hashable {
        let page: UUID
        let allowed: Bool
    }

    // A software fallback must retire the outgoing Metal sample immediately.
    // These dimensions describe the actual raster, not the display's resolution.
    private var stillReadout:CounterPlacement.Surface? {
        guard case .raster(let image)?=frame, let pixels=image.cgImage else { return nil }
        return .init(width:pixels.width,height:pixels.height,metalFX:false,edr:false,source:"Image")
    }

    private var presentation: PicturePresentation {
        PicturePresentation(shelf.renderer, fullscreen:shelf.hidden || shelf.prefs.fullscreen, failed:softwareOnly)
    }

    private var canPreload: Bool {
        shelf.foreground && presentation.prefetch && !shelf.constrained && shelf.pace != .skip &&
            shelf.canRead
    }

    // Let the current display choose the cadence for high and adaptive
    // motion. A static source frame is still shown for its authored duration.
    private var motionInterval:TimeInterval? {
        if shelf.constrained { return 1.0 / 60 }
        switch shelf.renderer.pace {
        case .adaptive, .high: return nil
        case .hz90: return 1.0 / 90
        case .standard, .demand: return 1.0 / 60
        }
    }

    private var specification: FrameSpec {
        if let clip=shelf.authoredInsert, clip.phase?.hold == .ramp { return clip.base }
        return shelf.activeFrame
    }

    private var ramp: Double {
        guard let phase=shelf.authoredInsert?.phase, phase.hold == .ramp else { return 0 }
        return Double(phase.shade)/255
    }

    var body: some View {
        GeometryReader { geo in
            let target = PresentationSize.resolve(shelf.canvas, inside: geo.size, scale: scale,
                                                  limit: shelf.renderer.resolution)
            let display = presentation
            let request = DrawingRequest(specification: specification, software: display.software,
                                         canvas: shelf.canvas, scaleTo: display.useMetalFX ? target : nil,
                                         colorMode:shelf.renderer.spatialColor, roots: shelf.paths?.contentRoots ?? [],
                                         attempt:retry)
            let actionVisit=drawVisit
            let commandOwner=pressOwner
            ZStack {
                if shelf.classic != nil {
                    ReaderLayerPalette.color(ReaderLayerPalette.ruleBlack)
                } else if frame != nil { Steel.ink } else { NightSky(centerMoon: true) }
                Group {
                    switch frame {
                    case .metal(let picture) where !display.software:
                        MetalStage(picture: picture, output: target, options: shelf.renderer,
                                   active: shelf.foreground, reading: shelf.panel == nil && !shelf.stopped,
                                   constrained: shelf.constrained, diagnostics: !shelf.hidden && shelf.panel == nil,
                                   page: shelf.page, subpage: shelf.subpage, speechWindow:shelf.speechWindow,
                                   counterFeed:counterFeed,
                                   counterLanguage:uiLanguage,filter:display.filter) { [shown=transitionKey] in
                            // A fading field can outlive its picture. Only the
                            // currently displayed Metal frame may force fallback.
                            guard shown == transitionKey, shelf.foreground,
                                  case .metal(let current)? = frame, current === picture else { return }
                            softwareOnly = true
                        }
                            .aspectRatio(shelf.canvas.aspect, contentMode: .fit)
                            .frame(width: geo.size.width, height: geo.size.height)
                    case .transitionColor(let rgb):
                        ReaderLayerPalette.color(ReaderLayerPalette.authored(rgb))
                            .aspectRatio(shelf.canvas.aspect, contentMode:.fit)
                            .frame(width:geo.size.width,height:geo.size.height)
                    case .raster(let image):
                        Image(uiImage: image).resizable()
                            .interpolation(display.filter == .nearest ? .none : (display.filter == .linear ? .low : .high))
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                    case .metal, nil:
                        ReaderLayerPalette.plane(ReaderLayerPalette.ruleClear)
                    }
                }
                .id(transitionKey).transition(.opacity)
                if let path = shelf.sceneFilm {
                    InlineSceneFilm(path:path,overlay:shelf.sceneFilmOverlay,
                                    active:shelf.filmPlaybackActive && shelf.panel == nil && shelf.sceneFilmVisible,
                                    media:shelf.paths, canvas:shelf.canvas, clock:shelf.sceneFilmClock)
                        .opacity(shelf.sceneFilmVisible ? 1 : 0)
                }
                if ramp>0 {
                    ReaderLayerPalette.color(ReaderLayerPalette.ruleBlack,opacity:ramp)
                        .aspectRatio(shelf.canvas.aspect,contentMode:.fit)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .scaleEffect((zoom * pinch).clamped(to: 1 ... 4))
            .offset(x: shift.width + drag.width + shiftX, y: shift.height + drag.height)
            .modifier(AuthoredMotion(entrance:reduceMotion || !shelf.foreground || shelf.panel != nil ? nil : shelf.entrance,
                                     scale:min(geo.size.width/CGFloat(shelf.canvas.width),
                                               geo.size.height/CGFloat(shelf.canvas.height)),
                                     minimumInterval:motionInterval))
            .overlay(Steel.ivory.opacity(glow).allowsHitTesting(false))
            // Fit only the picture. A smaller picture keeps the same gesture
            // and accessibility surface, even on a 44-point reading strip.
            .clipped()
            .scaleEffect(stageScale)
            .contentShape(Rectangle())
            .clipped()
            .gesture(press(request))
            .simultaneousGesture(slide(geo.size))
            .simultaneousGesture(magnify(geo.size))
            .simultaneousGesture(taps)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(shelf.hidden ? uiLanguage.ui("显示界面","操作ボタンを表示") : uiLanguage.ui("继续阅读"))
            .accessibilityIdentifier("scene-surface")
            .readerCounter(counterFeed,active:shelf.foreground && !shelf.hidden && shelf.panel == nil && shelf.renderer.counter,
                           still:shelf.renderer.counter ? stillReadout : nil)
            .modifier(SceneReadingFocus(area:readingArea))
            .accessibilityValue(Text(shelf.exportCheck))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                guard actionVisit==drawVisit, shelf.foreground, shelf.panel==nil else { return }
                guard acceptsGesture(commandOwner) else { return }
                guard rejected?.depicts(request) != true,request.attempt==retry else { return }
                shelf.advance()
            }
            // Retry changes the request ID, not the missing image. Keep both
            // the original gestures and accessibility inactive until delivery.
            .accessibilityHidden(rejected?.depicts(request) == true)
            .allowsHitTesting(rejected?.depicts(request) != true)
            .overlay {
                if rejected==request, shelf.foreground, shelf.panel==nil {
                    Button(shelf.prefs.subtitles.ui("画面载入失败，点此重试","画像を再読み込み")) {
                        guard actionVisit==drawVisit else { return }
                        guard rejected==request,retry==request.attempt,shelf.foreground,shelf.panel==nil else { return }
                        retry &+= 1
                    }
                    .buttonStyle(SlateButtonStyle(height:44,pointSize:16))
                    .frame(maxWidth:min(248,geo.size.width))
                    .accessibilityIdentifier("scene-retry")
                }
            }
            .task(id: request) { await show(request) }
            .onChange(of: shelf.artworkVisit) { _ in
                guard shelf.foreground, shelf.paths?.usesFolder == true,
                      request.specification.screenColor == nil else { return }
                // Retain the old pixels during the read. A missing source
                // must not keep them after the new request has failed.
                presented=nil
                retry &+= 1
            }
            .onChange(of: shelf.foreground) { active in
                if !active { finishHold(cancelled:true) }
                else if rejected != nil || presented != request { retry &+= 1 }
            }
        }
        .clipped()
        .onChange(of: shelf.hidden) { if !$0 { resetTransform() } }
        // SwiftUI can cancel a gesture without invoking onEnded. Release
        // only the fast-forward started by this finger, never menu playback.
        .onChange(of: pressActive) { if !$0 && !pressActive { pressedScene=nil; finishHold() } }
        .onChange(of: shelf.panel) { if $0 != nil { finishHold(cancelled:true) } }
        .onDisappear {
            finishHold(cancelled:true)
            drawVisit &+= 1
            frame=nil
            presented=nil
            rejected=nil
        }
        .task(id: shelf.page) { await applyEffect() }
        .task(id: PreloadRequest(page: shelf.page, allowed: canPreload), priority: .utility) {
            guard canPreload else { return }
            let epoch=await Compositor.shared.preloadEpoch
            do { try await Task.sleep(nanoseconds: 130_000_000) } catch { return }
            guard !Task.isCancelled, canPreload, let paths = shelf.paths,
                  let preview = shelf.engine?.upcomingFrame() else { return }
            await Compositor.shared.preload(RenderPlan(preview, canvas:shelf.canvas), media:paths, epoch:epoch)
        }
    }

    private func show(_ request: DrawingRequest) async {
        guard let paths=shelf.paths, !Task.isCancelled, request.attempt==retry,
              request.specification==specification, request.canvas==shelf.canvas,
              request.roots==paths.contentRoots else { return }
        drawVisit &+= 1
        let visit=drawVisit
        // Software mode cannot display a retained Metal frame. Release
        // its owner before admission so a rejected retry can recover.
        if request.software, case .metal? = frame {
            frame=nil
            presented=nil
        }
        let plan = RenderPlan(request.specification, canvas: request.canvas)
        let rendered: StagePicture?
        if let rgb = request.specification.screenColor {
            rendered = .transitionColor(rgb)
        } else if plan.items.isEmpty {
            rendered = nil
        } else {
            rendered = await Compositor.shared.display(plan, media:paths, useMetal: !request.software,
                                                        scaleTo:request.scaleTo, colorMode:request.colorMode)
        }
        // Rendering may finish after another page, a menu round trip or a
        // faster software frame. Only the latest mounted request can publish.
        guard visit==drawVisit, request.specification==specification,
              request.canvas==shelf.canvas, request.roots==shelf.paths?.contentRoots else { return }
        guard !Task.isCancelled,request.attempt==retry else { return }
        if rendered==nil,!plan.items.isEmpty {
            if presented?.depicts(request) != true { frame=nil; presented=nil }
            rejected=request
            if shelf.pace != .manual { shelf.stopPace() }
            return
        }
        rejected=nil
        presented=rendered==nil ? nil:request
        let insert=shelf.authoredInsert
        let animate = shelf.fadesEnabled && !reduceMotion && !shelf.prefs.reducedMotion &&
            (insert != nil || shelf.pace != .skip)
        // Waiting frames and register-driven scenes can carry their fade
        // on the active entrance without copying it onto the caption.
        let usesScript = shelf.entrance != nil || shelf.line?.transitions != nil
        let cross = insert?.remainingFade(at:ProcessInfo.processInfo.systemUptime)
            ?? (usesScript ? (shelf.entrance?.remainingFade ?? 0) : (shelf.line?.effect == "fade" ? 340 : 0))
        let duration = cross > 0 ? Double(cross)/1000 : (usesScript || insert != nil ? 0 : 0.12)
        let curve:Animation = insert == nil ? .easeOut(duration:duration) : .linear(duration:duration)
        withAnimation(animate && duration>0 ? curve : nil) {
            frame = rendered
            if animate && cross > 0 { transitionKey = UUID() }
        }
    }

    private func applyEffect() async {
        glow = 0
        shiftX = 0
        guard shelf.line?.transitions == nil, shelf.prefs.graphicEffect, !reduceMotion, !shelf.prefs.reducedMotion,
              shelf.pace != .skip, !shelf.hidden else { return }
        if shelf.line?.effect == "flash", Date().timeIntervalSince(lastGlow) > 1.25 {
            // A single soft pulse, with a cooldown even when the player taps quickly.
            lastGlow = Date()
            withAnimation(.easeIn(duration: 0.13)) { glow = 0.19 }
            do { try await Task.sleep(nanoseconds: 130_000_000) } catch { return }
            withAnimation(.easeOut(duration: 0.33)) { glow = 0 }
        } else if shelf.line?.effect == "quake" {
            for x: CGFloat in [5, -4, 2, 0] {
                withAnimation(.easeInOut(duration: 0.065)) { shiftX = x }
                do { try await Task.sleep(nanoseconds: 65_000_000) } catch { return }
            }
        }
    }

    private var acceptsTurn: Bool {
        !holding && pinch == 1 && ProcessInfo.processInfo.systemUptime >= blockInputUntil
    }

    private func finishHold(cancelled: Bool = false) {
        guard holding else { return }
        holding=false
        // A simultaneous drag may finish after the long press in this event.
        blockInputUntil=cancelled ? 0 : ProcessInfo.processInfo.systemUptime + 0.08
        let owner=touchSkipOwner
        touchSkipOwner=nil
        guard let owner, owner == shelf.touchSkipOwner else { return }
        if cancelled || !shelf.foreground || shelf.panel != nil {
            if shelf.pace == .skip { shelf.stopPace() }
        } else {
            shelf.endSkip()
        }
    }

    private var taps: some Gesture {
        let single = TapGesture().onEnded { [owner=pressOwner] _ in
            guard acceptsGesture(owner) else { return }
            if acceptsTurn { shelf.advance() }
        }
        if shelf.prefs.doubleTapAuto && !shelf.hidden {
            return AnyGesture(TapGesture(count: 2).exclusively(before: single)
                .onEnded { [owner=pressOwner] value in
                    guard acceptsGesture(owner) else { return }
                    if case .first = value, acceptsTurn { shelf.toggleAutomatic() }
                }.map { _ in () })
        }
        return AnyGesture(single.map { _ in () })
    }

    private struct PressedScene: Equatable {
        let input, artwork, drawing:UInt64
        let hidden:Bool
    }

    private var pressOwner:PressedScene {
        PressedScene(input:shelf.inputChangedAt,artwork:shelf.artworkVisit,drawing:drawVisit,hidden:shelf.hidden)
    }

    private func presentedForHold(_ request:DrawingRequest) -> Bool {
        guard request.attempt==retry, rejected?.depicts(request) != true,
              request.specification==specification, request.canvas==shelf.canvas,
              request.roots==(shelf.paths?.contentRoots ?? []) else { return false }
        // Movies check their own presentation clock at export. The generic
        // reader's built-in sky has no file-backed picture to wait for.
        if shelf.sceneFilmVisible && shelf.sceneFilm != nil { return true }
        let scene=request.specification
        if scene.bg==nil && scene.layers.isEmpty && scene.screenColor==nil { return true }
        return frame != nil && presented?.depicts(request)==true
    }

    private func press(_ request:DrawingRequest) -> some Gesture {
        let owner=pressOwner
        return LongPressGesture(minimumDuration: 0.46, maximumDistance: 12)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($pressActive) { value, active, _ in
                switch value {
                case .first(let down), .second(let down,_): active=down
                }
            }
            .onChanged { change in
                // A menu, another finger or a controller may reveal a
                // different page before the sequenced drag is delivered.
                guard owner==pressOwner else { return }
                if pressedScene==nil { pressedScene=(owner,nil) }
                guard pressedScene?.owner==owner else { return }
                if case .second(true,let touch?)=change, pressedScene?.initial==nil {
                    pressedScene?.initial=touch.time
                }
                guard !owner.hidden, shelf.prefs.holdSkip, shelf.acceptsGamepadInput,
                      shelf.panel == nil, shelf.pace != .skip else { return }
                if case .second(true, let touch?) = change, !holding,
                   swipeRegion?.accepts(touch.startLocation) != false, presentedForHold(request) {
                    holding = true
                    shelf.beginSkip(source:.longPress)
                    touchSkipOwner=shelf.touchSkipOwner
                }
            }
            .onEnded { value in
                // End the original hold across fast-forward page changes.
                // Never retire a later touch, even in the same mounted view.
                guard let active=pressedScene, active.owner==owner || (holding && owner==pressOwner) else { return }
                if case .second(true,let touch?)=value, let first=active.initial, touch.time < first { return }
                defer { pressedScene=nil; finishHold() }
                if owner.hidden, owner==pressOwner, !holding,
                   shelf.acceptsGamepadInput, shelf.panel == nil, zoom == 1, pinch == 1,
                   case .second(true, let touch?) = value,
                   swipeRegion?.accepts(touch.startLocation) != false,
                   abs(touch.translation.width) < 12, abs(touch.translation.height) < 12 {
                    guard presentedForHold(request) else {
                        shelf.showNote(shelf.prefs.subtitles.ui("正在更新画面，请稍后再存图。","画像の更新後にもう一度保存してください。"))
                        return
                    }
                    shelf.exportOriginal()
                }
            }
    }

    private func slide(_ size: CGSize) -> some Gesture {
        let region = swipeRegion ?? SwipeRegion(CGRect(origin:.zero,size:size),in:size)
        return DragGesture(minimumDistance: 18)
            .updating($drag) { value, state, _ in
                if shelf.hidden && zoom > 1 && region.accepts(value.startLocation) { state = value.translation }
            }
            .onEnded { [owner=pressOwner] value in
                guard acceptsGesture(owner) else { return }
                guard region.accepts(value.startLocation) else { return }
                if shelf.hidden && zoom > 1 {
                    let combined = CGSize(width: shift.width + value.translation.width,
                                          height: shift.height + value.translation.height)
                    shift = bounded(combined, size: size, scale: zoom)
                } else if shelf.prefs.swipes && acceptsTurn && !shelf.hidden {
                    let difference = value.translation
                    if abs(difference.width) >= 40 && abs(difference.width) > abs(difference.height) * 1.35 {
                        if difference.width < 0 { shelf.advance() } else { shelf.previousPage() }
                    } else if abs(difference.height) > 45 && abs(difference.height) > abs(difference.width) * 1.35 {
                        shelf.browseText(difference.height < 0 ? 1 : -1)
                    }
                }
            }
    }

    private func magnify(_ size: CGSize) -> some Gesture {
        MagnificationGesture()
            .updating($pinch) { value, state, _ in if shelf.hidden { state = value } }
            .onEnded { [owner=pressOwner] value in
                guard acceptsGesture(owner) else { return }
                guard shelf.hidden else { return }
                zoom = (zoom * value).clamped(to: 1 ... 4)
                shift = bounded(shift, size: size, scale: zoom)
            }
    }

    // A delayed tap (double-tap timeout), swipe or hidden-image gesture
    // must not act on a page that another device has already changed.
    private func acceptsGesture(_ owner:PressedScene) -> Bool {
        owner==pressOwner && shelf.panel==nil && shelf.acceptsGamepadInput &&
        shelf.engine != nil && !shelf.exitCommitted && rejected==nil
    }

    private func bounded(_ position: CGSize, size: CGSize, scale: CGFloat) -> CGSize {
        let x = size.width * (scale - 1) / 2
        let y = size.height * (scale - 1) / 2
        return CGSize(width: position.width.clamped(to: -x ... x), height: position.height.clamped(to: -y ... y))
    }

    private func resetTransform() {
        zoom = 1
        shift = .zero
    }
}
