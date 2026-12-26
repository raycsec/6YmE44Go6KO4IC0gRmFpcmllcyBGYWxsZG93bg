#if canImport(CoreML) && canImport(Accelerate) && canImport(AVFoundation)
import Foundation
import AVFoundation
import CoreML

@available(iOS 18.0, macOS 15.0, *)
final class LocalMandarin {
    struct Result {
        // Keep the calibrated float output through the AAC encoder. The
        // detached diagnostic export is the only client needing a PCM16 WAV.
        let pcm: [Float]
        let milliseconds: Double
        let seconds: Double
        var wave: Data { LocalMandarin.packWave(pcm) }
    }

    enum Issue: Error { case format, invalid, cancelled, rejected }
    private let speaker: MandarinSpeaker
    private let engine: QwenANEEngine
    // One immutable 1024-float narrator vector on this serial worker. The key
    // includes the work and reference digest. Never reuse a character vector.
    private var narrator: (key:String, voice:QwenVoiceFiles)?

    /// Call only on the private synthesis queue, with a verified model tree.
    init(root: URL) throws {
        try VoiceMemory.check(.cold)
        speaker = try MandarinSpeaker(base: root)
        try VoiceMemory.check(.loading)
        engine = try QwenANEEngine(modelsDirectory: root)
        try VoiceMemory.check(.running)
        guard engine.speakerDimension == 1024 else { throw Issue.invalid }
        // Character lines have their own references. Keep the much larger
        // per-voice KV prefix cache disabled, including for the narrator.
        engine.options.prefixCache = false
        engine.options.sampling = QwenSampling(temperature: 0.75, topK: 42, repetition: 1.07)
    }

    static func mono24k(_ url: URL) throws -> [Float] {
        let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let source = input.processingFormat
        guard (8_000...192_000).contains(source.sampleRate), (1...2).contains(source.channelCount),
              input.length > 0, Double(input.length) <= source.sampleRate * 15,
              let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(input.length)) else {
            throw Issue.format
        }
        try input.read(into: buffer)
        guard buffer.frameLength > 0 else { throw Issue.format }
        let output: AVAudioPCMBuffer
        if source.sampleRate == 24_000 && source.channelCount == 1 {
            output = buffer
        } else {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1),
                  let converter = AVAudioConverter(from: source, to: format),
                  let resampled = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 361_024) else {
                throw Issue.format
            }
            converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            var sent = false
            var error: NSError?
            let status = converter.convert(to: resampled, error: &error) { _, status in
                if sent { status.pointee = .endOfStream; return nil }
                status.pointee = .haveData
                sent = true
                return buffer
            }
            if let error { throw error }
            guard status != .error, resampled.frameLength > 0 else { throw Issue.format }
            output = resampled
        }
        guard let mono = output.floatChannelData?[0] else { throw Issue.format }
        let samples = UnsafeBufferPointer(start:mono, count:Int(output.frameLength))
        guard (12_000...360_000).contains(samples.count),
              samples.allSatisfy({ $0.isFinite && abs($0) <= 1.5 }),
              samples.contains(where:{ abs($0) > 0.01 }) else { throw Issue.invalid }
        return Array(samples)
    }

    /// The timer includes reference encoding, generation and vocoding. It excludes
    /// downloads, model loading/compilation, disk I/O, decoding, and the audio sink.
    func render(reference: [Float], text: String, seed: UInt64, narratorKey: String? = nil,
                cancelled: () -> Bool) throws -> Result {
        guard !cancelled() else { throw Issue.cancelled }
        let narrating = narratorKey != nil
        guard let phrases = DialogueProsody.phrases(text,narrating:narrating) else { throw Issue.rejected }
        let started = DispatchTime.now().uptimeNanoseconds
        try VoiceMemory.check(.running)
        let sourceDB = QwenSilence.analyze(samples:reference,sampleRate:24_000).speechLevelDB
        guard sourceDB.isFinite, sourceDB > -47 else { throw Issue.rejected }
        let voice: QwenVoiceFiles
        if let narratorKey, let narrator, narrator.key == narratorKey {
            voice = narrator.voice
        } else {
            VoiceCompute.mark("Encode speaker")
            voice = try speaker.voice(mono24k:reference)
            if let narratorKey { narrator = (narratorKey,voice) }
        }
        VoiceCompute.mark("Speaker vector ready")
        guard !cancelled() else { throw Issue.cancelled }
        var samples = [Float]()
        var probes = 0
        var lowMemory = false
        func shouldStop() -> Bool {
            guard !cancelled(), !lowMemory else { return true }
            probes &+= 1
            if probes % 8 == 0 {
                do { try VoiceMemory.check(.running) }
                catch { lowMemory = true }
            }
            return lowMemory
        }
        for (i, part) in phrases.enumerated() {
            guard !cancelled() else { throw Issue.cancelled }
            // An independent narrator's sample does not set the target timing.
            let duration = narrating ? max(1.2,Double(part.count)/4.2) : Double(reference.count)/24000
            let cap = Int(ceil(max(duration*1.38,Double(part.count)/3.4)*12.5+14))
            let result = try engine.render(text:part,voice:voice,seed:seed &+ UInt64(i),
                                           maxFrames:min(245,max(60,cap)),language:"zh",cancelled:shouldStop)
            if lowMemory { throw VoiceMemory.Issue.pressure }
            VoiceCompute.mark("Voice stop " + result.stopReason.rawValue + " duration " + String(result.audioSeconds))
            guard result.stopReason != .cancelled, !cancelled() else { throw Issue.cancelled }
            guard result.stopReason == .eos || result.stopReason == .trailingSilence,
                  result.sampleRate == 24_000, result.frames < result.frameCap,
                  result.silenceBefore.longestPause < 2, result.silence.speechLevelDB > -47,
                  result.samples.allSatisfy({ $0.isFinite }), result.audioSeconds > 0.75,
                  (0.45...1.65).contains(result.audioSeconds/duration) else { throw Issue.rejected }
            if i > 0 { samples.append(contentsOf:repeatElement(0,count:2400)) }
            guard samples.count+result.samples.count <= DialogueProsody.maxSamples else { throw Issue.rejected }
            if i == 0 { samples = result.samples } else { samples.append(contentsOf:result.samples) }
        }
        // The original speaker vector anchors timbre. Match only the slow
        // phrase envelope of each Japanese take, never the independent narrator.
        GraphProbe.live.dry = samples
        if !narrating, let aligned = DialogueProsody.transfer(reference:reference,generated:samples,
                                                              cancelled:cancelled) {
            samples = aligned.samples
        }
        guard !cancelled() else { throw Issue.cancelled }
        let targetDB = QwenSilence.analyze(samples:samples,sampleRate:24_000).speechLevelDB
        guard targetDB > -47 else { throw Issue.rejected }
        let delta = min(4.0,max(-4.0,sourceDB-targetDB))
        let pcm = try Self.normalized(samples,gain:Float(pow(10.0,delta/20.0)))
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) * 0.000001
        return Result(pcm:pcm,milliseconds:elapsed,seconds:Double(samples.count)/24_000)
    }

    static func wave(_ mono: [Float], gain: Float = 1) throws -> Data {
        packWave(try normalized(mono,gain:gain))
    }

    private static func normalized(_ mono:[Float], gain:Float) throws -> [Float] {
        let peak = mono.reduce(Float.zero) { max($0, abs($1)) }
        guard mono.count <= 600000, peak.isFinite, peak > 0.001, gain > 0, gain.isFinite,
              mono.allSatisfy({ $0.isFinite }) else { throw Issue.invalid }
        let level = min(gain, 0.94 / peak)
        return mono.map { $0 * level }
    }

    private static func packWave(_ mono:[Float]) -> Data {
        let count = UInt32(mono.count * 2)
        var out = Data(capacity: Int(count) + 44)
        func append<T: FixedWidthInteger>(_ value: T) {
            var bytes = value.littleEndian
            withUnsafeBytes(of: &bytes) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: "RIFF".utf8)
        append(count + 36)
        out.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(24000)); append(UInt32(48000)); append(UInt16(2)); append(UInt16(16))
        out.append(contentsOf: "data".utf8)
        append(count)
        let pcm = mono.map { Int16(($0 * 32767).rounded()).littleEndian }
        pcm.withUnsafeBytes { out.append(contentsOf: $0) }
        return out
    }
}
#endif
