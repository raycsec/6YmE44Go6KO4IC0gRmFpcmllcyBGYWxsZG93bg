import Foundation

// A neutral formant sweep, independent of any recording or project.
@main
enum VoiceSmoke {
    static func reference() -> [Float] {
        let vowel = [(730.0, 1100.0), (360.0, 2200.0), (520.0, 960.0), (570.0, 1770.0)]
        var phase = 0.0
        return (0..<100800).map { n -> Float in
            let t = Double(n) / 24000.0
            let part = Int(t / 0.35)
            let u = t / 0.35 - Double(part)
            let f0 = 193.0 + 19.0 * sin(t * 6.6) + 12.0 * sin(t * 22.0)
            phase += f0 * 2 * Double.pi / 24000
            let v = vowel[part % 4]
            var y = 0.0
            for k in 1...24 {
                let f = Double(k) * f0
                let one = exp(-pow((f - v.0) / 170, 2))
                let two = exp(-pow((f - v.1) / 220, 2))
                let amp = 0.35 / Double(k) + one * 0.29 + two * 0.17
                y += amp * sin(Double(k) * phase)
            }
            return Float(y * 0.29 * min(1.0, u * 19.0) * max(0.0, min(1.0, (0.91-u)*11)))
        }
    }

    @available(macOS 15, *)
    static func exercise(_ archive: URL, root: URL, rendered: URL) throws {
        let fm = FileManager.default
        let tiny = root.deletingLastPathComponent().appendingPathComponent("empty.ffmodel")
        try Data([1,2]).write(to: tiny)
        do {
            _ = try DialogueModelInstaller.install(from: tiny, in: root)
            fatalError("accepted truncated file")
        } catch DialogueModelInstaller.Failure.invalid {}
        let poison = root.deletingLastPathComponent().appendingPathComponent("broken.ffmodel")
        try DialogueWeights.header.write(to: poison)
        let handle = try FileHandle(forWritingTo: poison)
        try handle.truncate(atOffset: UInt64(DialogueModelInstaller.archiveSize))
        try handle.close()
        do {
            _ = try DialogueModelInstaller.install(from: poison, in: root)
            fatalError("accepted wrong digest")
        } catch DialogueModelInstaller.Failure.digest {}
        try fm.removeItem(at: poison)
        var checks = 0
        do {
            _ = try DialogueModelInstaller.install(from: archive, in: root) {
                checks += 1
                return checks > 15
            }
            fatalError("ignored cancellation")
        } catch DialogueModelInstaller.Failure.cancelled {}
        precondition(!fm.fileExists(atPath: DialogueModelInstaller.installed(in: root).path))
        let base = try DialogueModelInstaller.install(from: archive, in: root)
        let reopened = try DialogueModelInstaller.install(from: archive, in: root)
        precondition(base == reopened)
        print("PASS manifest, corruption, interrupted and resumed import,", DialogueModelInstaller.entries.count, "files")
        let start = Date()
        let model = try LocalMandarin(root: base)
        print("Core ML startup", Date().timeIntervalSince(start))
        let source = base.deletingLastPathComponent().appendingPathComponent("source.wav")
        try LocalMandarin.wave(reference()).write(to: source, options: .atomic)
        let mono = try LocalMandarin.mono24k(source)
        precondition(mono.count == 100800)
        do {
            _ = try model.render(reference: mono, text: "测试", seed: 1, cancelled: { true })
            fatalError("ignored cancellation")
        } catch LocalMandarin.Issue.cancelled {}
        do {
            _ = try model.render(reference: [], text: "测试", seed: 1, cancelled: { false })
            fatalError("empty reference")
        } catch is QwenANEError {}
        let text = "今天天气很好，我们一起去公园散步吧。"
        for seed: UInt64 in [314, 410, 451, 19] {
            do {
                let line = try model.render(reference: mono, text: text, seed: seed, cancelled: { false })
                try line.wave.write(to: rendered, options: .atomic)
                let samples = try LocalMandarin.mono24k(rendered)
                precondition(abs(Double(samples.count) - 24000.0 * line.seconds) < 1.0)
                let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
                precondition(line.milliseconds > 0 && peak > 0.02 && peak < 0.96)
                print("PASS Mandarin", seed, line.seconds, "s; inference", line.milliseconds, "ms; peak", peak)
                return
            } catch LocalMandarin.Issue.rejected { print("Discarded", seed) }
        }
        fatalError("no usable generated audio")
    }

    static func main() throws {
        guard #available(macOS 15, *) else { fatalError("need Core ML state support") }
        let args = CommandLine.arguments
        try exercise(URL(fileURLWithPath: args[1]), root: URL(fileURLWithPath: args[2], isDirectory: true),
                     rendered: URL(fileURLWithPath: args[3]))
    }
}
