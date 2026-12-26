import Foundation

/// One neutral sentence, deliberately different from the reference. No
/// character, private caption, save, imported clip, or original is consulted.
enum VoiceTrialFailure:Error,Equatable,Sendable {
    case disabled, unsupported, absent, reference, damaged, storage, memory, constrained
    case inference, invalid, encoding, muted, playback, cancelled, timeout

    var message:String {
        switch self {
        case .disabled: return "请先在系统设置中开启本地中文试配。"
        case .unsupported: return "本地生成需要 iOS 18 或更新系统。"
        case .absent: return "请先导入本地语音模型。"
        case .reference: return "应用内的试听参考音缺失或未通过核验。"
        case .damaged: return "语音模型未通过核验，请重新导入。"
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
    case playing(inference:Double,firstSound:Double?)
    case completed(inference:Double,firstSound:Double?)
    case cancelled, failed(VoiceTrialFailure)

    var running:Bool {
        switch self {
        case .queued,.checking,.generating,.preparing,.playing: return true
        default: return false
        }
    }

    var firstSoundMilliseconds:Double? {
        switch self {
        case .playing(_,let ms),.completed(_,let ms): return ms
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
        case .playing: return "正在播放本次生成的旁白"
        case .completed: return "本机生成试听已结束"
        case .cancelled: return VoiceTrialFailure.cancelled.message
        case .failed(let failure): return failure.message
        }
    }
}

struct VoiceTrialClip: Sendable {
    let url:URL
    let inferenceMilliseconds:Double
    let firstSignalSeconds:Double
    func remove() {
        guard url.lastPathComponent.hasPrefix("reader-trial-"), url.pathExtension=="m4a",
              url.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL
        else { return }
        try? FileManager.default.removeItem(at:url)
    }
}

enum VoiceTrial {
    static let referenceDigest = "2859556807d29d42ad341d1a2abcd4e525afa1235bba9048f04a6fe0d363516a"
    static var reference:URL? {
        Bundle.main.url(forResource:"VoiceTestReference",withExtension:"m4a")
            ?? Bundle.main.url(forResource:"VoiceTestReference",withExtension:"m4a",subdirectory:"Content")
    }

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
                       progress:(VoiceTrialState)->Void) throws -> VoiceTrialClip {
        guard !cancelled() else { throw VoiceTrialFailure.cancelled }
        progress(.generating)
        // A new render is mandatory on every button press. The only reused
        // state is the verified model and its fixed synthetic speaker vector.
        let trial = try model.render(reference:reference,text:VoiceTrialState.text,
                                     seed:UInt64.random(in:1...UInt64.max),
                                     narratorKey:"trial."+referenceDigest,cancelled:cancelled)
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
        return VoiceTrialClip(url:url,inferenceMilliseconds:trial.milliseconds,firstSignalSeconds:onset)
    }
}
