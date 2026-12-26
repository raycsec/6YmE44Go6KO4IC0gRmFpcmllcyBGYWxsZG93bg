import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(os)
import os
#endif
#if canImport(AVFoundation)
import AVFoundation
import AudioToolbox
#endif

/// A model archive owned by the user in Documents is never cache data.
enum SpeechStorageKind: Hashable, Sendable { case renders, models, archives }

struct SpeechStorageReport: Sendable {
    var bytes: [SpeechStorageKind:Int64] = [:]
    var removed: [SpeechStorageKind:Int64] = [:]
    var failed: Set<SpeechStorageKind> = []
    var shared = false
    var busy = false
}

enum VoiceCacheFailure: Error { case cancelled, invalid, encoding }

#if canImport(CryptoKit)
enum VoiceCacheFiles {
    /// Same-process exclusion for the Files picker and Settings cleanup. The
    /// installer separately coordinates group publication across applications.
    private static let gate = NSLock()

    static func attempt<T>(_ body:() throws -> T) rethrows -> T? {
        guard gate.try() else { return nil }
        defer { gate.unlock() }
        return try body()
    }

    static func ownedAudio(_ name:String) -> Bool {
        guard name.utf8.count == 68, name.hasSuffix(".m4a") || name.hasSuffix(".wav") else { return false }
        return name.utf8.prefix(64).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    struct Signature: Equatable, Sendable {
        let size: Int
        let inode: UInt64
        #if canImport(Darwin)
        private let device:Int64
        private let mtime, mtimeNanos, ctime, ctimeNanos:Int
        #else
        private let modified: Date
        #endif

        init?(_ url:URL) {
            self.init(url,allowed:45...1_200_044)
        }

        /// Source audio may be lossless, stereo, or at a higher sample rate.
        /// Keep the original render limit intact for cache and migration paths.
        init?(reference url:URL) {
            self.init(url,allowed:1...8_388_608)
        }

        private init?(_ url:URL,allowed:ClosedRange<Int>) {
            guard url.isFileURL else { return nil }
            #if canImport(Darwin)
            // One metadata lookup on a warm playback path. In-place writes
            // can preserve mtime and size. They cannot preserve status time.
            var info=stat()
            guard url.withUnsafeFileSystemRepresentation({ path in
                guard let path else { return false }
                return lstat(path,&info)==0
            }), info.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG),
               let count=Int(exactly:info.st_size), allowed.contains(count) else { return nil }
            size=count
            inode=UInt64(info.st_ino)
            device=Int64(info.st_dev)
            mtime=Int(info.st_mtimespec.tv_sec)
            mtimeNanos=Int(info.st_mtimespec.tv_nsec)
            ctime=Int(info.st_ctimespec.tv_sec)
            ctimeNanos=Int(info.st_ctimespec.tv_nsec)
            #else
            guard let stat = try? FileManager.default.attributesOfItem(atPath:url.path),
                  stat[.type] as? FileAttributeType == .typeRegular,
                  let bytes = stat[.size] as? NSNumber, allowed.contains(bytes.intValue),
                  let changed = stat[.modificationDate] as? Date,
                  let index = stat[.systemFileNumber] as? NSNumber else { return nil }
            size = bytes.intValue
            modified = changed
            inode = index.uint64Value
            #endif
        }
    }

    /// Only this engine's historical 24 kHz mono PCM16 files qualify. Never
    /// interpret an arbitrary imported or already compressed file as a master.
    static func legacyPCM(_ url:URL) throws -> [Float] {
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount:1_200_045), bytes.count > 44,
              bytes.count <= 1_200_044, bytes.count.isMultiple(of:2),
              bytes.starts(with:"RIFF".utf8), bytes[8..<16].elementsEqual("WAVEfmt ".utf8),
              bytes[36..<40].elementsEqual("data".utf8) else { throw VoiceCacheFailure.invalid }
        return try bytes.withUnsafeBytes { (raw:UnsafeRawBufferPointer) -> [Float] in
            func word(_ offset:Int) -> Int {
                Int(UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:offset,as:UInt32.self)))
            }
            guard word(4) == raw.count-8, word(16) == 16, word(20) == 0x0001_0001,
                  word(24) == 24_000, word(28) == 48_000, word(32) == 0x0010_0002,
                  word(40) == raw.count-44 else { throw VoiceCacheFailure.invalid }
            let samples = stride(from:44,to:raw.count,by:2).map { i in
                Float(Int16(littleEndian:raw.loadUnaligned(fromByteOffset:i,as:Int16.self))) / 32_768
            }
            guard samples.contains(where:{ abs($0) > 0.001 }) else { throw VoiceCacheFailure.invalid }
            return samples
        }
    }

    /// Called only from SpeechWorkshop after any in-flight render has left the
    /// queue. No shared container or user Documents path is accepted here.
    static func storage(cache:URL, personal:URL?, shared:Bool,
                        clear:Set<SpeechStorageKind>) -> SpeechStorageReport {
        attempt { inspect(cache:cache,personal:personal,shared:shared,clear:clear) }
            ?? SpeechStorageReport(shared:shared,busy:true)
    }

    private static func inspect(cache:URL, personal:URL?, shared:Bool,
                                clear:Set<SpeechStorageKind>) -> SpeechStorageReport {
        let fm = FileManager.default
        let id = DialogueModelInstaller.id
        var result = SpeechStorageReport(shared:shared)
        let expected = Set(DialogueModelInstaller.entries.map(\.path))
        let modelKinds:Set<SpeechStorageKind> = [.models,.archives]
        func attributes(_ url:URL) throws -> (FileAttributeType,Int64) {
            let a = try fm.attributesOfItem(atPath:url.path)
            guard let type = a[.type] as? FileAttributeType,
                  let size = (a[.size] as? NSNumber)?.int64Value, size >= 0 else {
                throw DialogueModelInstaller.Failure.invalid
            }
            return (type,size)
        }
        func directory(_ url:URL, _ kinds:Set<SpeechStorageKind>) -> Bool {
            if SharedModelStore.isDirectory(url) { return true }
            if fm.fileExists(atPath:url.path) || (try? fm.destinationOfSymbolicLink(atPath:url.path)) != nil {
                result.failed.formUnion(kinds)
            }
            return false
        }
        func tree(_ url:URL, partial:Bool, prefix:String="") throws -> Int64 {
            guard try attributes(url).0 == .typeDirectory else { throw DialogueModelInstaller.Failure.invalid }
            var bytes:Int64 = 0
            for name in try fm.contentsOfDirectory(atPath:url.path) {
                let path = prefix + name
                let item = url.appendingPathComponent(name)
                let (type,size) = try attributes(item)
                if type == .typeDirectory, expected.contains(where:{ $0.hasPrefix(path+"/") }) {
                    bytes += try tree(item,partial:partial,prefix:path+"/")
                } else if type == .typeRegular, expected.contains(path) || (partial && path == ".import") {
                    bytes += size
                } else { throw DialogueModelInstaller.Failure.invalid }
            }
            return bytes
        }
        func account(_ item:URL, _ kind:SpeechStorageKind) {
            let size:Int64
            do {
                if kind == .renders {
                    let a = try attributes(item)
                    guard a.0 == .typeRegular else { throw DialogueModelInstaller.Failure.invalid }
                    size = a.1
                } else { size = try tree(item,partial:kind == .archives) }
            } catch { result.failed.insert(kind); return }
            if clear.contains(kind) {
                do {
                    try fm.removeItem(at:item)
                    result.removed[kind,default:0] += size
                    return
                } catch { result.failed.insert(kind) }
            }
            result.bytes[kind,default:0] += size
        }
        func contents(_ dir:URL, _ kinds:Set<SpeechStorageKind>) -> [String] {
            guard directory(dir,kinds) else { return [] }
            do { return try fm.contentsOfDirectory(atPath:dir.path) }
            catch { result.failed.formUnion(kinds); return [] }
        }
        if directory(cache,[.models,.archives,.renders]) {
            let clips = cache.appendingPathComponent("Spoken",isDirectory:true)
            for name in contents(clips,[.renders]) where ownedAudio(name) {
                account(clips.appendingPathComponent(name),.renders)
            }
            let weights = cache.appendingPathComponent("Weights",isDirectory:true)
            for name in contents(weights,modelKinds) {
                if name == id { account(weights.appendingPathComponent(name),.models) }
                if name == id+".importing" { account(weights.appendingPathComponent(name),.archives) }
            }
        }
        if let personal, directory(personal,modelKinds) {
            let root = personal.appendingPathComponent("ReaderVoiceWeights",isDirectory:true)
            if directory(root,modelKinds) {
                let revision = root.appendingPathComponent(id,isDirectory:true)
                for name in contents(revision,modelKinds) {
                    if name == ".incoming" {
                        account(revision.appendingPathComponent(name),.archives)
                    } else if name.hasPrefix("ready-"), let n = UInt64(name.dropFirst(6)), name == "ready-\(n)" {
                        account(revision.appendingPathComponent(name),.models)
                    }
                }
            }
        }
        return result
    }
}
#endif

#if canImport(AVFoundation) && canImport(CryptoKit) && !VOICE_CACHE_FIXTURE
/// Called on the synthesis queue, never on the mixer or main actor. A failed
/// high-rate encoder can only retry from the original floating-point samples.
@available(iOS 18.0, macOS 15.0, *)
enum VoiceCacheAAC {
    private static let block = 8_192
    private static let supported = [22_050,24_000,32_000,44_100,48_000]
    private static let speechRates = encoderRates(sampleRate:24_000)

    /// The LC frame budget is 6144 bits per 1024 samples, per channel. The
    /// platform codec may advertise a smaller set for the current format.
    static func preferredRates(sampleRate:Int, channels:Int = 1, applicable:[Int]) -> [Int] {
        guard supported.contains(sampleRate), channels==1 || channels==2 else { return [] }
        let ceiling = sampleRate * 6 * channels
        let rates = Set(applicable.filter { $0 > 0 && $0 <= ceiling }).sorted(by:>)
        if rates.isEmpty {
            // Query unavailable. Try the format limit, then known AAC tiers.
            let presets = [256_000,224_000,192_000,160_000,144_000,128_000,96_000]
            return [ceiling] + presets.map { $0 * channels }.filter { $0 < ceiling }
        }
        // Accept a low ceiling only when the codec itself imposes it.
        let high = rates.filter { $0 >= 80_000 * channels }
        if high.isEmpty { return [rates[0]] }
        return Array(high.prefix(4))
    }

    static func encoderRates(sampleRate:Int, channels:Int = 1) -> [Int] {
        guard supported.contains(sampleRate), channels==1 || channels==2 else { return [] }
        #if canImport(AVFoundation)
        let settings:[String:Any] = [AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:Double(sampleRate),
                                      AVNumberOfChannelsKey:channels,AVEncoderAudioQualityKey:AVAudioQuality.max.rawValue]
        if let input = AVAudioFormat(standardFormatWithSampleRate:Double(sampleRate),channels:AVAudioChannelCount(channels)),
           let output = AVAudioFormat(settings:settings), let converter = AVAudioConverter(from:input,to:output) {
            return preferredRates(sampleRate:sampleRate,channels:channels,
                                  applicable:converter.applicableEncodeBitRates?.map(\.intValue) ?? [])
        }
        #endif
        return preferredRates(sampleRate:sampleRate,channels:channels,applicable:[])
    }

    struct Readback: Sendable {
        let frames: Int
        let audible: ClosedRange<Int>
    }

    struct Selection: Sendable {
        let sampleRate, highest, selected, attempts: Int
        let readback: Readback
    }

    private static func reportFallback(_ choice:Selection) {
        #if canImport(os)
        if choice.attempts > 1 {
            Logger().notice("AAC-LC \(choice.sampleRate) Hz, target \(choice.highest) -> \(choice.selected) bps after \(choice.attempts) attempts")
        }
        #endif
    }

    static func encode(_ samples:[Float], sampleRate:Int = 24_000,
                       report: (Selection)->Void = reportFallback, cancelled:()->Bool) throws -> Data {
        guard supported.contains(sampleRate), (1...(sampleRate*25)).contains(samples.count),
              samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else { throw VoiceCacheFailure.invalid }
        guard !cancelled() else { throw VoiceCacheFailure.cancelled }
        let manager = FileManager.default
        let rates = sampleRate == 24_000 ? speechRates : encoderRates(sampleRate:sampleRate)
        for (attempt,rate) in rates.enumerated() {
            guard !cancelled() else { throw VoiceCacheFailure.cancelled }
            let url = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            defer { try? manager.removeItem(at:url) }
            do {
                GraphProbe.live.attemptedRates.append(rate)
                GraphProbe.live.phase=1
                try write(samples,sampleRate:sampleRate,bitRate:rate,to:url,cancelled:cancelled)
                GraphProbe.live.phase=2
                guard let signature = VoiceCacheFiles.Signature(url) else { throw VoiceCacheFailure.invalid }
                GraphProbe.live.phase=3
                let readback = try validate(url,frames:samples.count,sampleRate:sampleRate,cancelled:cancelled)
                guard !cancelled() else { throw VoiceCacheFailure.cancelled }
                GraphProbe.live.phase=4
                let data = try Data(contentsOf:url)
                guard data.count == signature.size else { throw VoiceCacheFailure.invalid }
                report(Selection(sampleRate:sampleRate,highest:rates[0],selected:rate,
                                 attempts:attempt+1,readback:readback))
                return data
            } catch VoiceCacheFailure.cancelled {
                throw VoiceCacheFailure.cancelled
            } catch {
                GraphProbe.live.diag("CODEC_FAILURE",[sampleRate,rate,GraphProbe.live.phase,(error as NSError).code])
                if DialogueModelImport.reason(error) == .noSpace { throw DialogueModelInstaller.Failure.noSpace }
            }
        }
        throw VoiceCacheFailure.encoding
    }

    private static func write(_ samples:[Float],sampleRate:Int,bitRate:Int,to url:URL,cancelled:()->Bool) throws {
        let settings:[String:Any] = [
            AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:Double(sampleRate),
            AVNumberOfChannelsKey:1,AVEncoderBitRateKey:bitRate,
            AVEncoderAudioQualityKey:AVAudioQuality.max.rawValue
        ]
        GraphProbe.live.phase=11
        let file = try AVAudioFile(forWriting:url,settings:settings,commonFormat:.pcmFormatFloat32,interleaved:false)
        defer { file.close() }
        GraphProbe.live.phase=12
        guard let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(block)),
              let channel = buffer.floatChannelData?[0] else { throw VoiceCacheFailure.encoding }
        try samples.withUnsafeBufferPointer { source in
            guard let first = source.baseAddress else { throw VoiceCacheFailure.invalid }
            for offset in stride(from:0,to:source.count,by:block) {
                guard !cancelled() else { throw VoiceCacheFailure.cancelled }
                let count = min(block,source.count-offset)
                channel.update(from:first.advanced(by:offset),count:count)
                buffer.frameLength = AVAudioFrameCount(count)
                GraphProbe.live.phase=13
                try file.write(from:buffer)
            }
        }
    }

    /// Validate the actual elementary stream and the complete decoded duration
    /// before publication. Permit encoder priming and the final partial packet.
    @discardableResult
    static func validate(_ url:URL,frames:Int? = nil,sampleRate:Int = 24_000,cancelled:()->Bool) throws -> Readback {
        guard !cancelled() else { throw VoiceCacheFailure.cancelled }
        guard supported.contains(sampleRate) else { throw VoiceCacheFailure.invalid }
        GraphProbe.live.phase=31
        let file = try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        defer { file.close() }
        let format = file.fileFormat
        let length = file.length
        GraphProbe.live.phase=32
        GraphProbe.live.diag("AUDIO_STATS",[Int(format.streamDescription.pointee.mFormatID),Int(format.sampleRate),Int(format.channelCount),Int(file.length),frames ?? -1])
        guard format.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC,
              format.sampleRate == Double(sampleRate), format.channelCount == 1,
              (1...Int64(sampleRate*25+3072)).contains(length),
              let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(block))
        else { throw VoiceCacheFailure.invalid }
        let expected = frames ?? Int(length)
        guard (1...(sampleRate*25+3072)).contains(expected),
              abs(Int(length)-expected) <= 3_072 else { throw VoiceCacheFailure.invalid }
        var count = 0
        var first:Int?
        var last:Int?
        // AVAudioFile can expose a partial trailing AAC packet. Never issue
        // a read beyond its valid frames, even to test for end of file.
        while count < Int(length) {
            guard !cancelled() else { throw VoiceCacheFailure.cancelled }
            let request = AVAudioFrameCount(min(block,Int(length)-count))
            GraphProbe.live.phase=33
            try file.read(into:buffer,frameCount:request)
            GraphProbe.live.phase=331
            if count==0 || request<8192 { GraphProbe.live.diag("AUDIO_BLOCK",[count,Int(request),Int(buffer.frameLength)]) }
            guard buffer.frameLength > 0, buffer.frameLength <= request else { throw VoiceCacheFailure.invalid }
            count += Int(buffer.frameLength)
            GraphProbe.live.phase=332
            guard count <= expected + 3_072, let channel = buffer.floatChannelData?[0] else {
                throw VoiceCacheFailure.invalid
            }
            let block = UnsafeBufferPointer(start:channel,count:Int(buffer.frameLength))
            GraphProbe.live.phase=333
            guard block.allSatisfy({ $0.isFinite }) else { throw VoiceCacheFailure.invalid }
            if first == nil, let index = block.firstIndex(where:{ abs($0)>0.001 }) {
                first = count - block.count + index
            }
            if let index = block.lastIndex(where:{ abs($0)>0.001 }) {
                last = count - block.count + index
            }
        }
        GraphProbe.live.phase=34
        GraphProbe.live.diag("AUDIO_READ",[count,first ?? -1,last ?? -1])
        guard let first, let last, first<=last, abs(count-expected) <= 3_072 else { throw VoiceCacheFailure.invalid }
        return Readback(frames:count,audible:first...last)
    }
}
#endif
