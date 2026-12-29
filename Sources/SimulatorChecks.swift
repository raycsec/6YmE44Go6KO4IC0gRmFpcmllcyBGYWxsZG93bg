#if DEBUG && targetEnvironment(simulator)
import Foundation
import UIKit

/// Only this simulator build uses this adapter. All paths are per-test. The
/// audio UI tests create transient numeric samples in a fresh profile.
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
        do { return ClassicSkin(theme:try sample().story.theme,media:nil) }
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
    @MainActor static func recordSpeechProof(_ value:String) { InterfaceDemo.speechObserver?(value) }
    static func movieFixture() async throws -> URL { preconditionFailure("Media probe forbidden") }
    static func simulatorPack(in location:MediaPaths) throws -> URL { preconditionFailure("Import probe forbidden") }
    static func renderProof() async throws -> MediaPaths { preconditionFailure("Media probe forbidden") }
    static func samePixels(_ png:Data,reference:URL) throws -> Bool { preconditionFailure("Image probe forbidden") }
}
#endif

#if DEBUG && os(iOS) && targetEnvironment(simulator)
import AVFoundation

extension InterfaceDemo {
    static func prepareSpeechProof(in paths:MediaPaths) throws {
        let process=ProcessInfo.processInfo
        let flags=process.arguments
        guard let arg=flags.firstIndex(of:"-SpeechLocalMandarin"), arg+1<flags.count,
              flags[arg+1]=="NO", flags.contains("-SessionCheck"), flags.contains("-VoiceProof"),
              flags.contains("-NeutralAudio8"), !flags.contains("-UITestDemo"),
              let token=process.environment["FAIRIES_SIMULATOR_PROFILE"],
              let id=UUID(uuidString:token) else { throw ReaderError.empty }
        let temporary=FileManager.default.temporaryDirectory
        let stage=temporary.appendingPathComponent(id.uuidString,isDirectory:true)
        let destination=stage.appendingPathComponent("Empty",isDirectory:true)
        guard paths.packaged.standardizedFileURL.path==destination.standardizedFileURL.path else {
            throw ReaderError.empty
        }
        // Audio never comes from the app bundle or from a personal library.
        // Each input has one frequency and a short fade at both ends.
        let items:[(String,Double)]=[
            ("BGM/b0",241), ("SE/effect-check",730), ("SE/master-check",571),
            ("SE/library-check",349), ("SE/sample-check",613),
            ("Voice/ja/digit",483), ("Voice/zh/digit",694)
        ]
        for (name,hz) in items {
            let url=destination.appendingPathComponent(name+".m4a")
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            let rate=24000
            let format:[String:Any]=[
                AVFormatIDKey:kAudioFormatMPEG4AAC, AVSampleRateKey:rate,
                AVNumberOfChannelsKey:1, AVEncoderBitRateKey:64000
            ]
            let signal=try AVAudioFile(forWriting:url,settings:format)
            let frames=rate*16
            guard let block=AVAudioPCMBuffer(pcmFormat:signal.processingFormat,frameCapacity:4096),
                  let samples=block.floatChannelData?[0] else { throw ReaderError.empty }
            for offset in stride(from:0,to:frames,by:4096) {
                let count=min(4096,frames-offset)
                block.frameLength=AVAudioFrameCount(count)
                for sample in 0..<count {
                    let pos=offset+sample
                    let window=min(1.0,Double(min(pos,frames-1-pos))/256.0)
                    samples[sample]=Float(0.08*window*sin(2.0*Double.pi*hz*Double(pos)/Double(rate)))
                }
                try signal.write(from:block)
            }
        }
    }
}
#endif
