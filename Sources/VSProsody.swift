import Foundation

/// Controls the broad envelope of *generated* speech. The reference stays
/// read-only. This worker is sample-rate specific (24 kHz mono) and has no
/// model, playback, storage or platform dependencies.
enum DialogueProsody {
    static let rate = 24_000
    static let revision = "prosody-1"
    static let maxSamples = 600_000
    private static let frame = 240       // 10 ms, energy
    private static let hop = 480         // 20 ms, overlap/add
    private static let probeStep = 960   // 40 ms, pitch

    /// Prefer two complete phrases on the same speaker vector for long prose.
    /// Keep unbroken speech intact within the same context budget as Japanese.
    static func phrases(_ text: String, narrating: Bool) -> [String]? {
        guard text.utf8.count <= 512, !text.isEmpty, text.count <= (narrating ? 96 : 72),
              !text.contains("<"), !text.contains(">") else { return nil }
        func valid(_ value: String) -> Bool {
            // Also built on its own. Mirror the Han ranges in NarrationPhrasing.
            value.unicodeScalars.contains {
                switch $0.value {
                case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFA6D, 0xFA70...0xFAD9,
                     0x20000...0x2A6DF, 0x2A700...0x2B81D, 0x2B820...0x2CEAD, 0x2CEB0...0x2EBE0,
                     0x2EBF0...0x2EE5D, 0x2F800...0x2FA1D, 0x30000...0x3134A, 0x31350...0x33479:
                    return true
                default: return false
                }
            }
        }
        guard valid(text) else { return nil }
        if text.count <= 72 { return [text] }
        let chars = Array(text)
        let lower = max(15,chars.count-72), upper = min(72,chars.count-15)
        let cuts = (lower...upper).filter { "，。；？！：、…,.?!;".contains(chars[$0-1]) }
        let center = chars.count/2
        for cut in cuts.sorted(by:{ abs($0-center) < abs($1-center) }) {
            let a = String(chars[..<cut]), b = String(chars[cut...])
            if valid(a), valid(b) { return [a,b] }
        }
        return [text]
    }

    struct Pause: Sendable {
        let start: Int
        let end: Int
        var width: Int { end - start }
        var middle: Int { (start + end) / 2 }
    }

    struct Point: Sendable {
        let sample: Int
        let semitones: Double
        let db: Double
    }

    struct Profile: Sendable {
        let count: Int
        let voiced: Range<Int>
        let pauses: [Pause]
        let points: [Point]
        let center: Double
        let level: Double
        var duration: Double { Double(count) / Double(rate) }

        /// A weighted low-pass covering multiple syllables. A Mandarin lexical
        /// tone is much faster than this envelope and is never a pitch target.
        func contour(_ sample: Int) -> (pitch: Double, emphasis: Double)? {
            let radius = 13_200
            var f = 0.0, e = 0.0, weight = 0.0
            for p in points {
                let distance = abs(p.sample-sample)
                guard distance < radius else { continue }
                let w = 1 - Double(distance)/Double(radius)
                f += w * min(6,max(-6,p.semitones-center))
                e += w * min(9,max(-9,p.db-level))
                weight += w
            }
            return weight >= 1.2 ? (f/weight,e/weight) : nil
        }
    }

    /// A confidence-gated normalized autocorrelation. A 4:1 moving average
    /// reduces the lag search to 6 kHz. Only high-confidence voiced frames
    /// contribute. The first strong peak avoids common octave errors.
    private static func pitch(_ x: [Float], at center: Int,
                              buffer: inout [Float], sums: inout [Float]) -> Double? {
        let n = 288                       // 48 ms
        let first = center - n*2
        guard first >= 0, first+n*4 <= x.count else { return nil }
        var mean: Float = 0
        for k in 0..<n {
            let i = first+k*4
            let v = (x[i]+x[i+1]+x[i+2]+x[i+3])*0.25
            buffer[k]=v
            mean += v
        }
        mean /= Float(n)
        for k in 0..<n { buffer[k] -= mean }
        var best: Float = 0
        for lag in 11...91 {
            var cross: Float = 0, power: Float = 0
            for i in lag..<n {
                let a = buffer[i], b = buffer[i-lag]
                cross += a*b
                power += a*a+b*b
            }
            sums[lag] = 2*cross/max(power,1e-8)
            best = max(best,sums[lag])
        }
        guard best > 0.70 else { return nil }
        let gate = max(0.70, best*0.90)
        for lag in 12...90 {
            let a = sums[lag-1], b = sums[lag], c = sums[lag+1]
            guard b >= gate, b >= a, b > c else { continue }
            let offset = 0.5 * Double(c-a) / max(Double(2*b-a-c),1e-7)
            return 12*log2(6000/(Double(lag) + min(0.5,max(-0.5,offset))))
        }
        return nil
    }

    static func analyze(_ x: [Float], cancelled: () -> Bool = { false }) -> Profile? {
        guard (12_000...maxSamples).contains(x.count), !cancelled() else { return nil }
        var levels: [Double] = []
        levels.reserveCapacity(x.count/frame)
        for i in 0..<(x.count/frame) {
            var power: Float = 0
            for k in i*frame..<(i+1)*frame {
                let v = x[k]
                guard v.isFinite, abs(v) <= 2 else { return nil }
                power += v*v
            }
            levels.append(10*log10(Double(power)/Double(frame)+1e-12))
        }
        let threshold = levels.sorted()[levels.count*95/100]
        guard threshold > -47 else { return nil }
        let floor = max(-58,threshold-31)
        guard let first = levels.firstIndex(where:{ $0 > floor }),
              let last = levels.lastIndex(where:{ $0 > floor }), last-first >= 25 else { return nil }
        var gaps: [Pause] = []
        var i = first
        while i < last {
            if levels[i] > floor { i += 1; continue }
            let start = i
            while i < last && levels[i] <= floor { i += 1 }
            if i-start >= 6 && start-first >= 12 && last-i >= 12 {
                gaps.append(Pause(start:start*frame,end:i*frame))
            }
        }
        var probes: [Point] = []
        var scratch = [Float](repeating:0,count:288)
        var sums = [Float](repeating:0,count:92)
        for center in stride(from:probeStep,to:x.count-probeStep/2,by:probeStep) {
            guard !cancelled() else { return nil }
            let level = levels[center/frame]
            if level > threshold-24, let f = pitch(x,at:center,buffer:&scratch,sums:&sums) {
                probes.append(Point(sample:center,semitones:f,db:level))
            }
        }
        guard probes.count >= 5, probes.count*probeStep*10 >= x.count else { return nil }
        let median = probes.map(\.semitones).sorted()[probes.count/2]
        let stable = probes.filter { abs($0.semitones-median) < 9 }
        guard stable.count >= 5 else { return nil }
        return Profile(count:x.count,voiced:first*frame..<(last+1)*frame,pauses:gaps,
                       points:stable,center:median,level:stable.map(\.db).sorted()[stable.count/2])
    }

    /// Pair only nearby gaps, in order. Never split a spoken Mandarin syllable
    /// to invent a reference pause. Unmatched regions retain their own pacing.
    private static func aligned(_ source: Profile, _ target: Profile) -> [(Pause,Pause)] {
        var pairs: [(Pause,Pause)] = []
        var sourceEdge = 0, targetEdge = 0
        for from in source.pauses where from.width >= 3_600 && from.start-sourceEdge > 4_800 {
            let progress = Double(from.middle)/Double(source.count)
            var best: Pause?
            var distance = 0.18
            for to in target.pauses where to.start-targetEdge > 4_800 {
                let d = abs(Double(to.middle)/Double(target.count) - progress)
                    + (to.width < 2_400 ? 0.045 : 0)
                if d < distance { best = to; distance = d }
            }
            guard let best else { continue }
            pairs.append((from,best))
            sourceEdge = from.end
            targetEdge = best.end
        }
        return pairs
    }

    struct Adjustment: Sendable {
        let samples: [Float]
        let matchedPauses: Int
        let maxPitchShift: Double
        let maxEmphasis: Double
        let maximumTempoChange: Double
    }

    private struct Curve {
        var pitch: Double = 0
        var gain: Double = 0
        var peakPitch: Double = 0
        var peakGain: Double = 0
        var peakStretch: Double = 0

        mutating func follow(_ source: Profile, _ rendered: Profile, at reference: Int, and target: Int) {
            var shift = 0.0, level = 0.0
            if let a = source.contour(reference), let b = rendered.contour(target) {
                shift = min(0.65,max(-0.65,(a.pitch-b.pitch)*0.26))
                level = min(1.6,max(-1.6,(a.emphasis-b.emphasis)*0.36))
            }
            // Limit the slope to avoid flattening or reversing a short tone.
            pitch += min(0.045,max(-0.045,(shift-pitch)*0.25))
            gain += min(0.12,max(-0.12,(level-gain)*0.25))
            peakPitch = max(peakPitch,abs(pitch))
            peakGain = max(peakGain,abs(gain))
        }
    }

    /// Cubic sampling preserves more high-frequency consonant detail than
    /// linear interpolation. This is used only on the newly rendered waveform.
    private static func sample(_ x: [Float], at position: Double) -> Float {
        let i = Int(position)
        if i < 1 || i+2 >= x.count { return x[max(0,min(x.count-1,i))] }
        let f = Float(position-Double(i))
        let a = x[i-1], b = x[i], c = x[i+1], d = x[i+2]
        return b + 0.5*f*((c-a) + f*((2*a-5*b+4*c-d) + f*(3*(b-c)+d-a)))
    }

    /// Locate the closest phase-coherent join. A small displacement penalty
    /// prevents equal-score silence or repeatable vowels from drifting in time.
    private static func align(_ x: [Float], to tail: [Float], near center: Int,
                              range: Range<Int>, ratio: Double) -> Int {
        let margin = 240
        let from = max(range.lowerBound,center-margin)
        let end = min(range.upperBound-2*hop-48,center+margin)
        guard from < end else { return center }
        var scale: Float = 0
        for j in stride(from:0,to:hop,by:6) { scale += tail[j]*tail[j] }
        guard scale > 0.00001 else { return center }
        var best = center
        var score: Float = -2
        func visit(_ position: Int) {
            var cross: Float = 0, power: Float = 0
            for j in stride(from:0,to:hop,by:6) {
                let v = x[position+Int(Double(j)*ratio)]
                cross += v*tail[j]
                power += v*v
            }
            let cost = Float(abs(position-center))*0.00012
            let affinity = 2*cross / max(1e-8,scale+power) - cost
            if affinity > score { score = affinity; best = position }
        }
        for p in stride(from:from,through:end,by:4) { visit(p) }
        let peak = best
        for p in max(from,peak-3)...min(end,peak+3) { visit(p) }
        return best
    }

    /// WSOLA with slow pitch and emphasis modulation. No large rate jumps,
    /// no clipping of initial consonants or final syllables, bounded memory.
    private static func append(_ x: [Float], source: Profile, target: Profile, from: Range<Int>,
                               to: Range<Int>, curve: inout Curve, output: inout [Float],
                               cancelled: () -> Bool) -> Bool {
        guard from.count >= 3_600, to.count >= 3_600 else {
            output.append(contentsOf:x[to])
            return true
        }
        let stretch = min(1.065,max(0.935,1+0.53*(Double(from.count)/Double(to.count)-1)))
        curve.peakStretch = max(curve.peakStretch,abs(stretch-1))
        // Keep sentence endings (often a short, very low final particle) out
        // of overlap/add. Preserve a small unprocessed region around it,
        // including any existing encoder padding after the last consonant.
        let tailRoom = to.upperBound == target.count
            ? max(0,target.count-target.voiced.upperBound) + rate/4 : 0
        let preserved = min(to.count/3,tailRoom)
        let length = Int((Double(to.count-preserved)*stretch).rounded()) + preserved
        var tail = [Float](repeating:0,count:hop)
        var pos = 0
        while pos < length {
            guard !cancelled() else { return false }
            if length-pos <= preserved {
                output.append(contentsOf:x[(to.upperBound-(length-pos))..<to.upperBound])
                break
            }
            let progress = Double(pos)/Double(length)
            let at = to.lowerBound+Int(Double(pos)/stretch)
            let want = from.lowerBound+Int(progress*Double(from.count))
            curve.follow(source,target,at:want,and:at)
            let pitch = pow(2.0,curve.pitch/12)
            let gain = Float(pow(10.0,curve.gain/20))
            let offset = pos == 0 ? to.lowerBound : align(x,to:tail,near:at,range:to,ratio:pitch)
            let left = length-pos
            for j in 0..<min(left,hop) {
                let value = sample(x,at:min(Double(to.upperBound-1), Double(offset)+Double(j)*pitch))*gain
                let w = pos == 0 ? 1 : Float(j)/Float(hop)
                let mixed = tail[j]+w*(value-tail[j])
                // Blend back to the exact outgoing boundary before the next
                // gap. Silent edges are the only samples removed or inserted.
                if left-j < preserved+hop {
                    let end = x[to.upperBound-(left-j)]
                    output.append(end+(mixed-end)*(Float(max(0,left-j-preserved))/Float(hop)))
                } else { output.append(mixed) }
                tail[j] = sample(x,at:min(Double(to.upperBound-1),Double(offset)+Double(j+hop)*pitch))*gain
            }
            pos += hop
        }
        return true
    }

    /// A silent gap is resized in the middle only. Its two quiet edges and the
    /// adjacent consonants survive even when source and translation differ.
    private static func gap(_ x: [Float], pause: Pause, desired: Int, into out: inout [Float]) {
        let limit = min(27_600,max(1_440,desired))
        let shift = pause.width > 8_400 ? 7_680 : 5_280
        let width = max(1_440,pause.width+min(shift,max(-shift,Int(Double(limit-pause.width)*0.8))))
        let left = min(pause.width,width)/2
        let right = min(pause.width,width)-left
        let fade = min(120,left/2)
        out.append(contentsOf:x[pause.start..<(pause.start+left-fade)])
        for i in 0..<fade { out.append(x[pause.start+left-fade+i]*Float(fade-i)/Float(fade)) }
        if width > left+right { out.append(contentsOf:repeatElement(0,count:width-left-right)) }
        for i in 0..<fade { out.append(x[pause.end-right+i]*Float(i)/Float(fade)) }
        out.append(contentsOf:x[(pause.end-right+fade)..<pause.end])
    }

    /// Nil signals insufficient evidence. The caller can use the unchanged
    /// Mandarin result, or keep the original take if generation was rejected.
    static func transfer(reference: [Float], generated: [Float],
                         cancelled: () -> Bool = { false }) -> Adjustment? {
        guard let source = analyze(reference,cancelled:cancelled),
              let target = analyze(generated,cancelled:cancelled),
              (0.55...1.8).contains(source.duration/target.duration),
              abs(source.center-target.center) < 8 else { return nil }
        let pairs = aligned(source,target)
        var result = [Float]()
        result.reserveCapacity(min(maxSamples,Int(Double(generated.count)*1.08)))
        var curve = Curve()
        var a = 0, b = 0
        for (from,to) in pairs {
            guard append(generated,source:source,target:target,from:a..<from.start,to:b..<to.start,
                         curve:&curve,output:&result,cancelled:cancelled) else { return nil }
            gap(generated,pause:to,desired:from.width,into:&result)
            a = from.end
            b = to.end
        }
        guard append(generated,source:source,target:target,from:a..<source.count,to:b..<target.count,
                     curve:&curve,output:&result,cancelled:cancelled),
              !cancelled(), result.count <= maxSamples, result.allSatisfy({ $0.isFinite && abs($0) <= 1.5 }),
              abs(result.count-source.count) <= abs(target.count-source.count) + rate/10 else { return nil }
        return Adjustment(samples:result,matchedPauses:pairs.count,maxPitchShift:curve.peakPitch,
                          maxEmphasis:curve.peakGain,maximumTempoChange:curve.peakStretch)
    }
}
