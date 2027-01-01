// Adapted from TinyTrashLabs/gloam-voice-studio (GitHub)
// Sources/QwenANE/ANETalker.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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
import CoreML
import Foundation

/// Result of one talker pass.
struct GenResult {
    var codes: [Int64]          // frames x 16, frame-major
    var frames: Int
    var stop: QwenStopReason
    var promptLen: Int
    var prefillWall: Double
    var loopWall: Double
    /// Prompt rows whose KV came from the voice's cached prefix instead of a prefill.
    var prefixRowsReused: Int = 0
}

/// Talker + code predictor on the Neural Engine, a Swift port of tools/qcoreml.py.
///
/// * talker{0..<n}.mlmodelc: `layers / n` layers each (2 x 14 for 0.6B, 4 x 7 for 1.7B; the host config says
///   which), multifunction ("decode" T=1 / "prefill" T=64) sharing one MLState per chunk (k/v buffers
///   (8, LMAX, 128) fp16). A row is written by a one-hot blend
///   (`keep`, `place` inputs) because the ANE has no scatter and slice_update on a state ignores a
///   dynamic begin. Each chunk hands its residual to the next as (x_out, lo_out): a compensated fp16
///   stream (TwoSum), which keeps the g0 logits within ~0.3% of the fp32 reference.
/// * cp_ane.mlmodelc: one call per frame, 15 greedy sub-codes unrolled (argmax on the ANE). Its `hidden` and `e0`
///   inputs are 1024 wide; a 1.7B talker (2048) goes through the host's small_to_mtp_projection first.
/// Host side per frame (fp32): next talker input = codec[g0] + sum cp[k][code] + tts_pad, the RoPE
/// row and the mask/one-hot rows. CPU cost is ~1 ms per 80 ms frame on the Mac.
#if arch(arm64)
@available(iOS 18.0, macOS 15.0, *)
final class ANETalkerEngine {
    static let LMAX = 1024, P = 64, HD = 128
    /// Talker width, chunks and layers per chunk (from the host config).
    private let H: Int, chunks: Int, layersPerChunk: Int
    private let dec: [MLModel]
    private var pre: [MLModel]?
    // A deferred predictor and a failed predictor are distinct. Never
    // reopen a graph that already yielded a non-finite output.
    private var predictorPending: Bool
    private let coreMLDirectory: URL
    private var cp: MLModel?
    private var recovered: ReferenceDialogueDecoder.CodePredictor?
    private let host: HostTables
    private let ttsPad: [Float]
    private var states: [MLState]
    // persistent decode inputs (mutated in place each step)
    private let x, cosA, sinA, mask, place, keep, e0, cpHiddenIn: MLMultiArray
    // prefill inputs
    private let px, pcos, psin, pmask, pplace, pkeep: MLMultiArray
    // Only the block offset determines these five positional inputs.
    // The per-engine render lock protects them. Never reuse prompt values here.
    private var positionBlock: Int?
    private var logits = [Float](repeating: 0, count: 3072)
    /// Teacher forcing for parity tests: frames x 16 codes to feed instead of the engine's own (no EOS
    /// stop); the engine's own picks (sampler g0, code-predictor sub-codes) land in `forcedPicks`.
    /// Free-running sampling diverges after the first fp16 near-tie flip, so per-frame agreement is
    /// only meaningful when both sides see the same history.
    var forced: [[Int]]? = nil
    private(set) var forcedPicks: [[Int]] = []
    /// Restore / fill the voice's KV prefix (see `KVPrefix`). Off = every line prefills from row 0.
    var usePrefixCache = true
    /// Also stop when the raw (unsampled) argmax is EOS, not only when EOS is drawn.
    var eosOnArgmax = true

    /// Called on the serial speech queue, between utterances only. Leave the
    /// active decode graph and its MLState intact. An invalidated predictor
    /// stays invalid and continues to use the validated recovery path.
    func releaseOptionalGraphs() {
        guard ANEVocoder.mayReopen(coreMLDirectory) else { return }
        pre=nil
        if cp != nil {
            cp=nil
            predictorPending=true
        }
    }

    private static func load(_ dir:URL,_ name:String,_ fn:String?,cancelled:()->Bool) throws -> MLModel {
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        let stage:VoiceMemory.Stage = fn == nil ? .predictor : (fn == "decode" ? .decode:.prefill)
        try VoiceMemory.check(fn == nil ? .loading:.talker,stage:stage)
        return try autoreleasepool {
            let c=MLModelConfiguration()
            VoiceCompute.mark("Load " + name + " " + (fn ?? ""))
            c.computeUnits=VoiceCompute.units
            if let fn { c.functionName=fn }
            return try MLModel(contentsOf:dir.appendingPathComponent(name + ".mlmodelc"),configuration:c)
        }
    }

    init(coreMLDirectory dir: URL, host: HostTables, cancelled: () -> Bool = { false }) throws {
        self.host = host
        coreMLDirectory = dir
        H = host.hidden; chunks = host.cfg.talkerChunks; layersPerChunk = host.cfg.layers / host.cfg.talkerChunks
        let n = host.cfg.talkerChunks
        dec = try (0..<n).map { try Self.load(dir,"talker\($0)","decode",cancelled:cancelled) }
        // Only the immutable, verified application package is eligible for
        // reopening. A Files import may be replaced after initial admission.
        let bundled=ANEVocoder.mayReopen(dir)
        let staged=VoiceMemory.stagePrefill(available:VoiceMemory.available,immutable:bundled)
        predictorPending=staged
        if staged {
            pre=nil
            VoiceMemory.probe?.paths(staged:true)
        } else {
            pre=try (0..<n).map { try Self.load(dir,"talker\($0)","prefill",cancelled:cancelled) }
            cp=try Self.load(dir,"cp_ane",nil,cancelled:cancelled)
        }
        ttsPad = host.textProj([host.cfg.ttsPad])
        // The final graph may have consumed the remaining headroom.
        // Each layer holds both a key and a value array. Keep the running
        // budget available after the outstanding states are materialized.
        let bytesPerChunk = (host.cfg.layers / n) * 2 * KVStorage.count * MemoryLayout<Float16>.stride
        states = try dec.enumerated().map { i, model in
            guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
            try VoiceMemory.check(.running,reserving:(n-i)*bytesPerChunk,stage:.state)
            return model.makeState()
        }
        func f16(_ shape: [Int]) throws -> MLMultiArray {
            let a = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float16)
            memset(a.dataPointer, 0, shape.reduce(1, *) * 2)
            return a
        }
        let H = host.hidden, L = Self.LMAX, P = Self.P, HD = Self.HD
        let CH = host.cfg.cpHidden
        x = try f16([1, H]); cosA = try f16([1, HD]); sinA = try f16([1, HD]); mask = try f16([1, L])
        place = try f16([L, 1]); keep = try f16([L, 1]); e0 = try f16([1, CH]); cpHiddenIn = try f16([1, CH])
        px = try f16([P, H]); pcos = try f16([P, HD]); psin = try f16([P, HD]); pmask = try f16([P, L])
        pplace = try f16([L, P]); pkeep = try f16([L, 1])
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        try VoiceMemory.check(.running,stage:.state)
        resetStates()
        guard statesReady else { throw QwenANEError.invalid("unexpected talker state layout") }
    }

    @inline(__always) private static func p16(_ a: MLMultiArray) -> UnsafeMutablePointer<Float16> {
        a.dataPointer.assumingMemoryBound(to: Float16.self)
    }

    // Position-independent, shared by prefill and decode. Keep Double math.
    private static let ropeInverse: [Double] = (0..<(HD / 2)).map { i in
        1.0 / pow(1e6, Double(2 * i) / Double(HD))
    }

    private static func rope(_ pos: Int, _ c: UnsafeMutablePointer<Float16>, _ s: UnsafeMutablePointer<Float16>) {
        for i in 0..<(HD / 2) {
            let inv = ropeInverse[i]
            let a = Double(pos) * inv
            let cv = Float16(cos(a)), sv = Float16(sin(a))          // one rounding, like numpy float64 -> float16
            c[i] = cv; c[i + HD / 2] = cv; s[i] = sv; s[i + HD / 2] = sv
        }
    }

    /// Runs every chunk on the inputs already placed in `inputs` (each later chunk also gets the x_out/lo_out of the one before).
    private func runChunks(_ models: [MLModel]?, _ inputs: [String: MLMultiArray],
                           cancelled:()->Bool = { false }) throws -> MLFeatureProvider {
        var feed = inputs.mapValues { MLFeatureValue(multiArray: $0) }
        var out: MLFeatureProvider! = nil
        for c in 0..<chunks {
            if let models {
                out = try models[c].prediction(from: try MLDictionaryFeatureProvider(dictionary: feed), using: states[c])
            } else {
                // Discard a transient function before opening the next. The
                // matching decode graph owns MLState across both functions.
                out = try autoreleasepool {
                    let model=try Self.load(coreMLDirectory,"talker\(c)","prefill",cancelled:cancelled)
                    guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
                    try VoiceMemory.check(.running,stage:.prefill)
                    return try model.prediction(from:try MLDictionaryFeatureProvider(dictionary:feed),using:states[c])
                }
            }
            if let xo = out.featureValue(for: "x_out")?.multiArrayValue, let lo = out.featureValue(for: "lo_out")?.multiArrayValue {
                feed["x"] = MLFeatureValue(multiArray: xo); feed["lo"] = MLFeatureValue(multiArray: lo)
            }
        }
        return out
    }

    /// Whole prefill chunks that lie inside the prompt's voice-only prefix (the rows cannot be reused at a
    /// finer grain: the chunk grid is what keeps a restored prefix bit-identical to a fresh prefill).
    static func cacheableRows(_ p: Prompt) -> Int { min(p.prefixRows, p.T - 1) / P * P }

    /// No extra prefill model on a constrained, speaker-only prompt. Use
    /// the same causal T=1 graph, KV buffers, rotary positions and rounding
    /// as step(). This advances the prefix only: never sample or emit it.
    private func fillPrefixRows(_ prompt:Prompt, count:Int, cancelled:()->Bool) throws {
        let mp=Self.p16(mask), pl=Self.p16(place), kp=Self.p16(keep)
        for j in 0..<Self.LMAX { mp[j] = -10000; pl[j]=0; kp[j]=1 }
        let input=Self.p16(x)
        for row in 0..<count {
            guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
            if row % 8 == 0 { try VoiceMemory.check(.running,stage:.prefill) }
            let start=row*H
            for i in 0..<H { input[i]=Float16(prompt.embeds[start+i]) }
            try autoreleasepool {
                _ = try step(row,row == 0 ? nil:row-1)
            }
            guard Self.allFinite(logits) else { throw QwenANEError.nonFinite("talker prompt row") }
        }
    }

    /// Prefills rows 0..<T-1. With a usable cached prefix (`kv`) the first `kv.rows` rows are restored
    /// instead of computed; returns how many rows that was, and, when `p.voice` has none yet, a fresh
    /// snapshot of them for the caller to keep once the line proves finite.
    private func prefill(_ p: Prompt, cancelled: () -> Bool) throws -> (reused: Int, fresh: KVPrefix?) {
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        let H = self.H, L = Self.LMAX, P = Self.P, HD = Self.HD
        let n = p.T - 1                                   // the last row goes through decode
        let aligned = usePrefixCache && p.voice != nil ? Self.cacheableRows(p) : 0
        // Keep cached prefixes on the same 64-row grid. Preserve the fast
        // block path when a transient function can coexist with its scratch.
        if pre == nil, !usePrefixCache, n > 0,
           VoiceMemory.policy.conserve || (VoiceMemory.available ?? Int.max) < 768*VoiceMemory.mib {
            VoiceCompute.mark("Prefix on resident decoder")
            try fillPrefixRows(p,count:n,cancelled:cancelled)
            return (0,nil)
        }
        var s = 0
        var reused = 0
        if aligned > 0, let hit = p.voice?.kv, hit.rows == aligned, hit.matches(p.embeds), restoreKV(hit) {
            s = aligned; reused = aligned
        }
        while s < n {
            guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
            let rows = min(P, n - s)
            let xp = Self.p16(px)
            if rows < P { memset(xp + rows * H, 0, (P - rows) * H * 2) }
            p.embeds.withUnsafeBufferPointer { e in
                for i in 0..<(rows * H) { xp[i] = Float16(e[s * H + i]) }
            }
            if positionBlock != s {
                let mp = Self.p16(pmask), pl = Self.p16(pplace), kp = Self.p16(pkeep)
                let cp = Self.p16(pcos), sp = Self.p16(psin)
                memset(pplace.dataPointer, 0, L * P * 2)
                for i in 0..<L { kp[i] = 1 }
                for t in 0..<P {
                    let pos = s + t
                    Self.rope(pos, cp + t * HD, sp + t * HD)
                    for j in 0..<L { mp[t * L + j] = j <= pos ? 0 : -10000 }
                    if pos < L { pl[pos * P + t] = 1; kp[pos] = 0 }
                }
            }
            try autoreleasepool {
                _ = try runChunks(pre, ["x": px, "cos": pcos, "sin": psin, "mask": pmask, "place": pplace, "keep": pkeep],
                                  cancelled:cancelled)
            }
            positionBlock = s
            s += P
        }
        var fresh: KVPrefix? = nil
        if aligned > 0, reused == 0 {
            // Rows < aligned are never rewritten by later chunks (their one-hot `place` is 0 there), so the
            // state still holds exactly what the first chunks produced.
            fresh = snapshotKV(rows: aligned, embeds: Array(p.embeds[0..<(aligned * H)]))
        }
        return (reused, fresh)
    }

    // MARK: KV prefix snapshots (MLState read/write)

    private func stateNames() -> [(chunk: Int, name: String)] {
        let per = layersPerChunk
        return (0..<(per * chunks)).flatMap { i in ["k", "v"].map { (chunk: i / per, name: "\($0)\(i)") } }
    }

    /// MLState can supply a different mapping on each access. Never cache
    /// a state pointer or rely on a stride read outside the buffer callback.
    private static func access(_ a: MLMultiArray, rows: Int, _ op: KVStorage.Transfer) -> Bool {
        guard a.dataType == .float16, a.count == KVStorage.count,
              a.shape.map(\.intValue) == [KVStorage.heads, LMAX, HD] else { return false }
        return a.withUnsafeMutableBytes { raw, strides in
            KVStorage.apply(op, rows: rows, to: raw, strides: strides)
        }
    }

    /// One stale NaN can propagate through a masked slot. Fail closed if a
    /// state cannot be cleared, including during recovery after an ML error.
    private var statesReady = false
    func resetStates() {
        positionBlock = nil
        statesReady = false
        for (chunk, name) in stateNames() {
            let ok = states[chunk].withMultiArray(for: name) { a in
                Self.access(a, rows: Self.LMAX, .clear)
            }
            guard ok else { return }
        }
        statesReady = true
    }

    private func snapshotKV(rows: Int, embeds: [Float]) -> KVPrefix? {
        guard (1...Self.LMAX).contains(rows), embeds.count == rows * H else { return nil }
        var blocks: [Data] = []
        for (chunk, name) in stateNames() {
            var block = Data(count: KVStorage.heads * rows * Self.HD * 2)
            let ok = states[chunk].withMultiArray(for: name) { a in
                block.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                    Self.access(a, rows: rows, .save(dst))
                }
            }
            guard ok else { return nil }
            blocks.append(block)
        }
        return KVPrefix(rows: rows, embeds: embeds, buffers: blocks)
    }

    private func restoreKV(_ kv: KVPrefix) -> Bool {
        let names = stateNames()
        guard (1...Self.LMAX).contains(kv.rows), kv.embeds.count == kv.rows * H,
              kv.buffers.count == names.count,
              kv.buffers.allSatisfy({ $0.count == KVStorage.heads * kv.rows * Self.HD * 2 })
        else { return false }
        for (i, (chunk, name)) in names.enumerated() {
            let ok = states[chunk].withMultiArray(for: name) { a in
                kv.buffers[i].withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                    Self.access(a, rows: kv.rows, .restore(src))
                }
            }
            guard ok else { return false }
        }
        return true
    }

    /// One decode step of the row in `x` at position `pos`; fills `logits`, returns the hidden array.
    private func step(_ pos: Int, _ prevPos: Int?) throws -> MLMultiArray {
        let mp = Self.p16(mask), pl = Self.p16(place), kp = Self.p16(keep)
        if let q = prevPos { pl[q] = 0; kp[q] = 1 }
        mp[pos] = 0; pl[pos] = 1; kp[pos] = 0
        Self.rope(pos, Self.p16(cosA), Self.p16(sinA))
        let o = try runChunks(dec, ["x": x, "cos": cosA, "sin": sinA, "mask": mask, "place": place, "keep": keep])
        guard let lg = o.featureValue(for: "logits")?.multiArrayValue, let hid = o.featureValue(for: "hidden")?.multiArrayValue
        else { throw QwenANEError.invalid("talker outputs missing") }
        guard hid.count == H else { throw QwenANEError.invalid("talker hidden width") }
        try Self.read(lg, into: &logits)
        return hid
    }

    /// fp16 (or fp32) output array -> Float buffer
    private static func read(_ a: MLMultiArray, into out: inout [Float]) throws {
        let n = out.count
        guard n > 0, a.count == n, a.shape.last?.intValue == n,
              a.dataType == .float16 || a.dataType == .float32 else {
            throw QwenANEError.invalid("unexpected talker output layout")
        }
        let half = a.dataType == .float16
        // Hidden, logits and subcodes each use one row of scalars.
        // Use the strides of the actual mapping, even for padded outputs.
        try a.withUnsafeMutableBytes { raw,strides in
            let capacity = raw.count / (half ? 2 : 4)
            guard capacity > 0, let step = strides.last, step > 0,
                  n == 1 || step <= (capacity-1)/(n-1) else {
                throw QwenANEError.invalid("short talker output buffer")
            }
            if half {
                let p = raw.bindMemory(to:Float16.self)
                for i in 0..<n { out[i] = Float(p[i*step]) }
            } else {
                let p = raw.bindMemory(to:Float.self)
                for i in 0..<n { out[i] = p[i*step] }
            }
        }
    }

    private func setX(_ v: [Float]) {
        let xp = Self.p16(x)
        for i in 0..<H { xp[i] = Float16(v[i]) }
    }

    /// True when every value is a finite number (no NaN / Inf).
    static func allFinite(_ v: [Float]) -> Bool {
        for x in v where !x.isFinite { return false }
        return true
    }

    // All logits have already passed allFinite. The previous argmax used
    // strict >, so an earlier tie disqualifies EOS and a later tie does not.
    private static func eosLeads(_ row: [Float], _ eos: Int) -> Bool {
        guard row.indices.contains(eos) else { return false }
        let score = row[eos]
        for i in 0..<eos where row[i] >= score { return false }
        for i in (eos+1)..<row.count where row[i] > score { return false }
        return true
    }

    /// Test seam: poison the talker logits with NaN right after the step that follows this frame index.
    var injectNaNLogitsAtFrame: Int? = nil
    /// Test seam: poison the code predictor's sub-codes with NaN at this frame index.
    var injectNaNSubCodesAtFrame: Int? = nil

    /// Frames the KV window leaves after `promptRows` prompt rows.
    static func windowFrames(promptRows T: Int) -> Int { max(0, LMAX - T) }

    /// Generates frames until EOS, the cap, or `cancelled()`; `onFrame` gets each frame's 16 codes as they exist.
    /// A non-finite talker or unrecoverable code prediction resets the KV
    /// states before throwing. The next line starts with a clean context.
    func generate(prompt: Prompt, sampler: inout Sampler, eos: Int, maxNew: Int?,
                  cancelled: () -> Bool, onFrame: (Int, ArraySlice<Int64>) throws -> Void) throws -> GenResult {
        do {
            guard statesReady else { throw QwenANEError.invalid("talker state unavailable") }
            return try generateUnguarded(prompt: prompt, sampler: &sampler, eos: eos, maxNew: maxNew,
                                         cancelled: cancelled, onFrame: onFrame)
        } catch {
            resetStates()
            throw error
        }
    }

    /// CPU execution of the fp16 code predictor can return non-finite
    /// sub-codes on real inputs while zero-input graph checks still pass.
    /// Recompute only those 15 codes from the same verified weights. The
    /// talker, caller's sampler, frame position, KV and vocoder stay intact.
    private func subcodes(hidden: MLMultiArray, token: [Float], frame: Int,
                          vector: inout [Float], cf: inout [Float], cancelled: () -> Bool) throws -> [Int] {
        if injectNaNSubCodesAtFrame == frame {
            throw QwenANEError.nonFinite("injected invalid code predictor output")
        }
        try Self.read(hidden, into:&vector)
        guard Self.allFinite(vector) else { throw QwenANEError.nonFinite("talker hidden") }
        if let cp {
            // Materialize both inputs in the predictor's contiguous layout.
            // Never feed an alias into the previous model's internal buffers.
            let h = host.projectsForCodePredictor ? host.cpInput(vector) : vector
            let e = host.projectsForCodePredictor ? host.cpInput(token) : token
            guard h.count == cpHiddenIn.count, e.count == e0.count, h.count == e.count else {
                throw QwenANEError.invalid("code predictor input width")
            }
            let hp = Self.p16(cpHiddenIn), ep = Self.p16(e0)
            for i in h.indices { hp[i] = Float16(h[i]); ep[i] = Float16(e[i]) }
            let cpHidden = cpHiddenIn
            let co = try cp.prediction(from: try MLDictionaryFeatureProvider(dictionary: [
                    "hidden": MLFeatureValue(multiArray: cpHidden), "e0": MLFeatureValue(multiArray: e0)]))
            guard let ca = co.featureValue(for: "codes")?.multiArrayValue else { throw QwenANEError.invalid("cp codes missing") }
            try Self.read(ca, into: &cf)
            if let result = VoiceSubcodes.validated(cf) { return result }
            guard H == 1024, !host.projectsForCodePredictor else {
                throw QwenANEError.nonFinite("invalid code predictor output")
            }
            VoiceCompute.mark("Invalid fp16 code prediction")
            // Release the faulty graph before allocating any replacement
            // matrices. A cancelled setup retries from the same model path.
            self.cp = nil
        }
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        if recovered == nil {
            recovered = try ReferenceDialogueDecoder.CodePredictor(root:coreMLDirectory,host:host,cancelled:cancelled)
            VoiceCompute.mark("Accelerate code predictor ready")
        }
        guard let recovered else { throw QwenANEError.invalid("code predictor unavailable") }
        return try recovered.predict(hidden:vector,token:token,host:host,cancelled:cancelled)
    }

    private var shouldMapPredictor: Bool {
        #if os(iOS) && VOICE_NATIVE_ROWS && !targetEnvironment(simulator)
        guard H == 1024, !host.projectsForCodePredictor else { return false }
        let reserve=(VoiceMemory.Phase.running.rawValue+268)*VoiceMemory.mib + ANEVocoder.windowReserve
        return VoiceMemory.policy.conserve || (VoiceMemory.available ?? Int.max) < reserve
        #else
        return false
        #endif
    }

    private func generateUnguarded(prompt: Prompt, sampler: inout Sampler, eos: Int, maxNew: Int?,
                  cancelled: () -> Bool, onFrame: (Int, ArraySlice<Int64>) throws -> Void) throws -> GenResult {
        let H = self.H, L = Self.LMAX
        let T = prompt.T
        guard T > 0, T < L-8, prompt.embeds.count == T*H else {
            throw QwenANEError.invalid("prompt outside the ANE context window")
        }
        let requested = maxNew ?? effectiveMaxTokens(prompt.nTextTokens)
        guard requested > 0 else { throw QwenANEError.invalid("invalid frame limit") }
        let window = Self.windowFrames(promptRows: T)
        let cap = min(requested, window)
        let t0 = Date()
        VoiceCompute.mark("Prefill " + String(T))
        // A setting may have changed since opening this engine. Reclaim
        // optional graphs at this utterance boundary only. The release
        // routine never detaches graphs belonging to mutable imports.
        if pre != nil, VoiceMemory.policy.conserve { releaseOptionalGraphs() }
        if pre == nil {
            VoiceMemory.probe?.paths(staged:true)
            if cp != nil, VoiceMemory.policy.conserve ||
               (VoiceMemory.available ?? Int.max) < VoiceMemory.Phase.running.rawValue*VoiceMemory.mib + ANEVocoder.windowReserve {
                cp=nil
                predictorPending=true
            }
        }
        try VoiceMemory.check(.running,stage:.prefill)
        let (reused, freshPrefix) = try prefill(prompt,cancelled:cancelled)
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        if predictorPending {
            // Under pressure, use the existing FP16 mapped weights and
            // full-precision native row evaluator for the 15 residual codes.
            // Keep pending=true only on this reversible budget path. An
            // invalid predictor from subcodes() is never retried.
            if shouldMapPredictor {
                VoiceMemory.probe?.paths(mapped:true)
                if recovered == nil {
                    recovered=try ReferenceDialogueDecoder.CodePredictor(root:coreMLDirectory,host:host,cancelled:cancelled)
                    VoiceCompute.mark("Mapped code predictor for limited memory")
                }
            } else {
                recovered=nil
                cp=try Self.load(coreMLDirectory,"cp_ane",nil,cancelled:cancelled)
                predictorPending=false
            }
            guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        }
        try VoiceMemory.check(.running,stage:.decode)
        // decode mask: rows 0..T-2 visible, the rest hidden until written
        let mp = Self.p16(mask), pl = Self.p16(place), kp = Self.p16(keep)
        for j in 0..<L { mp[j] = j < T - 1 ? 0 : -10000; pl[j] = 0; kp[j] = 1 }
        setX(Array(prompt.embeds[((T - 1) * H)..<(T * H)]))
        VoiceCompute.mark("First decoding step")
        var hidden = try step(T - 1, nil)
        let prefillWall = Date().timeIntervalSince(t0)
        guard Self.allFinite(logits) else { throw QwenANEError.nonFinite("talker logits after prefill") }
        if let freshPrefix { prompt.voice?.kv = freshPrefix }      // only a prefix that produced finite logits is kept

        var pos = T
        var codes: [Int64] = []; codes.reserveCapacity(cap * 16)
        var hist: [Int] = []
        var stop = QwenStopReason.maxTokens
        var frames = 0
        // read() checks the mapping and overwrites every scalar before use.
        // Keep the two buffers per render, never across speakers or sessions.
        var hiddenRow = [Float](repeating: 0, count: H)
        var predictedRow = [Float](repeating: 0, count: 15)
        let t1 = Date()
        forcedPicks = []
        let capF = forced.map { min(cap, $0.count) } ?? cap
        for f in 0..<capF {
            // one autoreleasepool per frame: Core ML outputs and feature providers are autoreleased
            let done: Bool = try autoreleasepool {
                if cancelled() { stop = .cancelled; return true }
                var g0 = logits.withUnsafeBufferPointer { sampler.sample($0.baseAddress!, history: hist) }
                let ownG0 = g0
                if let fc = forced { g0 = fc[f][0] }
                if forced == nil && (g0 == eos || (eosOnArgmax && Self.eosLeads(logits,eos))) {
                    stop = .eos
                    return true
                }
                guard g0 >= 0, g0 < QwenVoiceFiles.codebookSize else { throw QwenANEError.nonFinite("first-codebook code \(g0) outside the vocoder's range") }
                // codecRow returns a fresh fp32 row. Reuse it after prediction.
                var e = host.codecRow(g0)
                // The fallback predictor owns its scratch KV. A real stop in
                // that path leaves the talker exactly as at the frame boundary.
                let usingFallback = cp == nil
                var subs: [Int]
                do {
                    subs = try subcodes(hidden:hidden,token:e,frame:f,
                                        vector:&hiddenRow,cf:&predictedRow,cancelled:cancelled)
                } catch LocalMandarin.Issue.cancelled where usingFallback && cancelled() {
                    stop = .cancelled; return true
                }
                if cancelled() { stop = .cancelled; return true }
                if let fc = forced { forcedPicks.append([ownG0] + subs); subs = Array(fc[f][1...]) }
                // next talker input (fp32 sum, one fp16 rounding)
                // same fp32 summation order as qonnx.Host.code_sum(g0, subs) + tts_pad
                try host.addPredictedCodes(subs,to:&e)
                for i in 0..<H { e[i] += ttsPad[i] }
                setX(e)
                hidden = try step(pos, pos - 1)
                if injectNaNLogitsAtFrame == f { logits[5] = .nan }
                guard Self.allFinite(logits) else { throw QwenANEError.nonFinite("talker logits at frame \(f)") }
                if cancelled() { stop = .cancelled; return true }
                codes.append(Int64(g0)); for k in 0..<15 { codes.append(Int64(subs[k])) }
                hist.append(g0)
                pos += 1; frames += 1
                #if VOICE_DIAGNOSTICS
                if frames == 1 || frames % 8 == 0 { VoiceCompute.mark("Frame " + String(frames)) }
                #endif
                try onFrame(frames, codes[(codes.count - 16)...])
                return false
            }
            if done { break }
        }
        if stop == .maxTokens && forced == nil && cap < requested { stop = .contextFull }   // the KV window, not the token cap, ended it
        return GenResult(codes: codes, frames: frames, stop: stop, promptLen: T,
                         prefillWall: prefillWall, loopWall: Date().timeIntervalSince(t1), prefixRowsReused: reused)
    }
}
#else
/// x86_64 macOS slice: Xcode compiles package targets for Intel even when the app is arm64-only,
/// and Float16 (the ANE models' I/O type) doesn't exist there. There's no Neural Engine on Intel
/// either, so the engine simply refuses to load.
@available(iOS 18.0, macOS 15.0, *)
final class ANETalkerEngine {
    static let LMAX = 1024
    var forced: [[Int]]? = nil
    private(set) var forcedPicks: [[Int]] = []
    var injectNaNLogitsAtFrame: Int? = nil
    var injectNaNSubCodesAtFrame: Int? = nil
    var usePrefixCache = true
    /// Also stop when the raw (unsampled) argmax is EOS, not only when EOS is drawn.
    var eosOnArgmax = true
    init(coreMLDirectory dir: URL, host: HostTables, cancelled: () -> Bool = { false }) throws {
        throw QwenANEError.invalid("the Neural Engine voice needs a Mac with Apple silicon")
    }
    static func allFinite(_ v: [Float]) -> Bool { v.allSatisfy { $0.isFinite } }
    func resetStates() {}
    static func windowFrames(promptRows T: Int) -> Int { max(0, LMAX - T) }
    static func cacheableRows(_ p: Prompt) -> Int { 0 }
    func generate(prompt: Prompt, sampler: inout Sampler, eos: Int, maxNew: Int?,
                  cancelled: () -> Bool, onFrame: (Int, ArraySlice<Int64>) throws -> Void) throws -> GenResult {
        throw QwenANEError.invalid("the Neural Engine voice needs a Mac with Apple silicon")
    }
}
#endif
#endif
