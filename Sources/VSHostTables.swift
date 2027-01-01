// Adapted from TinyTrashLabs/gloam-voice-studio (GitHub)
// Sources/QwenANE/HostTables.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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
import Accelerate

struct HostConfig {
    let ttsBos, ttsEos, ttsPad: Int
    let codecBos, codecEos, codecPad, codecThink, codecNothink, codecThinkBos, codecThinkEos: Int
    let vocab: Int
    let groups: Int
    /// Talker width: 1024 (0.6B), 2048 (1.7B). Sets every row the host builds for the talker.
    let hidden: Int
    /// Width of the text embedding (the input of the text projection): 2048 in both sizes.
    let textHidden: Int
    /// Code predictor width (1024 in both sizes). When it differs from `hidden` (1.7B) the host applies the
    /// model's small_to_mtp_projection to the talker's hidden state and codec[g0] before the code predictor.
    let cpHidden: Int
    let layers: Int
    /// Talker Core ML chunks (`talker0` ... `talker<n-1>`, `layers / talkerChunks` layers each): 2 for 0.6B, 4 for 1.7B.
    let talkerChunks: Int
    /// Bits of the text embedding table: 4 (0.6B), 8 (1.7B).
    let textEmbeddingBits: Int
    /// `codec_language_id`: lower-case language name -> codec token id ("spanish" -> 2054).
    let codecLanguageIDs: [String: Int]
    init(path: String) throws {
        guard let j = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any] else {
            throw QwenANEError.invalid("bad host config")
        }
        func i(_ k: String) -> Int { (j[k] as? Int) ?? 0 }
        ttsBos = i("tts_bos"); ttsEos = i("tts_eos"); ttsPad = i("tts_pad")
        codecBos = i("codec_bos"); codecEos = i("codec_eos"); codecPad = i("codec_pad")
        codecThink = i("codec_think"); codecNothink = i("codec_nothink")
        codecThinkBos = i("codec_think_bos"); codecThinkEos = i("codec_think_eos")
        vocab = i("vocab"); groups = i("num_code_groups")
        // A 0.6B set's config predates the size keys: every default below is the 0.6B value.
        func i(_ k: String, default d: Int) -> Int { (j[k] as? Int) ?? d }
        hidden = i("hidden", default: 1024); textHidden = i("text_hidden", default: 2048)
        cpHidden = i("cp_hidden", default: 1024); layers = i("layers", default: 28)
        talkerChunks = i("talker_chunks", default: 2); textEmbeddingBits = i("text_embedding_bits", default: 4)
        guard [1024,2048].contains(hidden), textHidden == 2048, cpHidden == 1024,
              groups == 16, vocab == 3072, (1...64).contains(layers), (1...4).contains(talkerChunks),
              layers % talkerChunks == 0, [4, 8].contains(textEmbeddingBits) else {
            throw QwenANEError.invalid("host config: inconsistent sizes (hidden \(hidden), layers \(layers), chunks \(talkerChunks), text bits \(textEmbeddingBits))")
        }
        var langs: [String: Int] = [:]
        for (k, v) in (j["codec_language_id"] as? [String: Any]) ?? [:] { if let id = v as? Int { langs[k.lowercased()] = id } }
        codecLanguageIDs = langs
        let control = [codecBos,codecEos,codecPad,codecThink,codecNothink,codecThinkBos,codecThinkEos]
        guard Set(control).count == control.count, control.allSatisfy((2048..<vocab).contains),
              let chinese = langs["chinese"], let japanese = langs["japanese"],
              chinese != japanese, !control.contains(chinese), !control.contains(japanese),
              langs.values.allSatisfy((2048..<vocab).contains) else {
            throw QwenANEError.invalid("codec IDs outside embedding bounds")
        }
    }
}

/// Host-side tables (text embedding + projection, codec embeddings) and the tokenizer.
final class HostTables {
    let cfg: HostConfig
    let tok: QwenTokenizer
    /// Talker width (see `HostConfig.hidden`).
    var hidden: Int { cfg.hidden }
    private let teQ, teS, teB, w1, b1, w2, b2, codec, cp: NPY
    /// small_to_mtp_projection (cpHidden x hidden, fp32) and its bias; nil when the widths match.
    private let cpProjW, cpProjB: NPY?

    init(dir: String) throws {
        cfg = try HostConfig(path: dir + "/config.json")
        tok = try QwenTokenizer(tokenizerJSON: dir + "/tokenizer.json")
        teQ = try NPY(path: dir + "/text_embedding_q.npy")
        teS = try NPY(path: dir + "/text_embedding_scales.npy")
        teB = try NPY(path: dir + "/text_embedding_biases.npy")
        w1 = try NPY(path: dir + "/text_proj_linear_fc1_w.npy")
        b1 = try NPY(path: dir + "/text_proj_linear_fc1_b.npy")
        w2 = try NPY(path: dir + "/text_proj_linear_fc2_w.npy")
        b2 = try NPY(path: dir + "/text_proj_linear_fc2_b.npy")
        codec = try NPY(path: dir + "/talker_codec_embedding.npy")
        cp = try NPY(path: dir + "/cp_codec_embedding.npy")
        if cfg.hidden != cfg.cpHidden {
            let w = try NPY(path: dir + "/cp_in_proj_w.npy"), b = try NPY(path: dir + "/cp_in_proj_b.npy")
            guard w.shape == [cfg.cpHidden,cfg.hidden], b.shape == [cfg.cpHidden],
                  w.descr == "<f4", b.descr == "<f4" else {
                throw QwenANEError.invalid("cp_in_proj has the wrong shape for a \(cfg.hidden)-wide talker")
            }
            cpProjW = w; cpProjB = b
        } else { cpProjW = nil; cpProjB = nil }
        // The BLAS calls and table lookups below use raw pointers. Prove all
        // widths, element types and token domains once, outside the frame loop.
        let d = cfg.textHidden, h = cfg.hidden
        let fp = ["<f2","<f4"]
        let textIDs = [cfg.ttsBos,cfg.ttsEos,cfg.ttsPad]
        guard let rows = teQ.shape.first,
              teQ.shape == [rows,d/(32/cfg.textEmbeddingBits)], teQ.descr == "<u4",
              teS.shape == [rows,d/64], teB.shape == teS.shape,
              fp.contains(teS.descr), fp.contains(teB.descr),
              w1.shape == [d,d], b1.shape == [d], w2.shape == [h,d], b2.shape == [h],
              [w1,b1,w2,b2].allSatisfy({ $0.descr == "<f4" }),
              codec.shape == [cfg.vocab,h], cp.shape == [15,2048,h],
              fp.contains(codec.descr), fp.contains(cp.descr),
              Set(textIDs).count == textIDs.count, textIDs.allSatisfy((0..<rows).contains),
              tok.fits(embeddingRows:rows) else {
            throw QwenANEError.invalid("host tensor shape, type or tokenizer mismatch")
        }
    }

    /// True when the code predictor takes a projection of the talker's width (1.7B).
    var projectsForCodePredictor: Bool { cpProjW != nil }

    /// small_to_mtp_projection of a talker-width vector (fp32 sgemv): what the code predictor's `hidden` and `e0`
    /// inputs are made of. The identity when the two widths match.
    func cpInput(_ v: [Float]) -> [Float] {
        guard let w = cpProjW, let b = cpProjB else { return v }
        var y = [Float](repeating: 0, count: cfg.cpHidden)
        cblas_sgemv(CblasRowMajor, CblasNoTrans, Int32(cfg.cpHidden), Int32(cfg.hidden), 1, w.f32, Int32(cfg.hidden), v, 1, 0, &y, 1)
        for o in 0..<cfg.cpHidden { y[o] += b.f32[o] }
        return y
    }

    /// text_proj: dequant 4- or 8-bit rows (group 64, MLX affine) -> fc1 -> silu -> fc2. Returns n x hidden.
    func textProj(_ ids: [Int]) -> [Float] {
        let n = ids.count
        if n == 0 { return [] }
        let D = cfg.textHidden, H = cfg.hidden, groupSize = 64, groups = D / groupSize
        let bits = cfg.textEmbeddingBits, perWord = 32 / bits, mask = UInt32((1 << bits) - 1), wordsPerRow = D / perWord
        var x = [Float](repeating: 0, count: n * D)
        let q = teQ.u32, s = teS, b = teB
        for (r, id) in ids.enumerated() {
            for g in 0..<groups {
                let sc = s.float(at: id * groups + g), bi = b.float(at: id * groups + g)
                for j in 0..<groupSize {
                    let k = g * groupSize + j
                    let code = (q[id * wordsPerRow + k / perWord] >> UInt32(bits * (k % perWord))) & mask
                    x[r * D + k] = Float(code) * sc + bi
                }
            }
        }
        var h = [Float](repeating: 0, count: n * D)
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(n), Int32(D), Int32(D), 1, x, Int32(D), w1.f32, Int32(D), 0, &h, Int32(D))
        for r in 0..<n { for o in 0..<D { let v = h[r * D + o] + b1.f32[o]; h[r * D + o] = v / (1 + expf(-v)) } }
        var y = [Float](repeating: 0, count: n * H)
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(n), Int32(H), Int32(D), 1, h, Int32(D), w2.f32, Int32(D), 0, &y, Int32(H))
        for r in 0..<n { for o in 0..<H { y[r * H + o] += b2.f32[o] } }
        return y
    }

    /// These two three-row projections belong to the fixed model, not a
    /// speaker or an utterance. Do not cache text, language rows or KV here.
    fileprivate struct FixedPromptRows {
        let ids: [Int]
        let role, bos, eos, pad: [Float]
    }
    private let fixedLock = NSLock()
    private var fixedRows: FixedPromptRows?

    fileprivate func fixedPromptRows() -> FixedPromptRows {
        fixedLock.lock()
        defer { fixedLock.unlock() }
        if let fixedRows { return fixedRows }
        let ids = Array(tok.encode("<|im_start|>assistant\nx<|im_end|>\n<|im_start|>assistant\n").prefix(3))
        // Retain the original GEMM shapes and precision, including at cold start.
        let tts = textProj([cfg.ttsBos, cfg.ttsEos, cfg.ttsPad])
        let rows = FixedPromptRows(ids:ids, role:textProj(ids),
                                   bos:Array(tts[0..<hidden]), eos:Array(tts[hidden..<(2 * hidden)]),
                                   pad:Array(tts[(2 * hidden)..<(3 * hidden)]))
        fixedRows = rows
        return rows
    }

    /// Talker codec embedding row (fp32; the table may be stored fp16).
    func codecRow(_ id: Int) -> [Float] {
        let H = cfg.hidden
        var r = [Float](repeating: 0, count: H)
        codec.copyFloats(from: id * H, count: H, to: &r)
        return r
    }
    /// cp table for sub-codebook k (0..14), code c (fp32; the table may be stored fp16).
    func cpRow(_ k: Int, _ c: Int) -> [Float] {
        let H = cfg.hidden
        var r = [Float](repeating: 0, count: H)
        cp.copyFloats(from: (k * 2048 + c) * H, count: H, to: &r)
        return r
    }

    /// The device decoder consumes all 15 predicted rows on every frame.
    /// Read the mapped fp32 table in-place, in the original summation order.
    func addPredictedCodes(_ codes: [Int], to output: inout [Float]) throws {
        let h = cfg.hidden
        guard output.count == h, codes.count == 15, codes.allSatisfy((0..<2048).contains) else {
            throw QwenANEError.invalid("predicted code outside embedding bounds")
        }
        if cp.isHalf {
            for (k,c) in codes.enumerated() {
                let row = cpRow(k,c)
                for i in 0..<h { output[i] += row[i] }
            }
        } else {
            let base = cp.f32
            output.withUnsafeMutableBufferPointer { target in
                for (k,c) in codes.enumerated() {
                    let row = base.advanced(by:(k*2048+c)*h)
                    for i in 0..<h { target[i] += row[i] }
                }
            }
        }
    }
}

/// The part spoken just before this one in the same break: its text ids (tokenised like a reference
/// transcript) and its codec frames, frame-major (frames x 16).
struct QwenContinuation {
    var textIds: [Int]
    var codes: [Int64]
    var frames: Int { codes.count / 16 }
}

struct Prompt {
    var embeds: [Float]        // T x hidden
    var T: Int
    var nTextTokens: Int
    var textIds: [Int]
    var refTextIds: [Int]
    var targetIds: [Int]
    /// Leading rows that are the same for every line of this voice: role (3) + think/speaker/bos (5) + the
    /// reference transcript's text rows. Everything after them (the line's own text, then the reference
    /// codec rows) depends on the line, because the ICL layout is [text rows ; codec rows].
    var prefixRows: Int = 0
    /// The voice's cached rows and talker KV prefix, when the engine keeps them (nil: build everything per line).
    var voice: VoicePrompt? = nil
}

/// Everything in an ICL prompt that depends only on the voice (reference text, reference codes, speaker
/// embedding), computed once: the role and think/speaker rows, the reference transcript's text rows and the
/// reference's codec rows (the bulk of the CPU work and of the prompt). `buildICLPrompt` stitches a line's
/// own rows between them. Also holds the talker's KV for the leading rows (`kv`), which the talker fills on
/// the voice's first line and every later line restores instead of prefilling again.
/// Language of a render, as the Qwen3-TTS codec names it (`config.json` `codec_language_id`).
public enum QwenLanguage {
    /// BCP-47 primary subtag -> the codec's language name.
    static let names: [String: String] = [
        "en": "english", "es": "spanish", "zh": "chinese", "de": "german", "it": "italian",
        "pt": "portuguese", "ja": "japanese", "ko": "korean", "fr": "french", "ru": "russian",
    ]

    /// The codec language name for a BCP-47 tag ("es", "es-MX", "en_US") or a codec name ("spanish");
    /// nil for nil, "auto", blank or a language Qwen has no token for. Nil means auto-detect.
    public static func codecName(for language: String?) -> String? {
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty, raw != "auto" else { return nil }
        let primary = raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? raw
        if let n = names[primary] { return n }
        return names.values.contains(raw) ? raw : nil
    }
}

final class VoicePrompt {
    let H: Int
    let roleIds: [Int]
    let role: [Float]          // 3 x H
    let comb: [Float]          // 5 x H
    let ttsEos: [Float]        // H
    let ttsPad: [Float]        // H
    let padRow: [Float]        // codec_pad row, added to every text row
    let refTextIds: [Int]
    let refRows: [Float]       // nRef x H
    let codecIcl: [Float]      // (Tref + 1) x H
    /// role + comb + refRows: the rows every line of this voice starts with.
    let prefix: [Float]
    var prefixRows: Int { prefix.count / H }
    /// Talker KV for the leading `kv.rows` rows (a multiple of the prefill chunk). Touched under the engine's lock.
    var kv: KVPrefix? = nil
    private let host: HostTables

    /// Codec ICL rows (+ tts_pad) for frame-major codes (frames x 16), summed in the same order as the
    /// reference's rows: first-codebook row, then the 15 code-predictor rows, then tts_pad.
    func codecRows(frameMajor codes: [Int64]) -> [Float] {
        let n = codes.count / 16
        var out = [Float](repeating: 0, count: n * H)
        for t in 0..<n {
            let r0 = host.codecRow(Int(codes[t * 16]))
            for j in 0..<H { out[t * H + j] = r0[j] }
        }
        for i in 0..<15 {
            for t in 0..<n {
                let row = host.cpRow(i, Int(codes[t * 16 + i + 1]))
                for j in 0..<H { out[t * H + j] += row[j] }
            }
        }
        for t in 0..<n { for j in 0..<H { out[t * H + j] += ttsPad[j] } }
        return out
    }

    /// Text rows (+ codec_pad) for an already tokenised transcript.
    func textRows(ids: [Int]) -> [Float] {
        var rows = host.textProj(ids)
        for r in 0..<(rows.count / H) { for j in 0..<H { rows[r * H + j] += padRow[j] } }
        return rows
    }

    /// A transcript's ids as the ICL prompt carries a reference transcript (upstream `ref_ids[:, 3:-2]`).
    static func transcriptIds(_ host: HostTables, _ text: String) -> [Int] {
        let ids = host.tok.encode("<|im_start|>assistant\n\(text)<|im_end|>\n")
        let rs = min(3, ids.count), re = max(rs, ids.count - 2)
        return Array(ids[rs..<re])
    }

    /// `language` nil (or "auto", or one Qwen has no token for) is language auto: think rows
    /// [nothink, think_bos, think_eos], exactly as before the parameter existed. A known language uses
    /// [think, think_bos, <language id>, think_eos], like qonnx.build_icl_prompt. It changes the shared
    /// prefix rows, so a voice's prompt (and its KV) is cached per language.
    init(host: HostTables, voice: QwenVoiceFiles, language: String? = nil) {
        let c = host.cfg
        let H = c.hidden
        self.H = H
        refTextIds = voice.isSpeakerOnly ? [] : Self.transcriptIds(host, voice.refText)
        // The first three ids of "<|im_start|>assistant\n<line>": the role rows. (A line that begins with a
        // newline can merge with the third id, so `buildICLPrompt` checks them against `roleIds` per line.)
        let fixed = host.fixedPromptRows()
        roleIds = fixed.ids
        let ttsBos = fixed.bos, ttsPad = fixed.pad
        ttsEos = fixed.eos
        self.ttsPad = ttsPad
        padRow = host.codecRow(c.codecPad)
        var refRows = host.textProj(refTextIds)
        for r in 0..<(refRows.count / H) { for j in 0..<H { refRows[r * H + j] += padRow[j] } }
        self.refRows = refRows
        // codec ICL: [codec_bos ; ref codec sum] + tts_pad
        let Tref = voice.refCodes[0].count
        var codecIcl = [Float](repeating: 0, count: (Tref + 1) * H)
        let bosRow = host.codecRow(c.codecBos)
        for j in 0..<H { codecIcl[j] = bosRow[j] }
        for t in 0..<Tref {
            let r0 = host.codecRow(voice.refCodes[0][t])
            for j in 0..<H { codecIcl[(t + 1) * H + j] = r0[j] }
        }
        for i in 0..<(c.groups - 1) where i + 1 < voice.refCodes.count {
            for t in 0..<Tref {
                let row = host.cpRow(i, voice.refCodes[i + 1][t])
                for j in 0..<H { codecIcl[(t + 1) * H + j] += row[j] }
            }
        }
        for r in 0..<(Tref + 1) { for j in 0..<H { codecIcl[r * H + j] += ttsPad[j] } }
        self.host = host
        self.codecIcl = codecIcl
        // prefix: think rows, speaker, pad, bos
        var prefix: [Float] = []
        let langID = QwenLanguage.codecName(for: language).flatMap { c.codecLanguageIDs[$0] }
        let think = langID.map { [c.codecThink, c.codecThinkBos, $0, c.codecThinkEos] }
            ?? [c.codecNothink, c.codecThinkBos, c.codecThinkEos]
        for id in think { prefix += host.codecRow(id) }
        prefix += voice.spkEmbedding
        for id in [c.codecPad, c.codecBos] { prefix += host.codecRow(id) }
        let pRows = prefix.count / H                       // 6 (7 with a language)
        role = fixed.role
        let padCount = pRows - 2
        var comb = [Float](repeating: 0, count: (padCount + 1) * H)
        for r in 0..<padCount { for j in 0..<H { comb[r * H + j] = ttsPad[j] + prefix[r * H + j] } }
        for j in 0..<H { comb[padCount * H + j] = ttsBos[j] + prefix[padCount * H + j] }
        self.comb = comb
        self.prefix = role + comb + refRows
    }
}

/// Port of qonnx.build_icl_prompt (language auto). `voicePrompt` supplies the voice's cached rows (built here,
/// not kept, when nil). The embeddings equal the uncached construction bit for bit.
func buildICLPrompt(host: HostTables, voice: QwenVoiceFiles, text: String, language: String? = nil,
                    voicePrompt: VoicePrompt? = nil, keepVoicePrompt: Bool = false,
                    continuation: QwenContinuation? = nil) -> Prompt {
    let H = host.hidden
    let vp = voicePrompt ?? VoicePrompt(host: host, voice: voice, language: language)
    let tgtIds = host.tok.encode("<|im_start|>assistant\n\(text)<|im_end|>\n<|im_start|>assistant\n")
    let ts = min(3, tgtIds.count), te = max(ts, tgtIds.count - 5)
    let textIds = Array(tgtIds[ts..<te])
    // a line whose first token merged with the role's last one has other role rows: build it whole
    let sameRole = tgtIds.prefix(3).elementsEqual(vp.roleIds)
    let role = sameRole ? vp.role : host.textProj(Array(tgtIds.prefix(3)))
    let projected = host.textProj(textIds)
    let prefixIsShared = role.count == vp.role.count && role == vp.role
    var full = prefixIsShared ? vp.prefix : role + vp.comb + vp.refRows
    // Reserve the final prompt once. Only the newly appended text and EOS
    // receive the pad row. Never write into the shared prefix or continuation.
    let carry = continuation.flatMap { $0.codes.isEmpty ? nil : $0 }
    let extra = carry.map { ($0.textIds.count + $0.frames) * H } ?? 0
    full.reserveCapacity(full.count + projected.count + vp.ttsEos.count + vp.codecIcl.count + extra)
    if let carry { full += vp.textRows(ids: carry.textIds) }
    let start = full.count
    full += projected
    full += vp.ttsEos
    for r in 0..<((full.count - start) / H) {
        let base = start + r * H
        for j in 0..<H { full[base + j] += vp.padRow[j] }
    }
    full += vp.codecIcl
    if let carry { full += vp.codecRows(frameMajor: carry.codes) }
    // A leading line break can join the role. Foundation may also normalize
    // long combining runs differently with the prompt attached. In either
    // case keep the standalone count that controls the generation budget.
    let reuseCount = host.tok.usesCompactIndex && sameRole && tgtIds.count >= 8 &&
        tgtIds.suffix(3).elementsEqual(vp.roleIds) && text.utf8.count <= 512 &&
        text.unicodeScalars.first?.properties.isWhitespace == false &&
        !text.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: return true
            default: return false
            }
        }
    let count = reuseCount ? textIds.count : host.tok.encode(text).count
    return Prompt(embeds: full, T: full.count / H, nTextTokens: count,
                  textIds: textIds, refTextIds: vp.refTextIds, targetIds: tgtIds,
                  prefixRows: prefixIsShared ? vp.prefixRows : 0,
                  voice: keepVoicePrompt && prefixIsShared ? vp : nil)
}
#endif
