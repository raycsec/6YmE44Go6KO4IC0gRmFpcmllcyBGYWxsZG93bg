// Adapted from TinyTrashLabs/gloam-voice-studio (GitHub)
// Sources/QwenANE/KVPrefix.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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

/// The talker's key/value state for the leading prompt rows of one voice (see `VoicePrompt`), copied out of
/// the Core ML `MLState` buffers after the voice's first prefill and copied back before a later line's
/// prefill, which then starts at row `rows` instead of row 0.
///
/// Why this is exact: prefill runs in fixed chunks of 64 rows and a row's key/value depends only on the
/// rows before it. `rows` is always a whole number of chunks, so the chunks that produced these rows
/// ran with exactly the inputs a fresh prefill gives them. `matches` additionally compares the prompt's own
/// embeddings against the ones the snapshot was made from, bit for bit, so a stale or foreign entry can
/// never be used.
final class KVPrefix {
    /// Prompt rows covered (a multiple of the prefill chunk).
    let rows: Int
    /// The embeddings (rows x 1024) the snapshot was computed from.
    let embeds: [Float]
    /// One compact fp16 block per state array ("k0", "v0", "k1", ... in layer order), heads x rows x headDim.
    let buffers: [Data]

    init(rows: Int, embeds: [Float], buffers: [Data]) {
        self.rows = rows; self.embeds = embeds; self.buffers = buffers
    }

    var byteCount: Int { buffers.reduce(0) { $0 + $1.count } + embeds.count * 4 }

    /// True when the first `rows` rows of `prompt` are bit-identical to the rows this snapshot was made from.
    func matches(_ prompt: [Float]) -> Bool {
        guard rows > 0, !embeds.isEmpty, prompt.count >= embeds.count else { return false }
        return embeds.withUnsafeBytes { a in
            prompt.withUnsafeBytes { b in memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0 }
        }
    }
}

/// Validates the strides of the current MLState mapping. Compact snapshots
/// always use [head, row, 128] order even if the model uses a different order.
enum KVStorage {
    static let heads = 8, slots = 1024, width = 128
    static let count = heads * slots * width

    enum Transfer {
        case clear
        case save(UnsafeMutableRawBufferPointer)
        case restore(UnsafeRawBufferPointer)
    }

    /// Positive, disjoint strides allow padding and permutations. Prove the
    /// final address fits before forming any offset or modifying a single byte.
    static func apply(_ operation: Transfer, rows: Int, to state: UnsafeMutableRawBufferPointer,
                      strides: [Int]) -> Bool {
        guard (1...slots).contains(rows), strides.count == 3, let base = state.baseAddress,
              state.count % 2 == 0, state.count / 2 >= count else { return false }
        let shape = [heads, slots, width]
        var extent = 1
        for i in strides.indices.sorted(by: { strides[$0] < strides[$1] }) {
            let step = strides[i]
            guard step >= extent, step <= (state.count / 2 - extent) / (shape[i] - 1) else { return false }
            extent += step * (shape[i] - 1)
        }
        let compact = heads * rows * width * 2
        switch operation {
        case .clear:
            guard rows == slots else { return false }
            if extent == count {
                memset(base, 0, count * 2)
                return true
            }
        case .save(let target):
            guard target.count == compact, target.baseAddress != nil else { return false }
        case .restore(let source):
            guard source.count == compact, source.baseAddress != nil else { return false }
        }
        let run = strides[2] == 1 ? width : 1
        for h in 0..<heads {
            for r in 0..<rows {
                let origin = h * strides[0] + r * strides[1]
                for d in stride(from: 0, to: width, by: run) {
                    let address = base.advanced(by: (origin + d * strides[2]) * 2)
                    let offset = ((h * rows + r) * width + d) * 2
                    switch operation {
                    case .clear: memset(address, 0, run * 2)
                    case .save(let dst): memcpy(dst.baseAddress!.advanced(by: offset), address, run * 2)
                    case .restore(let src): memcpy(address, src.baseAddress!.advanced(by: offset), run * 2)
                    }
                }
            }
        }
        return true
    }
}
#endif
