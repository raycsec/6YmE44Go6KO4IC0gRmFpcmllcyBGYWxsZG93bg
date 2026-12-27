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

enum VoiceCacheFailure: Error { case cancelled, invalid, encoding }

enum VoiceCacheFiles {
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


}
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


import Foundation
#if canImport(AVFoundation)
import AVFoundation
import AudioToolbox
#endif

enum DialogueModelImport {
    enum Failure { case fail, noSpace }
    static func reason(_ error:Error) -> Failure {
        (error as? CocoaError)?.code == .fileWriteOutOfSpace ? .noSpace : .fail
    }
}
enum DialogueModelInstaller { enum Failure:Error { case noSpace } }

struct CodecChecks {
    static func main() throws {
        guard #available(iOS 18,macOS 15,*) else { return }
        let supported=[22_050,24_000,32_000,44_100,48_000]
        for hz in supported {
            for channels in [1,2] {
                let cases=[hz*7,128_000,-1,0,hz*6,hz*6,96_000].map { $0*channels }
                let expected=[hz*6,128_000,96_000].map { $0*channels }
                precondition(VoiceCacheAAC.preferredRates(sampleRate:hz,channels:channels,applicable:cases)==expected)
                let rates=VoiceCacheAAC.encoderRates(sampleRate:hz,channels:channels)
                precondition(!rates.isEmpty && rates==rates.sorted(by:>) && rates[0] <= 6*hz*channels)
            }
        }
        precondition(VoiceCacheAAC.preferredRates(sampleRate:1,applicable:[80_000]).isEmpty)
        precondition(VoiceCacheAAC.preferredRates(sampleRate:24_000,channels:3,applicable:[80_000]).isEmpty)
        precondition(VoiceCacheAAC.preferredRates(sampleRate:24_000,applicable:[32_000,64_000])==[64_000])
        let raw=(0..<46_207).map { i in Float(sin(Double(i)*0.11)*0.14) }
        let out=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("test.m4a")
        var selected=[VoiceCacheAAC.Selection]()
        let data=try VoiceCacheAAC.encode(raw,report:{selected.append($0)},cancelled:{false})
        precondition(selected.count==1 && selected[0].selected<=selected[0].highest)
        try data.write(to:out)
        let span=try VoiceCacheAAC.validate(out,frames:raw.count,cancelled:{false})
        precondition(abs(span.frames-raw.count)<=3072 && span.audible.lowerBound<3072)
        precondition(abs(span.audible.upperBound-raw.count)<=3072)
        precondition(selected[0].readback.audible==span.audible)
        try seekAcrossBlocks(raw,out)
        do {
            try VoiceCacheAAC.validate(out,frames:1,cancelled:{false})
            fatalError("duration error not detected")
        } catch VoiceCacheFailure.invalid {}
        var probes=0
        do {
            _=try VoiceCacheAAC.encode(raw,cancelled:{ probes+=1; return probes>=3 })
            fatalError("chunk cancellation ignored")
        } catch VoiceCacheFailure.cancelled {}
        for invalid:[Float] in [[],[.nan],[.infinity],[-2.0]] {
            do {
                _=try VoiceCacheAAC.encode(invalid,cancelled:{false})
                fatalError("malformed audio accepted")
            } catch VoiceCacheFailure.invalid {}
        }
        #if canImport(AVFoundation)
        precondition(data.count<raw.count*2)
        for rate in supported {
            let signal=try VoiceCacheAAC.encode(raw,sampleRate:rate,cancelled:{false})
            try signal.write(to:out,options:.atomic)
            try VoiceCacheAAC.validate(out,frames:raw.count,sampleRate:rate,cancelled:{false})
        }
        print("PASS system AAC-LC encode and decode, partial final packet, duration, cancellation")
        #endif
    }

    @available(macOS 15,iOS 18,*)
    static func seekAcrossBlocks(_ raw:[Float],_ file:URL) throws {
        var test=raw
        let first=4_000, end=raw.count-4_120
        for i in test.indices where !(first..<14_000).contains(i) && !(32_000..<end).contains(i) {
            test[i]=0
        }
        let encoded=try VoiceCacheAAC.encode(test,cancelled:{false})
        try encoded.write(to:file,options:.atomic)
        let span=try VoiceCacheAAC.validate(file,frames:test.count,cancelled:{false})
        precondition(abs(span.audible.lowerBound-first)<=3072 && abs(span.audible.upperBound-end)<=3072)
        let decoded=try AVAudioFile(forReading:file,commonFormat:.pcmFormatFloat32,interleaved:false)
        defer { decoded.close() }
        let block=AVAudioPCMBuffer(pcmFormat:decoded.processingFormat,frameCapacity:512)!
        for (offset,expected) in [(36_771,true),(20_123,false),(8_190,true),(20_123,false),(36_771,true)] {
            decoded.framePosition=Int64(offset)
            try decoded.read(into:block)
            precondition(block.frameLength==512)
            let contents=UnsafeBufferPointer(start:block.floatChannelData![0],count:512)
            precondition(contents.contains { abs($0)>0.02 } == expected)
        }
    }
}

// No model, playback session, network, microphone, imported files or external samples.
// The controls run on the production encoder and its actual post-encode readback.
private enum NativeFailure: Error {
    case requirements, layoutUnavailable, callback, mismatch, unsupported, orphan, seek
}

@main private enum NativeCacheChecks {
    static func main() throws {
        guard #available(macOS 15, *) else { throw NativeFailure.requirements }
        let legacy=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("test.m4a")
        guard !FileManager.default.fileExists(atPath:legacy.path) else { throw NativeFailure.requirements }
        try CodecChecks.main()
        try FileManager.default.removeItem(at:legacy)
        try VoiceCacheAAC.testCache()
    }
}

@available(macOS 15, *)
private extension VoiceCacheAAC {
    enum Fault: String, CaseIterable { case none, unavailable, truncated, cancelled, unrecognized }

    /// One reproducible neutral, band-limited noise burst. Never played.
    static func control() -> [Float] {
        var seed:UInt32=0x5a3778de
        var previous:Float=0
        return (0..<31_227).map { _ in
            seed=seed &* 1_664_525 &+ 1_013_904_223
            previous = previous * 0.72 + Float(Int(seed >> 16)-32_768) * 0.0000017
            return previous
        }
    }

    static func samples(_ file:URL, offset:Int?=nil) throws -> [UInt32] {
        let reader=try AVAudioFile(forReading:file,commonFormat:.pcmFormatFloat32,interleaved:false)
        defer { reader.close() }
        guard reader.fileFormat.sampleRate==24_000, reader.fileFormat.channelCount==1,
              reader.fileFormat.streamDescription.pointee.mFormatID==kAudioFormatMPEG4AAC,
              (25_000...40_000).contains(Int(reader.length)),
              let buffer=AVAudioPCMBuffer(pcmFormat:reader.processingFormat,frameCapacity:2_048) else {
            throw NativeFailure.requirements
        }
        if let offset {
            guard offset>=0, offset+512<=reader.length else { throw NativeFailure.seek }
            reader.framePosition=Int64(offset)
        }
        let frames=offset==nil ? Int(reader.length) : 512
        var values=[UInt32]()
        values.reserveCapacity(frames)
        while values.count<frames {
            let request=AVAudioFrameCount(min(2_048,frames-values.count))
            try reader.read(into:buffer,frameCount:request)
            guard buffer.frameLength>0, buffer.frameLength<=request,
                  let ch=buffer.floatChannelData?[0] else { throw NativeFailure.mismatch }
            let block=UnsafeBufferPointer(start:ch,count:Int(buffer.frameLength))
            guard block.allSatisfy({ $0.isFinite }) else { throw NativeFailure.mismatch }
            values.append(contentsOf:block.map(\.bitPattern))
        }
        return values
    }

    static func testCache() throws {
        let fm=FileManager.default
        let base=URL(fileURLWithPath:fm.currentDirectoryPath,isDirectory:true)
            .appendingPathComponent("native-check-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:base,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:base) }
        let values=control()
        var choice:Selection?
        let complete=try encode(values,report:{ choice=$0 },cancelled:{false})
        guard let choice, choice.selected<=choice.highest, choice.attempts>0,
              choice.sampleRate==24_000 else { throw NativeFailure.requirements }
        let source=base.appendingPathComponent("full.m4a")
        try write(values,sampleRate:24_000,bitRate:choice.selected,to:source,cancelled:{false})
        let original=try Data(contentsOf:source)
        let first=try samples(source)
        let expected=try validate(source,frames:values.count,cancelled:{false})
        guard let packed=VoiceCacheLayout.compact(original),
              original.count-packed.count==28_672, original[32_768...]==packed[4_096...] else {
            throw NativeFailure.layoutUnavailable
        }
        // Verify that the actual encode entry point also chose the compact route.
        let fromEncoder=base.appendingPathComponent("from-encoder.m4a")
        try complete.write(to:fromEncoder,options:.withoutOverwriting)
        guard complete.count>4_096, complete[4_092..<4_096].elementsEqual("mdat".utf8),
              try samples(fromEncoder).count==first.count else { throw NativeFailure.unsupported }
        let short=base.appendingPathComponent("short.m4a")
        try write(Array(values.prefix(8_192)),sampleRate:24_000,bitRate:choice.selected,to:short,cancelled:{false})
        let shortBytes=try Data(contentsOf:short)
        for mode in Fault.allCases {
            let directory=base.appendingPathComponent(mode.rawValue,isDirectory:true)
            try fm.createDirectory(at:directory,withIntermediateDirectories:false)
            let full=directory.appendingPathComponent("original.m4a")
            var input=original
            if mode == .unrecognized {
                // Nonzero manufacturer data in 'free' may have a purpose.
                // A semantically valid AAC with this layout must stay untouched.
                input[24_000]=0x40
            }
            try input.write(to:full,options:.withoutOverwriting)
            var staged=false, faulty=false
            func checkCancellation() -> Bool {
                guard !staged else { return mode == .cancelled }
                do {
                    let candidates=try fm.contentsOfDirectory(atPath:directory.path).filter { $0 != "original.m4a" }
                    guard !candidates.isEmpty else { return false }
                    guard candidates.count==1, let name=candidates.first, name.hasSuffix(".m4a"),
                          UUID(uuidString:String(name.dropLast(4))) != nil else {
                        faulty=true
                        return true
                    }
                    let temporary=directory.appendingPathComponent(name)
                    guard try Data(contentsOf:temporary)==packed else { faulty=true; return true }
                    staged=true
                    // At the first cancellation point in validate(), the encoder
                    // has closed the file but AVAudioFile has not opened it yet.
                    if mode == .unavailable { try fm.removeItem(at:temporary) }
                    if mode == .truncated { try shortBytes.write(to:temporary,options:.atomic) }
                    return mode == .cancelled
                } catch {
                    faulty=true
                    return true
                }
            }
            let result:(Data,Readback)?
            do {
                result=try checkedOutput(input,url:full,frames:values.count,sampleRate:24_000,cancelled:checkCancellation)
            } catch VoiceCacheFailure.cancelled {
                result=nil
            }
            guard !faulty, staged==(mode != .unrecognized), (result==nil)==(mode == .cancelled) else {
                throw NativeFailure.callback
            }
            guard try fm.contentsOfDirectory(atPath:directory.path)==["original.m4a"],
                  try Data(contentsOf:full)==input else { throw NativeFailure.orphan }
            if let (bytes,span)=result {
                guard bytes==(mode == .none ? packed : input),
                      span.frames==expected.frames, span.audible==expected.audible else { throw NativeFailure.mismatch }
                let output=directory.appendingPathComponent("picked.m4a")
                try bytes.write(to:output,options:.withoutOverwriting)
                guard try samples(output)==first else { throw NativeFailure.mismatch }
                for offset in [0,first.count/2,first.count-768,3_205] {
                    guard try samples(output,offset:offset)==samples(source,offset:offset) else { throw NativeFailure.seek }
                }
            }
            print("CACHE_CASE",mode.rawValue)
        }
        print("CACHE_PAGE",original.count,packed.count,first.count,expected.audible.lowerBound,
              expected.audible.upperBound,choice.highest,choice.selected,choice.attempts)
    }
}
