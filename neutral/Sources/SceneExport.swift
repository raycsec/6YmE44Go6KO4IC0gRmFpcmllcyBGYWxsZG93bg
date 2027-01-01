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
                X22Witness.shared.didCommit(data)
                #if targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("-PhotoProof") {
                    let reference = paths.packaged.appendingPathComponent("reference.png")
                    guard try InterfaceDemo.samePixels(data,reference:reference) else { throw ArtworkError.render }
                    lastExportCheck = hidden ? "clean-hidden" : "clean-visible"
                }
                #endif
                guard photoOrigin(surface) == origin else { return }
                showPhotoNote("已存入相册 · \(output.width) × \(output.height) PNG",
                              origin:origin,surface:surface,saved:true)
            } catch { X22Witness.shared.failed(); if photoOrigin(surface) == origin { showPhotoNote(error.localizedDescription,origin:origin,surface:surface) } }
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
    // The independent runner measures this raster separately from the original PNG.
    static func verify(_ data:Data,_ kind:Int)throws->Data {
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
        let direct=try draw(image,rgb,w,h)
        guard kind==1 else {return direct}
        guard let restored=IndexedAlphaPNG.corrected(image,data:data,limit:4*1024*1024),
              restored.width==w,restored.height==h else {throw Failure(code:17)}
        var result=try draw(restored,rgb,w,h)
        result.append(direct)
        return result
    }
    private static func draw(_ image:CGImage,_ rgb:CGColorSpace,_ w:Int,_ h:Int)throws->Data {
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
        return actual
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
// Diagnostics for the two synthetic simulator saves only. Never enumerate Photos.
private enum X13Local {
    // Match the controller's 36-byte pattern followed by Python uuid.UUID().
    // That parser strips the dashes before checking for exactly 32 hex digits.
    private static func identifier(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard bytes.count == 36 else { return false }
        var digits = 0
        for byte in bytes {
            switch byte {
            case 48...57, 65...70, 97...102: digits += 1
            case 45: continue
            default: return false
            }
        }
        return digits == 32
    }
    private static func decimal(_ bytes: ArraySlice<UInt8>) -> Bool {
        !bytes.isEmpty && bytes.allSatisfy { (48...57).contains($0) }
    }
    static func asset(_ value: String) -> Bool {
        let pieces = Array(value.utf8).split(separator: 47, omittingEmptySubsequences: false)
        return pieces.count == 3 && identifier(pieces[0]) && pieces[1].first == 76 &&
               decimal(pieces[1].dropFirst()) && decimal(pieces[2])
    }
    static func filename(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.count == 46 && bytes.starts(with: "Scene-".utf8) &&
               bytes.suffix(4).elementsEqual(".png".utf8) && identifier(bytes.dropFirst(6).dropLast(4))
    }
    static func read(_ file: URL, _ count: Int) -> Data? {
        guard count > 0 && count < 131072, let stream = try? FileHandle(forReadingFrom:file) else { return nil }
        defer { try? stream.close() }
        var bytes = Data()
        do {
            while bytes.count < count {
                guard let data = try stream.read(upToCount:count-bytes.count), !data.isEmpty else { return nil }
                bytes.append(data)
            }
            if let extra = try stream.read(upToCount:1), !extra.isEmpty { return nil }
            return bytes
        } catch { return nil }
    }
    static func confirm(_ row: X13Witness, _ root: URL, _ png: Data, _ cg: Data, _ encoded: Data,
                        load: (URL,Int) -> Data? = read) throws {
        try X13.must(asset(row.asset),24)
        try X13.must(filename(row.filename),25)
        func matches(_ file:String, _ data:Data) -> Bool {
            load(root.appendingPathComponent(file),data.count) == data
        }
        try X13.must(matches("R19-\(row.kind).png",png),26)
        try X13.must(matches("R19-\(row.kind).cg",cg),27)
        try X13.must(encoded.count <= 4096 && matches("X13-\(row.kind).json",encoded),28)
        try X13.must(matches("X13.ticket",Data(row.ticket.utf8)),29)
    }
}

// Appended to SceneExport only in the two-item simulator fixture. The
// production button, render queue, writer and Photos transaction are intact.
@MainActor
final class X22Witness: ObservableObject {
    static let shared = X22Witness()
    @Published private(set) var value = -1
    private var root: URL?
    private var kind = 0
    private var ticket = ""
    private let key = "Art/UI/Pages/x13.png"

    func prepare(_ shelf: Shelf) {
        guard value == -1 else { return }
        do {
            let (base, token) = try X13.ticket("local.fairies.reader")
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-X13"), args.indices.contains(i+1),
                  let n = Int(args[i+1]), (1...2).contains(n),
                  PHPhotoLibrary.authorizationStatus(for:.addOnly) == .authorized else {
                throw X13.Failure(code:3)
            }
            for path in ["X13-\(n).json", "R19-\(n).png", "R19-\(n).cg"] {
                try X13.must(!FileManager.default.fileExists(atPath:base.appendingPathComponent(path).path),4)
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("X22-" + UUID().uuidString)
            let file = folder.appendingPathComponent(key)
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try X13.source.write(to:file,options:.withoutOverwriting)
            let paths = MediaPaths(documents:folder,packaged:folder,storage:folder,folders:[folder],usesFolder:false)
            try X13.must(paths.graphic(key) != nil,5)
            let (w,h) = X13.shape(n)
            var theme = ThemeSpec(style:"original",titleArt:nil,messageArt:nil,slotArt:nil,
                                  stripArt:nil,choiceArt:nil,titleBgm:nil,menu:nil,sprites:[:],
                                  backdrops:n == 1 ? [key] : [],tracks:[])
            if n == 2 {
                let pose = PortraitSet.Piece(name:"Probe",path:key)
                theme.cast = [PortraitSet(name:"Probe",poses:[pose],faces:[])]
            }
            root = base
            kind = n
            ticket = token
            shelf.x22Install(paths,theme:theme,canvas:CanvasSpec(width:w,height:h))
            try X13.must(shelf.renderer.freshCapture && (shelf.renderer.maximizePicture == (n == 2)),7)
            value = 0
        } catch let failure as X13.Failure {
            value = 100 + failure.code
        } catch {
            value = 130
        }
    }

    // The two fixed source rectangles are the same ones used for the
    // original byte proof. The preview and its export consume the same frame.
    func crop(_ board:FrameSpec) -> FrameSpec {
        guard kind == 2, board.bg == nil, board.layers.count == 1,
              board.layers.first?.path == key else { return board }
        return FrameSpec(base:nil,art:[ArtLayer(path:key,x:-5,y:-3,width:37,height:23)])
    }

    func didCommit(_ bytes: Data) {
        guard value == 0, let root else { value = 131; return }
        value = 1
        do {
            let (folder,token) = try X13.ticket("local.fairies.reader")
            try X13.must(folder == root && token == ticket,2)
            let n = kind
            let (w,h) = X13.shape(n)
            try X13.must(ExportGrid.pngSize(bytes) == CanvasSpec(width:w,height:h),6)
            let raster = try X13.verify(bytes,n)
            try bytes.write(to:root.appendingPathComponent("R19-\(n).png"),options:.withoutOverwriting)
            try raster.write(to:root.appendingPathComponent("R19-\(n).cg"),options:.withoutOverwriting)
            let (id,name) = try X13Capture.shared.item()
            let row = X13Witness(kind:n,ticket:ticket,asset:id,filename:name,png:X13.hash(bytes),pixels:X13.hash(raster))
            let encoded = try JSONEncoder().encode(row)
            try encoded.write(to:root.appendingPathComponent("X13-\(n).json"),options:.withoutOverwriting)
            try X13Local.confirm(row,root,bytes,raster,encoded)
            value = 99
        } catch let failure as X13.Failure {
            value = 100 + failure.code
        } catch {
            value = 132
        }
    }

    func failed() {
        if value == 0 { value = 133 }
    }
}
#endif
