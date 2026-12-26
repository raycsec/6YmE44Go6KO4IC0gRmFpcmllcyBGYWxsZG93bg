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
    static func readable(_ part: String) -> Bool {
        part.unicodeScalars.contains {
            (0x3041...0x3096).contains($0.value) || (0x30A1...0x30FA).contains($0.value) ||
            (0x4E00...0x9FFF).contains($0.value)
        }
    }

    static func japanese(_ text: String) -> [String]? {
        // Byte-level BPE produces at most one token per input byte. Reserve
        // the other half of the 1,024 rows for the prompt and audio frames.
        guard text.utf8.count <= 512, (1...96).contains(text.count),
              !text.contains("<"), !text.contains(">") else { return nil }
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

/// The existence of a caption does not imply that it is the narrator's speech.
/// A stage sound accompanying prose stays on its own bus in either language.
enum NarrationKind: Equatable {
    case recordedVoice, namedDialogue, unidentifiedSpeaker, effect, picture, prose

    static func classify(_ line: Dialogue) -> Self {
        if line.voice?.clean != nil { return .recordedVoice }
        let sound = line.se?.clean != nil || line.stageSounds?.isEmpty == false
        guard let text = line.zh.clean ?? line.ja?.clean else { return sound ? .effect : .picture }
        let name = line.audioIdentity
        if !name.isEmpty {
            if ["未知", "未知话者", "不明", "不明话者", "某人", "unknown"].contains(name.lowercased())
                || !name.contains(where: { $0.isLetter || $0.isNumber }) { return .unidentifiedSpeaker }
            return .namedDialogue
        }
        guard line.voiceChannel == nil, line.localSpeech == nil,
              !"「『“\"【（(‘".contains(text.first ?? " ") else { return .unidentifiedSpeaker }
        guard text.unicodeScalars.contains(where: {
            (0x4E00...0x9FFF).contains($0.value) ||
                (line.zh.clean == nil && (0x3041...0x30FA).contains($0.value))
        }) else {
            return sound ? .effect : .picture
        }
        // Standalone cries and effects without a named speaker aren't prose.
        let syllables = text.filter(\.isLetter)
        if !syllables.isEmpty && syllables.allSatisfy({ "啊呀唔呜哇哈哼哎嗯哦唉噢欸咦嘶咳嘭砰轰咚哒咔嚓喀啪嗒嗡哗沙啦叮当铃铛咣哐噗唰".contains($0) }) {
            return sound ? .effect : .unidentifiedSpeaker
        }
        return .prose
    }
}

/// The private bundle has a bilingual voice. Legacy narrator imports are
/// Mandarin only. Never substitute a translation or a character recording.
struct NarrationCatalog: Sendable {
    static let actor = EmbeddedSpeech.actor
    /// Also reserve the original WAV, its lossless wrap and the older AAC.
    /// Renaming an audition file must not promote it to a character source.
    static let reservedReferences: Set<String> = [
        EmbeddedSpeech.digest,
        "c8bd63a37ac42c9095e761b9c40b2e04fd1473ea2bdfd3d5f5edba0b1e081d4c",
        "fdb6fa05344cd06a327a5efd54f5ca2e2b78e3c16ca2f03aecaee44dfb179c4f",
        "0c3216f906aa32b9ea262fa9713af51ba08eb6a07444f1cbe3d42328b3437883",
        "4246cde42335683fa354526680cc31c31bea39c94d1485ec51499395c8fe9208",
        "4df6dde4e42634c31e2eecbce0d734f10de5fa70776f76301631a8d3a31a669e",
        "2859556807d29d42ad341d1a2abcd4e525afa1235bba9048f04a6fe0d363516a"
    ]
    struct Binding: Sendable {
        let take: String
        let reference: String?
        let permit: SpeechPermit?
        var recorded: Bool { reference == nil }
    }
    private let project: String
    private let prefix: String
    private let recordings: Set<String>
    private let recordedJapanese: Set<String>
    private let reference: String?
    private let digest: String?
    var hasReference: Bool { reference != nil }
    var supportsJapanese: Bool {
        !recordedJapanese.isEmpty || (reference == EmbeddedSpeech.key && digest == EmbeddedSpeech.digest)
    }

    init(project: String, keys: Set<String>, builtIn:Bool = EmbeddedSpeech.required,
         japaneseClips:Set<String> = []) {
        self.project = project
        let base = "nar1.\(project.utf8.count).\(project)."
        prefix = base
        guard builtIn || !keys.isEmpty || !japaneseClips.isEmpty, Story.validID(project) else {
            recordings = []
            recordedJapanese = []
            reference = nil
            digest = nil
            return
        }
        let refs = keys.filter { $0.hasPrefix(base + "r.") }
        recordings = keys.filter { $0.hasPrefix(base + "c.") }
        recordedJapanese = japaneseClips.filter { $0.hasPrefix(base + "j.") }
        if builtIn {
            reference = EmbeddedSpeech.key
            digest = EmbeddedSpeech.digest
            return
        }
        // A second active reference is ambiguous. Pre-recorded lines still work.
        if refs.count == 1, let ref = refs.first,
           let sha = Self.decodeReference(String(ref.dropFirst(base.utf8.count + 2))) {
            reference = ref
            digest = sha
        } else {
            reference = nil
            digest = nil
        }
    }

    private static func decodeReference(_ text: String) -> String? {
        guard text.utf8.count == 43, !text.contains("+"), !text.contains("/") else { return nil }
        let encoded = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + "="
        guard let data = Data(base64Encoded:encoded), data.count == 32,
              data.base64EncodedString() == encoded else { return nil }
        return data.map { String(format:"%02x",$0) }.joined()
    }

    /// Exposed for the pack builder. The filename stamp invalidates stale
    /// captions on edit. The package itself is authenticated by its SHA-256.
    func take(for line: Dialogue, language: VoiceLanguage = .zh) -> String? {
        let original: String
        switch language {
        case .zh:
            guard line.zh.clean != nil else { return nil }
            original = line.zh
        case .ja:
            guard supportsJapanese, let script = line.ja?.clean,
                  !"「『“\"【（(‘".contains(script.first ?? " "),
                  !script.contains("<"), !script.contains(">"),
                  NarrationPhrasing.readable(script) else { return nil }
            original = script
        }
        guard NarrationKind.classify(line) == .prose else { return nil }
        guard let key=SpeechPermit.destination(prefix:prefix + (language == .ja ? "j." : "c."),
                                               id:line.id, text:original) else { return nil }
        // An authored studio take has no inference context limit. Missing
        // takes still obey the same segmentation rules as the renderer.
        if language == .ja, !recordedJapanese.contains(key),
           NarrationPhrasing.japanese(original) == nil { return nil }
        return key
    }

    func binding(for line: Dialogue, language: VoiceLanguage = .zh) -> Binding? {
        guard reference != nil || !(language == .ja ? recordedJapanese : recordings).isEmpty,
              let key = take(for:line, language:language) else { return nil }
        if (language == .ja ? recordedJapanese : recordings).contains(key) {
            return Binding(take:key, reference:nil, permit:nil)
        }
        if language == .ja && (reference != EmbeddedSpeech.key || digest != EmbeddedSpeech.digest) {
            return nil
        }
        let original = language == .ja ? line.ja : line.zh
        guard let reference, let digest, let original, let caption = original.clean, caption.count <= 96,
              !caption.contains("<"), !caption.contains(">") else { return nil }
        let permit = SpeechPermit(project:project, id:line.id, take:key, actor:Self.actor,
                                  caption:original, input:caption, sourceSHA256:digest)
        return Binding(take:key, reference:reference, permit:permit)
    }

    func binding(for line: Dialogue, in activeProject: String, language: VoiceLanguage = .zh) -> Binding? {
        activeProject == project ? binding(for:line, language:language) : nil
    }

    func identity(for line: Dialogue) -> String {
        if line.voice?.clean == nil,
           binding(for:line) != nil || (supportsJapanese && binding(for:line, language:.ja) != nil) {
            return Self.actor
        }
        return line.audioIdentity
    }
}
