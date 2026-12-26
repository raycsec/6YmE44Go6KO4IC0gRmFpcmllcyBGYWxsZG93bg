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
    // Loading the optional fp32 predictor maps 267 MiB of fp16 constants,
    // expands 420 MiB of matrices, and needs additional working room.
    enum Phase: Int { case cold = 2048, predictor = 960, loading = 512, running = 160 }
    static func enough(_ bytes: Int, for phase: Phase) -> Bool {
        bytes >= phase.rawValue * 1_048_576
    }
    static func check(_ phase: Phase) throws {
        #if os(iOS) && !targetEnvironment(simulator)
        guard enough(Int(os_proc_available_memory()),for:phase) else { throw Issue.pressure }
        #endif
    }
}

