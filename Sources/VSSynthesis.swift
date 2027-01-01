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


    /// Lives only on this render's serial inference worker. Deliver the
    /// original causal sample order, without per-packet gain changes. The
    /// archive still uses the checked, whole-line loudness measurement.
    private final class LiveFrames {
        private let output:@Sendable ([Float]) -> Void
        private var first=[Float]()
        private var started=false
        private var total=0
        private(set) var invalid=false
        init(_ output:@escaping @Sendable ([Float]) -> Void) { self.output=output }

        func forward(_ samples:[Float]) {
            guard !invalid, !samples.isEmpty else { return }
            guard samples.count <= DialogueProsody.maxSamples-total else { invalid=true;return }
            // Keep immutable, in-range packets on their original storage.
            // Reject non-finite values and apply the original clamp to outliers.
            let safe:[Float]
            if samples.allSatisfy({ abs($0)<=1 }) {
                safe=samples
            } else {
                guard samples.allSatisfy({ $0.isFinite }) else { invalid=true;return }
                safe=samples.map { min(Float(1),max(-1,$0)) }
            }
            total += samples.count
            if started { output(safe);return }
            if first.isEmpty { first=safe } else { first.append(contentsOf:safe) }
            // Require two voiced windows before starting a player. Holding
            // a leading click or silence is never counted as first sound.
            guard VoiceTrial.firstSignal(first) != nil else { return }
            started=true
            output(first)
            first.removeAll()
        }
    }

    enum Issue: Error { case format, invalid, cancelled, rejected }
    // Only a verified, read-only bundle can reopen on a vector miss.
    typealias SpeakerLoader = @Sendable (_ cancelled: () -> Bool) throws -> MandarinSpeaker
    private var deferredSpeaker: SpeakerLoader?
    private var speaker: MandarinSpeaker?
    private let engine: QwenANEEngine
    private struct SpeakerKey: Equatable {
        let reference: String
        let revision = VoiceRenderProfile.speakerRevision
    }

    // One immutable 1024-float narrator vector on this serial worker. The key
    // includes the work and reference digest. Never reuse a character vector.
    private var narrator: (key:SpeakerKey, voice:QwenVoiceFiles, level:Double)?
    // Only the built-in narrator can leave this model, as a small value.
    // Never retain the encoder, generated audio, or a role's reference.
    var bundledNarrator: (vector:[Float], level:Double)? {
        get {
            guard let narrator, narrator.key == SpeakerKey(reference:EmbeddedSpeech.key),
                  narrator.voice.isSpeakerOnly else { return nil }
            return (narrator.voice.spkEmbedding, narrator.level)
        }
        set {
            guard narrator == nil, let item = newValue, item.level.isFinite, item.level > -47,
                  let voice = try? QwenVoiceFiles(speakerOnly:item.vector) else { return }
            narrator = (SpeakerKey(reference:EmbeddedSpeech.key), voice, item.level)
        }
    }

    // Separate, per-model LRU for verified named dialogue with no take.
    // Four vectors occupy 16 KiB. No waveform, transcript or KV is retained.
    private var roleVectors: [(key:SpeakerKey,voice:QwenVoiceFiles)] = []

    /// This can only guide the serial worker after checking the source hash.
    /// The renderer verifies the key again before using a cached vector.
    func hasRoleVoice(_ key:String) -> Bool {
        let current = SpeakerKey(reference:key)
        return roleVectors.contains { $0.key == current }
    }

    /// Call only on the private synthesis queue, with a verified model tree.
    init(root: URL, deferredSpeaker: SpeakerLoader? = nil, primeNarrator:[Float]? = nil,
         opening: @Sendable (Int) -> Void = { _ in },
         cancelled: () -> Bool = { false }) throws {
        guard !cancelled() else { throw Issue.cancelled }
        // Mutable packages cannot safely stream a second graph from disk.
        let phase=VoiceMemory.admission(resident:false,immutable:deferredSpeaker != nil)
        try VoiceMemory.check(phase,stage:.admission)
        self.deferredSpeaker = deferredSpeaker
        if deferredSpeaker == nil {
            speaker = try MandarinSpeaker(base: root)
        } else if let reference=primeNarrator {
            // Already on the sole graph loader. Never enqueue a nested open.
            // Retain only the verified embedding before opening the decoder.
            let level=try Self.sourceLevel(reference)
            let voice=try autoreleasepool {
                let encoder=try MandarinSpeaker(base:root)
                guard !cancelled() else { throw Issue.cancelled }
                try VoiceMemory.check(.running,stage:.reference)
                return try Self.encode(encoder,reference:reference,cancelled:cancelled)
            }
            narrator=(SpeakerKey(reference:EmbeddedSpeech.key),voice,level)
        }
        guard !cancelled() else { throw Issue.cancelled }
        try VoiceMemory.check(.loading,stage:.host)
        engine = try QwenANEEngine(modelsDirectory: root, opening:opening, cancelled:cancelled)
        guard !cancelled() else { throw Issue.cancelled }
        try VoiceMemory.check(.running,stage:.state)
        guard engine.speakerDimension == 1024 else { throw Issue.invalid }
        // Character lines have their own references. Keep the much larger
        // per-voice KV prefix cache disabled, including for the narrator.
        let profile = VoiceRenderProfile.active
        var options = engine.options
        options.prefixCache = false
        options.capPauses = profile.capPauses
        options.sampling = QwenSampling(temperature:profile.temperature, topK:profile.topK,
                                        repetition:profile.repetition, eosOnArgmax:profile.eosOnArgmax)
        engine.options = options
    }

    /// Release only graphs backed by this installation's immutable bundle.
    /// The speaker vector, decoder state and saved audio remain valid.
    func releaseOptionalGraphs() {
        guard deferredSpeaker != nil else { return }
        speaker=nil
        engine.clearVocoderGraphs()
        #if arch(arm64)
        (engine.talker as? ANETalkerEngine)?.releaseOptionalGraphs()
        #endif
    }

    private func encoder(cancelled: () -> Bool) throws -> MandarinSpeaker {
        if let speaker { return speaker }
        guard let load = deferredSpeaker else { throw Issue.invalid }
        guard !cancelled() else { throw Issue.cancelled }
        if let bytes=VoiceMemory.available,bytes < VoiceMemory.Phase.speaker.rawValue*VoiceMemory.mib {
            releaseOptionalGraphs()
        }
        let ready = try load(cancelled)
        guard !cancelled() else { throw Issue.cancelled }
        try VoiceMemory.check(.running,stage:.reference)
        speaker = ready
        return ready
    }

    private static func sourceLevel(_ reference:[Float]) throws -> Double {
        let level=QwenSilence.analyze(samples:reference,sampleRate:24_000).speechLevelDB
        guard level.isFinite,level > -47 else { throw Issue.rejected }
        return level
    }

    private static func encode(_ encoder:MandarinSpeaker,reference:[Float],
                               cancelled:()->Bool) throws -> QwenVoiceFiles {
        VoiceCompute.mark("Encode speaker")
        return try encoder.voice(mono24k:reference) {
            guard !cancelled() else { throw Issue.cancelled }
        }
    }

    static func mono24k(_ url: URL, protectReference:Bool=false) throws -> [Float] {
        let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        defer { input.close() }
        let source = input.processingFormat
        let frames = input.length
        guard (8_000...192_000).contains(source.sampleRate), (1...2).contains(source.channelCount),
              // Keep the old 15 s × 192 kHz × stereo source-buffer ceiling.
              frames > 0, frames <= 5_760_000 / Int64(source.channelCount),
              Double(frames) <= source.sampleRate * Double(MandarinSpeaker.referenceSeconds) else {
            throw Issue.format
        }
        if protectReference {
            // Source, resampler output where needed, and owned mono array.
            // Input bounds above cap the arithmetic before conversion to Int.
            let original=Int(frames)*Int(source.channelCount)
            let mono=Int(ceil(Double(frames)*24_000/source.sampleRate))
            let extra=source.sampleRate == 24_000 && source.channelCount == 1 ? 0 : mono+1024
            try VoiceMemory.check(.running,reserving:(original+extra+mono)*MemoryLayout<Float>.stride,
                                  stage:.reference)
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(frames)) else {
            throw Issue.format
        }
        try input.read(into:buffer,frameCount:AVAudioFrameCount(frames))
        guard buffer.frameLength > 0, abs(Int64(buffer.frameLength)-frames)<=1024 else { throw Issue.format }
        let output: AVAudioPCMBuffer
        if source.sampleRate == 24_000 && source.channelCount == 1 {
            output = buffer
        } else {
            // One packet of spare space for the resampler. Short lines no
            // longer reserve the maximum mono output.
            let expected = Int(ceil(Double(buffer.frameLength)*24_000/source.sampleRate))
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1),
                  let converter = AVAudioConverter(from: source, to: format),
                  let resampled = AVAudioPCMBuffer(pcmFormat:format, frameCapacity:AVAudioFrameCount(expected+1024)) else {
                throw Issue.format
            }
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            var sent = false
            var error: NSError?
            let status = converter.convert(to: resampled, error: &error) { _, status in
                if sent { status.pointee = .endOfStream; return nil }
                status.pointee = .haveData
                sent = true
                return buffer
            }
            if let error { throw error }
            guard status != .error, resampled.frameLength > 0,
                  abs(Int(resampled.frameLength)-expected)<=1024 else { throw Issue.format }
            output = resampled
        }
        return try withExtendedLifetime(output) {
            guard let mono = output.floatChannelData?[0] else { throw Issue.format }
            let samples = UnsafeBufferPointer(start:mono, count:Int(output.frameLength))
            guard MandarinSpeaker.referenceSamples.contains(samples.count),
                  samples.allSatisfy({ $0.isFinite && abs($0) <= 1.5 }),
                  samples.contains(where:{ abs($0) > 0.01 }) else { throw Issue.invalid }
            return Array(samples)
        }
    }

    /// Independent Japanese narration and cast dialogue can be entirely kana.
    /// Preserve the same-line Mandarin-only contour path.
    static func phrases(_ text:String, language:String, narrating:Bool) -> [String]? {
        if language == "zh" { return DialogueProsody.phrases(text,narrating:narrating) }
        guard language == "ja", narrating else { return nil }
        return NarrationPhrasing.japanese(text)
    }

    /// The timer includes non-cached reference encoding, generation and vocoding.
    /// A primed narrator is included in cold model open instead. It excludes
    /// downloads, model loading/compilation, disk I/O, decoding, and the audio sink.
    func render(reference: [Float]?, text: String, seed: UInt64, narratorKey: String? = nil,
                roleWithoutTake: Bool = false, roleVoiceKey:String? = nil, language:String = "zh",
                stream:(@Sendable ([Float]) -> Void)? = nil,
                firstCodec:(@Sendable () -> Void)? = nil,
                cancelled: () -> Bool) throws -> Result {
        guard !cancelled() else { throw Issue.cancelled }
        guard roleWithoutTake ? narratorKey == nil : roleVoiceKey == nil else { throw Issue.rejected }
        if let key = roleVoiceKey {
            guard key.utf8.count == 64,
                  key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { throw Issue.rejected }
        }
        guard reference != nil || roleVoiceKey != nil else { throw Issue.invalid }
        let narratorKey = narratorKey.map { SpeakerKey(reference:$0) }
        let roleVoiceKey = roleVoiceKey.map { SpeakerKey(reference:$0) }
        let independent = narratorKey != nil || roleWithoutTake
        // A matched take needs whole-sentence contour alignment first. Never
        // start an unaligned preview in place of that calibrated waveform.
        let live = independent ? stream.map { LiveFrames($0) } : nil
        guard let phrases = Self.phrases(text,language:language,narrating:independent) else { throw Issue.rejected }
        let started = DispatchTime.now().uptimeNanoseconds
        try VoiceMemory.check(.running,stage:.reference)
        let sourceDB:Double
        let voice: QwenVoiceFiles
        if let narratorKey, let narrator, narrator.key == narratorKey {
            voice = narrator.voice
            sourceDB = narrator.level
        } else if let roleVoiceKey, let index=roleVectors.firstIndex(where:{ $0.key==roleVoiceKey }) {
            let entry=roleVectors.remove(at:index)
            roleVectors.append(entry)
            voice=entry.voice
            sourceDB=0 // A different line's loudness is never transferred.
        } else {
            guard let reference else { throw Issue.invalid }
            sourceDB = try Self.sourceLevel(reference)
            voice = try autoreleasepool {
                defer {
                    // A healthy dialogue session can reuse the encoder. On a
                    // tight budget reclaim its graph before allocating audio.
                    if deferredSpeaker != nil,
                       narratorKey != nil || (VoiceMemory.available ?? Int.max) < 768*VoiceMemory.mib {
                        speaker=nil
                    }
                }
                return try Self.encode(encoder(cancelled:cancelled),reference:reference,cancelled:cancelled)
            }
            guard !cancelled() else { throw Issue.cancelled }
            if let narratorKey { narrator = (narratorKey,voice,sourceDB) }
            if let roleVoiceKey {
                if roleVectors.count >= 4 { roleVectors.removeFirst() }
                roleVectors.append((roleVoiceKey,voice))
            }
        }
        VoiceCompute.mark("Speaker vector ready")
        guard !cancelled() else { throw Issue.cancelled }
        var samples = [Float]()
        // The first completed phrase already carries its final level. Never
        // reuse it after joining another phrase or accepting a changed contour.
        var phraseLevel: Double?
        var probes = 0
        var lowMemory = false
        func shouldStop() -> Bool {
            guard !cancelled(), !lowMemory else { return true }
            probes &+= 1
            if probes % 8 == 0 {
                do { try VoiceMemory.check(.running,stage:.synthesis) }
                catch { lowMemory = true }
            }
            return lowMemory
        }
        for (i, part) in phrases.enumerated() {
            guard !cancelled() else { throw Issue.cancelled }
            // A different sentence gives no evidence of this line's timing.
            let duration = independent ? max(1.2,Double(part.count)/4.2) : Double(reference?.count ?? 0)/24000
            let cap = Int(ceil(max(duration*1.38,Double(part.count)/3.4)*12.5+14))
            // A long, unbroken sentence in either language can reach this path.
            // One codec frame is 1,920 samples. Never exceed the 25 s cache
            // limit, and never accept a render terminated by the cap below.
            let limit = part.count > 72 ? DialogueProsody.maxSamples/1_920 : 245
            let result: QwenRender
            do {
                if i > 0 { live?.forward([Float](repeating:0,count:2_400)) }
                result = try engine.render(text:part,voice:voice,seed:seed &+ UInt64(i),
                                           maxFrames:min(limit,max(60,cap)),
                                           chunkFrames:[8,12,10],
                                           language:language,cancelled:shouldStop,
                                           firstCodec:i == 0 ? firstCodec : nil,
                                           onAudio:live.map { bridge in { bridge.forward($0) } })
                if live?.invalid == true { throw Issue.rejected }
            } catch Issue.cancelled where lowMemory {
                // Prefill and the fallback predictor throw on cancellation.
                // Surface the same pressure event as a cancelled decoder frame.
                throw VoiceMemory.Issue.pressure
            }
            if lowMemory { throw VoiceMemory.Issue.pressure }
            VoiceCompute.mark("Voice stop " + result.stopReason.rawValue + " duration " + String(result.audioSeconds))
            guard result.stopReason != .cancelled, !cancelled() else { throw Issue.cancelled }
            // A translated line can naturally be much shorter or longer.
            // Validate the generated signal itself, never its runtime ratio.
            guard result.stopReason == .eos || result.stopReason == .trailingSilence,
                  result.sampleRate == 24_000, result.frames > 0, result.frames <= result.generatedFrames,
                  result.generatedFrames < result.frameCap,
                  result.silenceBefore.longestPause < 2, result.silence.speechLevelDB > -47,
                  result.samples.allSatisfy({ $0.isFinite }), result.samples.count >= 4_800
            else { throw Issue.rejected }
            let gap = i == 0 ? 0 : 2_400
            guard result.samples.count <= DialogueProsody.maxSamples-samples.count-gap else { throw Issue.rejected }
            if i == 0 {
                samples = result.samples
                phraseLevel = result.silence.speechLevelDB
            } else {
                phraseLevel = nil
                // Both lengths are known. Check before expanding the first phrase
                // and move it at most once, including the original 100 ms pause.
                samples.reserveCapacity(samples.count+gap+result.samples.count)
                samples.append(contentsOf:repeatElement(Float.zero,count:gap))
                samples.append(contentsOf:result.samples)
            }
        }
        try VoiceMemory.check(.running,stage:.audio)
        // Only a matched take lends its contour. A same-role reference from
        // another sentence must never supply pitch, loudness or duration.
        if !independent, let reference, let aligned = DialogueProsody.transfer(reference:reference,generated:samples,
                                                              cancelled:cancelled),
           let accepted = VoiceContour.review(reference:reference,original:samples,candidate:aligned,
                                              cancelled:cancelled) {
            samples = accepted.samples
            phraseLevel = nil
        }
        guard !cancelled() else { throw Issue.cancelled }
        let targetDB = phraseLevel ?? QwenSilence.analyze(samples:samples,sampleRate:24_000).speechLevelDB
        guard targetDB > -47 else { throw Issue.rejected }
        let delta = roleWithoutTake ? 0 : min(4.0,max(-4.0,sourceDB-targetDB))
        try Self.normalize(&samples,gain:Float(pow(10.0,delta/20.0)))
        let pcm=samples
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) * 0.000001
        return Result(pcm:pcm,milliseconds:elapsed,seconds:Double(pcm.count)/24_000)
    }

    static func wave(_ mono: [Float], gain: Float = 1) throws -> Data {
        var buffer=mono
        try normalize(&buffer,gain:gain)
        return packWave(buffer)
    }

    private static func normalize(_ mono:inout [Float], gain:Float) throws {
        guard mono.count <= DialogueProsody.maxSamples, gain > 0, gain.isFinite else { throw Issue.invalid }
        var peak=Float.zero
        for x in mono {
            guard x.isFinite else { throw Issue.invalid }
            peak=max(peak,abs(x))
        }
        guard peak > 0.001 else { throw Issue.invalid }
        let level=min(gain,0.94 / peak)
        for i in mono.indices { mono[i] *= level }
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
