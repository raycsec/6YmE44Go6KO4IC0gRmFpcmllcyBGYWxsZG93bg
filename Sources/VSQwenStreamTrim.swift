// Adapted from TinyTrashLabs/gloam-voice-studio (GitHub)
// Sources/QwenANE/QwenStreamTrim.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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

/// Trims dead air off a line that is being STREAMED, one vocoder chunk at a time.
///
/// Keep a short pre-roll. Hold a trailing quiet run until speech resumes
/// or finish() retains only the permitted tail. With capPauses enabled at
/// 24 kHz, only confirmed internal gaps below half a 16-bit step are capped.
/// Louder pauses including quiet breaths are always kept in full.
public final class QwenStreamTrimmer {
    public static let speechFloorDB = -45.0
    public static let belowPeakDB = 40.0
    private let capPauses: Bool
    private let sampleRate: Int
    private let window: Int
    private let maxLeading: Int
    private let maxTrailing: Int
    private var started = false
    private var peakDB = -120.0
    private var held: [Float] = []

    public init(sampleRate: Int, maxLeading: Double = 0.05, maxTrailing: Double = 0.1, capPauses: Bool = false) {
        self.capPauses = capPauses
        self.sampleRate = sampleRate
        window = max(1, Int(Double(sampleRate) * QwenSilence.windowSeconds))
        self.maxLeading = Int(maxLeading * Double(sampleRate))
        self.maxTrailing = Int(maxTrailing * Double(sampleRate))
    }

    private func windowDB(_ x: ArraySlice<Float>) -> [Double] {
        var out: [Double] = []
        var a = x.startIndex
        while a < x.endIndex {
            let b = min(x.endIndex, a + window)
            var s = 0.0
            for j in a..<b { let v = Double(x[j]); s += v * v }
            out.append(10 * log10(s / Double(b - a) + 1e-12))
            a = b
        }
        return out
    }

    private var releasedQuiet = 0

    // A future phrase can change the line's global silence level. Only shorten
    // complete 20 ms windows whose peaks are below half a signed 16-bit step.
    // The slice can start inside a window after pre-roll or a held quiet tail.
    private func delivered(_ pcm: [Float], priorVoice: Bool, prefix: Int, cut: Int, levels: [Double]) -> [Float] {
        let limit = 16_800 // 700 ms at 24 kHz
        guard capPauses, sampleRate == 24_000 else { return pcm }
        let grid = (prefix % window + window - cut % window) % window
        func quiet(_ value: Float) -> Bool { abs(value) < 1.0 / 65_536 }
        // A 50 ms pre-roll can leave half a 20 ms window in the previous
        // delivery. Count a split quiet window only if both halves qualify.
        let split = grid > 0 && releasedQuiet == window-grid && pcm.prefix(grid).allSatisfy(quiet)
        let partial = (pcm.count + window - grid) % window
        releasedQuiet = partial > 0 && pcm.suffix(partial).allSatisfy(quiet) ? partial : 0
        guard pcm.count > limit else { return pcm }
        // Skip a PCM scan unless the cached levels allow a long gap, counting
        // both partially aligned windows as potentially silent.
        let possible = levels.reduce(prefix + 2 * window) { $1 < QwenSilence.floorDB ? $0 + window : $0 }
        guard possible > limit else { return pcm }

        let half = 5_400 // 225 ms on either side
        let fade = 240 // 10 ms, as in QwenSilence.cap
        var i = grid, start = split ? grid - window : grid, copied = 0
        var output = [Float]()
        while i <= pcm.count - window {
            let end = i + window
            if !pcm[i..<end].allSatisfy(quiet) {
                // This window ends the quiet run. Never touch an unresolved tail.
                if (start > grid || priorVoice), i - start > limit {
                    let a = start + half, b = i - half
                    if output.isEmpty { output.reserveCapacity(pcm.count - (b-a)) }
                    output.append(contentsOf: pcm[copied..<(a-fade)])
                    for k in 0..<fade {
                        let t = Float(k + 1) / Float(fade + 1)
                        output.append(pcm[a-fade+k] * (1-t) + pcm[b-fade+k] * t)
                    }
                    copied = b
                }
                start = end
            }
            i = end
        }
        guard copied > 0 else { return pcm }
        output.append(contentsOf: pcm[copied...])
        return output
    }

    /// Feeds the next chunk; returns the samples that are now safe to play (possibly none).
    public func push(_ chunk: [Float]) -> [Float] {
        guard !chunk.isEmpty else { return [] }
        let db = windowDB(chunk[...])
        peakDB = max(peakDB, db.max() ?? -120)
        let thr = max(peakDB - Self.belowPeakDB, QwenSilence.floorDB)
        let priorVoice = started
        var body = chunk[...]
        if !started {
            guard peakDB >= Self.speechFloorDB, let first = db.firstIndex(where: { $0 >= thr }) else {
                // Preserve only the allowed pre-roll. A quiet onset at the
                // end of a packet must survive the next packet's detection.
                if maxLeading > 0 {
                    if chunk.count >= maxLeading { held = Array(chunk.suffix(maxLeading)) }
                    else {
                        held.append(contentsOf: chunk)
                        if held.count > maxLeading { held.removeFirst(held.count - maxLeading) }
                    }
                }
                return []
            }
            held = Array(held.suffix(max(0, maxLeading - first * window)))
            started = true
            body = chunk[max(0, first * window - maxLeading)...]
        }
        // Trailing silent windows of `body`, aligned to its own start.
        let bdb = body.startIndex == chunk.startIndex ? db : windowDB(body)
        var keepWindows = bdb.count
        while keepWindows > 0, bdb[keepWindows - 1] < thr { keepWindows -= 1 }
        let keep = min(body.count, keepWindows * window)
        if keepWindows == 0 {
            held.append(contentsOf: body)
            return []
        }
        // A whole packet with no pending silence can share its immutable Float storage.
        if held.isEmpty, body.startIndex == chunk.startIndex, keep == chunk.count {
            return delivered(chunk, priorVoice: priorVoice, prefix: 0, cut: 0, levels: bdb)
        }
        let prefix = held.count
        var out = held
        held = []
        out.append(contentsOf: body.prefix(keep))
        held.append(contentsOf: body.dropFirst(keep))
        return delivered(out, priorVoice: priorVoice, prefix: prefix, cut: body.startIndex, levels: bdb)
    }

    /// The line is over: returns the allowed tail of the held silence (at most `maxTrailing`), if the line started.
    public func finish() -> [Float] {
        defer { held = [] }
        guard started else { return [] }
        return Array(held.prefix(maxTrailing))
    }
}
#endif
