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

/// One decimal MB is 1,000,000 bytes. The item count remains a separate ceiling.
enum RenderFileBudget {
    static let minimum = 30_000_000
    static let maximum = 100_000_000

    static func limit(freeDisk: Int64?, freeMemory: Int?, constrained: Bool,
                      lowPower: Bool, pressure: Bool) -> Int {
        if pressure || constrained { return minimum }
        var result = lowPower ? 65_000_000 : maximum
        if let disk = freeDisk {
            if disk < 1_000_000_000 { return minimum }
            if disk < 2_000_000_000 { result = min(result, 50_000_000) }
            else if disk < 4_000_000_000 { result = min(result, 75_000_000) }
        }
        if let memory = freeMemory {
            if memory < 192 * 1_024 * 1_024 { return minimum }
            if memory < 512 * 1_024 * 1_024 { result = min(result, 60_000_000) }
        }
        return result
    }
}

/// A render can be open in both the reading and the preview mixer. A ticket
/// holds just its URLs until the last transport has let go, even across pause
/// and route recovery. The very short critical sections never perform I/O.
final class VoiceRenderUse: @unchecked Sendable {
    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var readers: [URL:Int] = [:]
        var writers: Set<URL> = []
    }
    private static let registry = Registry()
    private var held: Set<URL> = []

    func acquire(_ url: URL) -> Bool {
        let state = Self.registry
        state.lock.lock()
        defer { state.lock.unlock() }
        guard !state.writers.contains(url) else { return false }
        if held.insert(url).inserted { state.readers[url, default:0] += 1 }
        return true
    }

    func holds(_ url: URL) -> Bool {
        let state = Self.registry
        state.lock.lock()
        defer { state.lock.unlock() }
        return held.contains(url)
    }

    deinit {
        let state = Self.registry
        state.lock.lock()
        defer { state.lock.unlock() }
        for url in held {
            if let n = state.readers[url], n > 1 { state.readers[url] = n - 1 }
            else { state.readers[url] = nil }
        }
    }

    static func beginWrite(_ url: URL) -> Bool {
        registry.lock.lock()
        defer { registry.lock.unlock() }
        return registry.readers[url] == nil && registry.writers.insert(url).inserted
    }

    static func endWrite(_ url: URL) {
        registry.lock.lock()
        registry.writers.remove(url)
        registry.lock.unlock()
    }
}

struct SpeechStorageReport: Sendable {
    var renderLimit = RenderFileBudget.maximum
    var bytes: [SpeechStorageKind:Int64] = [:]
    var removed: [SpeechStorageKind:Int64] = [:]
    // Count the same owned, regular files as the render LRU, including zero-byte slots.
    var renderFiles = 0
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

        /// The sealed model uses exact lengths from its executable manifest.
        init?(modelPart url:URL) {
            self.init(url,allowed:1...Int.max)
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
    // Do not let a title become a path or share another title's cache budget.
    static func spoken(in cache:URL, book:String?) -> URL {
        let folder=book.map { "Spoken-" + $0.utf8.map { String(format:"%02x",$0) }.joined() } ?? "Spoken"
        return cache.appendingPathComponent(folder,isDirectory:true)
    }

    static func storage(cache:URL, personal:URL?, shared:Bool,
                        clear:Set<SpeechStorageKind>, book:String? = nil) -> SpeechStorageReport {
        attempt { inspect(cache:cache,personal:personal,shared:shared,clear:clear,book:book) }
            ?? SpeechStorageReport(shared:shared,busy:true)
    }

    /// Caller owns the mutation reservation. Never recursively remove an
    /// unexpected directory or follow a replaced cache parent.
    static func removeRender(_ url:URL) throws {
        let directory = url.deletingLastPathComponent()
        guard ownedAudio(url.lastPathComponent), directory.lastPathComponent == "Spoken",
              SharedModelStore.isDirectory(directory.deletingLastPathComponent()),
              SharedModelStore.isDirectory(directory) else { throw VoiceCacheFailure.invalid }
        #if canImport(Darwin)
        let removed = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return Darwin.unlink(path) == 0 || errno == ENOENT
        }
        guard removed else { throw VoiceCacheFailure.encoding }
        #else
        let attrs = try FileManager.default.attributesOfItem(atPath:url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw VoiceCacheFailure.invalid }
        try FileManager.default.removeItem(at:url)
        #endif
    }

    private static func inspect(cache:URL, personal:URL?, shared:Bool,
                                clear:Set<SpeechStorageKind>, book:String?) -> SpeechStorageReport {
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
                if clear.isEmpty { try Task.checkCancellation() }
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
            if clear.isEmpty && Task.isCancelled { return }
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
                    // A cancellation post to the mixer can still be in flight.
                    // Keep any live or paused file in the measured remainder.
                    if kind == .renders {
                        guard VoiceRenderUse.beginWrite(item) else { throw VoiceCacheFailure.cancelled }
                        defer { VoiceRenderUse.endWrite(item) }
                        try removeRender(item)
                    } else {
                        try fm.removeItem(at:item)
                    }
                    result.removed[kind,default:0] += size
                    return
                } catch { result.failed.insert(kind) }
            }
            if kind == .renders { result.renderFiles += 1 }
            result.bytes[kind,default:0] += size
        }
        func contents(_ dir:URL, _ kinds:Set<SpeechStorageKind>) -> [String] {
            guard directory(dir,kinds) else { return [] }
            do { return try fm.contentsOfDirectory(atPath:dir.path) }
            catch { result.failed.formUnion(kinds); return [] }
        }
        if directory(cache,[.models,.archives,.renders]) {
            let clips = spoken(in:cache,book:book)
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
                try write(samples,sampleRate:sampleRate,bitRate:rate,to:url,cancelled:cancelled)
                guard let signature = VoiceCacheFiles.Signature(url) else { throw VoiceCacheFailure.invalid }
                guard !cancelled() else { throw VoiceCacheFailure.cancelled }
                let original = try Data(contentsOf:url)
                guard original.count == signature.size else { throw VoiceCacheFailure.invalid }
                let result = try checkedOutput(original,url:url,frames:samples.count,
                                               sampleRate:sampleRate,cancelled:cancelled)
                guard !cancelled() else { throw VoiceCacheFailure.cancelled }
                report(Selection(sampleRate:sampleRate,highest:rates[0],selected:rate,
                                 attempts:attempt+1,readback:result.1))
                return result.0
            } catch VoiceCacheFailure.cancelled {
                throw VoiceCacheFailure.cancelled
            } catch {
                if DialogueModelImport.reason(error) == .noSpace { throw DialogueModelInstaller.Failure.noSpace }
            }
        }
        throw VoiceCacheFailure.encoding
    }

    private static func checkedOutput(_ original:Data, url:URL, frames:Int, sampleRate:Int,
                                      cancelled:()->Bool) throws -> (Data, Readback) {
        if sampleRate == 24_000, let compact=VoiceCacheLayout.compact(original) {
            guard !cancelled() else { throw VoiceCacheFailure.cancelled }
            let file=url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".m4a")
            do {
                try compact.write(to:file,options:.withoutOverwriting)
                defer { try? FileManager.default.removeItem(at:file) }
                return (compact,try validate(file,frames:frames,sampleRate:sampleRate,cancelled:cancelled))
            } catch VoiceCacheFailure.cancelled {
                throw VoiceCacheFailure.cancelled
            } catch {
                // Some OS versions may rely on their original alignment.
                // Preserve the first encode and its quality on any read failure.
            }
        }
        return (original,try validate(url,frames:frames,sampleRate:sampleRate,cancelled:cancelled))
    }

    private static func write(_ samples:[Float],sampleRate:Int,bitRate:Int,to url:URL,cancelled:()->Bool) throws {
        let settings:[String:Any] = [
            AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:Double(sampleRate),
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
    @discardableResult
    static func validate(_ url:URL,frames:Int? = nil,sampleRate:Int = 24_000,cancelled:()->Bool) throws -> Readback {
        guard !cancelled() else { throw VoiceCacheFailure.cancelled }
        guard supported.contains(sampleRate) else { throw VoiceCacheFailure.invalid }
        let file = try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        defer { file.close() }
        let format = file.fileFormat
        let length = file.length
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
            try file.read(into:buffer,frameCount:request)
            guard buffer.frameLength > 0, buffer.frameLength <= request else { throw VoiceCacheFailure.invalid }
            count += Int(buffer.frameLength)
            guard count <= expected + 3_072, let channel = buffer.floatChannelData?[0] else {
                throw VoiceCacheFailure.invalid
            }
            let block = UnsafeBufferPointer(start:channel,count:Int(buffer.frameLength))
            guard block.allSatisfy({ $0.isFinite }) else { throw VoiceCacheFailure.invalid }
            if first == nil, let index = block.firstIndex(where:{ abs($0)>0.001 }) {
                first = count - block.count + index
            }
            if let index = block.lastIndex(where:{ abs($0)>0.001 }) {
                last = count - block.count + index
            }
        }
        guard let first, let last, first<=last, abs(count-expected) <= 3_072 else { throw VoiceCacheFailure.invalid }
        return Readback(frames:count,audible:first...last)
    }
}

/// New, local AVAudioFile output only. The observed single-track M4A
/// reserves 32 KiB before its AAC. Keep a 4 KiB-aligned first packet
/// and all metadata. A different layout takes the original path.
private enum VoiceCacheLayout {
    static func compact(_ encoded:Data) -> Data? {
        let original=32_768, drop=28_672
        guard (original+1...1_200_044).contains(encoded.count) else { return nil }
        return encoded.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) -> Data? in
            // Only read inside boxes whose bounds were checked by the caller.
            func word(_ at:Int) -> Int {
                Int(UInt32(bigEndian:bytes.loadUnaligned(fromByteOffset:at,as:UInt32.self)))
            }
            func boxes(_ extent:Range<Int>, _ names:[String]) -> [Range<Int>]? {
                var start=extent.lowerBound
                var result=[Range<Int>]()
                for name in names {
                    guard extent.upperBound-start >= 8 else { return nil }
                    let length=word(start)
                    guard length >= 8, length <= extent.upperBound-start,
                          bytes[(start+4)..<(start+8)].elementsEqual(name.utf8) else { return nil }
                    result.append((start+8)..<(start+length))
                    start+=length
                }
                return start == extent.upperBound ? result : nil
            }
            guard let top=boxes(0..<bytes.count,["ftyp","moov","free","mdat"]),
                  top[0].count==20, word(top[0].lowerBound)==0x4d344120,
                  top[3].lowerBound==original, top[2].count>=drop,
                  bytes[top[2]].allSatisfy({ $0==0 }),
                  let movie=boxes(top[1],["mvhd","trak","udta"]),
                  let track=boxes(movie[1],["tkhd","mdia"]),
                  let media=boxes(track[1],["mdhd","hdlr","minf"]),
                  let info=boxes(media[2],["smhd","dinf","stbl"]),
                  let ref=boxes(info[1],["dref"])?.first, ref.count==20,
                  word(ref.lowerBound+4)==1, word(ref.lowerBound+8)==12,
                  word(ref.lowerBound+12)==0x75726C20, word(ref.lowerBound+16)==1,
                  let meta=boxes(movie[2],["meta"])?.first, meta.count>=4,
                  let user=boxes((meta.lowerBound+4)..<meta.upperBound,["hdlr","ilst"]),
                  let tag=boxes(user[1],["----"])?.first, boxes(tag,["mean","name","data"]) != nil,
                  let table=boxes(info[2],["stsd","stts","stsc","stsz","stco"]),
                  table[0].count==95, word(table[0].lowerBound+4)==1,
                  word(table[0].lowerBound+8)==87, word(table[0].lowerBound+12)==0x6d703461,
                  word(table[0].lowerBound+40)==24_000<<16,
                  table[1].count==16, word(table[1].lowerBound+12)==1_024,
                  table[2].count>=8, table[3].count>=12, table[4].count>=8 else { return nil }
            let map=table[2].lowerBound, sizes=table[3].lowerBound, positions=table[4].lowerBound
            let entries=word(map+4), packets=word(sizes+8), chunks=word(positions+4)
            guard word(map)==0, word(sizes)==0, word(sizes+4)==0, word(positions)==0,
                  (1...2).contains(entries), table[2].count==8+entries*12,
                  (1...600).contains(packets), table[3].count==12+packets*4,
                  word(table[1].lowerBound+8)==packets,
                  (1...packets).contains(chunks), table[4].count==8+chunks*4,
                  word(map+8)==1, entries==1 || (chunks>1 && word(map+20)==chunks) else { return nil }
            // Verify exact coverage. Reject hidden padding, duplicate or
            // overlapping chunks, and any reference outside the audio.
            var cursor=original, packet=0
            for chunk in 0..<chunks {
                let entry=map+8+((entries==2 && chunk==chunks-1) ? 12:0)
                let count=word(entry+4)
                guard cursor==word(positions+8+chunk*4), word(entry+8)==1,
                      count>0, count<=packets-packet else { return nil }
                for _ in 0..<count {
                    let size=word(sizes+12+packet*4)
                    guard size>0, size<=bytes.count-cursor else { return nil }
                    cursor+=size
                    packet+=1
                }
            }
            guard cursor==bytes.count, packet==packets else { return nil }
            let cut=top[2].upperBound
            var packed=Data(capacity:bytes.count-drop)
            packed.append(contentsOf:bytes[0..<(cut-drop)])
            packed.append(contentsOf:bytes[cut..<bytes.count])
            packed.withUnsafeMutableBytes { (output:UnsafeMutableRawBufferPointer) in
                func adjust(_ offset:Int) {
                    let value=UInt32(word(offset)-drop).bigEndian
                    output.storeBytes(of:value,toByteOffset:offset,as:UInt32.self)
                }
                adjust(top[2].lowerBound-8)
                for index in 0..<chunks { adjust(positions+8+index*4) }
            }
            return packed
        }
    }
}

#endif
