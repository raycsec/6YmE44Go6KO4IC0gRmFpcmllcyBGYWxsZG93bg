// Adapted from TinyTrashLabs/gloam-voice-studio (GitHub)
// Sources/QwenANE/Audio.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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

import Foundation
#if os(iOS) && !targetEnvironment(simulator)
import os
import Darwin
#endif

/// Only fresh kernel readings may grant admission. The values kept for the
/// settings screen are observations, never a source of future permissions.
enum VoiceMemory {
    enum Issue: Error { case pressure }
    static let mib = 1 << 20

    struct Policy: Sendable, Equatable {
        static let relaxedKey="ReaderRelaxedSpeechMemory"
        static let extendedKey="ReaderUseExtendedMemory"
        let relaxed:Bool
        let conserve:Bool
        var tolerance:Int { relaxed ? 1024*mib : 0 }

        static var current:Self {
            let settings=UserDefaults.standard
            return Self(relaxed:settings.bool(forKey:relaxedKey),
                        conserve:settings.object(forKey:extendedKey) != nil && !settings.bool(forKey:extendedKey))
        }
    }
    // A worker and its graph loader must share one policy. Preference changes
    // only apply to the next utterance. No defaults access in the frame loop.
    static var policy:Policy { probe?.policy ?? .current }

    enum Phase: Int {
        // On the native path cold is a cache-reclamation target only.
        // An unsealed source must still fit the full non-reopenable set.
        #if os(iOS) && arch(arm64) && VOICE_NATIVE_ROWS && !targetEnvironment(simulator)
        case cold = 1536, full = 2048, predictor = 224
        #else
        case cold = 2048, predictor = 960
        #endif
        case loading = 512, talker = 608, speaker = 320, running = 160
    }
    // A read-only cold load needs at least one mandatory decode function
    // (the larger weight file is 427 MiB, plus scratch and operating room).
    // Check each subsequent graph and remaining KV allocation independently
    // against fresh OS credit. Never deduct already resident weights twice.
    static func admission(resident:Bool, immutable:Bool) -> Phase {
        if resident { return .running }
        #if os(iOS) && arch(arm64) && VOICE_NATIVE_ROWS && !targetEnvironment(simulator)
        return immutable ? .talker : .full
        #else
        return .cold
        #endif
    }

    enum Stage: String, Sendable {
        case admission, verification, encoder, reference, host, vocoder, decode, prefill
        case predictor, state, synthesis, recovery, audio
    }
    enum Reason: String, Sendable {
        case budget, warning, cooldown, fft
    }

    struct Reading: Sendable, Equatable {
        var stage: Stage
        var available: Int?
        var required: Int
        var footprint: Int?
        var peak: Int?
        var lowest: Int?
        var reason: Reason?
        var staged = false
        var mapped = false
        // Local UI only. Do not change the MLM1 interchange schema.
        var beforeVerification:Int?
        var afterVerification:Int?
        var estimate:Int?
        var tolerance=0
        var conserve=false

        var fields: String {
            func bytes(_ count:Int?) -> String { count.map(String.init) ?? "na" }
            return "MLM1 stage=\(stage.rawValue) available=\(bytes(available))"
                + " required=\(required) footprint=\(bytes(footprint)) peakSample=\(bytes(peak)) lowSample=\(bytes(lowest))"
                + " reason=\(reason?.rawValue ?? "none") staged=\(staged ? 1 : 0) mapped=\(mapped ? 1 : 0)"
        }
    }

    /// One recorder per request. A retired trial cannot publish to a new
    /// one, even when Core ML returns from a slow, non-cancellable open.
    final class Probe: @unchecked Sendable {
        private let lock=NSLock()
        private var row:Reading?
        private var lastFootprint:TimeInterval?
        private var sealed=false
        private var staged=false
        private var mapped=false
        let policy:Policy
        init(policy:Policy = .current) { self.policy=policy }

        var reading:Reading? {
            lock.lock(); defer { lock.unlock() }
            return row
        }
        func close() {
            lock.lock(); defer { lock.unlock() }
            sealed=true
        }
        func paths(staged:Bool=false,mapped:Bool=false) {
            lock.lock(); defer { lock.unlock() }
            guard !sealed else { return }
            self.staged = self.staged || staged
            self.mapped = self.mapped || mapped
            row?.staged=self.staged
            row?.mapped=self.mapped
        }
        // Bracket only a real model digest pass, not a reused verification.
        func verification(start:Bool) {
            let footprint=VoiceMemory.footprint()
            let available=VoiceMemory.available
            lock.lock(); defer { lock.unlock() }
            guard !sealed, var sample=row, sample.reason == nil else { return }
            if start { sample.beforeVerification=footprint }
            else { sample.afterVerification=footprint }
            if let footprint {
                sample.footprint=footprint
                sample.peak=max(sample.peak ?? 0,footprint)
            }
            if let available {
                sample.available=available
                sample.lowest=min(sample.lowest ?? available,available)
            }
            row=sample
        }
        func sample(_ stage:Stage, available:Int?, required:Int, estimate:Int?=nil, reason:Reason?=nil,
                    measure:()->Int? = VoiceMemory.footprint) {
            let time=ProcessInfo.processInfo.systemUptime
            lock.lock(); defer { lock.unlock() }
            guard !sealed, row?.reason == nil else { return }
            var peak=row?.peak, low=row?.lowest, footprint=row?.footprint
            if let available { low=min(available,low ?? available) }
            // task_info is relatively expensive, so do not run it on every
            // decoder check. Always sample transitions and failed checks.
            if reason != nil || stage != row?.stage || time-(lastFootprint ?? -1) >= 0.25 {
                lastFootprint=time
                footprint=measure()
                if let bytes=footprint { peak=max(peak ?? 0,bytes) }
            }
            row=Reading(stage:stage,available:available,required:required,footprint:footprint,peak:peak,
                        lowest:low,reason:reason,staged:staged,mapped:mapped,
                        beforeVerification:row?.beforeVerification,afterVerification:row?.afterVerification,
                        estimate:estimate,tolerance:policy.tolerance,conserve:policy.conserve)
        }
        func warning() {
            let previous=reading
            sample(previous?.stage ?? .admission,available:VoiceMemory.available,
                   required:previous?.required ?? 0,estimate:previous?.estimate,reason:.warning)
        }
    }
    @TaskLocal static var probe:Probe?

    static var available:Int? {
        #if os(iOS) && !targetEnvironment(simulator)
        Int(clamping:os_proc_available_memory())
        #else
        nil
        #endif
    }

    static func footprint() -> Int? {
        #if os(iOS) && !targetEnvironment(simulator)
        var info=task_vm_info_data_t()
        let capacity=MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride
        var count=mach_msg_type_number_t(capacity)
        let status=withUnsafeMutablePointer(to:&info) { ptr in
            ptr.withMemoryRebound(to:integer_t.self,capacity:capacity) {
                task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count)
            }
        }
        guard status==KERN_SUCCESS,info.phys_footprint>0 else { return nil }
        return Int(clamping:info.phys_footprint)
        #else
        return nil
        #endif
    }

    // Headroom is a fresh OS measurement, never a synthetic +1 GiB credit.
    // Only estimated model residency receives the user's single allowance.
    // Concrete PCM / KV bytes, the running reserve and predictor working
    // storage remain mandatory, even for the most permissive policy.
    struct Demand {
        let estimate:Int
        let required:Int
        init?(_ phase:Phase, pending:Int, extra:Int, policy:Policy) {
            let base=phase.rawValue*mib
            guard pending>=0,extra>=0,pending<=Int.max-base,extra<=Int.max-base-pending else { return nil }
            estimate=base+pending+extra
            let working=(phase == .predictor ? base : Phase.running.rawValue*mib)+pending
            required=max(working,estimate-policy.tolerance)
        }
    }
    static func floor(_ phase:Phase) -> Int {
        Demand(phase,pending:0,extra:0,policy:policy)?.required ?? Int.max
    }
    static func enough(_ bytes:Int, for phase:Phase, reserving pending:Int=0) -> Bool {
        guard let demand=Demand(phase,pending:pending,extra:0,policy:policy) else { return false }
        return bytes>=demand.required
    }
    static func check(_ phase:Phase, reserving pending:Int=0, estimating extra:Int=0,
                      stage:Stage = .admission) throws {
        let request=Demand(phase,pending:pending,extra:extra,policy:policy)
        let bytes=available
        let ok=request.map { demand in bytes.map { $0>=demand.required } ?? true } ?? false
        probe?.sample(stage,available:bytes,required:request?.required ?? Int.max,
                      estimate:request?.estimate,reason:ok ? nil:.budget)
        if !ok { throw Issue.pressure }
    }

    /// Unshared weights for both 0.6B prefill functions can total 847 MiB.
    /// Keep a further 267 MiB for the predictor, 112 MiB for K/V and space
    /// for its inputs, framework scratch and at least 160 MiB while running.
    static func stagePrefill(available:Int?, immutable:Bool) -> Bool {
        guard immutable else { return false }
        if policy.conserve { return true }
        guard let available else { return false }
        return available < 1_600*mib
    }
    /// A real memory warning merits a longer pause than a rejected estimate.
    /// A deliberate retry can proceed once the short quiet period elapsed
    /// and a new reading proves there is space. Never spin on a low reading.
    struct Backoff: Sendable {
        let at:TimeInterval
        let warning:Bool
        var until:TimeInterval { at + (warning ? 30:10) }
        func blocks(at now:TimeInterval, manual:Bool, available:Int?, phase:Phase) -> Bool {
            guard now < until else { return false }
            guard manual, now-at >= (warning ? 3:1), let available else { return true }
            return !VoiceMemory.enough(available,for:phase)
        }
    }
}

/// Greedy sub-codes are integers even when exported as fp16. Clamping a
/// corrupt prediction to a table edge can turn a silent failure into noise.
enum VoiceSubcodes {
    static func validated(_ values: [Float]) -> [Int]? {
        guard values.count == 15, values.allSatisfy({
            $0.isFinite && $0 >= 0 && $0 < 2048 && $0 == $0.rounded()
        }) else { return nil }
        return values.map { Int($0) }
    }
}

/// Shared by the reader, the on-device audition and the derived audio cache.
/// Pitch, playback speed and volume are applied later by the mixer.
struct VoiceRenderProfile: Equatable, Sendable {
    let temperature: Double
    let topK: Int
    let repetition: Float
    let eosOnArgmax: Bool
    let capPauses: Bool

    static let active = VoiceRenderProfile(temperature:0.75, topK:42, repetition:1.07,
                                           eosOnArgmax:true, capPauses:true)
    // Only derived voices change. The signed model and original recordings stay valid.
    static let speakerRevision = "mel24-periodic-v1"
    static let cacheRevision = active.identity

    var identity: String {
        ["vector06-v2-w8-12-10", String(temperature.bitPattern), String(topK), String(repetition.bitPattern),
         eosOnArgmax ? "1" : "0", capPauses ? "1" : "0", Self.speakerRevision].joined(separator:".")
    }
}

/// Check the actual scalar strides supplied to the Core ML mutable-buffer
/// closure. A padded or transposed matrix need not be stored row by row.
enum VoiceMatrix {
    static func fits(rows:Int, columns:Int, strides:[Int], capacity:Int) -> Bool {
        guard (1...4096).contains(rows), (1...4096).contains(columns),
              strides.count == 3, capacity > 0 else { return false }
        let r = strides[1], c = strides[2]
        guard r > 0, c > 0, r / columns >= c || c / rows >= r,
              rows == 1 || r <= (capacity-1)/(rows-1) else { return false }
        let left = capacity-1-(rows-1)*r
        return columns == 1 || c <= left/(columns-1)
    }

    static func paddedMel(_ values:[Float], frames:Int, rows:Int, bands:Int, strides:[Int],
                          into target:UnsafeMutableBufferPointer<Float>) -> Bool {
        guard fits(rows:rows,columns:bands,strides:strides,capacity:target.count),
              (1...rows).contains(frames), values.count == frames*bands,
              let base = target.baseAddress else { return false }
        let r = strides[1], c = strides[2]
        if c == 1 && r == bands {
            values.withUnsafeBufferPointer { source in
                if let p = source.baseAddress { base.update(from:p,count:source.count) }
            }
            if frames < rows { (base + frames*bands).update(repeating:0,count:(rows-frames)*bands) }
        } else {
            for i in 0..<rows {
                for j in 0..<bands { base[i*r+j*c] = i < frames ? values[i*bands+j] : 0 }
            }
        }
        return true
    }
}

/// Some models stop within the first 8 frames. In a cold final chunk there
/// is no previous history to index, so left-pad just that missing context.
enum VocoderWindow {
    /// The reference and continuation are primed separately. Two incomplete
    /// histories cannot jointly satisfy the first eight-frame context.
    static func startsCold(reference:Int, continuation:Int) -> Bool {
        reference < 8 && continuation < 8
    }

    /// The fixed w12/w20 outputs are [batch, channel, time] mono tensors.
    /// Only the last axis may be strided, with bounds checked before reading.
    static func samples(_ data:UnsafeBufferPointer<Float>, shape:[Int], strides:[Int],
                        context:Int, count:Int, frames:Int? = nil) -> [Float]? {
        guard context == 0 || context == 8 || context == 10 else { return nil }
        let total = (context == 0 ? 12 : 20)*1920
        guard shape == [1,1,total], count == total, strides.count == 3,
              data.count > 0, strides[2] > 0, strides[2] <= (data.count - 1)/(total - 1)
        else { return nil }
        let step = strides[2], start = context*1920
        // Validate the entire compiled output above, even for a partial last block.
        let available = total / 1920 - context
        let active = frames ?? available
        guard (1...available).contains(active) else { return nil }
        let end = start + active * 1920
        if step == 1 { return Array(data[start..<end]) }
        return (start..<end).map { data[$0*step] }
    }
    static func write(_ values:[Float], channels:Int, frames:Int, context:Int, strides:[Int],
                      into target:UnsafeMutableBufferPointer<Float>, history:inout [Float],
                      extend:Bool = false) -> Bool {
        guard context == 0 || context == 8 || context == 10 else { return false }
        let width = context == 0 ? 12 : 20
        let prior = context == 10 ? 10 : 8
        guard (1...1024).contains(channels), (1...(width-context)).contains(frames),
              !extend || (context == 8 && frames == 12),
              values.count == frames*channels, history.count == channels*prior,
              VoiceMatrix.fits(rows:channels,columns:width,strides:strides,capacity:target.count)
              else { return false }
        let s1 = strides[1], s2 = strides[2]
        for c in 0..<channels {
            for t in 0..<context { target[c*s1+t*s2] = history[c*prior+t] }
            for t in 0..<(width-context) { target[c*s1+(context+t)*s2] = t < frames ? values[t*channels+c] : 0 }
        }
        // Never retain padding from a partial final chunk in the next history.
        let retain = extend ? 10 : prior
        if extend { history = [Float](repeating:0,count:channels*retain) }
        return copyHistory(UnsafeBufferPointer(target),channels:channels,frames:context+frames,width:retain,
                           channelStride:s1,timeStride:s2,into:&history)
    }

    static func copyHistory(_ x: UnsafeBufferPointer<Float>, channels: Int, frames: Int, width: Int,
                            channelStride: Int, timeStride: Int, into history: inout [Float]) -> Bool {
        guard channels > 0, channels <= 1024, (1...20).contains(frames), (1...8).contains(width) || (width == 10 && frames >= 10),
              history.count == channels*width, channelStride > 0, timeStride > 0,
              x.count > 0, channelStride <= x.count, timeStride <= x.count,
              channelStride <= (x.count-1)/max(1,channels-1),
              timeStride <= (x.count-1-(channels-1)*channelStride)/max(1,frames-1) || frames == 1
              else { return false }
        let skipped = max(0,width-frames)
        for c in 0..<channels {
            for j in 0..<skipped { history[c*width+j] = 0 }
            for j in skipped..<width {
                history[c*width+j] = x[c*channelStride+(frames-width+j)*timeStride]
            }
        }
        return true
    }
}

#if canImport(CoreML) && canImport(Accelerate)

let sampleRate = 24000
let samplesPerFrame = 1920

/// Frames to keep: cuts only TRUE trailing silence -- the run after the last audible chunk, when it
/// is at least `stopS` long (keeping `stopS` of it, as the streaming tracker would have). A long
/// pause with speech after it is never a cut point: that used to drop whole sentences mid-part
/// (Spanish takes pause >1.5 s mid-line); mid-line pauses are shortened by `QwenSilence.cap`.
func trailingSilenceCut(_ wav: [Float], frames total: Int, chunk: Int = 12, floorDb: Float = -35, stopS: Float = 1.5) -> Int {
    guard total > 0, chunk > 0, wav.count % samplesPerFrame == 0,
          total == wav.count / samplesPerFrame, floorDb.isFinite,
          stopS.isFinite, stopS >= 0 else { return total }
    // Search backwards from the real last frame. The last chunk often has
    // fewer than twelve frames. One codec frame holds exactly four windows.
    let win = sampleRate / 50
    var remaining = total
    while remaining > 0 {
        let first = remaining - min(remaining, chunk)
        for end in stride(from:remaining*samplesPerFrame, to:first*samplesPerFrame, by:-win) {
            var energy: Float = 0
            for i in (end-win)..<end { energy += wav[i] * wav[i] }
            guard energy.isFinite else { return total }
            if 20 * log10f(sqrtf(energy / Float(win)) + 1e-9) > floorDb {
                let trailing = wav.count - end
                guard Float(trailing) / Float(sampleRate) >= stopS else { return total }
                let keep = end + Int(stopS * Float(sampleRate))
                return min(total,(keep + samplesPerFrame - 1) / samplesPerFrame)
            }
        }
        remaining = first
    }
    return total
}
#endif
