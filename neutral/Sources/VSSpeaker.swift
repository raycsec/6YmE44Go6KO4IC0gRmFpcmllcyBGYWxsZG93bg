// Adapted from TinyTrashLabs/gloam-voice-studio (GitHub)
// Sources/QwenANE/QwenVoicePrep.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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
import CoreML

enum VoiceCompute {
    @inline(__always) static func mark(_ operation: @autoclosure () -> String) {
        #if VOICE_DIAGNOSTICS
        let line = String(format:"%.3f", ProcessInfo.processInfo.systemUptime) + " " + operation() + "\n"
        FileHandle.standardError.write(Data(line.utf8))
        #endif
    }
    static var units: MLComputeUnits {
        #if VOICE_CPU_TEST
        return .cpuOnly
        #else
        return .cpuAndNeuralEngine
        #endif
    }
}

/// Only retained by the serial speech worker.
@available(iOS 18.0, macOS 15.0, *)
final class MandarinSpeaker {
    static let speakerFrames = 4096
    // Keep the complete same-line reference. At 24 seconds this uses
    // 2,250 of the encoder's 4,096 mel rows. Output limits stay separate.
    static let referenceSeconds = 24
    static let referenceSamples = 9_600...(referenceSeconds * 24_000)
    private let model: MLModel
    // One synchronous prediction at a time on the synthesis queue. A 2 MiB
    // input tensor can be reused because paddedMel writes every feature,
    // including the entire unused tail, before the next prediction.
    private let arr: MLMultiArray
    private let n: MLMultiArray

    init(base: URL) throws {
        try VoiceMemory.check(.speaker,stage:.encoder)
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly
        let url = base.appendingPathComponent("coreml/QwenSpeakerEncoder.mlmodelc")
        VoiceCompute.mark("Load speaker")
        let graph = try MLModel(contentsOf:url,configuration:cfg)
        let inputs=graph.modelDescription.inputDescriptionsByName
        guard let features=inputs["mel"]?.multiArrayConstraint,
              features.shape.map(\.intValue)==[1, Self.speakerFrames, QwenMel.nMels],
              features.dataType == .float32, let length=inputs["n_frames"]?.multiArrayConstraint,
              length.shape.map(\.intValue)==[1], length.dataType == .int32 else {
            throw QwenANEError.invalid("unexpected speaker encoder input")
        }
        model = graph
        arr = try MLMultiArray(shape:features.shape,dataType:.float32)
        n = try MLMultiArray(shape:length.shape,dataType:.int32)
    }

    func voice(mono24k x: [Float], checkpoint: () throws -> Void = {}) throws -> QwenVoiceFiles {
        guard Self.referenceSamples.contains(x.count),
              x.allSatisfy({ $0.isFinite && abs($0) <= 1.5 }),
              x.contains(where: { abs($0) > 0.01 }) else {
            throw QwenANEError.invalid("invalid reference")
        }
        return try QwenVoiceFiles(speakerOnly: embedding(x,dimension:1024,checkpoint:checkpoint))
    }

    private func embedding(_ x: [Float], dimension: Int, checkpoint: () throws -> Void) throws -> [Float] {
        let (mel, frames) = try QwenMel.logMel(x,checkpoint:checkpoint)
        try checkpoint()
        let F = Self.speakerFrames
        guard frames > 0, frames <= F, mel.count == frames * QwenMel.nMels else { throw QwenANEError.invalid("reference exceeds model capacity") }
        let written = arr.withUnsafeMutableBytes { raw, strides in
            VoiceMatrix.paddedMel(mel,frames:frames,rows:F,bands:QwenMel.nMels,strides:strides,
                                  into:raw.bindMemory(to:Float.self))
        }
        guard written else { throw QwenANEError.invalid("speaker input layout") }
        n[0] = NSNumber(value: frames)
        try checkpoint()
        let out: MLFeatureProvider
        do {
            out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["mel": arr, "n_frames": n]))
        } catch { throw QwenANEError.invalid("speaker encoder: \(error)") }
        guard let e = out.featureValue(for: "embedding")?.multiArrayValue, e.count == dimension else {
            throw QwenANEError.invalid("speaker encoder returned no \(dimension)-value embedding (is this model set the other size's?)")
        }
        return (0..<dimension).map { e[$0].floatValue }
    }

}
#endif
