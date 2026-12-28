#if DEBUG && targetEnvironment(simulator)
import Foundation
import UIKit

/// Only this simulator build uses this adapter. All paths are per-test. Three
/// transient synthetic fixtures replace the usual text-only controls.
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
    @MainActor static func recordSpeechProof(_ value:String) { if ProcessInfo.processInfo.arguments.contains("-ReadTones") {
            InterfaceDemo.speechObserver?(value)
        } else {
            SyntheticAudioProbe.capture(value)
        } }
    static func prepareSpeechProof(in paths:MediaPaths) throws { try SyntheticAudioProbe.prepare(in:paths) }
    static func movieFixture() async throws -> URL { preconditionFailure("Media probe forbidden") }
    static func simulatorPack(in location:MediaPaths) throws -> URL { preconditionFailure("Import probe forbidden") }
    static func renderProof() async throws -> MediaPaths { preconditionFailure("Media probe forbidden") }
    static func samePixels(_ png:Data,reference:URL) throws -> Bool { preconditionFailure("Image probe forbidden") }
}
#endif

#if DEBUG && targetEnvironment(simulator)
import UIKit

/// Keep one configured scene delegate for every launch. Reconnecting an
/// iPad session must select the route from this process, even when UIKit
/// restores a prior configuration without calling configurationForConnecting.
/// No reader, Shelf or audio observers are created by standalone routing.
@MainActor
final class SignalScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var reader: LandscapeScene?
    private let result = UILabel()
    private var started = false
    private var owner: Task<Void,Never>?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-ReadTones") {
            precondition(args.contains("-VoiceProof") && args.contains("-ToneProbe")
                         && !args.contains("-FilmProbe") && !args.contains("-PixelProbe"))
            let delegate = LandscapeScene()
            reader = delegate
            delegate.scene(scene, willConnectTo:session, options:connectionOptions)
            self.window = delegate.window
            precondition(window?.rootViewController != nil)
            return
        }
        let window = UIWindow(windowScene:scene)
        let root = UIViewController()
        root.view.backgroundColor = .black
        result.textColor = .white
        result.font = .monospacedSystemFont(ofSize:14,weight:.medium)
        result.textAlignment = .center
        result.numberOfLines = 0
        result.accessibilityIdentifier = "signal-running"
        result.isAccessibilityElement = true
        result.text = "Measuring"
        result.translatesAutoresizingMaskIntoConstraints = false
        root.view.addSubview(result)
        NSLayoutConstraint.activate([
            result.leadingAnchor.constraint(equalTo:root.view.safeAreaLayoutGuide.leadingAnchor,constant:12),
            result.trailingAnchor.constraint(equalTo:root.view.safeAreaLayoutGuide.trailingAnchor,constant:-12),
            result.centerYAnchor.constraint(equalTo:root.view.centerYAnchor)
        ])
        window.rootViewController = root
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        if let reader {
            reader.sceneDidBecomeActive(scene)
            return
        }
        guard !started else { return }
        started = true
        owner = Task { @MainActor [weak self] in
            guard let self else { return }
            let args = ProcessInfo.processInfo.arguments
            let audio = args.contains("-ToneProbe")
            let render = args.contains("-PixelProbe")
            let film = args.contains("-FilmProbe")
            guard [audio,render,film].filter({ $0 }).count == 1,
                  audio == args.contains("-VoiceProof"),
                  !UserDefaults.standard.bool(forKey:"SpeechLocalMandarin"),
                  InterfaceDemo.simulatorPaths != nil else {
                self.finish("invalid probe selection")
                return
            }
            do {
                if audio {
                    self.finish(try await SyntheticAudioProbe.run())
                } else if film {
                    self.finish(try await SyntheticFilmCheck.run())
                } else {
                    self.finish(try await SyntheticRenderCheck.run())
                }
            } catch {
                let err = error as NSError
                let note = String(describing:error)
                    .replacingOccurrences(of:#"(?:/|[a-zA-Z]+://)\S+"#,with:"<path>",options:.regularExpression)
                self.finish("failed \(err.code) \(String(note.prefix(180)))")
            }
        }
    }

    private func finish(_ text:String) {
        guard !Task.isCancelled else { return }
        result.text = text
        result.accessibilityLabel = text
        result.accessibilityIdentifier = "signal-complete"
    }
    func sceneWillResignActive(_ scene:UIScene) {
        reader?.sceneWillResignActive(scene)
    }
    @available(iOS 26.0, *)
    func windowScene(_ scene:UIWindowScene, didUpdateEffectiveGeometry previous:UIWindowScene.Geometry) {
        reader?.windowScene(scene, didUpdateEffectiveGeometry:previous)
    }
    func sceneDidDisconnect(_ scene:UIScene) {
        reader?.sceneDidDisconnect(scene)
        reader = nil
        window = nil
        owner?.cancel()
        owner = nil
        started = false
    }
}
#endif

#if DEBUG && targetEnvironment(simulator)
import Foundation
@preconcurrency import AVFoundation

/// All input is generated inside the simulator. This checks the common
/// 24-bit lossless stereo bed plus 48 kHz stereo and mono AAC switch.
enum SyntheticStereo {
    private struct Failure: Error {
        let reason: String
        init(_ reason:String) { self.reason=reason }
    }

    private static func sample(_ i:Int,_ channel:Int,_ hz:Int,_ frequency:Double) -> Float {
        let note = channel == 0 ? frequency : frequency * 1.5
        let wave=sin(2*Double.pi*note*Double(i)/Double(hz))
        // The quantisation keeps values exactly representable in Float32,
        // requires more than 16 bits, and has ample headroom on both sides.
        return Float(Int(wave*13_000)*96)/8_388_608
    }

    private static func encode(_ url:URL, lossless:Bool, frames:Int,
                               channels:Int, rate:Int, tone:Double) throws {
        var settings:[String:Any]=[AVNumberOfChannelsKey:channels,AVSampleRateKey:rate]
        if lossless {
            settings[AVFormatIDKey]=kAudioFormatAppleLossless
            settings[AVEncoderBitDepthHintKey]=24
        } else {
            settings[AVFormatIDKey]=kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey]=channels == 1 ? 96_000 : 160_000
        }
        let file=try AVAudioFile(forWriting:url,settings:settings)
        let format=file.processingFormat
        guard !format.isInterleaved, Int(format.channelCount)==channels,
              let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(frames)),
              let data=buffer.floatChannelData else { throw Failure("input format") }
        buffer.frameLength=AVAudioFrameCount(frames)
        for c in 0..<channels {
            for i in 0..<frames { data[c][i]=sample(i,c,rate,tone) }
        }
        try file.write(from:buffer)
    }

    private static func decode(_ url:URL, lossless:Bool, frames:Int,
                               channels:Int, rate:Int, tone:Double) throws {
        let file=try AVAudioFile(forReading:url)
        let format=file.processingFormat
        let original=file.fileFormat.streamDescription.pointee
        guard original.mFormatID == (lossless ? kAudioFormatAppleLossless : kAudioFormatMPEG4AAC),
              original.mSampleRate==Double(rate), Int(original.mChannelsPerFrame)==channels,
              !format.isInterleaved, Int(format.channelCount)==channels, format.sampleRate==Double(rate),
              let pcm=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(frames)),
              let data=pcm.floatChannelData else { throw Failure("decode format") }
        try file.read(into:pcm,frameCount:AVAudioFrameCount(frames))
        let n=Int(pcm.frameLength)
        if lossless {
            guard n==frames, file.length==Int64(frames) else { throw Failure("decoded duration") }
            for c in 0..<channels {
                for i in 0..<n {
                    guard data[c][i]==sample(i,c,rate,tone) else { throw Failure("ALAC changed sample") }
                }
            }
        } else {
            guard n>frames-2048 else { throw Failure("truncated AAC") }
        }
        var power=[Double](repeating:0,count:channels)
        var difference=0.0
        for i in (n/4)..<(3*n/4) {
            for c in 0..<channels {
                let x=Double(data[c][i])
                guard x.isFinite else { throw Failure("invalid sample") }
                power[c]+=x*x
            }
            if channels==2 { difference+=abs(Double(data[0][i]-data[1][i])) }
        }
        if tone==0 {
            guard power.allSatisfy({$0<0.0001}) else { throw Failure("silent input") }
        } else {
            guard power.allSatisfy({$0>Double(n)*0.001}),
                  channels==1 || difference>Double(n)*0.01 else { throw Failure("lost channel") }
        }
    }

    // The player runs on the production audio queue. This observation is
    // sampled only after the speech probe has already advanced independently.
    static func hasBed(_ player:AVAudioPlayer?) -> Bool {
        guard let player, player.isPlaying, player.isMeteringEnabled,
              player.numberOfLoops == -1, player.numberOfChannels == 2,
              !player.enableRate, player.format.sampleRate == 44_100,
              abs(player.duration-2.0)<0.002, player.currentTime > 0 else { return false }
        player.updateMeters()
        let left = player.averagePower(forChannel:0)
        let right = player.averagePower(forChannel:1)
        return left.isFinite && right.isFinite && left > -65 && right > -65
    }

    static func write(_ url:URL, item:String, frequency:Double, seconds:Double) throws {
        let process=ProcessInfo.processInfo
        guard ["-VoiceProof","-ToneProbe","-ReadTones","-StereoCheck"].allSatisfy({ process.arguments.contains($0) }),
              let raw=process.environment["FAIRIES_SIMULATOR_PROFILE"], let id=UUID(uuidString:raw),
              ["BGM/bed.m4a","Voice/ja/quiet.m4a","Voice/ja/one.m4a","Voice/zh/two.m4a","Voice/ja/three.m4a"].contains(item),
              url.standardizedFileURL==FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
                  .appendingPathComponent("Empty").appendingPathComponent(item).standardizedFileURL,
              !FileManager.default.fileExists(atPath:url.path) else { throw Failure("fixture scope") }
        let bed=item=="BGM/bed.m4a"
        let channels=bed || item=="Voice/ja/one.m4a" || item=="Voice/zh/two.m4a" ? 2 : 1
        let rate=bed ? 44_100 : 48_000
        let frames=Int((seconds*Double(rate)).rounded())
        try encode(url,lossless:bed,frames:frames,channels:channels,rate:rate,tone:frequency)
        try decode(url,lossless:bed,frames:frames,channels:channels,rate:rate,tone:frequency)
    }
}
#endif

#if DEBUG && targetEnvironment(simulator)
import Foundation
@preconcurrency import AVFoundation

// BEGIN portable audio assertions
struct ToneReadback: Sendable {
    var gain: Double
    var rate: Double
    var cents: Double
    var music: Double
    var processed: Bool
}

/// Strictly synthetic data. No Story, media, voice or microphone input from a user.
private enum ToneRules {
    struct Failure: LocalizedError {
        var tag: String
        init(_ tag:String) { self.tag=tag }
        var errorDescription:String? { "tone-probe " + tag }
    }
    static let success = "tone-v2 silent=1 live=11 auto=5 replay=4 handoff=1 pitch=5 duration=5 pairs=2"
    static let document = Data(#"""
    {
      "id":"probe.tones.v1","title":"01","start":"s",
      "theme":{"style":"original","mobileInterface":"third","readerFeatures":{"messageWindowKeys":true}},
      "scenes":[{"id":"s","title":"01","lines":[
        {"id":"q","name":"0","zh":"0","voice":"quiet","bgm":"bed","voiceChannel":0},
        {"id":"a","name":"1","zh":"111","voice":"one","bgm":"bed","voiceChannel":1},
        {"id":"b","name":"2","zh":"2","voice":"two","bgm":"bed","voiceChannel":2},
        {"id":"c","name":"1","zh":"3","voice":"three","bgm":"bed","voiceChannel":1},
        {"id":"d","name":"3","zh":"444","voice":"brief","bgm":"bed","voiceChannel":3},
        {"id":"e","name":"4","zh":"555555","voice":"long","bgm":"bed","voiceChannel":4}]}],
      "flow":{"start":0,"entries":{"s":0},"code":[
        {"line":"q"},{"line":"a"},{"line":"b"},{"line":"c"},
        {"stopKey":901,"choices":[{"label":"1","target":5},{"label":"2","target":6}]},
        {"line":"d"},{"line":"e"},
        {"stopKey":902,"choices":[{"label":"3","target":8},{"label":"4","target":9}]},
        {"end":true},{"end":true}]}
    }
    """#.utf8)

    struct Event {
        let meter:String
        let requested:String?
        let sounding:String?
        let displayed:String?
        let phase:String
        let automatic:Bool
        let waitingChoice:Bool
    }
    /// The first delivery must still be the running normal-speed player. The
    /// second must be a nonzero-offset transfer of that same player. Require
    /// a fresh, independent meter event even for back-to-back replays.
    static let expected:[(key:String, cue:String, phase:String, rate:Int, path:String)] = [
        ("ja-one","a","page",100,"direct"),
        ("ja-one","a","page",125,"pitch:resumed"),
        ("ja-one","a","history",125,"pitch"),
        ("ja-one","a","history",125,"pitch"),
        ("ja-one","a","auto",125,"pitch"),
        ("zh-two","b","auto",125,"pitch"),
        ("ja-three","c","auto",125,"pitch"),
        ("zh-two","b","history",150,"pitch"),
        ("ja-one","a","history",200,"pitch"),
        ("zh-brief","d","auto",100,"direct"),
        ("zh-long","e","auto",100,"direct")
    ]
    static let cases:[(rate:Double, semitones:Double)] = [(0.5,0),(1.25,0),(2,0),(1.5,3),(0.75,-2)]
    static let lengths:[String:Double] = ["q":1.2,"a":2.4,"b":1.9,"c":1.7,"d":1.2,"e":6.0]

    /// Independent from both Preferences and the values supplied by the mixer.
    /// These are the player and audio-unit controls, not speaker pressure.
    static func verifyControls(_ observed:ToneReadback?, at tag:String, gain:Double,
                               rate:Double, cents:Double, music:Double) throws {
        let label="controls-"+tag
        guard let r=observed else { throw Failure(label+"-inactive") }
        guard r.processed == (rate != 1 || cents != 0) else { throw Failure(label+"-path") }
        guard abs(r.gain-gain)<0.0005 else { throw Failure(label+"-voice") }
        guard abs(r.music-music)<0.0005 else { throw Failure(label+"-music") }
        guard abs(r.rate-rate)<0.001 else { throw Failure(label+"-rate") }
        guard abs(r.cents-cents)<0.5 else { throw Failure(label+"-pitch") }
    }

    struct ClockReading {
        var language:String, muted:Bool
        var elapsed:Double, duration:Double, fraction:Double, remaining:Double
        var page:Int, pages:Int
    }

    /// Validate against the authored tone lengths, never the engine's own
    /// estimate. AAC priming and padding can shift the decoded sample count.
    static func clockAdvanced(_ sample:ClockReading, from first:Double?, position n:Int) throws -> Bool {
        guard expected.indices.contains(n),expected[n].phase=="auto",
              let length=lengths[expected[n].cue] else { throw Failure("clock-case") }
        let item=expected[n], code=String(n+1)
        guard sample.language==String(item.key.prefix(2)),!sample.muted,
              sample.page>=1,sample.page<=sample.pages else { throw Failure("clock-route-"+code) }
        guard sample.duration.isFinite,abs(sample.duration-length)<=0.09,
              sample.elapsed.isFinite,sample.elapsed>0,sample.elapsed<sample.duration,
              abs(sample.fraction-sample.elapsed/sample.duration)<=0.0001,
              abs(sample.remaining-(sample.duration-sample.elapsed)*100/Double(item.rate))<=0.003
        else { throw Failure("clock-time-"+code) }
        guard let first else { return false }
        guard first.isFinite,first>0,sample.elapsed>=first-0.002 else { throw Failure("clock-backward-"+code) }
        return sample.elapsed-first>=0.012
    }

    static func validate(_ e:Event, position n:Int) throws {
        guard expected.indices.contains(n) else { throw Failure("extra-meter") }
        let x=expected[n], code=String(n+1)
        let header="\(x.key)@\(x.rate):music:"
        let paths = x.path == "direct" ? ["file","cached"]:[x.path]
        guard paths.contains(where:{e.meter == header+$0}) else { throw Failure("track-"+code) }
        guard e.requested == x.cue, e.sounding == x.cue else { throw Failure("ticket-"+code) }
        guard e.phase==x.phase, e.automatic==(x.phase=="auto") else { throw Failure("mode-"+code) }
        if !(7...8).contains(n) {
            guard e.displayed==x.cue && !e.waitingChoice else { throw Failure("cursor-"+code) }
        } else {
            guard e.waitingChoice else { throw Failure("history-moved-"+code) }
        }
    }

    static func verifyTrace(_ events:[Event], silence:Double, automatic:Double) throws {
        guard events.count==expected.count else { throw Failure("meter-count") }
        for (i,e) in events.enumerated() { try validate(e,position:i) }
        guard silence.isFinite && silence>=0.40 else { throw Failure("silent-control") }
        // The 500 ms text timer alone would clear all three in 1.2 s. A
        // conservative one-sided bound tolerates variable simulator load.
        let normal=["a","b","c"].reduce(0.0) { $0 + (lengths[$1] ?? 0) }
        guard automatic.isFinite && automatic>=normal/1.25*0.80 else { throw Failure("early-turn") }
    }

    static func verifyPairs(short:Double, long:Double) throws {
        // Compare against the independent authored timing, with generous
        // scheduling headroom. Using 12 s or 0.6 s for these turns must fail.
        guard short.isFinite, short>=0.96, short<6 else { throw Failure("pairs-short") }
        guard long.isFinite, long>=4.8, long<11 else { throw Failure("pairs-long") }
    }

    /// Windowed energy bounds timing independently from the rate reported by
    /// AVAudioUnitTimePitch. Positive transitions with hysteresis measure
    /// frequency in the central 60% of that detected interval.
    static let hz=48_000
    static let sourceHz=440.0
    static let activeSeconds=1.6
    struct Measurement { let hz:Double; let seconds:Double }
    static func assess(_ pcm:[Float], rate:Double, semitones:Double) throws -> Measurement {
        let window=hz/100
        guard rate.isFinite, (0.5...2).contains(rate), semitones.isFinite, abs(semitones)<=4,
              pcm.count>=window*35, pcm.count<=hz*8 else { throw Failure("pcm-bounds") }
        var levels=[Double]()
        for j in 0..<(pcm.count/window) {
            var energy=0.0
            for p in (j*window)..<((j+1)*window) {
                let a=Double(pcm[p])
                guard a.isFinite && abs(a)<1.1 else { throw Failure("pcm-amplitude") }
                energy += a*a
            }
            levels.append(sqrt(energy/Double(window)))
        }
        guard let peak=levels.max(), peak>=0.01 else { throw Failure("pcm-silent") }
        let threshold=max(0.005,peak*0.22)
        let voiced=levels.indices.filter { levels[$0] > threshold }
        guard let first=voiced.first, let last=voiced.last,
              first>1 && last+4<levels.count else { throw Failure("pcm-edges") }
        let span=last-first+1
        let measured=Double(span)/100
        let expectedDuration=activeSeconds/rate
        guard abs(measured-expectedDuration)<=0.055+expectedDuration*0.09 else {
            throw Failure("duration-\(Int(rate*100))")
        }
        guard voiced.count*100 >= span*95 else { throw Failure("pcm-gap") }
        let start=first*window + span*window/5, end=(last+1)*window - span*window/5
        var up=0, armed=false
        let band=Float(peak*0.10)
        for i in start..<end {
            if pcm[i] < -band { armed=true }
            else if armed && pcm[i]>band { up+=1; armed=false }
        }
        let f=Double(up)*Double(hz)/Double(end-start)
        let expectedHz=sourceHz*pow(2.0,semitones/12.0)
        guard abs(f/expectedHz-1)<0.025 else { throw Failure("pitch-\(Int(rate*100))") }
        return Measurement(hz:f,seconds:measured)
    }

    static func signal(_ i:Int, frames:Int, frequency:Double, rate:Int) -> Float {
        let ramp=min(1,Double(min(i,frames-1-i))/256)
        return Float(0.20*ramp*sin(2*Double.pi*frequency*Double(i)/Double(rate)))
    }
}
// END portable audio assertions


/// Run in a fresh isolated process before launching any other Shelf.
@MainActor enum SyntheticAudioProbe {
    private static weak var owner:Shelf?
    private static var events=[ToneRules.Event]()

    /// Called only from AudioRack.measure via the simulator adapter after
    /// its playback clock advances and the dedicated speech meter exceeds
    /// -65 dB. Never call this from a request, prepare or completion hook.
    static func capture(_ value:String) {
        guard let s=owner else { return }
        let mode = s.panel == .history ? "history" : (s.pace == .automatic ? "auto":"page")
        events.append(.init(meter:value,requested:s.spokenID,sounding:s.soundingID,displayed:s.line?.id,
                            phase:mode,automatic:s.pace == .automatic,waitingChoice:s.engine?.awaitingChoice == true))
        InterfaceDemo.speechObserver?(value)
    }

    private nonisolated static func sandbox() throws -> URL {
        let process=ProcessInfo.processInfo
        let args=Set(process.arguments)
        guard args.contains("-ToneProbe"), args.contains("-VoiceProof"),
              args.isDisjoint(with:["-SessionCheck","-RequestCheck","-ClassicDemo","-UITestDemo","-UITestDemoHome",
                                     "-RenderProof","-PhotoProof","-MediaDemo","-BadVoice"]),
              !UserDefaults.standard.bool(forKey:"SpeechLocalMandarin"),
              let raw=process.environment["FAIRIES_SIMULATOR_PROFILE"],let id=UUID(uuidString:raw)
        else { throw ToneRules.Failure("launch") }
        return FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString,isDirectory:true)
    }

    /// Called by Shelf.reload on its normal preparation worker.
    nonisolated static func prepare(in paths:MediaPaths) throws {
        let root=try sandbox()
        let fm=FileManager.default
        guard paths.installed.isEmpty, paths.usesFolder,
              paths.documents.standardizedFileURL.path==root.appendingPathComponent("Documents").standardizedFileURL.path,
              paths.storage.standardizedFileURL.path==root.appendingPathComponent("State").standardizedFileURL.path,
              paths.packaged.standardizedFileURL.path==root.appendingPathComponent("Empty").standardizedFileURL.path,
              !fm.fileExists(atPath:paths.packaged.path) else { throw ToneRules.Failure("profile") }
        try fm.createDirectory(at:paths.packaged,withIntermediateDirectories:true)
        func write(_ item:String, _ frequency:Double, _ seconds:Double, _ rate:Int) throws {
            let url=paths.packaged.appendingPathComponent(item)
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            if ProcessInfo.processInfo.arguments.contains("-StereoCheck") {
                try SyntheticStereo.write(url,item:item,frequency:frequency,seconds:seconds)
                return
            }
            let format:[String:Any]=[AVFormatIDKey:kAudioFormatMPEG4AAC,AVNumberOfChannelsKey:1,
                                    AVSampleRateKey:rate,AVEncoderBitRateKey:96_000]
            let output=try AVAudioFile(forWriting:url,settings:format)
            let n=AVAudioFrameCount((seconds*Double(rate)).rounded())
            guard let buffer=AVAudioPCMBuffer(pcmFormat:output.processingFormat,frameCapacity:n),
                  let samples=buffer.floatChannelData?[0] else { throw ToneRules.Failure("aac-format") }
            buffer.frameLength=n
            for i in 0..<Int(n) {
                samples[i]=ToneRules.signal(i,frames:Int(n),frequency:frequency,rate:rate)
            }
            try output.write(from:buffer)
        }
        // An audible looping bed and physically silent AAC, followed by two
        // different sample rates and language selection in both directions.
        try write("BGM/bed.m4a",213,2,44_100)
        try write("Voice/ja/quiet.m4a",0,ToneRules.lengths["q"]!,44_100)
        try write("Voice/ja/one.m4a",441,ToneRules.lengths["a"]!,44_100)
        try write("Voice/zh/two.m4a",523,ToneRules.lengths["b"]!,48_000)
        try write("Voice/ja/three.m4a",659,ToneRules.lengths["c"]!,44_100)
        try Data([0,1,2,3]).write(to:paths.packaged.appendingPathComponent("Voice/zh/three.m4a"))
        if !ProcessInfo.processInfo.arguments.contains("-ReadTones") {
            // The two reader-tap suites stop at the first choice. Generate
            // dual-language tracks only in this automatic-clock process.
            try write("Voice/ja/brief.m4a",490,12,44_100)
            try write("Voice/zh/brief.m4a",530,ToneRules.lengths["d"]!,48_000)
            try write("Voice/ja/long.m4a",610,0.6,44_100)
            try write("Voice/zh/long.m4a",670,ToneRules.lengths["e"]!,48_000)
            for (take,expected) in [("brief",12.0),("long",0.6)] {
                let options=paths.clips(take,preferred:.zh)
                guard options.map(\.language)==[.zh,.ja],
                      let japanese=options.last?.url else { throw ToneRules.Failure("pairs-files") }
                let check=try AVAudioFile(forReading:japanese)
                let length=Double(check.length)/check.processingFormat.sampleRate
                guard length.isFinite,abs(length-expected)<0.09 else { throw ToneRules.Failure("pairs-files") }
            }
        }
        try ToneRules.document.write(to:paths.packaged.appendingPathComponent("story.json"),options:.atomic)
    }

    /// Offline render uses the production time/pitch configuration. Deliberate
    /// leading and trailing silence distinguish actual duration from latency.
    private nonisolated static func offline() throws {
        let hz=ToneRules.hz, lead=hz/5, active=Int(ToneRules.activeSeconds*Double(hz))
        let total=lead+active+hz
        guard let format=AVAudioFormat(standardFormatWithSampleRate:Double(hz),channels:1),
              let input=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(total)),
              let data=input.floatChannelData?[0] else { throw ToneRules.Failure("input") }
        input.frameLength=AVAudioFrameCount(total)
        for i in 0..<total {
            let j=i-lead
            data[i] = j<0 || j>=active ? 0 : ToneRules.signal(j,frames:active,frequency:ToneRules.sourceHz,rate:hz)
        }
        for test in ToneRules.cases {
            let engine=AVAudioEngine(), player=AVAudioPlayerNode(), pitch=AVAudioUnitTimePitch()
            engine.attach(player)
            engine.attach(pitch)
            engine.connect(player,to:pitch,format:format)
            engine.connect(pitch,to:engine.mainMixerNode,format:format)
            try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:1024)
            defer { player.stop(); engine.stop(); engine.disableManualRenderingMode() }
            VoiceTimeStretch.configure(pitch,rate:test.rate,semitones:test.semitones)
            guard let block=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:1024) else {
                throw ToneRules.Failure("output")
            }
            player.scheduleBuffer(input)
            try engine.start()
            player.play()
            // Remain within the queued buffer. Stop after the transition back
            // to silence, before asking AVAudioEngine to supply new input.
            let target=Int(Double(lead+active+hz*3/4)/test.rate)
            var pcm=[Float]()
            pcm.reserveCapacity(target+1024)
            var attempts=0
            while pcm.count<target && attempts<target/1024+150 {
                attempts+=1
                let status=try engine.renderOffline(1024,to:block)
                if status == .cannotDoInCurrentContext { continue }
                guard status == .success, block.frameLength>0, let frames=block.floatChannelData?[0] else {
                    throw ToneRules.Failure("render")
                }
                pcm.append(contentsOf:UnsafeBufferPointer(start:frames,count:Int(block.frameLength)))
            }
            guard pcm.count>=target else { throw ToneRules.Failure("render-stalled") }
            let result=try ToneRules.assess(pcm,rate:test.rate,semitones:test.semitones)
            print("tone-window x\(Int(test.rate*100)) hz=\(Int(result.hz.rounded())) ms=\(Int((result.seconds*1000).rounded()))")
        }
    }

    private static var now:Double { ProcessInfo.processInfo.systemUptime }
    private static func wait(_ key:String, seconds:Double=6, until condition:()->Bool) async throws {
        let stop=now+seconds
        while !condition() {
            guard now<stop else { throw ToneRules.Failure("timeout-"+key) }
            try await Task.sleep(nanoseconds:20_000_000)
        }
    }
    private static func receipt(_ count:Int) async throws {
        // A request or a prepared player is insufficient. Record the last
        // reached stage on timeout, but accept only a live metered sample.
        let stop=now+6
        var requested=false, prepared=false, pitched=false, sounding=false
        let cue=ToneRules.expected[count-1].cue
        while events.count<count {
            if let s=owner, s.spokenID==cue {
                requested=true
                prepared = prepared || s.playback != nil
                pitched = pitched || s.playback?.usedPitchUnit == true
                sounding = sounding || s.soundingID==cue
            }
            if now>=stop {
                let bits=[requested,prepared,pitched,sounding].map { $0 ? "1":"0" }.joined()
                throw ToneRules.Failure("timeout-meter-\(count)-phase-\(bits)-observed-\(events.count)" + (MeterTrace.live?.report ?? ""))
            }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        try ToneRules.validate(events[count-1],position:count-1)
        if ToneRules.expected[count-1].phase=="auto" { try await verifyAutomaticClock(count) }
    }

    /// Start only after the mixer has delivered non-silent samples. A stale
    /// snapshot, a stationary playhead or a different take cannot pass.
    private static func verifyAutomaticClock(_ count:Int) async throws {
        guard let game=owner else { throw ToneRules.Failure("clock-owner") }
        let cue=ToneRules.expected[count-1].cue, token=game.page, stop=now+0.55
        var first:Double?
        repeat {
            let p=await game.automaticProgress()
            guard game.page==token,game.line?.id==cue,game.spokenID==cue,game.soundingID==cue,
                  game.pace == .automatic else { throw ToneRules.Failure("clock-ticket-\(count)") }
            if let p,p.phase == .voice,let language=p.language,let elapsed=p.elapsed,
               let duration=p.duration,let fraction=p.fraction,let remaining=p.remaining,elapsed>0 {
                let reading=ToneRules.ClockReading(language:language.rawValue,muted:p.muted,
                    elapsed:elapsed,duration:duration,fraction:fraction,remaining:remaining,
                    page:p.textPage,pages:p.pageCount)
                if try ToneRules.clockAdvanced(reading,from:first,position:count-1) { return }
                if first==nil { first=elapsed }
            }
            try await Task.sleep(nanoseconds:20_000_000)
        } while now<stop
        throw ToneRules.Failure("clock-stalled-\(count)")
    }

    /// Only sample after a confirmed meter receipt. Every read crosses the
    /// mixer queue behind the real production settings update.
    private static func controls(_ game:Shelf, _ tag:String, cycle:UInt64, cue:String,
                                 gain:Double, rate:Double, cents:Double) async throws {
        let values=await game.signalReadback()
        try ToneRules.verifyControls(values,at:tag,gain:gain,rate:rate,cents:cents,music:0.5)
        guard game.signalGeneration==cycle,game.spokenID==cue else {
            throw ToneRules.Failure("controls-"+tag+"-restarted")
        }
        guard game.soundingID==(gain==0 ? nil : cue) else {
            throw ToneRules.Failure("controls-"+tag+"-indicator")
        }
    }

    private static func settingsOnDirect(_ game:Shelf) async throws {
        let cycle=game.signalGeneration
        game.bind(\.musicVolume).wrappedValue=0.5
        game.bind(\.volume).wrappedValue=0.8
        try await controls(game,"direct",cycle:cycle,cue:"a",gain:0.8,rate:1,cents:0)
        game.bind(\.volume).wrappedValue=0
        try await controls(game,"mute",cycle:cycle,cue:"a",gain:0,rate:1,cents:0)
        game.bind(\.volume).wrappedValue=0.8
        try await controls(game,"restore",cycle:cycle,cue:"a",gain:0.8,rate:1,cents:0)
    }

    private static func settingsOnNode(_ game:Shelf, role:String) async throws {
        let cycle=game.signalGeneration
        guard game.playback?.language == .ja, game.playback?.semitones==1 else {
            throw ToneRules.Failure("controls-ja-offset")
        }
        try await controls(game,"ja",cycle:cycle,cue:"a",gain:0.8,rate:1.25,cents:100)
        game.gainBinding(role).wrappedValue=0.5
        game.bind(\.femaleVolume).wrappedValue=0.8
        game.bind(\.[voiceChannel:1]).wrappedValue=0.75
        try await controls(game,"mix",cycle:cycle,cue:"a",gain:0.24,rate:1.25,cents:100)
        game.gainBinding(role).wrappedValue=0
        try await controls(game,"actor",cycle:cycle,cue:"a",gain:0,rate:1.25,cents:100)
        game.gainBinding(role).wrappedValue=0.5
        game.changeRate(1.5)
        try await controls(game,"rate",cycle:cycle,cue:"a",gain:0.24,rate:1.5,cents:100)
        game.changeRate(1.25)
        game.bind(\.[voiceChannel:1]).wrappedValue=0
        try await controls(game,"bus",cycle:cycle,cue:"a",gain:0,rate:1.25,cents:100)
        game.bind(\.[voiceChannel:1]).wrappedValue=1
        game.bind(\.femaleVolume).wrappedValue=1
        game.gainBinding(role).wrappedValue=1
        try await controls(game,"reset",cycle:cycle,cue:"a",gain:0.8,rate:1.25,cents:100)
    }

    private static func pairedTracks(_ game:Shelf) async throws {
        game.changeRate(1)
        let start=now
        game.advance(0)
        if game.dialogueHidden { game.toggleDialogue() }
        if game.pace != .automatic { game.toggleAutomatic() }
        try await receipt(10)
        try await receipt(11)
        let cut=now
        let token=game.page
        guard let cycle=game.voicePageCycle, let plan=VoicePagePlan([1,2,3]), game.line?.id=="e" else {
            throw ToneRules.Failure("pairs-setup")
        }
        game.trackTextPages(plan.lengths,for:token)
        let follow=Task { @MainActor in await game.followVoicePages(plan,token:token,cycle:cycle) }
        defer { follow.cancel() }
        for page in [1,2] {
            try await wait("pairs-page",seconds:5) { game.page != token || game.subpage>=page }
            guard game.page==token,game.subpage==page,game.soundingID=="e",
                  let p=await game.automaticProgress(), p.phase == .voice, p.language == .zh,
                  p.textPage==page+1, p.pageCount==3, let f=p.fraction,
                  f >= (page==1 ? 1.0/6:0.5)-0.01, f < (page==1 ? 0.5:1) else {
                throw ToneRules.Failure("pairs-caption")
            }
        }
        try await wait("pairs-choice",seconds:8) { game.engine?.awaitingChoice==true && game.pace == .manual }
        guard game.soundingID==nil,game.page != token,game.playbackNote==nil else {
            throw ToneRules.Failure("pairs-terminal")
        }
        try ToneRules.verifyPairs(short:cut-start,long:now-cut)
    }

    static func run() async throws -> String {
        let root=try sandbox()
        guard owner==nil, let paths=InterfaceDemo.simulatorPaths,
              root.standardizedFileURL.path==paths.packaged.deletingLastPathComponent().standardizedFileURL.path,
              !FileManager.default.fileExists(atPath:root.path) else { throw ToneRules.Failure("fresh-uuid") }
        try await Task.detached(priority:.userInitiated) { try offline() }.value
        let game=Shelf()
        let old=InterfaceDemo.speechObserver
        owner=game
        events=[]
        defer {
            game.stopPace()
            game.endSession(.exit)
            InterfaceDemo.speechObserver=old
            owner=nil
            events=[]
        }
        await game.launch()
        guard !game.isDemo, game.index?.story.projectID=="probe.tones.v1",
              game.prefs.voice == .zh, game.prefs.playbackRate==1, game.prefs.musicVolume>0,
              let first=game.index?.line("a"), let second=game.index?.line("b")
        else { throw ToneRules.Failure("load") }
        game.bind(\.autoWait).wrappedValue=500
        game.bind(\.typeDelay).wrappedValue=0
        game.start()
        try await wait("silent-start") { game.soundingID=="q" && game.playback != nil }
        let silenceStart=now
        try await wait("silent-end") { game.soundingID==nil }
        let silent=now-silenceStart
        guard game.line?.id=="q",game.spokenID=="q", events.isEmpty else {
            throw ToneRules.Failure("bed-counted-as-speech")
        }
        game.advance()
        try await receipt(1)
        guard game.playback?.usedPitchUnit==false, game.playback?.language == .ja,
              game.playback?.requested == .zh else { throw ToneRules.Failure("fallback") }
        try await settingsOnDirect(game)
        game.changeRate(1.25)
        try await receipt(2)
        let startPage=game.page
        let startCount=game.engine?.trail.count
        game.show(.history)
        game.pitchBinding(first.audioIdentity,language:.ja).wrappedValue=1
        game.replay(first)
        try await receipt(3)
        try await settingsOnNode(game,role:first.audioIdentity)
        game.pitchBinding(first.audioIdentity,language:.ja).wrappedValue=0
        game.replay(first)
        try await receipt(4)
        try await controls(game,"zero",cycle:game.signalGeneration,cue:"a",gain:0.8,rate:1.25,cents:0)
        game.closePanel()
        guard game.page==startPage,game.engine?.trail.count==startCount,game.panel==nil,
              game.soundingID==nil else { throw ToneRules.Failure("history-close") }
        // Reproduce hiding a long caption while its first subpage is
        // selected. The next automatic stop must still wait for its take.
        game.trackTextPages([1,1,1],for:startPage)
        game.toggleDialogue()
        guard game.dialogueHidden, game.pageCount==3, game.subpage==0 else {
            throw ToneRules.Failure("hidden-caption-setup")
        }
        let start=now
        game.toggleAutomatic()
        try await receipt(5)
        try await receipt(6)
        guard now-start >= 0.80*2.4/1.25 else { throw ToneRules.Failure("hidden-early-turn") }
        try await receipt(7)
        try await wait("choice") { game.engine?.awaitingChoice==true && game.pace == .manual }
        let elapsed=now-start
        let choicePage=game.page
        game.show(.history)
        game.changeRate(1.5)
        game.pitchBinding(second.audioIdentity,language:.zh).wrappedValue = -2
        game.replay(second)
        try await receipt(8)
        try await controls(game,"zh",cycle:game.signalGeneration,cue:"b",gain:0.8,rate:1.5,cents:-200)
        game.changeRate(2)
        game.replay(first)
        try await receipt(9)
        try await controls(game,"independent",cycle:game.signalGeneration,cue:"a",gain:0.8,rate:2,cents:0)
        game.stopAudition()
        game.closePanel()
        guard game.page==choicePage,game.engine?.awaitingChoice==true,game.soundingID==nil,
              game.spokenID==nil,game.panel==nil else { throw ToneRules.Failure("history-after-choice") }
        try await pairedTracks(game)
        try ToneRules.verifyTrace(events,silence:silent,automatic:elapsed)
        let log=events.enumerated().map { "#\($0.offset+1) \($0.element.meter)" }
        guard game.proofLog==(" "+log.joined(separator:" ")),game.historyValue==log.last else {
            throw ToneRules.Failure("meter-forwarding")
        }
        return ToneRules.success
    }
}
#endif

// Simulator-only. Link this file in the disposable test target with the app
// sources and CanvasGPU.metal. It neither opens a book nor writes to Photos.
#if targetEnvironment(simulator) || SYNTHETIC_RENDER_PREFLIGHT
import Foundation
#if targetEnvironment(simulator)
import UIKit
import ImageIO
import MetalKit
#if canImport(MetalFX)
import MetalFX
#endif
#endif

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

    // This part also runs on Windows against the production GRD decoder.
    static func verifyFixtures() throws -> Int {
        var samples=0
        for (tile,alt) in Tile.allCases.map({ ($0,false) }) + [(.field,true)] {
            let bytes=tile.bytes(alternate:alt)
            let source=PacGraphicSource(data:bytes)
            let slice=PacGraphicSlice(offset:0,length:source.length)
            let pixel=try source.decode(slice,order:.rgba,storage:.canvas,
                                        limits:PacGraphicLimits(chunkBytes:131))
            let d=tile.layout
            guard pixel.width==d.width,pixel.height==d.height,
                  pixel.descriptor.x==d.left,pixel.descriptor.y==d.top,
                  pixel.bytesPerRow==d.width*4 else { throw Mismatch("tile-bounds") }
            try pixel.bytes.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                for y in 0..<d.height {
                    for x in 0..<d.width {
                        let index=(y*d.width+x)*4
                        let value=Ink(Int(raw[index]),Int(raw[index+1]),Int(raw[index+2]),Int(raw[index+3]))
                        guard value==tile.sample(x,y,alternate:alt) else { throw Mismatch("tile-content") }
                        samples+=1
                    }
                }
            }
            let broken=PacGraphicSource(data:Data(bytes.dropLast()))
            do {
                _ = try broken.decode(PacGraphicSlice(offset:0,length:broken.length))
                throw Mismatch("short-plane-accepted")
            } catch PacGraphicError.lengthsDisagree {}
        }
        guard Scene.fit.pixel(0,31) == .clear,Scene.fit.pixel(0,117) == .clear,
              Scene.fit.pixel(0,32) == Ink(0,255,255),
              Scene.fit.pixel(w-1,116) == Ink(0,0,0),
              Scene.alpha.pixel(0,16) == Ink(0,128,128,128),
              Scene.alpha.pixel(3,16) == .clear,
              Scene.overlap.pixel(0,16) == Ink(127,128,128),
              Scene.overlap.pixel(45,54) != Scene.reverse.pixel(45,54),
              Scene.middle.pixel(45,54) == Ink(0,0,0),
              Scene.last.pixel(45,82) == Ink(128,0,128),
              Scene.overlap.pixel(w-2,h-1) != Scene.plain.pixel(w-2,h-1)
        else { throw Mismatch("oracle") }
        return samples
    }

    #if targetEnvironment(simulator) || SYNTHETIC_RENDER_PLANS
    private static var canvas: CanvasSpec { CanvasSpec(width:w,height:h) }
    private static func makePlan(_ scene:Scene) throws -> RenderPlan {
        let shifted=ArtLayer(path:Tile.glass.file,x:-19,y:11)
        let badge=ArtLayer(path:Tile.badge.file,x:33,y:45)
        let edge=ArtLayer(path:Tile.glass.file,x:229,y:122)
        let frame:FrameSpec
        switch scene {
        case .plain: frame=FrameSpec(background:Tile.field.file)
        case .fit: frame=FrameSpec(background:Tile.banner.file)
        case .alpha: frame=FrameSpec(base:nil,art:[shifted])
        case .reverse: frame=FrameSpec(base:Tile.field.file,art:[badge,shifted,edge])
        case .middle:
            frame=FrameSpec(base:Tile.field.file,art:[shifted]).overlay([badge,edge],shade:128)
        case .last:
            frame=FrameSpec(base:Tile.field.file,art:[shifted,badge,edge]).overlay([],shade:127)
        case .overlap,.swapped:
            let fixture = #"""
            {"id":"synthetic","zh":"CAPTION-MUST-NOT-BE-DRAWN","bg":"Art/field.grd",
             "layers":[{"path":"Art/glass.grd","x":-19,"y":11},
                       {"path":"Art/notPresent.grd","tests":[{"flag":13,"op":"==","value":0}]},
                       {"path":"Art/badge.grd","x":33,"y":45,"tests":[{"flag":13,"op":"==","value":1}]},
                       {"path":"Art/glass.grd","x":229,"y":122}]}
            """#
            let line=try JSONDecoder().decode(Dialogue.self,from:Data(fixture.utf8))
            frame=FrameSpec(line,flags:[13:1])
            guard frame.layers == [shifted,badge,edge] else { throw Mismatch("order-or-flag") }
        }
        return RenderPlan(frame,canvas:canvas)
    }
    static func verifyPlans() throws -> Int {
        for scene in Scene.allCases {
            let plan=try makePlan(scene)
            guard plan.canvas==canvas else { throw Mismatch("canvas") }
            guard plan.items.count==([Scene.plain,.fit,.alpha].contains(scene) ? 1 : 4)
            else { throw Mismatch("items") }
            let expected:Int?
            switch scene {
            case .middle: expected=2
            case .last: expected=4
            default: expected=nil
            }
            guard plan.shadeBefore==expected,plan.shadeOpacity==(scene == .middle ? 128:127)
            else { throw Mismatch("dimmer") }
            for item in plan.items {
                guard let tile=Tile.allCases.first(where:{$0.file==item.path}) else { throw Mismatch("source") }
                let d=tile.layout
                let rect=item.destination(CGSize(width:d.width,height:d.height),on:canvas)
                guard rect.width==CGFloat(d.width),rect.height==CGFloat(d.height),
                      rect.minX == CGFloat(item.layer?.x ?? 0),
                      rect.minY == (tile == .banner ? 32:CGFloat(item.layer?.y ?? 0))
                else { throw Mismatch("geometry") }
            }
        }
        return Scene.allCases.count
    }
    #endif

    #if targetEnvironment(simulator)
    private static func fixture(_ root:URL,alternate:Bool) throws -> MediaPaths {
        let fm=FileManager.default
        try fm.createDirectory(at:root.appendingPathComponent("Art",isDirectory:true),
                               withIntermediateDirectories:true)
        for tile in Tile.allCases {
            let data=tile.bytes(alternate:alternate)
            try data.write(to:root.appendingPathComponent(tile.file),options:.atomic)
            if tile == .glass {
                try Data(data.dropLast()).write(to:root.appendingPathComponent("Art/short.grd"),options:.atomic)
            }
        }
        return MediaPaths(documents:root,packaged:root,storage:root,catalog:StoryCatalog(),
                          folders:[root],usesFolder:false)
    }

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

    // No currentDrawable or display link is necessary. Read the production
    // quad pipeline into a shared BGRA texture after it finishes.
    private static func readback(_ picture:MetalPicture,_ size:CanvasSpec) throws -> [UInt8] {
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,
                                width:size.width,height:size.height,mipmapped:false)
        desc.usage = .renderTarget
        desc.storageMode = .shared
        guard let target=picture.pipeline.device.makeTexture(descriptor:desc)
        else { throw Mismatch("metal-target") }
        let pass=MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture=target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor=MTLClearColorMake(0,0,0,1)
        guard let command=picture.pipeline.submit(picture.planes,pass:pass)
        else { throw Mismatch("metal-submit") }
        command.waitUntilCompleted()
        guard command.status == .completed else { throw Mismatch("metal-command") }
        var out=[UInt8](repeating:0,count:size.width*size.height*4)
        out.withUnsafeMutableBytes { bytes in
            target.getBytes(bytes.baseAddress!,bytesPerRow:size.width*4,
                            from:MTLRegionMake2D(0,0,size.width,size.height),mipmapLevel:0)
        }
        return out
    }

    /// Sample two adjacent texels at quarter-pixel offsets through both real
    /// display pipelines. Compositing and PNG export do not receive this flag.
    private static func verifyDisplayFilters(on pipeline: MetalPipeline) throws {
        let input = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:2,height:1,mipmapped:false)
        input.storageMode = .shared
        input.usage = .shaderRead
        guard let stripe = pipeline.device.makeTexture(descriptor:input) else { throw Mismatch("display-filter") }
        let blackWhite: [UInt32] = [0xff000000, 0xffffffff]
        blackWhite.withUnsafeBytes {
            stripe.replace(region:MTLRegionMake2D(0,0,2,1),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:8)
        }
        let bounds = CGRect(x:0,y:0,width:4,height:1)
        let quad = MetalPlane(texture:stripe,target:bounds,canvas:bounds.size)
        for edr in [false,true] {
            let target = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat:edr ? .rgba16Float : .bgra8Unorm,width:4,height:1,mipmapped:false)
            target.usage = .renderTarget
            target.storageMode = .shared
            guard let result = pipeline.device.makeTexture(descriptor:target) else { throw Mismatch("display-filter") }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = result
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            for sharp in [false,true,false] {
                guard let command = pipeline.submit([quad],pass:pass,headroom:edr ? 1:nil,nearest:sharp)
                else { throw Mismatch("display-filter") }
                command.waitUntilCompleted()
                guard command.status == .completed else { throw Mismatch("display-filter") }
                let pixels: [Float]
                if edr {
                    var out = [Float16](repeating:0,count:16)
                    out.withUnsafeMutableBytes {
                        result.getBytes($0.baseAddress!,bytesPerRow:32,from:MTLRegionMake2D(0,0,4,1),mipmapLevel:0)
                    }
                    pixels = out.map { Float($0) }
                } else {
                    var out = [UInt8](repeating:0,count:16)
                    out.withUnsafeMutableBytes {
                        result.getBytes($0.baseAddress!,bytesPerRow:16,from:MTLRegionMake2D(0,0,4,1),mipmapLevel:0)
                    }
                    pixels = out.map { Float($0) / 255 }
                }
                let expected: [Float] = sharp ? [0,0,1,1] : (edr ? [0,0.0509,0.5225,1] : [0,0.25,0.75,1])
                for x in 0..<4 {
                    for c in 0..<4 {
                        let value: Float = c == 3 ? 1 : expected[x]
                        guard abs(pixels[4*x+c]-value) < 0.012 else { throw Mismatch("display-filter") }
                    }
                }
            }
        }
    }

    // The UIKit counter is a sibling of the plane. Do not represent a
    // detached view as proof of physical display, Apple HUD or actual FPS.
    @MainActor private static func hud(_ picture:MetalPicture, plan:RenderPlan, paths:MediaPaths,
                                        reference:[UInt8]) async throws {
        let suite="SyntheticCanvas."+UUID().uuidString
        guard let prefs=UserDefaults(suiteName:suite) else { throw Mismatch("suite") }
        defer { prefs.removePersistentDomain(forName:suite) }
        guard !ProcessInfo.processInfo.arguments.contains("-RendererFrameCounter")
        else { throw Mismatch("hud-argument-override") }
        prefs.set(false,forKey:"RendererFrameCounter")
        let disabled=RendererOptions(defaults:prefs)
        prefs.set(true,forKey:"RendererFrameCounter")
        let enabled=RendererOptions(defaults:prefs)
        guard enabled.counter && !disabled.counter else { throw Mismatch("hud-defaults-override") }
        let view=MetalStage.FieldView(frame:canvas.bounds,device:picture.pipeline.device)
        defer { view.shutdown() }
        view.isPaused=true
        view.autoResizeDrawable=false
        let page=UUID()
        let speech=VoiceWindow()
        // Reuse one field and page so a stale label or ignored preference
        // cannot be concealed by replacing the view between assertions.
        let steps=[(true,true,true),(true,true,false),(true,true,true),
                   (false,true,true),(true,true,true),(true,false,true),(true,true,true)]
        var counter:UILabel?
        for (index,step) in steps.enumerated() {
            let (requested,active,diagnostics)=step
            let options=requested ? enabled:disabled
            let shown=requested && active && diagnostics
            let settings=MetalStage(picture:picture,output:canvas,options:options,active:active,reading:true,
                                    constrained:false,diagnostics:diagnostics,page:page,subpage:0,
                                    speechWindow:speech,failed:{})
            view.configure(settings)
            let labels=view.subviews.compactMap { $0 as? UILabel }
            guard labels.count==1, let label=labels.first else { throw Mismatch("hud-count-\(index)-\(labels.count)") }
            if let counter, counter !== label { throw Mismatch("hud-recreated-\(index)") }
            counter=label
            guard label.isHidden != shown else { throw Mismatch("hud-visibility-\(index)") }
            guard !label.isUserInteractionEnabled && !label.isAccessibilityElement else { throw Mismatch("hud-input-\(index)") }
            if shown && label.frame.isEmpty { throw Mismatch("hud-size-\(index)") }
            let data=try await Compositor.export.png(plan,media:paths)
            guard try components(read(data))==reference else { throw Mismatch("hud-in-export") }
        }
    }

    @MainActor private static func scaling(_ device:MTLDevice,source:Compositor,paths:MediaPaths,
                                            plan:RenderPlan,reference:[UInt8]) async throws -> (Int,String) {
        #if canImport(MetalFX)
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return (0,"unsupported-device") }
        let output=CanvasSpec(width:w*2,height:h*2)
        var checked=0
        var fallback=[String]()
        for mode in SpatialColor.allCases {
            guard case .metal(let result) = await source.display(plan,media:paths,useMetal:true,
                                                                scaleTo:output,colorMode:mode)
            else { throw Mismatch("scale-dispatch") }
            if let actual=result.fxSize {
                guard actual==output else { throw Mismatch("scale-dimensions") }
                let bytes=try readback(result,output)
                // Each sample is far away from a shape edge. Require stable
                // swatches, never claim pixel equality after spatial upscaling.
                for (x,y) in [(109,23),(191,27),(108,123),(183,127)] {
                    let index=4*(y*2*output.width+x*2)
                    let actual=Ink(Int(bytes[index+2]),Int(bytes[index+1]),Int(bytes[index]),Int(bytes[index+3]))
                    guard actual.distance(Scene.overlap.pixel(x,y))<=10 else { throw Mismatch("scale-pixel") }
                }
                checked+=1
            } else {
                fallback.append(mode.rawValue)
            }
            let data=try await Compositor.export.png(plan,media:paths)
            guard try components(read(data))==reference else { throw Mismatch("scaled-export") }
        }
        return (checked,fallback.isEmpty ? "" : "fallback-"+fallback.joined(separator:"+"))
        #else
        return (0,"framework-unavailable")
        #endif
    }

    /// A native 74 x 68 foreground in a 37 x 34 scene rectangle must survive
    /// as 74 x 68 pixels. A denser but off-canvas layer cannot enlarge the file.
    @MainActor private static func checkMixedDensities(_ paths:MediaPaths) async throws {
        let badge=ArtLayer(path:Tile.badge.file,x:10,y:10,width:37,height:34)
        let hidden=ArtLayer(path:Tile.glass.file,x:300,y:5,width:1,height:1)
        let grid=CanvasSpec(width:w*2,height:h*2)
        let plan=RenderPlan(FrameSpec(base:Tile.field.file,art:[badge,hidden]),canvas:canvas)
        let png=try await Compositor.export.png(plan,media:paths,freshCapture:true)
        guard ExportGrid.pngSize(png)==grid,
              let src=CGImageSourceCreateWithData(png as CFData,nil),
              let cg=CGImageSourceCreateImageAtIndex(src,0,nil),
              CGImageSourceGetStatusAtIndex(src,0) == .statusComplete else { throw Mismatch("density-header") }
        let bytes=try components(cg,expected:grid)
        func pixel(_ x:Int,_ y:Int)->Ink {
            let i=(y*grid.width+x)*4
            return Ink(Int(bytes[i]),Int(bytes[i+1]),Int(bytes[i+2]),Int(bytes[i+3]))
        }
        // Compare every foreground pixel, including the transparent border.
        let d=Tile.badge.layout
        for y in 0..<d.height {
            for x in 0..<d.width {
                let expected=Tile.badge.sample(x,y).over(Ink(255,0,0))
                guard pixel(x+20,y+20)==expected else { throw Mismatch("density-foreground") }
            }
        }
        // A nearest-neighbor fallback would have only pure red and green.
        let boundary=(w/2)*2
        let smooth=(boundary-2...boundary+1).contains { x in
            let p=pixel(x,14)
            return p.a==255 && p.r>0 && p.g>0
        }
        guard smooth, pixel(24,grid.height-20)==Ink(0,0,255),
              pixel(grid.width-20,grid.height-20)==Ink(255,255,255) else { throw Mismatch("density-fit") }
    }

    /// Keep the original fixture roots immutable. Exercise a same-name replacement
    /// in this test's own disposable folder, while the exporter still has the old tile.
    @MainActor private static func checkCaptureAndThumbnails(_ folder:URL) async throws {
        let paths=try fixture(folder,alternate:false)
        let plan=try makePlan(.overlap)
        let first=try await Compositor.export.png(plan,media:paths)
        try await checkMixedDensities(paths)
        let target=folder.appendingPathComponent(Tile.field.file)
        try Tile.field.bytes(alternate:true).write(to:target,options:.atomic)
        let second=try await Compositor.export.png(plan,media:paths,freshCapture:true)
        let a=try components(read(first))
        let b=try components(read(second))
        guard a != b else { throw Mismatch("fresh-reused") }
        _=try compare(a,scene:.overlap,metal:false)
        _=try compare(b,scene:.swapped,metal:false)

        let art=FrameSpec(base:Tile.field.file,art:[
            ArtLayer(path:Tile.glass.file,x:41.5,y:34.25,width:231,height:163)
        ]).overlay([ArtLayer(path:Tile.badge.file,x:109,y:127)],shade:119)
        let worker=Compositor(memoryMB:2)
        for (full,small) in [
            (CanvasSpec(width:640,height:360), CanvasSpec(width:320,height:180)),
            (CanvasSpec(width:360,height:640), CanvasSpec(width:101,height:180))
        ] {
            guard let source=await worker.frame(art,media:paths,canvas:full),
                  let direct=await worker.frame(art,media:paths,canvas:full,thumbnail:true)?.cgImage,
                  let native=await worker.frame(art,media:paths,canvas:full,thumbnail:true,nativeThumbnails:true)?.cgImage,
                  source.cgImage?.width==full.width, source.cgImage?.height==full.height,
                  direct.width==small.width, direct.height==small.height else { throw Mismatch("thumb-size") }
            let format=UIGraphicsImageRendererFormat()
            format.scale=1
            format.opaque=false
            format.preferredRange = .standard
            let expected=UIGraphicsImageRenderer(size:small.size,format:format).image { output in
                output.cgContext.interpolationQuality = .high
                source.draw(in:small.bounds)
            }
            guard let reference=expected.cgImage,
                  try components(reference,expected:small)==components(native,expected:small) else {
                throw Mismatch("thumb-native-pixels")
            }
        }
        try Data(Tile.field.bytes().dropLast()).write(to:target,options:.atomic)
        do {
            _=try await Compositor.export.png(plan,media:paths,freshCapture:true)
        } catch ArtworkError.render { return }
        throw Mismatch("fresh-broken-layer")
    }

    @MainActor static func run() async throws -> String {
        let checked=try verifyFixtures()
        let plans=try verifyPlans()
        let fm=FileManager.default
        let tmp=fm.temporaryDirectory.appendingPathComponent("SyntheticCanvas-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:tmp) }
        let a=try fixture(tmp.appendingPathComponent("A",isDirectory:true),alternate:false)
        let b=try fixture(tmp.appendingPathComponent("B",isDirectory:true),alternate:true)
        let screen=Compositor(memoryMB:2)
        var peak=0, GPUpeak=0
        var pngCount=0, gpuCount=0
        var reference=[UInt8]()
        var visible:MetalPicture?
        let hasMetal=MTLCreateSystemDefaultDevice() != nil
        for scene in Scene.allCases + [.overlap] {
            let paths=scene == .swapped ? b : a
            let plan=try makePlan(scene)
            let bytes=try await Compositor.export.png(plan,media:paths)
            let decoded=try components(read(bytes))
            let fresh=try await Compositor.export.png(plan,media:paths,freshCapture:true)
            guard try components(read(fresh))==decoded else { throw Mismatch("fresh-"+scene.rawValue) }
            peak=max(peak,try compare(decoded,scene:scene,metal:false))
            pngCount+=1
            guard case .raster(let image) = await screen.display(plan,media:paths,useMetal:false),
                  let cg=image.cgImage else { throw Mismatch("software-missing-"+scene.rawValue) }
            let software=try components(cg)
            if software != decoded {
                guard let i=decoded.indices.first(where:{ decoded[$0] != software[$0] }) else {
                    throw Mismatch("software-size")
                }
                let name=cg.colorSpace?.name.map { String(describing:$0) } ?? "absent"
                let point="\(i/4%w)x\(i/4/w)c\(i%4)"
                throw Mismatch("software-vs-png-\(scene.rawValue)-\(point)-got\(software[i])-png\(decoded[i])-\(name)")
            }
            if scene == .plain {
                try bytes.write(to:paths.packaged.appendingPathComponent("Art/clean.png"),options:.atomic)
                let one=RenderPlan(FrameSpec(background:"Art/clean.png"),canvas:canvas)
                guard try await Compositor.export.png(one,media:paths)==bytes,
                      try await Compositor.export.png(one,media:paths,freshCapture:true)==bytes else { throw Mismatch("passthrough") }
            }
            if scene == .overlap {
                if !reference.isEmpty, reference != decoded { throw Mismatch("root-restore") }
                reference=decoded
            }
            switch await screen.display(plan,media:paths,useMetal:true) {
            case .metal(let value):
                guard hasMetal,value.fxSize==nil else { throw Mismatch("unexpected-scale") }
                GPUpeak=max(GPUpeak,try compare(readback(value,canvas),scene:scene,metal:true))
                gpuCount+=1
                if scene == .overlap { visible=value }
            case .raster(let fallback):
                if hasMetal {
                    let library=MTLCreateSystemDefaultDevice()?.makeDefaultLibrary()
                    let quad=library?.makeFunction(name:"canvasQuad") != nil
                    let ink=library?.makeFunction(name:"canvasInk") != nil
                    throw Mismatch("silent-metal-fallback-\(scene.rawValue)-quad\(quad)-ink\(ink)")
                }
                guard let cg=fallback.cgImage,try components(cg)==decoded else {
                    throw Mismatch("no-metal-raster-"+scene.rawValue)
                }
            case .transitionColor,nil:throw Mismatch("render-missing")
            }
        }
        for defect in ["Art/notPresent.grd","Art/short.grd"] {
            let missing=FrameSpec(base:Tile.field.file,art:[ArtLayer(path:defect)])
            let plan=RenderPlan(missing,canvas:canvas)
            for hardware in [false,true] {
                if let _ = await screen.display(plan,media:a,useMetal:hardware) { throw Mismatch("partial-frame") }
            }
            do {
                _=try await Compositor.export.png(plan,media:a)
                throw Mismatch("partial-export")
            } catch ArtworkError.render {}
        }
        let plan=try makePlan(.overlap)
        guard !reference.isEmpty,plans==Scene.allCases.count,pngCount==plans+1,
              gpuCount==(hasMetal ? pngCount:0) else { throw Mismatch("coverage") }
        var passes=0, reason="no-metal-device"
        if let picture=visible {
            try verifyDisplayFilters(on:picture.pipeline)
            try await hud(picture,plan:plan,paths:a,reference:reference)
            (passes,reason)=try await scaling(picture.pipeline.device,source:screen,paths:a,
                                               plan:plan,reference:reference)
        }
        let final=try await Compositor.export.png(plan,media:a)
        guard try components(read(final))==reference else { throw Mismatch("post-failure") }
        await screen.flush()
        try await checkCaptureAndThumbnails(tmp.appendingPathComponent("Capture",isDirectory:true))
        var report:[String:Any]=[
            "freshCases":pngCount,"freshReplace":true,"freshCorruptRejected":true,"nativeThumbnails":2,
            "status":"pass","png":"pass","canvas":"257x149","grdPixels":checked,
            "pngCases":pngCount,"pngPixels":pngCount*pixels,"pngMaxError":peak,
            "pngIdentity":true,"invalidRejected":2,"rootRestore":true,
            "metal":hasMetal ? "pass":"skip","metalPixels":gpuCount*pixels,
            "filterSamples":visible == nil ? 0:96,
            "hud":visible == nil ? "skip":"pass",
            "metalFX":reason.isEmpty && passes>0 ? "pass":"skip",
            "scaledModes":passes,"reason":reason
        ]
        if gpuCount>0 { report["metalMaxError"]=GPUpeak }
        let data=try JSONSerialization.data(withJSONObject:report,options:.sortedKeys)
        return String(decoding:data,as:UTF8.self)
    }
    #endif
}
#endif

// Only this temporary simulator target creates the two short, silent movies.
// Numeric checks can also run without Apple frameworks on the build host.
#if (DEBUG && targetEnvironment(simulator)) || FILM_NUMERIC_CHECK
import Foundation
#if DEBUG && targetEnvironment(simulator)
import UIKit
import CoreVideo
import ImageIO
@preconcurrency import AVFoundation
#endif

enum SyntheticFilmCheck {
    private struct Fault: LocalizedError, CustomStringConvertible {
        let description: String
        init(_ tag:String) { description = "film-" + tag }
        var errorDescription:String? { description }
    }

    private static let w=160, h=96
    private static let fps:Int32=4
    private static let count=24
    private static let masked:Set<Int>=[0,7,14,23]
    private static let success="film-v1 canvas=160x96 pts=24 plain=24 overlay=4 reject=2 clock=pass owner=pass roots=pass"
    private static var order:[Int] { (0..<count).map { ($0*7)%count } }

    /// Simulator H.264 backpressure can outlast a fixed number of wakeups.
    /// Limit both the longest stall and the whole input stream. A terminal
    /// writer state must fail immediately, even if the track still looks ready.
    private struct WriterWindow {
        enum Step: Equatable { case append, wait(UInt64), stopped, stalled, deadline }
        private let deadline: TimeInterval
        private var lastProgress: TimeInterval
        private var delay: UInt64 = 4_000_000

        init(_ now: TimeInterval) {
            deadline = now + 40
            lastProgress = now
        }

        mutating func step(writing:Bool, ready:Bool, at now:TimeInterval) -> Step {
            guard writing else { return .stopped }
            guard now < deadline else { return .deadline }
            if ready {
                lastProgress = now
                delay = 4_000_000
                return .append
            }
            guard now - lastProgress < 20 else { return .stalled }
            defer { delay = min(64_000_000, delay * 2) }
            return .wait(delay)
        }
    }

    // The four gray levels have 24 distinct permutations. At 4 frames per
    // second all timestamps are exact, and a stale or nearest keyframe fails.
    private static func levels(_ index:Int, alternate:Bool) -> [Int] {
        var available=[24,90,162,228]
        var rank=alternate ? count-1-index : index
        return [6,2,1,1].map { span in
            let digit=rank/span
            rank%=span
            return available.remove(at:digit)
        }
    }

    private static func paint(_ bytes:UnsafeMutableRawBufferPointer, rowBytes:Int,
                              index:Int, alternate:Bool) throws {
        guard (0..<count).contains(index),rowBytes>=w*4,
              bytes.count>=rowBytes*h else { throw Fault("pixel-buffer") }
        let inks=levels(index,alternate:alternate).map { UInt8($0) }
        for y in 0..<h {
            for x in 0..<w {
                let gray=inks[(y>=48 ? 2:0)+(x>=80 ? 1:0)]
                let k=y*rowBytes+4*x
                bytes[k]=gray
                bytes[k+1]=gray
                bytes[k+2]=gray
                bytes[k+3]=255
            }
        }
    }

    // H.264 is lossy. Check every source pixel against its own tile with
    // less than half the smallest code separation. PNG alpha stays exact.
    private static func verifyPlain(_ bytes:[UInt8], index:Int, alternate:Bool) throws {
        guard bytes.count==w*h*4 else { throw Fault("plain-size") }
        let shades=levels(index,alternate:alternate)
        for y in 0..<h {
            for x in 0..<w {
                let g=shades[2*(y/(h/2))+x/(w/2)]
                let k=4*(y*w+x)
                let r=Int(bytes[k]), green=Int(bytes[k+1]), b=Int(bytes[k+2])
                guard bytes[k+3]==255, max(abs(r-g),abs(green-g),abs(b-g))<=28,
                      max(r,green,b)-min(r,green,b)<=6 else {
                    throw Fault("frame-\(index)-\(x)x\(y)-want\(g)-got\(r),\(green),\(b),\(bytes[k+3])")
                }
            }
        }
    }

    // Compare a second export from the same timestamp. The effect bounds
    // below are an independent oracle in the original 160 x 96 coordinates.
    private static func verifyCover(_ covered:[UInt8], clean:[UInt8], index:Int) throws {
        guard covered.count==w*h*4,clean.count==covered.count else { throw Fault("cover-size") }
        var changed=0
        for y in 0..<h {
            for x in 0..<w {
                let panel=(36..<68).contains(y) && (64..<112).contains(x)
                let corner=y>=76 && x<24
                let offset=4*(y*w+x)
                if panel || corner { changed+=1 }
                guard covered[offset+3]==255 else { throw Fault("cover-opacity") }
                for channel in 0..<3 {
                    let k=offset+channel
                    let old=Int(clean[k]), actual=Int(covered[k])
                    let expected:Int
                    if panel && x<80 { expected=255 }
                    else if (panel && x<96) || (corner && x<8) { expected=(old*127+127)/255 }
                    else if panel || corner { expected=0 }
                    else { expected=old }
                    guard abs(actual-expected)<=2 else {
                        throw Fault("overlay-\(index)-\(x)x\(y)-want\(expected)-got\(actual)")
                    }
                }
            }
        }
        guard changed==2016 else { throw Fault("coverage") }
    }

    #if DEBUG && targetEnvironment(simulator)
    private static let key="Movie/tiles.mp4"
    private static let graphic="Art/mask.png"
    private static var canvas:CanvasSpec { CanvasSpec(width:w,height:h) }
    private static var plain:FrameSpec { FrameSpec(base:nil,art:[]) }
    private static var cover:FrameSpec {
        FrameSpec(base:nil,art:[ArtLayer(path:graphic,x:48,y:28),ArtLayer(path:graphic,x:-40,y:68)])
    }
    private static func tick(_ n:Int) -> CMTime { CMTime(value:Int64(n),timescale:fps) }

    private static func append(_ index:Int, alternate:Bool, pool:CVPixelBufferPool,
                               adaptor:AVAssetWriterInputPixelBufferAdaptor) throws {
        var entry:CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&entry)==kCVReturnSuccess,
              let pixel=entry,CVPixelBufferGetWidth(pixel)==w,CVPixelBufferGetHeight(pixel)==h,
              CVPixelBufferGetPixelFormatType(pixel)==kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixel,[])==kCVReturnSuccess else { throw Fault("buffer-lock") }
        do {
            defer { CVPixelBufferUnlockBaseAddress(pixel,[]) }
            guard let start=CVPixelBufferGetBaseAddress(pixel) else { throw Fault("buffer-address") }
            let stride=CVPixelBufferGetBytesPerRow(pixel)
            let dst=UnsafeMutableRawBufferPointer(start:start,count:stride*h)
            try paint(dst,rowBytes:stride,index:index,alternate:alternate)
        }
        guard adaptor.append(pixel,withPresentationTime:tick(index)) else { throw Fault("append-\(index)") }
    }

    private static func writeMovie(_ file:URL, alternate:Bool) async throws {
        let writer=try AVAssetWriter(outputURL:file,fileType:.mp4)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        let compression:[String:Any]=[
            AVVideoAverageBitRateKey:400_000,AVVideoMaxKeyFrameIntervalKey:6,
            AVVideoExpectedSourceFrameRateKey:Int(fps),AVVideoAllowFrameReorderingKey:false
        ]
        let output:[String:Any]=[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:w,
                                 AVVideoHeightKey:h,AVVideoCompressionPropertiesKey:compression]
        let track=AVAssetWriterInput(mediaType:.video,outputSettings:output)
        track.expectsMediaDataInRealTime=false
        let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:track,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:w,kCVPixelBufferHeightKey as String:h
        ])
        guard writer.canAdd(track) else { throw Fault("writer-input") }
        writer.add(track)
        guard writer.startWriting() else { throw Fault("writer-start") }
        writer.startSession(atSourceTime:.zero)
        guard let pool=adaptor.pixelBufferPool else { throw Fault("writer-pool") }
        let lane=alternate ? "b":"a"
        var capacity=WriterWindow(ProcessInfo.processInfo.systemUptime)
        var index=0
        while index<count {
            try Task.checkCancellation()
            let status=writer.status
            switch capacity.step(writing:status == .writing,ready:track.isReadyForMoreMediaData,
                                 at:ProcessInfo.processInfo.systemUptime) {
            case .append:
                try append(index,alternate:alternate,pool:pool,adaptor:adaptor)
                index+=1
            case .wait(let nanos):
                try await Task.sleep(nanoseconds:nanos)
            case .stopped:
                let code=writer.error.map { ($0 as NSError).code } ?? 0
                throw Fault("writer-\(lane)-state-\(index)-\(status.rawValue)-\(code)")
            case .stalled: throw Fault("writer-\(lane)-stalled-\(index)")
            case .deadline: throw Fault("writer-\(lane)-deadline-\(index)")
            }
        }
        writer.endSession(atSourceTime:tick(count))
        track.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw Fault("writer-finish") }
        let asset=AVURLAsset(url:file)
        let duration=try await asset.load(.duration)
        let video=try await asset.loadTracks(withMediaType:.video)
        let audio=try await asset.loadTracks(withMediaType:.audio)
        guard duration.isNumeric,CMTimeCompare(duration,tick(count))==0,video.count==1,audio.isEmpty
        else { throw Fault("track-layout") }
    }

    @MainActor private static func setup(_ root:URL, alternate:Bool) async throws -> MediaPaths {
        let fm=FileManager.default
        for name in ["Movie","Art"] {
            try fm.createDirectory(at:root.appendingPathComponent(name,isDirectory:true),
                                   withIntermediateDirectories:true)
        }
        try await writeMovie(root.appendingPathComponent(key),alternate:alternate)
        if !alternate {
            let format=UIGraphicsImageRendererFormat()
            format.scale=1
            format.opaque=false
            format.preferredRange = .standard
            let renderer=UIGraphicsImageRenderer(size:CGSize(width:64,height:40),format:format)
            let png=renderer.pngData { surface in
                let ctx=surface.cgContext
                ctx.clear(CGRect(x:0,y:0,width:64,height:40))
                ctx.setBlendMode(.copy)
                for (x,white,alpha) in [(16,255,255),(32,0,128),(48,0,255)] {
                    let g=CGFloat(white)/255
                    ctx.setFillColor(red:g,green:g,blue:g,alpha:CGFloat(alpha)/255)
                    ctx.fill(CGRect(x:CGFloat(x),y:8,width:16,height:32))
                }
            }
            try png.write(to:root.appendingPathComponent(graphic),options:.atomic)
        }
        return MediaPaths(documents:root,packaged:root,storage:root,catalog:StoryCatalog(),
                          folders:[root],usesFolder:false)
    }

    private static func pixels(_ moment:SceneFilmMoment, paths:MediaPaths, overlay:Bool,
                               fresh:Bool=false) async throws -> [UInt8] {
        let sample=FilmExportNote.Observation()
        let data:Data
        do {
            data=try await FilmExportNote.$live.withValue(sample) {
                try await Compositor.export.moviePNG(moment,foreground:overlay ? cover:plain,
                                                     media:paths,canvas:canvas,freshCapture:fresh)
            }
        } catch {
            throw sample.failure(error)
        }
        let info=CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard data.starts(with:[137,80,78,71,13,10,26,10]),
              let source=CGImageSourceCreateWithData(data as CFData,nil),
              CGImageSourceGetCount(source)==1,let image=CGImageSourceCreateImageAtIndex(source,0,nil),
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              image.width==w,image.height==h,let space=CGColorSpace(name:CGColorSpace.sRGB),
              let context=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                    space:space,bitmapInfo:info),let memory=context.data
        else { throw Fault("png-decode") }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image,in:canvas.bounds)
        return withExtendedLifetime(context) {
            Array(UnsafeBufferPointer(start:memory.assumingMemoryBound(to:UInt8.self),count:w*h*4))
        }
    }

    private static func reject(_ moment:SceneFilmMoment, paths:MediaPaths,
                               foreground:FrameSpec, size:CanvasSpec, test:String) async throws {
        do {
            _ = try await Compositor.export.moviePNG(moment,foreground:foreground,media:paths,canvas:size)
        } catch ArtworkError.render { return }
        throw Fault("accepted-"+test)
    }

    @MainActor private static func ready(_ clock:SceneFilmClock, paths:MediaPaths,
                                         expected:URL) async throws -> AVPlayerItem {
        for _ in 0..<600 {
            try Task.checkCancellation()
            if let item=clock.player.currentItem {
                guard item.status != .failed else { throw Fault("player-item") }
                if let now=clock.moment(for:key,media:paths) {
                    guard now.url==expected,now.time.isNumeric,now.time >= .zero,
                          item.status == .readyToPlay,clock.player.rate==0,clock.player.isMuted
                    else { throw Fault("player-initial") }
                    return item
                }
            }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        throw Fault("player-timeout")
    }

    @MainActor private static func seek(_ clock:SceneFilmClock, paths:MediaPaths,
                                        expected:URL, index:Int) async throws -> SceneFilmMoment {
        let time=tick(index)
        let complete:Bool=await withCheckedContinuation { continuation in
            clock.player.seek(to:time,toleranceBefore:.zero,toleranceAfter:.zero) { finished in
                continuation.resume(returning:finished)
            }
        }
        guard complete,let now=clock.moment(for:key,media:paths),now.url==expected,
              now.time.isNumeric,CMTimeCompare(now.time,time)==0 else { throw Fault("exact-seek") }
        return now
    }

    @MainActor private static func verifyClock(a:MediaPaths,b:MediaPaths) async throws {
        guard let fileA=a.film(key),let fileB=b.film(key),fileA != fileB else { throw Fault("roots") }
        let clock=SceneFilmClock()
        let one=UUID(), two=UUID()
        let surface=AVPlayerLayer(player:clock.player)
        surface.frame=canvas.bounds
        defer {
            surface.player=nil
            clock.close(owner:two)
            clock.close(owner:one)
        }
        guard clock.moment(for:key,media:a)==nil else { throw Fault("unbound") }
        clock.bind(key,media:a,owner:one,active:false)
        let first=try await ready(clock,paths:a,expected:fileA)
        let early=try await seek(clock,paths:a,expected:fileA,index:7)
        guard clock.moment(for:key,media:b)==nil,clock.moment(for:"Movie/wrong.mp4",media:a)==nil
        else { throw Fault("foreign-key") }
        // Same loop, new owner. An old onDisappear and an old active update
        // must not tear down, restart or advance the retained item.
        clock.bind(key,media:a,owner:two,active:false)
        clock.close(owner:one)
        clock.activity(true,owner:one)
        try await Task.sleep(nanoseconds:150_000_000)
        guard clock.player.currentItem === first,clock.player.rate==0,
              let hold=clock.moment(for:key,media:a),CMTimeCompare(hold.time,early.time)==0
        else { throw Fault("old-owner") }
        clock.activity(true,owner:two)
        var moved=false
        for _ in 0..<500 {
            if let moment=clock.moment(for:key,media:a),moment.time >= tick(8) {
                moved=true
                break
            }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        clock.activity(false,owner:two)
        guard moved else { throw Fault("player-not-moving") }
        try await Task.sleep(nanoseconds:80_000_000)
        guard let paused=clock.moment(for:key,media:a) else { throw Fault("lost-pause") }
        try await Task.sleep(nanoseconds:150_000_000)
        guard clock.player.rate==0,clock.player.timeControlStatus == .paused,
              let later=clock.moment(for:key,media:a),
              abs(later.time.seconds-paused.time.seconds)<0.002 else { throw Fault("pause-drift") }
        let pausedPixels=try await pixels(paused,paths:a,overlay:false)
        guard let ordinal=(0..<count).last(where:{ tick($0)<=paused.time }),
              paused.time<tick(count) else { throw Fault("pause-index") }
        try verifyPlain(pausedPixels,index:ordinal,alternate:false)
        // The captured tap must remain at its old time after playback changes.
        let archived=try await pixels(early,paths:a,overlay:false)
        try verifyPlain(archived,index:7,alternate:false)

        // The same relative key now points to a new movie with reversed ranks.
        clock.bind(key,media:b,owner:one,active:false)
        clock.close(owner:two)
        guard clock.moment(for:key,media:a)==nil else { throw Fault("stale-root") }
        let next=try await ready(clock,paths:b,expected:fileB)
        guard next !== first else { throw Fault("stale-item") }
        let late=try await seek(clock,paths:b,expected:fileB,index:7)
        let current=try await pixels(late,paths:b,overlay:false)
        try verifyPlain(current,index:7,alternate:true)
        guard archived != current,clock.moment(for:key,media:a)==nil else { throw Fault("same-root-image") }
        clock.close(owner:one)
        guard clock.player.currentItem==nil,clock.player.items().isEmpty,
              clock.moment(for:key,media:b)==nil else { throw Fault("clock-close") }
    }

    @MainActor static func run() async throws -> String {
        let fm=FileManager.default
        let root=fm.temporaryDirectory.appendingPathComponent("Film-"+UUID().uuidString,isDirectory:true)
        var phase="start"
        do {
            try fm.createDirectory(at:root,withIntermediateDirectories:false)
            defer { try? fm.removeItem(at:root) }
            phase="write-a"
            let a=try await setup(root.appendingPathComponent("A",isDirectory:true),alternate:false)
            guard let file=a.film(key) else { throw Fault("unresolved-film") }
            var checked=Set<Int>(), layers=Set<Int>()
            for n in order {
                try Task.checkCancellation()
                let moment=SceneFilmMoment(url:file,time:tick(n))
                phase="plain-\(n)"
                let plainBytes=try await pixels(moment,paths:a,overlay:false)
                try verifyPlain(plainBytes,index:n,alternate:false)
                checked.insert(n)
                if masked.contains(n) {
                    phase="mask-\(n)"
                    let layered=try await pixels(moment,paths:a,overlay:true)
                    try verifyCover(layered,clean:plainBytes,index:n)
                    phase="source-mask-"+String(n)
                    let fresh=try await pixels(moment,paths:a,overlay:true,fresh:true)
                    try verifyCover(fresh,clean:plainBytes,index:n)
                    let plainFresh=try await pixels(moment,paths:a,overlay:false,fresh:true)
                    try verifyPlain(plainFresh,index:n,alternate:false)
                    layers.insert(n)
                }
            }
            guard checked==Set(0..<count),layers==masked,layers.count==4 else { throw Fault("coverage") }
            let good=SceneFilmMoment(url:file,time:tick(7))
            phase="wrong-size"
            try await reject(good,paths:a,foreground:plain,size:CanvasSpec(width:w-2,height:h),test:phase)
            phase="missing-layer"
            let missing=FrameSpec(base:nil,art:[ArtLayer(path:graphic),ArtLayer(path:"Art/absent.png")])
            try await reject(good,paths:a,foreground:missing,size:canvas,test:phase)
            phase="write-b"
            let b=try await setup(root.appendingPathComponent("B",isDirectory:true),alternate:true)
            phase="clock"
            try await verifyClock(a:a,b:b)
            return success
        } catch let issue as Fault {
            throw issue
        } catch let issue as FilmExportNote.Failure {
            throw Fault("\(phase)-code\(issue.code)-\(issue.reason)")
        } catch {
            // Suppress paths from system errors, keep the exact failing operation.
            throw Fault("\(phase)-code\((error as NSError).code)")
        }
    }
    #endif
}
#endif

#if DEBUG && targetEnvironment(simulator)
// Attached only in the neutral signal projection. No paths or arbitrary
// descriptions are copied into the report. Each sampled PNG owns a scope.
enum FilmExportNote {
    final class Observation: @unchecked Sendable {
        private let lock=NSLock()
        private var label:String?
        func first(_ value:String) {
            lock.lock()
            defer { lock.unlock() }
            if label == nil { label=value }
        }
        func failure(_ error:Error) -> Failure {
            lock.lock()
            defer { lock.unlock() }
            let reason:String
            if let issue=error as? ArtworkError {
                switch issue {
                case .empty: reason="empty"
                case .denied: reason="denied"
                case .render: reason=label ?? "render"
                case .tooLarge: reason="budget"
                }
            } else if error is CancellationError { reason="cancel" }
            else {
                switch (error as NSError).domain {
                case "AVFoundationErrorDomain": reason="av"
                case NSCocoaErrorDomain: reason="file"
                case NSOSStatusErrorDomain: reason="os"
                default: reason="system"
                }
            }
            return Failure(code:(error as NSError).code,reason:reason)
        }
    }
    struct Failure:Error {
        let code:Int
        let reason:String
    }
    @TaskLocal static var live:Observation?
    static func render(_ tag:String) -> ArtworkError {
        live?.first(tag)
        return .render
    }
    static func rejected(_ tag:String) -> Bool {
        live?.first(tag)
        return false
    }
    private static func name(_ space:CGColorSpace) -> String {
        guard let raw=space.name else { return "unnamed" }
        if CFEqual(raw,CGColorSpace.sRGB) { return "srgb" }
        if CFEqual(raw,CGColorSpace.displayP3) { return "p3" }
        if CFEqual(raw,CGColorSpace.itur_709) { return "709" }
        return "other"
    }
    static func mix(_ a:CGColorSpace,_ b:CGColorSpace) -> ArtworkError {
        render("mix-"+name(a)+"-"+name(b))
    }
}

// The signal fixture has a 160 x 96 frame and two placements of the same
// sRGB overlay. Check all 16-bit components before and after PNG encoding.
enum NeutralFilmICC {
    private static let w=160, h=96
    static func fault(_ source:[UInt16],_ frame:[UInt16],_ saved:[UInt16],ramp:Bool) -> String? {
        guard source.count==w*h*4, frame.count==source.count, saved==frame else { return "png-readback" }
        var detailed=0, fine=0
        // Each channel must retain more than 256 distinct ramp values.
        // Stop growing the three sets as soon as that is established.
        var levels=Array(repeating:Set<UInt16>(),count:3)
        for y in 0..<h {
            for x in 0..<w {
                let k=(y*w+x)*4
                guard frame[k+3]==65535, source[k+3]==65535 else { return "bitmap" }
                let panel=(36..<68).contains(y) && (64..<112).contains(x)
                let corner=y>=76 && x<24
                for i in k..<(k+3) {
                    let old=Int(source[i]), new=Int(frame[i])
                    if panel && x<80 {
                        guard new>=65531 else { return "precision" }
                    } else if (panel && x<96) || (corner && x<8) {
                        guard abs(new-(old*127+127)/255)<=1 else { return "precision" }
                    } else if panel || corner {
                        guard new==0 else { return "precision" }
                    } else {
                        guard new==old else { return "precision" }
                        if ramp && levels[i-k].count<257 { levels[i-k].insert(frame[i]) }
                        if new%257 != 0 { detailed+=1 }
                        // In [0.5,1] the spacing of binary16 values is 1/2048.
                        // Require the synthetic ramp to retain values between
                        // those levels, even if the reference was rounded too.
                        if ramp && new>=32768 {
                            let index=(new*2048+32767)/65535
                            let quantized=(index*65535+1024)/2048
                            if abs(new-quantized)>3 { fine+=1 }
                        }
                    }
                }
            }
        }
        return ramp && (detailed < w*h || fine < w*h/16 || levels.contains { $0.count<=256 }) ? "precision":nil
    }

    #if DEBUG && targetEnvironment(simulator)
    static var active:Bool { FilmExportNote.live != nil }

    private static let info=CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
    private static func words(_ image:CGImage,_ p3:CGColorSpace) throws -> [UInt16] {
        guard image.width==w, image.height==h,
              let context=CGContext(data:nil,width:w,height:h,bitsPerComponent:16,bytesPerRow:w*8,
                                    space:p3,bitmapInfo:info),
              context.bitsPerComponent==16, let memory=context.data else { throw FilmExportNote.render("bitmap") }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        return withExtendedLifetime(context) {
            Array(UnsafeBufferPointer(start:memory.assumingMemoryBound(to:UInt16.self),count:w*h*4))
        }
    }

    // Use the actual unnamed movie profile on this synthetic opaque colour
    // ramp. The decoder's gray tiles alone do not exercise all three primaries.
    private static func gradient(_ space:CGColorSpace) throws -> CGImage {
        var values=[UInt16](repeating:65535,count:w*h*4)
        for i in 0..<(w*h) {
            values[4*i]=UInt16(truncatingIfNeeded:i*4093+79)
            values[4*i+1]=UInt16(truncatingIfNeeded:i*997+12347)
            values[4*i+2]=UInt16(truncatingIfNeeded:i*181+241)
        }
        let data=values.withUnsafeBytes { Data($0) }
        guard let provider=CGDataProvider(data:data as CFData),
              let image=CGImage(width:w,height:h,bitsPerComponent:16,bitsPerPixel:64,bytesPerRow:w*8,
                                space:space,bitmapInfo:CGBitmapInfo(rawValue:info),provider:provider,decode:nil,
                                shouldInterpolate:false,intent:.defaultIntent) else { throw FilmExportNote.render("bitmap") }
        return image
    }

    static func verify(_ movie:CGImage,_ image:CGImage,_ png:Data,
                       render:(CGImage) throws -> (CGImage,Data)) throws {
        guard let space=movie.colorSpace else { throw FilmExportNote.render("color-absent") }
        guard space.name==nil else { return }
        guard let icc=space.copyICCData(),let reopened=CGColorSpace(iccData:icc),
              reopened.model == .rgb, !reopened.isWideGamutRGB,
              !CGColorSpaceUsesExtendedRange(reopened), !CGColorSpaceUsesITUR_2100TF(reopened),
              let p3=CGColorSpace(name:CGColorSpace.displayP3) else { throw FilmExportNote.render("color-invalid") }
        func check(_ base:CGImage,_ frame:CGImage,_ data:Data,_ ramp:Bool) throws {
            guard data.count>25, data[24]==16, frame.bitsPerComponent==16,
                  let source=CGImageSourceCreateWithData(data as CFData,nil),
                  let saved=CGImageSourceCreateImageAtIndex(source,0,nil), saved.bitsPerComponent==16,
                  CGImageSourceGetStatusAtIndex(source,0) == .statusComplete else { throw FilmExportNote.render("png-readback") }
            for sample in [frame,saved] {
                guard let tag=sample.colorSpace, CFEqual(tag,p3) || tag.name.map({ CFEqual($0,CGColorSpace.displayP3) })==true
                else { throw FilmExportNote.render("color-invalid") }
            }
            let baseline=try words(base,p3), actual=try words(frame,p3), readback=try words(saved,p3)
            if let error=fault(baseline,actual,readback,ramp:ramp) { throw FilmExportNote.render(error) }
        }
        try check(movie,image,png,false)
        let ramp=try gradient(reopened)
        let (frame,data)=try render(ramp)
        try check(ramp,frame,data,true)
    }
    #endif
}
#endif
