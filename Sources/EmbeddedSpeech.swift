import Foundation

/// This flag is set by the private product builder only. Never infer a
/// bundled voice from an arbitrary file or an editable preference.
enum EmbeddedSpeech {
    static let required = Bundle.main.object(forInfoDictionaryKey:"SpeechEmbeddedModelRequired") as? Bool == true
    static let actor = "@narrator.zh.v1"
    // Only a newer signed build changes this revision and its pinned digest.
    // The speaker identity remains stable, but old model output is not reused.
    static let revision = 3
    static let digest = "2c6be0400cdd5fb2c230dd2a47a914f37e2d51da0eaa59421b611d8701e019f0"
    static let key = "embedded.narrator.\(revision)." + digest
    static var reference:URL? {
        Bundle.main.url(forResource:"VoiceTestReference",withExtension:"m4a")
            ?? Bundle.main.url(forResource:"VoiceTestReference",withExtension:"m4a",subdirectory:"Content")
    }
}

/// One decision for the catalogue, preview and renderer. Japanese prose may
/// span an entire sentence without punctuation. Keep it in one context in
/// that case, so a forced cut cannot change a word or a kanji reading.
enum NarrationPhrasing {
    static func japanese(_ text: String) -> [String]? {
        // Byte-level BPE produces at most one token per input byte. Reserve
        // the other half of the 1,024 rows for the prompt and audio frames.
        guard text.utf8.count <= 512, (1...96).contains(text.count),
              !text.contains("<"), !text.contains(">") else { return nil }
        func readable(_ part: String) -> Bool {
            part.unicodeScalars.contains {
                (0x3041...0x3096).contains($0.value) || (0x30A1...0x30FA).contains($0.value) ||
                (0x4E00...0x9FFF).contains($0.value)
            }
        }
        guard readable(text) else { return nil }
        if text.count <= 72 { return [text] }
        let chars = Array(text)
        let lower = max(15, chars.count-72), upper = min(72, chars.count-15)
        let center = chars.count/2
        let cuts = (lower...upper).filter { "。！？、…，,.!?".contains(chars[$0-1]) }
        for cut in cuts.sorted(by: { abs($0-center) < abs($1-center) }) {
            let a = String(chars[..<cut]), b = String(chars[cut...])
            if readable(a), readable(b) { return [a,b] }
        }
        return [text]
    }
}

