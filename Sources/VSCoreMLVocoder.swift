// Adapted from TinyTrashLabs/gloam-voice-studio (GitHub)
// Sources/QwenANE/CoreMLVocoder.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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

/// Split streaming vocoder (the "final gated path" of render_fast.py --vocoder ane):
///   head     codes -> hidden, Swift/Accelerate on the CPU, exact streaming (VocoderHead)
///   upF      Core ML fp32, CPU only: hidden window (1,1024,W) -> (1,1536,4W)   [W = 12 first chunk, 20 after]
///   upMall   Core ML fp16, ANE (cpuAndNeuralEngine): (1,1536,4W) -> waveform (1,1,W*1920)
/// Both are fixed-shape multifunction models ("w12", "w20"). Core ML's CPU (BNNS) path traps on
/// enumerated shapes, and a device can fall back to the CPU. A Swift error is recoverable,
/// a platform trap during the first prediction is not. Refuse legacy upMall before loading.
/// Default blocks use 12 new frames and 8 left frames. For a cold
/// [8,12,10] stream, w12 covers 0..<8 and w20 covers 0..<20. Later
/// w20 windows keep the full ten-frame causal context and add ten frames.
///
/// `begin(context:)` primes the head with the voice's reference codes (their audio is dropped), the
/// way upstream's ICL decode does. Without it the vocoder starts cold and the first word comes out
/// wrong: a first word pitched an octave high, heard as a voice crack. The primed state is cached
/// per voice, so only the first line of a voice pays for it.
@available(iOS 18.0, macOS 15.0, *)
final class ANEVocoder {
    static let C = 12, L = 8
    private let head: VocoderHead
    private struct WindowGraphs {
        let filter:MLModel
        let upsampler:MLModel
    }
    private let graphRoot:URL
    private let reloadable:Bool
    private var firstWindow:WindowGraphs?
    private var nextWindow:WindowGraphs?
    // Rounded sizes of upF and upMall in the verified 0.6B application
    // package. These are admission reserves, not measured resident sizes.
    private static let filterReserve=123*VoiceMemory.mib
    private static let upsamplerReserve=80*VoiceMemory.mib
    static let windowReserve=filterReserve+upsamplerReserve
    private let in12: MLMultiArray, in20: MLMultiArray
    private var hist = [Float](repeating: 0, count: 1024 * ANEVocoder.L)    // channel-major, 8 or 10 frames
    private var pending: [Int64] = []          // caller thread only (frames not yet submitted as a chunk)
    /// Frames per chunk, in order; the last entry repeats. Every entry is 1...12 (a window holds 12 new frames and
    /// a short chunk is zero-padded on the right, which is causal and changes none of its samples). The default is
    /// whole 12-frame chunks. Set between lines; caller thread only.
    var chunkSchedule: [Int] = [ANEVocoder.C]
    private var chunkIndex = 0                 // caller thread only: chunks submitted this line
    private var unprimedFirstChunk = false     // caller thread only: the next chunk has no left context
    private var wantFrames: Int {
        if unprimedFirstChunk { return chunkSchedule.first == Self.L ? Self.L : Self.C }
        if chunkSchedule.isEmpty { return Self.C }

        return min(Self.C, max(1, chunkSchedule[min(chunkIndex, chunkSchedule.count - 1)]))
    }
    private var first = true
    private var wav: [Float] = []
    private var primed: [[Int64]: (head: VocoderHead.State, hist: [Float])] = [:]   // per voice reference
    private var primedOrder: [[Int64]] = []    // least recently used first; `primed` never holds more than `maxPrimed`
    static let maxPrimed = 4
    /// Number of primed voice states held (read on the vocoder queue).
    var primedCount: Int { queue.sync { primed.count } }
    /// Wall seconds spent decoding (head + upsamplers) since `resetStats`; read after `finish()`/`drain()`.
    private(set) var wall = 0.0
    /// When true, chunks decode on `queue` while the caller keeps generating. Every touch of the head,
    /// `hist`, `first`, `wav`, `primed` and `wall` happens on that queue (or inline when false).
    var overlap = true
    private let queue = DispatchQueue(label: "qwen.ane.vocoder", qos: .userInitiated)
    private let errLock = NSLock()
    private var firstError: Error?
    private(set) var waitWall = 0.0
    /// Streaming hook: each decoded chunk (up to 12 x 1920 samples, the exact samples `finish()` later returns)
    /// right after it is decoded, in order, on the vocoder queue (or inline when `overlap` is off). Set it
    /// between lines; it must not block. nil (the default) changes nothing about the returned audio.
    var onChunk: (([Float]) -> Void)?

    static func mayReopen(_ dir:URL) -> Bool {
        guard dir.isFileURL, let model=BundledDialogueModel.application.location() else { return false }
        let graphs=model.appendingPathComponent("coreml",isDirectory:true)
        return dir.path == graphs.path && SharedModelStore.isDirectory(graphs)
    }

    private static func openWindow(in dir:URL,first:Bool,staged:Bool,
                                   cancelled:()->Bool) throws -> WindowGraphs {
        func load(_ name:String,_ units:MLComputeUnits,_ function:String?,reserve:Int) throws -> MLModel {
            guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
            if staged {
                try VoiceMemory.check(.running,estimating:reserve,stage:.vocoder)
            } else {
                try VoiceMemory.check(.loading,stage:.vocoder)
            }
            VoiceCompute.mark("Load " + name + " " + (function ?? ""))
            return try autoreleasepool {
                let config=MLModelConfiguration()
                config.computeUnits=units
                if let function { config.functionName=function }
                return try MLModel(contentsOf:dir.appendingPathComponent(name+".mlmodelc"),configuration:config)
            }
        }
        let width=first ? "12":"20"
        let function="w"+width
        let combined=FileManager.default.fileExists(atPath:dir.appendingPathComponent("upF.mlmodelc").path)
        let filter=try load(combined ? "upF":"upF_"+width,.cpuOnly,combined ? function:nil,reserve:windowReserve)
        let upsampler=try load("upMall",VoiceCompute.units,function,reserve:upsamplerReserve)
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        try VoiceMemory.check(.running,stage:.vocoder)
        return WindowGraphs(filter:filter,upsampler:upsampler)
    }

    init(modelsDirectory: URL, cancelled: () -> Bool = { false }) throws {
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        head = try VocoderHead(dir: modelsDirectory.appendingPathComponent("vochead").path)
        let dir = modelsDirectory.appendingPathComponent("coreml")
        graphRoot=dir
        let immutable=Self.mayReopen(dir)
        reloadable=immutable
        guard Self.functions(of:dir.appendingPathComponent("upMall.mlmodelc")).isSuperset(of:["w12","w20"]) else {
            throw QwenANEError.invalid("fixed vocoder windows required")
        }
        if VoiceMemory.stagePrefill(available:VoiceMemory.available,immutable:immutable) {
            VoiceMemory.probe?.paths(staged:true)
        } else {
            firstWindow=try Self.openWindow(in:dir,first:true,staged:false,cancelled:cancelled)
            nextWindow=try Self.openWindow(in:dir,first:false,staged:false,cancelled:cancelled)
        }
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        in12 = try MLMultiArray(shape: [1, 1024, 12], dataType: .float32)
        in20 = try MLMultiArray(shape: [1, 1024, 20], dataType: .float32)
        // The first real chunk fills every logical cell via VocoderWindow.write.
        // Do not run either upsampler on a synthetic silent window.
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
    }

    // Decoder-queue only (or the serial producer when overlap is off).
    // w12 is used just once at a cold start. Do not open w20 until a real
    // continuation exists. Never discard history or pad a window to fake it.
    private func graphs(first:Bool) throws -> WindowGraphs {
        if let ready=first ? firstWindow : nextWindow { return ready }
        guard reloadable else { throw QwenANEError.invalid("vocoder graphs unavailable") }
        VoiceMemory.probe?.paths(staged:true)
        if VoiceMemory.policy.conserve || (VoiceMemory.available ?? Int.max) < 512*VoiceMemory.mib {
            if first { nextWindow=nil } else { firstWindow=nil }
        }
        let ready=try Self.openWindow(in:graphRoot,first:first,staged:true,
                                      cancelled:{ self.takeErrorIfAny() != nil })
        if first { firstWindow=ready } else { nextWindow=ready }
        return ready
    }

    /// The engine lock excludes a producer while the decoder queue drains.
    func releaseOptionalGraphs() {
        guard reloadable else { return }
        queue.sync { firstWindow=nil; nextWindow=nil }
    }

    /// Drops the primed per-voice states; the next line of each voice primes again.
    func dropCaches() { queue.sync { primed.removeAll(); primedOrder.removeAll() } }

    func resetStats() { drain(); wall = 0; waitWall = 0 }

    /// Runs `work` on the vocoder queue (overlap) or inline, in submission order; the first error is kept.
    private func submit(_ work: @escaping () throws -> Void) {
        // DispatchQueue does not inherit the producer's task-local probe.
        // Retain the request's sealed recorder, never the owning UI.
        let probe=VoiceMemory.probe
        let run = { [self] in
            errLock.lock(); let failed = firstError != nil; errLock.unlock()
            if failed { return }
            do { try VoiceMemory.$probe.withValue(probe) { try work() } }
            catch { errLock.lock(); if firstError == nil { firstError = error }; errLock.unlock() }
        }
        if overlap { queue.async(execute: run) } else { run() }
    }

    /// Blocks until everything submitted so far has run.
    func drain() { if overlap { queue.sync {} } }

    /// Only the producer calls this. Mark the line before waiting so queued chunks
    /// can skip expensive work. Do not rearm the queue or its hook until it is idle.
    func abandon() {
        errLock.lock()
        if firstError == nil { firstError = LocalMandarin.Issue.cancelled }
        errLock.unlock()
        pending = []
        queue.sync { wav = []; head.reset() }
        _ = takeError()
    }

    private func takeError() -> Error? {
        errLock.lock(); defer { errLock.unlock() }
        let e = firstError; firstError = nil; return e
    }

    /// Starts a line. `context` is the voice's reference codes, frame-major (T x 16). With `overlap`
    /// the (possibly slow, first-line) priming runs on the vocoder queue, ahead of the first chunk.
    ///
    /// `continuation` (frame-major codes, the part just before this line in the same break) is streamed through
    /// the head after the voice's primed state, its audio dropped: the line then decodes as the next frames of
    /// what was just played, the way upstream decodes a continuation [reference ; previous ; line] in one pass.
    func begin(context: [Int64]?, continuation: [Int64]? = nil) {
        drain(); _ = takeError()
        pending = []; pending.reserveCapacity(Self.C * 16)
        chunkIndex = 0
        unprimedFirstChunk = VocoderWindow.startsCold(reference:(context?.count ?? 0)/16,
                                                       continuation:(continuation?.count ?? 0)/16)
        waitWall = 0
        // A live policy change applies at a line boundary, not in the
        // middle of a prediction. Keep a matching width for short replies.
        if reloadable && VoiceMemory.policy.conserve {
            let cold=unprimedFirstChunk
            queue.sync { if cold { nextWindow=nil } else { firstWindow=nil } }
        }
        submit { [self] in
            for input in [context,continuation].compactMap({ $0 }) {
                guard input.count % 16 == 0, input.count <= 16*1024,
                      input.allSatisfy({ $0 >= 0 && $0 < QwenVoiceFiles.codebookSize }) else {
                    throw QwenANEError.invalid("invalid vocoder history")
                }
            }
            beginOnQueue(context: context)
            if let cont = continuation, cont.count >= 16 { continueOnQueue(cont) }
        }
    }

    /// Runs `codes` through the head from the current state and makes their last hidden frames the upsampler's
    /// left context. Their audio is never produced.
    private func continueOnQueue(_ codes: [Int64]) {
        let T = codes.count / 16, L = Self.L
        if first && T < L { return }      // no primed history to extend: the line starts cold, as without it
        let h = codes.withUnsafeBufferPointer { head.process(codes: $0.baseAddress!, frames: T) }
        if T >= L {
            for c in 0..<1024 { for j in 0..<L { hist[c * L + j] = h[(T - L + j) * 1024 + c] } }
        } else {
            // fewer than 8 new frames: shift the history left and append them
            for c in 0..<1024 {
                for j in 0..<(L - T) { hist[c * L + j] = hist[c * L + j + T] }
                for j in 0..<T { hist[c * L + L - T + j] = h[j * 1024 + c] }
            }
        }
        first = false
    }

    private func beginOnQueue(context: [Int64]?) {
        wav = []
        if let ctx = context, ctx.count / 16 >= Self.L {
            let p: (head: VocoderHead.State, hist: [Float])
            if let hit = primed[ctx] {
                p = hit
                if let i = primedOrder.firstIndex(of: ctx) { primedOrder.remove(at: i) }
            } else {
                p = prime(ctx); primed[ctx] = p
                while primed.count >= Self.maxPrimed + 1, let old = primedOrder.first {
                    primedOrder.removeFirst(); primed[old] = nil
                }
            }
            primedOrder.append(ctx)
            head.state = p.head; hist = p.hist; first = false
            return
        }
        head.reset()
        hist = [Float](repeating: 0, count: 1024 * Self.L)
        first = true
    }

    /// Runs the reference codes through the head once (no upsampler: their audio is never kept) and
    /// returns the state a line then starts from: head K/V + conv history, and the upsampler's
    /// 8-frame left context = the reference's last 8 hidden frames. Identical to streaming the
    /// reference ahead of the line and dropping its audio.
    private func prime(_ ctx: [Int64]) -> (head: VocoderHead.State, hist: [Float]) {
        let T = ctx.count / 16, L = Self.L
        head.reset()
        let h = ctx.withUnsafeBufferPointer { head.process(codes: $0.baseAddress!, frames: T) }
        var hs = [Float](repeating: 0, count: 1024 * L)
        for c in 0..<1024 { for j in 0..<L { hs[c * L + j] = h[(T - L + j) * 1024 + c] } }
        return (head.state, hs)
    }

    /// Adds the 16 codes for a frame. Dispatch only after a complete scheduled block.
    func push(frame: ArraySlice<Int64>) throws {
        if let e = takeErrorIfAny() { throw e }
        guard frame.count == 16, frame.allSatisfy({ $0 >= 0 && $0 < QwenVoiceFiles.codebookSize }) else {
            throw QwenANEError.invalid("vocoder frame has a code outside 0..<\(QwenVoiceFiles.codebookSize)")
        }
        pending.append(contentsOf: frame)
        if pending.count == wantFrames * 16 { submitPending() }
    }

    private func takeErrorIfAny() -> Error? {
        errLock.lock(); defer { errLock.unlock() }
        return firstError
    }

    private func submitPending() {
        let codes = pending
        pending.removeAll(keepingCapacity: true)
        // Capture this on the producer. Neither chunkIndex nor the
        // schedule can be consulted later from the decoder queue.
        let extend = chunkIndex == 1 && codes.count == 12*16 && chunkSchedule == [8,12,10]
        chunkIndex += 1
        unprimedFirstChunk = false
        submit { [self] in try chunk(codes, extend:extend) }
    }

    /// Flushes the partial last chunk and returns the whole line (frames * 1920 samples).
    /// Waits for the queue to drain (`waitWall` is how long that took) and rethrows the first decode error.
    func finish(cancelled: () -> Bool = { false }) throws -> [Float] {
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        if !pending.isEmpty { submitPending() }
        let w0 = ProcessInfo.processInfo.systemUptime
        if overlap {
            // The stop probe owns producer state. Never call it on the decoder.
            let done = DispatchSemaphore(value: 0)
            queue.async { done.signal() }
            while done.wait(timeout: .now() + .milliseconds(20)) == .timedOut {
                if cancelled() { throw LocalMandarin.Issue.cancelled }
            }
        }
        waitWall = ProcessInfo.processInfo.systemUptime - w0
        if let e = takeError() { throw e }
        guard !cancelled() else { throw LocalMandarin.Issue.cancelled }
        var out: [Float] = []
        queue.sync { out = wav; wav = []; head.reset() }      // hands the buffer over on the owning queue
        return out
    }

    /// `codes` is frame-major (frames x 16). Returns 24 kHz mono float samples (frames * 1920).
    func decode(codes: [Int64], frames n: Int, context: [Int64]? = nil) throws -> [Float] {
        guard (0...1024).contains(n), codes.count == n*16 else {
            throw QwenANEError.invalid("invalid vocoder sequence")
        }
        begin(context: context)
        do {
            for f in 0..<n { try push(frame: codes[(f * 16)..<(f * 16 + 16)]) }
            return try finish()
        } catch { abandon(); throw error }
    }

    // MARK: one chunk

    private func chunk(_ codes: [Int64], extend:Bool) throws {
        let w0 = ProcessInfo.processInfo.systemUptime
        let n = codes.count / 16, C = Self.C, L = Self.L
        guard (1...C).contains(n), codes.count == n*16 else {
            throw QwenANEError.invalid("invalid vocoder chunk")
        }
        let h = codes.withUnsafeBufferPointer { head.process(codes: $0.baseAddress!, frames: n) }    // n x 1024
        let win = first ? in12 : in20
        let ctx = first ? 0 : (hist.count == 1024*10 ? 10 : L)
        // First w12, then w20 with either 8 or 10 real history frames.
        let copied = win.withUnsafeMutableBytes { raw, strides in
            VocoderWindow.write(h,channels:1024,frames:n,context:ctx,strides:strides,
                                into:raw.bindMemory(to:Float.self),history:&hist,extend:extend)
        }
        guard copied else { throw QwenANEError.invalid("unexpected vocoder context strides") }
        if let e = takeErrorIfAny() { throw e }
        let out = try predict(window: win, first: first, context:ctx, frames:n)
        if let e = takeErrorIfAny() { throw e }
        guard out.count == n*1920 else { throw QwenANEError.invalid("short vocoder window") }
        wav.append(contentsOf: out)
        onChunk?(out)
        first = false
        wall += ProcessInfo.processInfo.systemUptime - w0
    }

    /// The function names a compiled model declares (its metadata.json `functions`); empty for a
    /// single-function model.
    static func functions(of model: URL) -> Set<String> {
        guard let d = try? Data(contentsOf: model.appendingPathComponent("metadata.json")),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]],
              let fs = j.first?["functions"] as? [[String: Any]] else { return [] }
        return Set(fs.compactMap { $0["name"] as? String })
    }

    /// Return the new samples only, excluding the existing left context.
    private func predict(window: MLMultiArray, first: Bool, context:Int, frames:Int) throws -> [Float] {
        try autoreleasepool {
            let ctx = first ? 0 : context
            let pair=try graphs(first:first)
            let x = try pair.filter.prediction(from: MLDictionaryFeatureProvider(dictionary: ["hidden": window]))
            guard let xv = x.featureValue(for: "x") else { throw QwenANEError.invalid("upF: no output x") }
            if let e = takeErrorIfAny() { throw e }
            let y = try pair.upsampler.prediction(from: MLDictionaryFeatureProvider(dictionary: ["x": xv]))
            guard let wv = y.featureValue(for: "wav")?.multiArrayValue else { throw QwenANEError.invalid("upMall: no output wav") }
            guard wv.dataType == .float32 else { throw QwenANEError.invalid("upMall wav is not float32") }
            let shape = wv.shape.map { $0.intValue }
            let count = wv.count
            // The pointer callback's strides may differ from a prior property
            // read. Consume the current layout without mutating the waveform.
            let samples = wv.withUnsafeMutableBytes { raw, strides in
                VocoderWindow.samples(UnsafeBufferPointer(raw.bindMemory(to:Float.self)),
                                      shape:shape,strides:strides,context:ctx,count:count,frames:frames)
            }
            guard let samples else { throw QwenANEError.invalid("unexpected waveform output layout") }
            return samples
        }
    }
}
#endif
