// Adapted from TinyTrashLabs/gloam-voice-studio (GitHub)
// Sources/QwenANE/QwenMel.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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
import Accelerate
import Foundation

/// The mel the Qwen3-TTS speaker encoder was trained on (upstream `mel_spectrogram`; mlx_audio's
/// qwen3_tts.mel_spectrogram), on Accelerate: 24 kHz, n_fft 1024, hop 256, 128 mels, 0..12 kHz,
/// reflect pad 384 each side (no centring), periodic Hann, MAGNITUDE `sqrt(re^2 + im^2 + 1e-9)`,
/// Slaney mel scale and area normalisation, `ln(max(., 1e-5))`.
///
/// NOT the mlx-audio-swift fork's `computeMelSpectrogram` (power spectrum, HTK, Whisper-style
/// scaling): the speaker encoder was not trained on that and its embedding is a different vector
/// (cosine ~0.6). Spec: qwen-onnx-cpu/docs/voice-prep-coreml.md.
enum QwenMel {
    static let sampleRate = 24000
    static let nFFT = 1024
    static let hop = 256
    static let nMels = 128
    static let fMax = 12000.0
    private static let nBins = nFFT / 2 + 1

    /// Number of mel frames for `n` samples: `1 + (n + 768 - 1024) / 256`.
    static func frameCount(samples n: Int) -> Int { 1 + (n + (nFFT - hop) - nFFT) / hop }

    /// librosa.filters.mel(sr, n_fft, n_mels, fmin 0, fmax 12000, htk=False, norm="slaney"), (nMels x nBins).
    static let filterbank: [Float] = {
        func hz2mel(_ f: Double) -> Double {
            f >= 1000 ? 15 + log(f / 1000) / (log(6.4) / 27) : f / (200.0 / 3)
        }
        func mel2hz(_ m: Double) -> Double {
            m >= 15 ? 1000 * exp(log(6.4) / 27 * (m - 15)) : m * (200.0 / 3)
        }
        let lo = hz2mel(0), hi = hz2mel(fMax)
        let melF = (0..<(nMels + 2)).map { mel2hz(lo + (hi - lo) * Double($0) / Double(nMels + 1)) }
        let fftF = (0..<nBins).map { Double(sampleRate) / 2 * Double($0) / Double(nBins - 1) }
        var fb = [Float](repeating: 0, count: nMels * nBins)
        for m in 0..<nMels {
            let fdiff0 = melF[m + 1] - melF[m], fdiff1 = melF[m + 2] - melF[m + 1]
            let norm = 2 / (melF[m + 2] - melF[m])
            for k in 0..<nBins {
                let lower = -(melF[m] - fftF[k]) / fdiff0
                let upper = (melF[m + 2] - fftF[k]) / fdiff1
                fb[m * nBins + k] = Float(max(0, min(lower, upper)) * norm)
            }
        }
        return fb
    }()

    /// The unmodified speaker weights use torch.hann_window(n), periodic by default.
    private static let window: [Float] = (0..<nFFT).map {
        Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(nFFT)))
    }

    /// Log-mel of mono 24 kHz `x`, frames x 128, row-major. Needs more than 384 samples (reflect pad).
    static func logMel(_ x: [Float], checkpoint: () throws -> Void = {}) throws -> (mel: [Float], frames: Int) {
        let pad = (nFFT - hop) / 2
        guard x.count > pad else { throw QwenANEError.invalid("short mel input") }
        try checkpoint()
        let frames = frameCount(samples:x.count)

        let log2n = vDSP_Length(10)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            VoiceMemory.probe?.sample(.reference, available:VoiceMemory.available,required:0,reason:.fft)
            throw VoiceMemory.Issue.pressure
        }
        defer { vDSP_destroy_fftsetup(setup) }

        // Every bin is written exactly once, then SGEMM consumes the entire spectrum.
        let mag = UnsafeMutablePointer<Float>.allocate(capacity:frames * nBins)
        defer { mag.deallocate() }
        var edge = [Float](repeating:0,count:nFFT)
        var frame = [Float](repeating: 0, count: nFFT)
        var re = [Float](repeating: 0, count: nFFT / 2)
        var im = [Float](repeating: 0, count: nFFT / 2)
        func multiply(_ samples:[Float], at start:Int) {
            samples.withUnsafeBufferPointer { src in
                window.withUnsafeBufferPointer { w in
                    vDSP_vmul(src.baseAddress! + start, 1, w.baseAddress!, 1, &frame, 1, vDSP_Length(nFFT))
                }
            }
        }
        // A reference can span 2,250 windows. Only the speech worker
        // polls its owner, never a BLAS or Core ML callback.
        for f in 0..<frames {
            if f > 0 && f.isMultiple(of: 64) { try checkpoint() }
            let start = f * hop - pad
            if start >= 0 && start + nFFT <= x.count {
                multiply(x,at:start)
            } else {
                // Reflect only the boundary frames, excluding each endpoint.
                // x.count > pad also covers a single frame crossing both ends.
                for j in 0..<nFFT {
                    let i = start + j
                    let index = i < 0 ? -i : (i < x.count ? i : 2 * (x.count - 1) - i)
                    edge[j] = x[index]
                }
                multiply(edge,at:0)
            }
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer {
                        $0.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: nFFT / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(nFFT / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                }
            }
            // zrip packs DC in re[0] and Nyquist in im[0]; its output is 2x the true DFT.
            let base = f * nBins
            for k in 0..<nBins {
                let r: Float, i: Float
                if k == 0 { r = re[0] * 0.5; i = 0 }
                else if k == nBins - 1 { r = im[0] * 0.5; i = 0 }
                else { r = re[k] * 0.5; i = im[k] * 0.5 }
                (mag + base + k).initialize(to:(r * r + i * i + 1e-9).squareRoot())
            }
        }

        try checkpoint()
        // mel = mag (frames x bins) . fb^T (bins x mels)
        // Reuse the consumed spectrum for the thresholded intermediate.
        // Source and destination stay disjoint at all three calls.
        precondition(nMels <= nBins)
        let size = frames * nMels
        let mel = [Float](unsafeUninitializedCapacity:size) { buffer, initialized in
            let output = buffer.baseAddress!
            cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(frames), Int32(nMels), Int32(nBins),
                        1, mag, Int32(nBins), filterbank, Int32(nBins), 0, output, Int32(nMels))
            var floor: Float = 1e-5
            vDSP_vthr(output, 1, &floor, mag, 1, vDSP_Length(size))
            var n = Int32(size)
            vvlogf(output, mag, &n)
            initialized = size
        }
        return (mel, frames)
    }
}
#endif
