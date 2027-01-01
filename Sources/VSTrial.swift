import Foundation

/// One neutral sentence, deliberately different from the reference. No
/// character, private caption, save, imported clip, or original is consulted.
enum VoiceTrialFailure:Error,Equatable,Sendable {
    case disabled, unsupported, absent, reference, damaged, storage, memory, constrained
    case inference, invalid, encoding, muted, playback, cancelled, timeout

    var message:String {
        switch self {
        case .disabled: return EmbeddedSpeech.required
            ? "请先在系统设置中开启「本地中文语音」。" : "请先在系统设置中开启本地中文试配。"
        case .unsupported: return "本地生成需要 iOS 18 或更新系统。"
        case .absent: return EmbeddedSpeech.required ? "应用内的语音模型不完整，请检查安装文件。" : "请先导入本地语音模型。"
        case .reference: return "应用内的试听参考音缺失或未通过核验。"
        case .damaged: return EmbeddedSpeech.required ? "应用内的语音模型未通过核验，请检查安装文件。" : "语音模型未通过核验，请重新导入。"
        case .storage: return "空间不足，清理后可重试。"
        case .memory: return "设备可用内存不足，稍后重试。"
        case .constrained: return "当前设备过热或处于低电量模式，稍后重试。"
        case .inference: return "本地语音模型未能完成生成。"
        case .invalid: return "生成结果未通过语音检查，请重试。"
        case .encoding: return "生成结果未能完成编码或解码。"
        case .muted: return "配音音量为零，请先调高音量。"
        case .playback: return "未能播放生成的试听，请检查音频输出。"
        case .cancelled: return "已取消试听。"
        case .timeout: return "本次试听等待超时，请稍后重试。"
        }
    }
}

enum VoiceTrialState: Equatable, Sendable {
    static let text = "雨停了，远处的钟声又响了起来。"
    case idle, queued, checking, generating, preparing(inference:Double)
    case streaming(firstSound:Double?)
    case playing(inference:Double,firstSound:Double?)
    case completed(inference:Double,firstSound:Double?)
    case cancelled, failed(VoiceTrialFailure)

    var running:Bool {
        switch self {
        case .queued,.checking,.generating,.preparing,.streaming,.playing: return true
        default: return false
        }
    }

    var firstSoundMilliseconds:Double? {
        switch self {
        case .streaming(let ms),.playing(_,let ms),.completed(_,let ms): return ms
        default: return nil
        }
    }

    var inferenceMilliseconds:Double? {
        switch self {
        case .preparing(let ms),.playing(let ms,_),.completed(let ms,_): return ms
        default: return nil
        }
    }

    var message:String {
        switch self {
        case .idle: return "用本机模型生成一段新的普通话旁白。"
        case .queued: return "试听已排队"
        case .checking: return "正在核验并准备本地模型"
        case .generating: return "正在本机生成旁白"
        case .preparing: return "正在准备播放"
        case .streaming,.playing: return "正在播放本次生成的旁白"
        case .completed: return "本机生成试听已结束"
        case .cancelled: return VoiceTrialFailure.cancelled.message
        case .failed(let failure): return failure.message
        }
    }
}

/// One explicit settings trial. The worker may be finishing the AAC file
/// while the UI is already playing PCM. Keep those observations separate.
@MainActor final class TrialTrace {
    enum Stage:String { case request, recovery, queued, checking, generating, finalizing, delivered }
    let memory = VoiceMemory.Probe()
    // One origin for terminal status, first packet, player progress and sound.
    let requestedAt = ProcessInfo.processInfo.systemUptime
    private(set) var stage = Stage.request
    private var presented = "idle"
    private var end:VoiceTrialState?
    private var detail = ""

    func advance(_ value: Stage) { if end == nil { stage=value } }

    func observe(_ state: VoiceTrialState) {
        guard end == nil else { return }
        switch state {
        case .idle: presented="idle"
        case .queued: presented="queued"; stage = .queued
        case .checking: presented="checking"
        case .generating: presented="generating"
        case .preparing: presented="preparing"
        case .streaming: presented="streaming"
        case .playing: presented="playing"
        case .completed: memory.close(); end=state
        case .cancelled, .failed:
            memory.close()
            end=state
            let ms=(ProcessInfo.processInfo.systemUptime-requestedAt)*1000
            if ms.isFinite, ms>=0 {
                detail=" stage=\(stage.rawValue) display=\(presented) elapsedMS=\(ms)"
            }
        }
    }

    func fields(for state: VoiceTrialState) -> String { state==end ? detail : "" }
}

/// One completed render. The RTF denominator is the verified PCM before AAC
/// priming, independent of speaker volume, interruptions and playback rate.
/// Model acquisition excludes request queuing and reference-file decoding.
struct VoiceTrialTiming: Sendable, Equatable {
    let inferenceMilliseconds: Double
    let modelReused: Bool
    let modelOpenSeconds: Double
    let sampleCount: Int
    var readout: TrialReadout?
    var renderRTF: Double { inferenceMilliseconds * 24 / Double(sampleCount) }

    init?(inference:Double, samples:Int, reused:Bool, modelOpen:TimeInterval) {
        guard inference.isFinite, inference>0, inference<=90_000,
              modelOpen.isFinite, modelOpen>=0, modelOpen<=90,
              (1...600_000).contains(samples) else { return nil }
        inferenceMilliseconds = inference
        sampleCount = samples
        modelReused = reused
        modelOpenSeconds = modelOpen
    }
}

struct VoiceTrialClip: Sendable {
    let url:URL
    let inferenceMilliseconds:Double
    let firstSignalSeconds:Double
    var sampleCount:Int = 0
    var timing:VoiceTrialTiming?
    func remove() {
        guard url.lastPathComponent.hasPrefix("reader-trial-"), url.pathExtension=="m4a",
              url.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL
        else { return }
        try? FileManager.default.removeItem(at:url)
    }
}

enum VoiceTrial {
    static let referenceDigest = EmbeddedSpeech.digest
    static var reference:URL? { EmbeddedSpeech.reference }

    /// Locate two consecutive 10 ms windows above the noise floor in the
    /// *decoded* take. This timestamp is used with the actual player clock.
    /// An encoder's priming frames or a single click do not count as speech.
    static func firstSignal(_ samples:[Float]) -> Double? {
        let width = 240
        guard samples.count >= width*2, samples.allSatisfy({ $0.isFinite }) else { return nil }
        let peak = samples.reduce(Float.zero) { max($0,abs($1)) }
        let threshold = max(Float(0.002),peak*0.012)
        let limit = threshold * threshold * Float(width)
        var start:Int?
        for offset in stride(from:0,through:samples.count-width,by:width) {
            let block = samples[offset..<(offset+width)]
            guard block.reduce(Float.zero,{ $0+$1*$1 }) >= limit else { start=nil; continue }
            if let start { return Double(start)/24_000 }
            start = block.firstIndex(where:{ abs($0) >= threshold })
        }
        return nil
    }

    @available(iOS 18.0, macOS 15.0, *)
    static func render(model:LocalMandarin,reference:[Float],cancelled:()->Bool,
                       stream:(@Sendable ([Float]) -> Void)? = nil,
                       watch:TrialWatch? = nil,
                       progress:(VoiceTrialState)->Void) throws -> VoiceTrialClip {
        guard !cancelled() else { throw VoiceTrialFailure.cancelled }
        progress(.generating)
        // A new render is mandatory on every button press. The only reused
        // state is the verified model and its fixed synthetic speaker vector.
        watch?.mark(.render)
        let trial = try model.render(reference:reference,text:VoiceTrialState.text,
                                     seed:UInt64.random(in:1...UInt64.max),
                                     narratorKey:EmbeddedSpeech.key,stream:stream,
                                     firstCodec:{ watch?.mark(.codec) },cancelled:cancelled)
        guard !cancelled() else { throw VoiceTrialFailure.cancelled }
        guard trial.milliseconds.isFinite, trial.milliseconds>0 else { throw VoiceTrialFailure.invalid }
        progress(.preparing(inference:trial.milliseconds))
        let data = try VoiceCacheAAC.encode(trial.pcm,cancelled:cancelled)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "reader-trial-"+UUID().uuidString+".m4a")
        try data.write(to:url,options:.withoutOverwriting)
        var handedOff = false
        defer { if !handedOff { try? FileManager.default.removeItem(at:url) } }
        guard !cancelled() else { throw VoiceTrialFailure.cancelled }
        guard let decoded = try? LocalMandarin.mono24k(url), let onset = firstSignal(decoded) else {
            throw VoiceTrialFailure.encoding
        }
        guard !cancelled() else { throw VoiceTrialFailure.cancelled }
        handedOff = true
        return VoiceTrialClip(url:url,inferenceMilliseconds:trial.milliseconds,firstSignalSeconds:onset,
                              sampleCount:trial.pcm.count)
    }
}

// Trial only. Record scalar observations, never the audio, dialogue or device identity.
struct TrialReadout: Sendable, Equatable {
    let packetMS: Double?
    let cursorMS: Double?
    let waitingEvents: Int
    // New samples after the committed PCM queue drained. Distinct from
    // delayed wait notifications, device route changes and deliberate pauses.
    var refills: Int? = nil
    let before: String
    let after: String
    // Local, selectable details. Keep the versioned V04 clipboard format unchanged.
    var queueMS: Double? = nil
    var renderToCodecMS: Double? = nil
    var renderToPacketMS: Double? = nil

    static var environment: String {
        #if targetEnvironment(simulator)
        return "simulator"
        #elseif os(iOS) && !targetEnvironment(macCatalyst)
        return ProcessInfo.processInfo.isiOSAppOnMac ? "mac" : "iOS"
        #else
        return "host"
        #endif
    }
    static var power: String {
        #if os(iOS)
        let p=ProcessInfo.processInfo
        let state: String
        switch p.thermalState {
        case .nominal: state="nominal"
        case .fair: state="fair"
        case .serious: state="serious"
        case .critical: state="critical"
        @unknown default: state="unknown"
        }
        return state + (p.isLowPowerModeEnabled ? "+lowPower" : "")
        #else
        return "unknown"
        #endif
    }

    func line(_ timing:VoiceTrialTiming, first:Double?, stream:Bool, warm:Int, ratio:Double?) -> String {
        func value(_ x: Double?) -> String {
            guard let x, x.isFinite, x>=0 else { return "-" }
            return String(x)
        }
        var parts=["V04",Self.environment,stream ? "stream" : "AAC",
                   timing.modelReused ? "reused" : "loaded",
                   "openMS="+value(timing.modelOpenSeconds*1000),
                   "packetMS="+value(stream ? packetMS:nil), "cursorMS="+value(cursorMS),
                   "soundMS="+value(first), "renderMS="+value(timing.inferenceMilliseconds),
                   "pcm24k=\(timing.sampleCount)", "RTF="+value(timing.renderRTF),
                   "waitEvents="+(stream ? String(waitingEvents):"-"), "power="+before+"/"+after]
        if stream, timing.modelReused, warm>=2, let ratio, ratio.isFinite, ratio>0 {
            parts += ["warmN=\(warm)", "warmRTF="+value(ratio)]
        }
        return parts.joined(separator:" ")
    }
}

// One instance per submitted trial. Worker and mixer write on their own queues;
// the main actor freezes a value after the matching completion.
final class TrialWatch: @unchecked Sendable {
    private let lock=NSLock()
    private let start:TimeInterval
    private let before:String
    private var packet:Double?
    private var cursor:Double?
    private var waits=0
    private var refills:Int?
    private var submitted, entered, rendering, codec:Double?
    enum Mark { case enqueued, worker, render, codec }

    // Each edge runs at the source, never when the UI receives its status.
    // These are optional request-relative offsets, not playback events.
    func mark(_ step:Mark, at now:TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let ms=(now-start)*1000
        guard ms.isFinite, ms>=0 else { return }
        lock.lock()
        defer { lock.unlock() }
        switch step {
        case .enqueued:
            if submitted == nil { submitted=ms }
        case .worker:
            if entered == nil, let submitted, ms>=submitted { entered=ms }
        case .render:
            if rendering == nil, let entered, ms>=entered { rendering=ms }
        case .codec:
            if codec == nil, let rendering, ms>=rendering, packet == nil { codec=ms }
        }
    }

    func seal(refills:Int) {
        lock.lock()
        defer {lock.unlock()}
        if self.refills==nil, refills>=0 { self.refills=refills }
    }

    let memory: VoiceMemory.Probe
    init(start:TimeInterval, before:String = TrialReadout.power, memory: VoiceMemory.Probe = .init()) {
        self.memory=memory
        self.start=start
        self.before=before
    }
    func observe(packetReady:Bool, at now:TimeInterval) {
        let ms=(now-start)*1000
        guard ms.isFinite, ms>=0 else { return }
        lock.lock()
        defer { lock.unlock() }
        if packetReady {
            if packet==nil { packet=ms }
        } else if cursor==nil { cursor=ms }
    }
    func buffering() {
        lock.lock()
        waits+=1
        lock.unlock()
    }
    func snapshot(after:String = TrialReadout.power) -> TrialReadout {
        lock.lock()
        defer { lock.unlock() }
        var row=TrialReadout(packetMS:packet,cursorMS:cursor,waitingEvents:waits,refills:refills,before:before,after:after)
        if let submitted, let entered { row.queueMS=entered-submitted }
        if let rendering {
            if let codec { row.renderToCodecMS=codec-rendering }
            if let packet, packet>=rendering { row.renderToPacketMS=packet-rendering }
        }
        return row
    }
}
