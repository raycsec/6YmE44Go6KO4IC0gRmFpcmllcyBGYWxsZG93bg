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
#endif

/// Advisory headroom, not the device's amount of installed memory. A process
/// can lose headroom during a multi-model load. Never cache this reading.
enum VoiceMemory {
    enum Issue: Error { case pressure }
    enum Phase: Int { case cold = 2048, loading = 512, running = 160 }
    static func enough(_ bytes: Int, for phase: Phase) -> Bool {
        bytes >= phase.rawValue * 1_048_576
    }
    static func check(_ phase: Phase) throws {
        #if os(iOS) && !targetEnvironment(simulator)
        guard enough(Int(os_proc_available_memory()),for:phase) else { throw Issue.pressure }
        #endif
    }
}

/// Some models stop within the first 8 frames. In a cold final chunk there
/// is no previous history to index, so left-pad just that missing context.
enum VocoderWindow {
    static func copyHistory(_ x: UnsafeBufferPointer<Float>, channels: Int, frames: Int, width: Int,
                            channelStride: Int, timeStride: Int, into history: inout [Float]) -> Bool {
        guard channels > 0, channels <= 1024, (1...20).contains(frames), (1...8).contains(width),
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
    let win = sampleRate / 50
    var lastLoudSample = -1
    var done = 0
    while done + chunk <= total {
        let a = done * samplesPerFrame, b = (done + chunk) * samplesPerFrame
        for w in 0..<((b - a) / win) {
            var ss: Float = 0
            for i in 0..<win { let v = wav[a + w * win + i]; ss += v * v }
            if 20 * log10f(sqrtf(ss / Float(win)) + 1e-9) > floorDb { lastLoudSample = a + (w + 1) * win }
        }
        done += chunk
    }
    guard lastLoudSample >= 0 else { return total }
    let trailing = Float(total * samplesPerFrame - lastLoudSample) / Float(sampleRate)
    guard trailing >= stopS else { return total }
    let keep = lastLoudSample + Int(stopS * Float(sampleRate))
    return min(total, (keep + samplesPerFrame - 1) / samplesPerFrame)
}
#endif
