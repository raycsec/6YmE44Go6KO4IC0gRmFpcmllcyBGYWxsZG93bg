import Foundation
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
        let modified: Date
        let inode: UInt64

        init?(_ url:URL) {
            guard let stat = try? FileManager.default.attributesOfItem(atPath:url.path),
                  stat[.type] as? FileAttributeType == .typeRegular,
                  let bytes = stat[.size] as? NSNumber, (45...1_200_044).contains(bytes.intValue),
                  let changed = stat[.modificationDate] as? Date,
                  let index = stat[.systemFileNumber] as? NSNumber else { return nil }
            size = bytes.intValue
            modified = changed
            inode = index.uint64Value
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

    static func encode(_ samples:[Float], cancelled:()->Bool) throws -> Data {
        guard (1...600_000).contains(samples.count),
              samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else { throw VoiceCacheFailure.invalid }
        let manager = FileManager.default
        for rate in [128_000,96_000] {
            guard !cancelled() else { throw VoiceCacheFailure.cancelled }
            let url = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            defer { try? manager.removeItem(at:url) }
            do {
                try write(samples,bitRate:rate,to:url,cancelled:cancelled)
                guard let signature = VoiceCacheFiles.Signature(url) else { throw VoiceCacheFailure.invalid }
                try validate(url,frames:samples.count,cancelled:cancelled)
                guard !cancelled() else { throw VoiceCacheFailure.cancelled }
                let data = try Data(contentsOf:url)
                guard data.count == signature.size else { throw VoiceCacheFailure.invalid }
                return data
            } catch VoiceCacheFailure.cancelled {
                throw VoiceCacheFailure.cancelled
            } catch {
                if DialogueModelImport.reason(error) == .noSpace { throw DialogueModelInstaller.Failure.noSpace }
            }
        }
        throw VoiceCacheFailure.encoding
    }

    private static func write(_ samples:[Float],bitRate:Int,to url:URL,cancelled:()->Bool) throws {
        let settings:[String:Any] = [
            AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:24_000.0,
            AVNumberOfChannelsKey:1,AVEncoderBitRateKey:bitRate,
            AVEncoderAudioQualityKey:AVAudioQuality.max.rawValue
        ]
        let file = try AVAudioFile(forWriting:url,settings:settings,commonFormat:.pcmFormatFloat32,interleaved:false)
        defer { file.close() }
        guard let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(block)),
              let channel = buffer.floatChannelData?[0] else { throw VoiceCacheFailure.encoding }
        try samples.withUnsafeBufferPointer { source in
            guard let first = source.baseAddress else { throw VoiceCacheFailure.invalid }
            for offset in stride(from:0,to:source.count,by:block) {
                guard !cancelled() else { throw VoiceCacheFailure.cancelled }
                let count = min(block,source.count-offset)
                channel.update(from:first.advanced(by:offset),count:count)
                buffer.frameLength = AVAudioFrameCount(count)
                try file.write(from:buffer)
            }
        }
    }

    /// Validate the actual elementary stream and the complete decoded duration
    /// before publication. Permit encoder priming and the final partial packet.
    static func validate(_ url:URL,frames:Int? = nil,cancelled:()->Bool) throws {
        guard !cancelled() else { throw VoiceCacheFailure.cancelled }
        let file = try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        defer { file.close() }
        let format = file.fileFormat
        guard format.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC,
              format.sampleRate == 24_000, format.channelCount == 1, (1...603_072).contains(file.length),
              let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(block))
        else { throw VoiceCacheFailure.invalid }
        let expected = frames ?? Int(file.length)
        guard abs(Int(file.length)-expected) <= 3_072 else { throw VoiceCacheFailure.invalid }
        var count = 0
        var audible = false
        while true {
            guard !cancelled() else { throw VoiceCacheFailure.cancelled }
            buffer.frameLength = 0
            try file.read(into:buffer)
            guard buffer.frameLength > 0 else { break }
            count += Int(buffer.frameLength)
            guard count <= expected + 3_072, let channel = buffer.floatChannelData?[0] else {
                throw VoiceCacheFailure.invalid
            }
            let block = UnsafeBufferPointer(start:channel,count:Int(buffer.frameLength))
            guard block.allSatisfy({ $0.isFinite }) else { throw VoiceCacheFailure.invalid }
            if !audible { audible = block.contains { abs($0) > 0.001 } }
        }
        guard audible, abs(count-expected) <= 3_072 else { throw VoiceCacheFailure.invalid }
    }
}
#endif
