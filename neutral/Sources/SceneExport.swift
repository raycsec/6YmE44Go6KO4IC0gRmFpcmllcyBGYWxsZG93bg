import Foundation
import Photos
import UniformTypeIdentifiers

enum ArtworkError: LocalizedError {
    case empty, render, denied, tooLarge
    var errorDescription: String? {
        switch self {
        case .empty: return "当前没有可保存的场景图。"
        case .render: return "场景图层没有完整载入，未保存图片。"
        case .tooLarge: return "整图尺寸或预计内存占用超出安全范围，未降采样或保存。"
        case .denied: return "请在系统设置中允许本应用仅添加照片，再点「存图」。"
        }
    }
}

/// Only a deliberate save or long press reaches Photos. Never enumerate the photo library.
enum AlbumWriter {
    static func add(_ png: Data) async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard status == .authorized || status == .limited else { throw ArtworkError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            let asset = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.uniformTypeIdentifier = UTType.png.identifier
            options.originalFilename = "Scene-\(UUID().uuidString).png"
            asset.addResource(with: .photo, data: png, options: options)
            X13Capture.shared.save(asset.placeholderForCreatedAsset?.localIdentifier,options.originalFilename)
        }
    }
}

extension Shelf {
    // A foreground folder refresh can change the bytes behind a displayed key.
    // Reject only new requests. A photo already awaiting permission finishes
    // with its captured data and its original delivery token.
    var pendingArtworkRead:Bool {
        guard let paths, paths.usesFolder else { return false }
        return preparingArtwork(at:paths.contentRoots)
    }

    func artworkSaveReady() -> Bool {
        guard pendingArtworkRead else { return true }
        showNote(prefs.subtitles.ui("正在更新画面，请稍后再存图。","画像の更新後にもう一度保存してください。"))
        return false
    }

    func exportOriginal(_ gallery: FrameSpec? = nil, sourceCanvas: CanvasSpec? = nil,
                        surface: PhotoSurface? = nil) {
        guard !exporting, let paths else { return }
        guard artworkSaveReady() else { return }
        // Capture before stopping skip: changing pace can expose a different
        // layer or resume the next insert. A gallery never borrows a story movie.
        let scene = gallery ?? activeFrame
        let motion = gallery == nil && sceneFilmVisible ? sceneFilm : nil
        let moment = motion.flatMap { sceneFilmClock.moment(for:$0, media:paths) }
        let overlay = moment == nil ? nil : sceneFilmOverlay
        let plan = RenderPlan(scene, canvas: sourceCanvas ?? canvas)
        let options = renderer
        if motion != nil && moment == nil {
            showNote("动画正在载入，请稍后再保存。")
            return
        }
        guard moment != nil || !plan.items.isEmpty else { showNote(ArtworkError.empty.localizedDescription); return }
        guard PhotoAdmission.begin() else { showNote("另一个窗口正在保存图片，请稍后再试。"); return }
        pauseForPicture()
        let origin=photoOrigin(surface)
        exporting = true
        Task {
            defer { exporting = false; PhotoAdmission.finish() }
            do {
                let data: Data
                if let moment, let overlay {
                    if options.freshCapture {
                        data = try await Compositor.export.moviePNG(moment,foreground:overlay,media:paths,
                                                                    canvas:plan.canvas,freshCapture:true)
                    } else {
                        data = try await Compositor.export.moviePNG(moment,foreground:overlay,media:paths,canvas:plan.canvas)
                    }
                } else if options.freshCapture {
                    data = try await Compositor.export.png(plan,media:paths,freshCapture:true)
                } else {
                    data = try await Compositor.export.png(plan, media: paths)
                }
                try Task.checkCancellation()
                guard let output = ExportGrid.pngSize(data) else { throw ArtworkError.render }
                // The request may have queued behind another decode before
                // acquiring its first file revision. Do not commit a new file
                // under the previous display. From add() on, bytes are fixed.
                guard !pendingArtworkRead else { throw ArtworkError.render }
                try await AlbumWriter.add(data)
                #if targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("-PhotoProof") {
                    let reference = paths.packaged.appendingPathComponent("reference.png")
                    guard try InterfaceDemo.samePixels(data,reference:reference) else { throw ArtworkError.render }
                    lastExportCheck = hidden ? "clean-hidden" : "clean-visible"
                }
                #endif
                guard photoOrigin(surface) == origin else { return }
                haptic()
                showNote("已存入相册 · \(output.width) × \(output.height) PNG")
            } catch { if photoOrigin(surface) == origin { showNote(error.localizedDescription) } }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import Foundation
import ImageIO
import CoreGraphics
import CryptoKit
import Photos
import UniformTypeIdentifiers

struct X13Witness:Codable,Sendable {
    let kind:Int
    let ticket:String
    let asset:String
    let filename:String
    let png:String
    let pixels:String
}
enum X13 {
    struct Failure:Error {let code:Int}
    static func must(_ condition:Bool,_ code:Int)throws {if !condition {throw Failure(code:code)}}
    static func hash(_ bytes:Data)->String {
        SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
    }
    static let source=Data([137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82,0,0,0,37,0,0,0,23,4,3,0,0,0,126,2,155,150,0,0,0,1,115,82,71,66,0,174,206,28,233,0,0,0,24,80,76,84,69,255,0,255,255,0,0,255,0,0,0,255,0,0,0,255,255,255,0,255,0,0,0,255,255,11,149,9,131,0,0,0,8,116,82,78,83,0,64,128,255,192,255,255,0,124,201,211,21,0,0,1,215,73,68,65,84,120,1,1,204,1,51,254,0,5,39,64,114,20,5,99,64,54,20,5,39,64,114,20,5,99,64,48,0,48,83,101,6,99,65,38,3,97,48,83,4,54,80,86,52,19,96,48,0,98,20,33,113,39,3,97,54,99,22,48,114,23,18,65,38,3,96,64,0,7,32,70,53,98,71,20,22,49,101,6,80,86,5,113,70,19,23,64,0,80,86,5,112,53,2,32,99,23,80,100,2,113,37,114,71,99,23,64,0,86,2,112,36,113,65,117,49,117,6,113,36,98,70,3,32,83,22,80,0,5,112,36,96,66,6,67,20,32,87,19,71,19,87,99,23,82,6,80,0,112,36,96,83,23,82,6,66,53,113,52,96,36,23,83,22,66,6,112,0,53,113,66,7,82,6,66,2,70,3,86,2,49,117,67,23,83,37,112,0,2,49,6,66,6,69,2,87,18,53,112,83,16,101,32,100,96,37,112,0,32,101,51,22,66,2,87,97,52,103,101,49,7,66,49,71,16,36,96,0,83,33,100,82,50,71,17,36,87,117,67,17,116,35,53,70,18,52,96,0,7,69,48,37,118,18,52,87,118,67,32,103,66,3,36,119,18,52,16,0,32,22,71,97,51,69,103,117,67,32,22,69,16,50,86,112,18,67,16,0,116,97,3,36,86,112,101,67,32,22,116,97,3,36,86,112,101,67,32,0,50,84,119,0,18,67,33,17,103,69,17,3,36,86,103,118,84,50,48,0,97,2,35,68,33,0,119,116,82,16,51,36,85,103,7,101,85,34,48,0,85,102,119,119,101,85,82,35,51,34,84,86,103,7,118,84,85,34,0,0,18,35,67,51,35,0,17,37,84,70,102,119,119,102,100,69,82,17,0,0,103,0,119,118,119,116,119,118,103,0,0,102,101,84,69,85,17,17,0,0,67,51,50,34,51,0,0,2,34,34,85,68,69,85,82,17,17,16,16,0,119,118,102,102,85,85,84,68,68,51,51,50,34,34,17,17,16,0,0,0,35,51,51,1,17,16,0,119,0,0,0,0,0,51,0,1,17,16,112,10,147,98,32,1,224,156,225,0,0,0,0,73,69,78,68,174,66,96,130])
    static let pixels=["03721d83a51847688239a438a39269f318f1657b7d71f05050133fe6cad1ccce","bee67f10884f9e89f319e030e2eb0b58799023bcf90f7c8b4ddbd638eb69dc5c"]
    static func shape(_ n:Int)->(Int,Int){n==1 ? (37,23):(23,13)}
    static func ticket(_ bundle:String)throws->(URL,String) {
        let env=ProcessInfo.processInfo.environment
        guard let d=env["SIMULATOR_UDID"],UUID(uuidString:d) != nil,
              let tag=env["SIMULATOR_DEVICE_NAME"],let token=UUID(uuidString:String(tag.dropFirst(11))),
              tag=="PhotoProbe-"+token.uuidString.lowercased(), Bundle.main.bundleIdentifier==bundle,
              let root=FileManager.default.urls(for:.libraryDirectory,in:.userDomainMask).first
        else{throw Failure(code:1)}
        let ticket=try String(contentsOf:root.appendingPathComponent("X13.ticket"),encoding:.utf8)
        let prefix=tag+"|"+d.uppercased()+"|"
        try must(ticket.hasPrefix(prefix) && UUID(uuidString:String(ticket.dropFirst(prefix.count))) != nil,2)
        return(root,ticket)
    }
    // IHDR and full PNG bytes are checked separately. RGB under zero alpha is
    // intentionally preserved only for the source, never reconstructed from a premultiplied surface.
    // Failure classes only. The original digest remains the sole pixel pass condition.
    static func diagnose(_ bytes:Data,_ kind:Int)throws {
        let (w,h)=shape(kind)
        let palette:[[UInt8]]=[
            [0,0,0,0],[64,0,0,64],[128,0,0,128],[0,255,0,255],
            [0,0,192,192],[255,255,0,255],[255,0,0,255],[0,0,0,0]
        ]
        var target=Data()
        for j in 0..<h {
            for i in 0..<w {
                let x=i + (kind==1 ? 0:5),y=j + (kind==1 ? 0:3)
                let k=(5*x + 3*y + (x*y)/7) ^ ((x+2*y)/5)
                target.append(contentsOf:palette[k%8])
            }
        }
        try must(hash(target)==pixels[kind-1] && bytes.count==target.count,17)
        if bytes.allSatisfy({$0==0}) {throw Failure(code:18)}
        if bytes.indices.allSatisfy({bytes[$0]==target[(h-1-$0/(4*w))*(4*w)+($0%(4*w))]}) {
            throw Failure(code:19)
        }
        var mask=0
        for i in bytes.indices where bytes[i] != target[i] {
            let alpha=target[i|3]
            mask |= i%4==3 ? 8 : alpha==0 ? 1 : alpha==255 ? 4 : 2
        }
        switch mask {
        case 1: throw Failure(code:20)
        case 2: throw Failure(code:21)
        case 4: throw Failure(code:22)
        case 8: throw Failure(code:24)
        default: throw Failure(code:mask&8==0 ? 25:26)
        }
    }
    static func verify(_ data:Data,_ kind:Int)throws->String {
        try must(kind==1 || kind==2,10)
        let(w,h)=shape(kind)
        try must(data.count>32 && data.count<131072 && data.starts(with:[137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]),11)
        try must(data[24]==(kind==1 ? 4:8) && data[25]==(kind==1 ? 3:6),12)
        if kind==1 {try must(data==source,13)}
        guard let src=CGImageSourceCreateWithData(data as CFData,nil),
              CGImageSourceGetCount(src)==1,
              let image=CGImageSourceCreateImageAtIndex(src,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(src,0) == .statusComplete,
              let prop=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
              (prop[kCGImagePropertyOrientation] as? Int ?? 1)==1,
              image.width==w,image.height==h else {throw Failure(code:14)}
        guard let profile=image.colorSpace,let rgb=CGColorSpace(name:CGColorSpace.sRGB),
              let space=(profile.model == .indexed ? profile.baseColorSpace:profile),
              space.model == .rgb,CFEqual(space,rgb) || space.name.map({CFEqual($0,CGColorSpace.sRGB)})==true
        else{throw Failure(code:15)}
        // Keep the destination alive and read only the completed, visible rows.
        let row = (w*4 + 63) & ~63
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: row*h, alignment: 64)
        defer { bytes.deallocate() }
        bytes.initializeMemory(as: UInt8.self, repeating: 0, count: row*h)
        let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let c=CGContext(data:bytes,width:w,height:h,bitsPerComponent:8,bytesPerRow:row,space:rgb,bitmapInfo:flags),
              c.bytesPerRow==row else {throw Failure(code:16)}
        let rect = CGRect(x:0,y:0,width:w,height:h)
        c.clear(rect)
        c.setBlendMode(.normal)
        c.interpolationQuality = .none
        c.draw(image,in:rect)
        c.flush()
        var actual=Data(capacity:w*h*4)
        try withExtendedLifetime(c) {
            guard let address=c.data,address==bytes else {throw Failure(code:16)}
            for y in 0..<h {
                actual.append(address.advanced(by:y*row).assumingMemoryBound(to:UInt8.self),count:w*4)
            }
        }
        let computed=hash(actual)
        if computed != pixels[kind-1] { try diagnose(actual,kind) }
        try must(computed==pixels[kind-1],17)
        return computed
    }
}


// The production add-only writer remains the only call creating a resource.
private final class X13Capture:@unchecked Sendable {
    static let shared=X13Capture()
    private let lock=NSLock()
    private var events:[(String,String)]=[]
    func save(_ id:String?,_ name:String?){
        lock.lock();defer{lock.unlock()}
        events.append((id ?? "",name ?? ""))
    }
    func item()throws->(String,String){
        lock.lock();defer{lock.unlock()}
        guard events.count==1,!events[0].0.isEmpty,events[0].1.hasPrefix("Scene-"),
              events[0].1.hasSuffix(".png") else { throw X13.Failure(code:23) }
        return events[0]
    }
}
@MainActor struct X13Root:View {
    @State private var status=0
    var body:some View {
        VStack(spacing:24) {
            Text(verbatim:"State").accessibilityIdentifier("x13-state")
                .accessibilityValue(Text(verbatim:String(status)))
            Button("Export") {
                guard status==0 else{return}
                status=1
                Task { @MainActor in
                    do {try await save();status=99}
                    catch let e as X13.Failure {status=100+e.code}
                    catch {status=130+status}
                }
            }.buttonStyle(.borderedProminent).accessibilityIdentifier("x13-export").disabled(status != 0)
        }
    }
    private func save()async throws{
        let(root,ticket)=try X13.ticket("local.fairies.reader")
        let args=ProcessInfo.processInfo.arguments
        guard let i=args.firstIndex(of:"-X13"),args.indices.contains(i+1),let n=Int(args[i+1]),(1...2).contains(n),
              PHPhotoLibrary.authorizationStatus(for:.addOnly) == .authorized else {throw X13.Failure(code:3)}
        let file=root.appendingPathComponent("X13-\(n).json")
        try X13.must(!FileManager.default.fileExists(atPath:file.path),4)
        let base=FileManager.default.temporaryDirectory.appendingPathComponent("X13-"+UUID().uuidString,isDirectory:true)
        status=2
        try FileManager.default.createDirectory(at:base.appendingPathComponent("Art/UI/Pages"),withIntermediateDirectories:true)
        let key="Art/UI/Pages/x13.png"
        try X13.source.write(to:base.appendingPathComponent(key),options:.withoutOverwriting)
        let media=MediaPaths(documents:base,packaged:base,storage:base,folders:[base],usesFolder:false)
        try X13.must(media.graphic(key) != nil,5)
        let(w,h)=X13.shape(n)
        let layer=ArtLayer(path:key,x:-5,y:-3,width:37,height:23)
        let frame=n==1 ? FrameSpec(background:key):FrameSpec(base:nil,art:[layer])
        let canvas=CanvasSpec(width:w,height:h)
        status=3
        let bytes=try await Compositor.export.png(RenderPlan(frame,canvas:canvas),media:media,freshCapture:true)
        status=4
        try X13.must(ExportGrid.pngSize(bytes)==canvas,6)
        let pixels=try X13.verify(bytes,n)
        status=5
        try await AlbumWriter.add(bytes)
        status=6
        let(id,name)=try X13Capture.shared.item()
        let result=X13Witness(kind:n,ticket:ticket,asset:id,filename:name,png:X13.hash(bytes),pixels:pixels)
        try JSONEncoder().encode(result).write(to:file,options:.withoutOverwriting)
    }
}
#endif

