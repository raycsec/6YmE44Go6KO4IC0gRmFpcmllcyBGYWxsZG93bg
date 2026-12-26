// Adapted from TinyTrashLabs/gloam-voice-studio (GitHub)
// Sources/QwenANE/Tokenizer.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
// Changes for offline dialogue use: speaker-vector prompts, bounded inputs,
// cold vocoder start, no on-device voice import, and platform guards.
// MIT License
// 
// Copyright (c) 2026 TinyTrashLabs
// 
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
// 
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
// 
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

#if canImport(CoreML) && canImport(Accelerate)
import Foundation
import CryptoKit

/// Qwen2 byte-level BPE, ported from the HF tokenizers.json the Python pipeline
/// uses (qonnx.Host.encode): isolated regex split -> ByteLevel -> BPE merges.
/// Special tokens (<|im_start|> etc.) are matched literally first.
final class QwenTokenizer {
    // Neither the vocabulary nor its concatenated pair strings are needed
    // during generation. A pair of token IDs maps to its rank and result ID.
    private let largestID:Int
    private var mergesByID: [UInt64: UInt64] = [:]
    private var specials: [String: Int] = [:]
    private let splitRegex: NSRegularExpression
    private let specialRegex: NSRegularExpression?
    private var bytes: [UInt32] = Array(repeating:.max,count:256)
    private let gate=NSLock()
    // The pre-tokenizer may return a whole Chinese clause as one "word".
    // Keep a bounded ring of short fragments instead of retaining a transcript.
    static let maxCachedWords = 2048
    private var cache: [String: [Int]] = [:]
    private var words: [String] = []
    private var next = 0
    private(set) var usesCompactIndex=false
    var cachedWordCount: Int {
        gate.lock()
        defer { gate.unlock() }
        return cache.count
    }

    private static func specialPattern(_ specials:[String:Int]) throws -> NSRegularExpression? {
        let alt=specials.keys.sorted { $0.count>$1.count }
            .map { NSRegularExpression.escapedPattern(for:$0) }.joined(separator:"|")
        return alt.isEmpty ? nil : try NSRegularExpression(pattern:alt)
    }

    /// An optional, deterministic acceleration index, stored next to the
    /// signed model directory. Verify the index AND its actual tokenizer.
    /// Missing, old, modified or foreign indices fall back to the JSON path.
    private struct Index {
        struct Metadata: Decodable {
            let specials:[String:Int]
            let pattern:String
        }
        let metadata:Metadata
        let bytes:[UInt32]
        let pairs:[UInt64:UInt64]
        let largest:Int

        static func read(source:Data,location:URL) -> Self? {
            #if canImport(CryptoKit)
            guard let root=Bundle.main.resourceURL?.appendingPathComponent("Content/Models",isDirectory:true),
                  location.standardizedFileURL==root.appendingPathComponent("Mandarin06/host/tokenizer.json").standardizedFileURL
            else { return nil }
            let url=root.appendingPathComponent("MandarinTokenizerV1.idx")
            guard let stat=try? FileManager.default.attributesOfItem(atPath:url.path),
                  stat[.type] as? FileAttributeType == .typeRegular,
                  (stat[.size] as? NSNumber)?.intValue==1_817_496,
                  let data=try? Data(contentsOf:url,options:.mappedIfSafe),data.count==1_817_496,
                  SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()
                    == "3e76aead7098612f83aacb46d3b1bd8dcd236123b176587d629e3b6c306524ce",
                  data.prefix(8).elementsEqual("VSBT0001".utf8),
                  data[8..<40].elementsEqual(SHA256.hash(data:source)) else { return nil }
            return data.withUnsafeBytes { raw in
                func field(_ position:Int) -> UInt32 {
                    UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:position,as:UInt32.self))
                }
                let count=Int(field(40)), largest=Int(field(44)), length=Int(field(48))
                let start=52+256*4
                guard count==151_291,largest==151_642,length>0,
                      start+count*12+length==raw.count,
                      let metadata=try? JSONDecoder().decode(Metadata.self,from:data.suffix(length)) else { return nil }
                let bytes=(0..<256).map { field(52+$0*4) }
                guard bytes.allSatisfy({ $0<=largest }) else { return nil }
                var ranks=[UInt64:UInt64](minimumCapacity:count)
                for rank in 0..<count {
                    let p=start+rank*12
                    let a=field(p), b=field(p+4), merged=field(p+8)
                    guard a<=largest, b<=largest, merged<=largest else { return nil }
                    ranks[(UInt64(a)<<32)|UInt64(b)] = (UInt64(rank)<<32)|UInt64(merged)
                }
                guard ranks.count==count else { return nil }
                return Self(metadata:metadata,bytes:bytes,pairs:ranks,largest:largest)
            }
            #else
            return nil
            #endif
        }
    }

    init(tokenizerJSON path: String) throws {
        let url=URL(fileURLWithPath:path)
        let source = try Data(contentsOf:url,options:.mappedIfSafe)
        if let index=Index.read(source:source,location:url) {
            largestID=index.largest
            bytes=index.bytes
            mergesByID=index.pairs
            specials=index.metadata.specials
            splitRegex=try NSRegularExpression(pattern:index.metadata.pattern)
            specialRegex=try Self.specialPattern(index.metadata.specials)
            usesCompactIndex=true
            return
        }
        let obj = try JSONSerialization.jsonObject(with:source)
        guard let root = obj as? [String: Any], let model = root["model"] as? [String: Any],
              let v = model["vocab"] as? [String: Int], let merges = model["merges"] as? [Any] else {
            throw QwenANEError.invalid("tokenizer.json: unexpected layout")
        }
        guard !v.isEmpty,let largest=v.values.max(),largest<Int(UInt32.max),
              v.values.allSatisfy({ $0>=0 }),Set(v.values).count==v.count,
              merges.count<Int(UInt32.max) else {
            throw QwenANEError.invalid("invalid tokenizer range")
        }
        largestID=largest
        mergesByID.reserveCapacity(merges.count)
        for (i, m) in merges.enumerated() {
            let a,b:String
            if let text=m as? String, let delimiter=text.utf8.firstIndex(of:32) {
                a=String(text[..<delimiter])
                b=String(text[text.index(after:delimiter)...])
            } else if let pair=m as? [String],pair.count==2 {
                a=pair[0]
                b=pair[1]
            } else { throw QwenANEError.invalid("malformed BPE pair") }
            guard let l=v[a],let r=v[b],let result=v[a+b] else {
                throw QwenANEError.invalid("unknown BPE token")
            }
            mergesByID[(UInt64(l)<<32)|UInt64(r)]=(UInt64(i)<<32)|UInt64(result)
        }
        if let added = root["added_tokens"] as? [[String: Any]] {
            for a in added {
                guard let c = a["content"] as? String, !c.isEmpty, let id = a["id"] as? Int else {
                    throw QwenANEError.invalid("invalid special token")
                }
                specials[c] = id
            }
        }
        // pattern from pre_tokenizer.pretokenizers[0].pattern.Regex
        var pattern = #"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}{1,3}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"#
        if let pre = root["pre_tokenizer"] as? [String: Any], let list = pre["pretokenizers"] as? [[String: Any]],
           let pat = list.first?["pattern"] as? [String: Any], let rx = pat["Regex"] as? String { pattern = rx }
        splitRegex = try NSRegularExpression(pattern: pattern)
        specialRegex=try Self.specialPattern(specials)
        // GPT-2 bytes_to_unicode
        var bs = Array(33...126) + Array(161...172) + Array(174...255)
        var cs = bs
        var n = 0
        for b in 0..<256 where !bs.contains(b) { bs.append(b); cs.append(256 + n); n += 1 }
        for (b,c) in zip(bs,cs) {
            if let id=v[String(UnicodeScalar(UInt32(c))!)] { bytes[b]=UInt32(id) }
        }
    }

    func fits(embeddingRows count: Int) -> Bool {
        let range = 0..<max(0,count)
        return range.contains(largestID) && specials.values.allSatisfy(range.contains)
    }

    func encode(_ text: String) -> [Int] {
        gate.lock()
        defer { gate.unlock() }
        var out: [Int] = []
        let ns = text as NSString
        var last = 0
        let matches = specialRegex?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []
        for m in matches {
            if m.range.location > last { out += encodePlain(ns.substring(with: NSRange(location: last, length: m.range.location - last))) }
            let token = ns.substring(with: m.range)
            if let id = specials[token] { out.append(id) }
            else { out += encodePlain(token) }
            last = m.range.location + m.range.length
        }
        if last < ns.length { out += encodePlain(ns.substring(from: last)) }
        return out
    }

    private func encodePlain(_ s: String) -> [Int] {
        var out: [Int] = []
        let ns = s as NSString
        var last = 0
        func word(_ w: String) {
            if w.isEmpty { return }
            if let c = cache[w] { out += c; return }
            let ids = bpe(w)
            if w.utf8.count <= 160 && ids.count <= 64 {
                if words.count < Self.maxCachedWords {
                    words.append(w)
                } else {
                    cache.removeValue(forKey:words[next])
                    words[next] = w
                    next = (next + 1) % Self.maxCachedWords
                }
                cache[w] = ids
            }
            out += ids
        }
        for m in splitRegex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > last { word(ns.substring(with: NSRange(location: last, length: m.range.location - last))) }
            word(ns.substring(with: m.range))
            last = m.range.location + m.range.length
        }
        if last < ns.length { word(ns.substring(from: last)) }
        return out
    }

    private func bpe(_ w: String) -> [Int] {
        var parts=w.utf8.map { bytes[Int($0)] }
        while parts.count > 1 {
            var best=UInt64.max, pair:UInt64=0
            for i in 1..<parts.count {
                let key=(UInt64(parts[i-1])<<32)|UInt64(parts[i])
                if let entry=mergesByID[key],entry<best { best=entry; pair=key }
            }
            guard best != .max else { break }
            let a=UInt32(pair>>32), b=UInt32(truncatingIfNeeded:pair)
            let merged=UInt32(truncatingIfNeeded:best)
            // Compact in place, preserving left-to-right non-overlapping merges.
            var i=0,output=0
            while i<parts.count {
                let left=parts[i]
                if i+1<parts.count,left==a,parts[i+1]==b {
                    parts[output]=merged
                    i+=2
                } else {
                    parts[output]=left
                    i+=1
                }
                output+=1
            }
            parts.removeLast(parts.count-output)
        }
        return parts.compactMap { $0 == .max ? nil : Int($0) }
    }
}
#endif
