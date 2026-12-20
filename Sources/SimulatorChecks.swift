#if targetEnvironment(simulator)
import Foundation
import CryptoKit
import UIKit

/// Only simulator UI automation opts into this isolated, generated document.
/// No application data, file picker history or production saves are used by the checks.
extension InterfaceDemo {
    /// These flat, blank test swatches exercise real-size atlas slicing and the local image
    /// loader. They are built in the simulator cache and never shipped as app artwork.
    @MainActor
    static func atlas() -> ClassicSkin {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("SyntheticAtlas",isDirectory:true)
        let paths = MediaPaths(documents:tmp, packaged:tmp,storage:tmp)
        let directory = tmp.appendingPathComponent("Art",isDirectory:true)
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            var sprites: [String:String] = [:]
            func sheet(_ key:String,_ width:Int,_ height:Int,_ colors:[UIColor]) throws {
                let output = directory.appendingPathComponent(key+".png")
                if !FileManager.default.fileExists(atPath:output.path) {
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    format.opaque = true
                    let image = UIGraphicsImageRenderer(size:CGSize(width:width,height:height),format:format)
                    let data = image.pngData { ctx in
                        let tile = CGFloat(width)/CGFloat(colors.count)
                        for (i,shade) in colors.enumerated() {
                            shade.setFill()
                            ctx.fill(CGRect(x:CGFloat(i)*tile,y:0,width:tile,height:CGFloat(height)))
                        }
                    }
                    try data.write(to:output,options:.atomic)
                }
                sprites[key] = "Art/"+key+".png"
            }
            let base = UIColor(red:0.13,green:0.18,blue:0.28,alpha:1)
            let dark = UIColor(red:0.07,green:0.085,blue:0.15,alpha:1)
            try sheet("dialogue",1280,720,[base])
            try sheet("new",2088,56,[base,.gray,.brown])
            try sheet("blue",656,32,[.lightGray,.systemBlue,.blue,.darkGray])
            try sheet("selBody",992,56,[base])
            try sheet("settings1",1280,720,[dark])
            try sheet("settings2",1280,720,[base])
            try sheet("extras",1280,720,[dark])
            try sheet("library",1280,720,[dark])
            for name in ["load","config","exit","additional","chronicle"] { sprites[name]=sprites["new"] }
            let theme = ThemeSpec(style:"original", titleArt:nil, messageArt:nil, slotArt:nil,
                                  stripArt:nil, choiceArt:nil, titleBgm:nil, menu:nil, sprites:sprites,
                                  backdrops:[], tracks:[])
            let result = ClassicSkin(theme:theme,media:paths)
            precondition(result.stone?.cgImage?.width == 976)
            precondition(result.sprite("new",columns:3,state:2)?.cgImage?.width == 696)
            precondition(result.sprite("blue",columns:4,state:3)?.cgImage?.height == 32)
            return result
        } catch { preconditionFailure("Simulator fixture failed: \(error)") }
    }

    static var simulatorPaths: MediaPaths? {
        guard let key = ProcessInfo.processInfo.environment["FAIRIES_SIMULATOR_PROFILE"],
              let token = UUID(uuidString: key) else { return nil }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(token.uuidString)
        return MediaPaths(documents: base.appendingPathComponent("Documents"),
                          packaged: base.appendingPathComponent("Empty"),
                          storage: base.appendingPathComponent("State"))
    }

    static func simulatorPack(in location: MediaPaths) throws -> URL {
        let fresh = location.installed.isEmpty
        let revision = #"{"lines":{"a.1":{"text":"钟声响了。风从海上吹来。"}}}"#
        let body = fresh ? data : Data(revision.utf8)
        let sha = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let item: [String: Any] = ["path": fresh ? "story.json" : "Locales/zh.json",
                                   "size": body.count, "sha256": sha]
        let manifest: [String: Any] = ["files": [item], "project": "local.fairies.sample",
                                       "mode": fresh ? "full" : "patch"]
        let bytes = try JSONSerialization.data(withJSONObject: manifest)
        var archive = Data("FFPACK01".utf8)
        var length = UInt64(bytes.count).littleEndian
        withUnsafeBytes(of: &length) { archive.append(contentsOf: $0) }
        archive.append(bytes)
        archive.append(body)
        try location.files.createDirectory(at: location.documents, withIntermediateDirectories: true)
        let url = location.documents.appendingPathComponent("Fixture.ffpack")
        try archive.write(to: url, options: .atomic)
        return url
    }
}
#endif
