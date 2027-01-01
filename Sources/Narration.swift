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
        let content = AssetDepot.resources.appendingPathComponent("Content",isDirectory:true)
        let file = content.appendingPathComponent("VoiceTestReference.m4a")
        let fm = FileManager.default
        guard content.isFileURL,
              (try? fm.attributesOfItem(atPath:content.path)[.type]) as? FileAttributeType == .typeDirectory,
              (try? fm.attributesOfItem(atPath:file.path)[.type]) as? FileAttributeType == .typeRegular
        else { return nil }
        return file
    }
}

/// One decision for the catalogue, preview and renderer. Japanese prose may
/// span an entire sentence without punctuation. Keep it in one context in
/// that case, so a forced cut cannot change a word or a kanji reading.
enum NarrationPhrasing {
    // Unicode 17 assigned Han + compatibility ideographs. Keep this in sync
    // with the standalone VSProsody target, independent of the OS Unicode data.
    static func readable(_ part: String, allowKana: Bool = true) -> Bool {
        part.unicodeScalars.contains {
            switch $0.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFA6D, 0xFA70...0xFAD9,
                 0x20000...0x2A6DF, 0x2A700...0x2B81D, 0x2B820...0x2CEAD, 0x2CEB0...0x2EBE0,
                 0x2EBF0...0x2EE5D, 0x2F800...0x2FA1D, 0x30000...0x3134A, 0x31350...0x33479:
                return true
            // Halfwidth length, voicing and punctuation marks alone are silent.
            case 0x3041...0x3096, 0x309F, 0x30A1...0x30FA, 0x30FF, 0x31F0...0x31FF,
                 0xFF66...0xFF6F, 0xFF71...0xFF9D, 0x1B000...0x1B122, 0x1B132,
                 0x1B150...0x1B152, 0x1B155, 0x1B164...0x1B167:
                return allowKana
            default: return false
            }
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
        guard NarrationPhrasing.readable(text, allowKana:line.zh.clean == nil) else {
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
    private let supplements: [String:Supplement]
    private let reference: String?
    private let digest: String?
    var hasReference: Bool { reference != nil }
    var supportsJapanese: Bool {
        !recordedJapanese.isEmpty || (reference == EmbeddedSpeech.key && digest == EmbeddedSpeech.digest)
    }

    init(project: String, keys: Set<String>, builtIn:Bool = EmbeddedSpeech.required,
         japaneseClips:Set<String> = [], supplements:[String:Supplement] = [:]) {
        self.supplements = builtIn ? supplements : [:]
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

    /// Additional marked-up prose is eligible only as an installed studio
    /// recording. Revision markers pair the project, cue and both captions.
    /// Pack admission verifies the full SHA-256 receipts before installation.
    private static let reviewedProse: Set<UInt64> = [
        // JP27. Uncredited introductions and remembered quotations only.
        // The original (empty Japanese) edition key still requires its matching take.
        0x066c805019d346c8, 0x20d0dd7bb21ff22c, 0x2b8ac031b8bca79d,
        0x5cbb8b7e955f8888, 0x8e67acf249a1ec38, 0x911573cf444e7bed,
        0xb0d9da15adac4bff, 0xc8bc38e38b68a376, 0xd3fbb1826c2e69ea,
        0x044500f18bd6bd83, 0x053741cbe94b0355, 0x0644c3c55b7f1974, 0x06e7590c9cd0afe5, 0x0709cd809cd2f15e,
        0x08114bdb841b9d6d, 0x08f2c08a5e5285b3, 0x0ee2621dbf03bf7c, 0x0fd06fea42db5e03, 0x100fbe28785e66f7,
        0x11b0362b00dac995, 0x131923227b8de606, 0x17d6532d9c88a681, 0x1b653171c10e438e, 0x1c32826cc9c813d3,
        0x1d3939a48e0f9841, 0x2010f40486df5dc9, 0x202ecff3d37a565a, 0x24362bf501d98746, 0x25bf45b970cf862a,
        0x270db82db2622665, 0x277ddf8678df0c2f, 0x289ead5b483a2b4d, 0x2a3aa23821fa5389, 0x31bc0830f7514965,
        0x32275405470056df, 0x37c7087328eb5ab8, 0x393a49bc5f822313, 0x3980b503e2b7bc57, 0x3aa30c4047be1198,
        0x3b19ca1af736a39d, 0x3ccf554deae830c0, 0x3da91a5b21b9f754, 0x40493ca79e084d78, 0x430cd722df08ed6e,
        0x453d0fe269407b1b, 0x4593adfc9bcf001c, 0x4ad8b1f07097997b, 0x4b7d9152d5142f08, 0x4ca88b275d258feb,
        0x503b73dfda776e74, 0x505f892d0301f981, 0x521a34b761aa342f, 0x545bf5e832980a60, 0x567ddd984666cb5b,
        0x56b8d8bc590a8690, 0x56e6b9fdcd9e348b, 0x58cb6b8a932d4f1e, 0x5938efe5b0fecaf3, 0x5bf45334a5dc7da0,
        0x5cd5c9ae4f80bcee, 0x5cdf67748b83d607, 0x5dfe637734eb9235, 0x5e075488f5a3953f, 0x60266ec068073bda,
        0x624983dace220615, 0x63a81c05afc441d7, 0x669b4239da073b04, 0x68287111e8412093, 0x6a300c4fcd83ada3,
        0x6e363d77ac129f04, 0x70edabd4584aba55, 0x724f29234b6426bf, 0x72e7104dca4c9bc7, 0x74d15b9338dff92f,
        0x769eaeb213672dc7, 0x770c2ec10fedf43e, 0x78d3773379334a8e, 0x79d1756bef8e4bd7, 0x7abc1c77050bf6a8,
        0x7b380d35b1b83c56, 0x7c2abd6f5a38e947, 0x7c6b607d31b3ca09, 0x7dd494e672bcb46a, 0x821317b25f7a6f4e,
        0x83d31ca00ece9b9c, 0x83edc7fe0c5e4ff7, 0x84330fba47c39869, 0x87f566a840c56706, 0x8a9e6d85b3b59289,
        0x8b1773b7f76b277a, 0x8b8a96c4aa93a633, 0x8cdaef19d2f2cf51, 0x8e99a23339af810c, 0x907834b41ba18b94,
        0x923235c2d78b68b1, 0x9a95afbebe82006a, 0x9aca747fac35248d, 0x9bf5b278e0c85e3d, 0x9e62f91a79daaf07,
        0x9e95c7a96705cb36, 0xa00a5b4d3a29f959, 0xa4425ac7d0967be7, 0xa63f6e6a8377cbee, 0xa7d9c5b01449a323,
        0xa82e9706d866dc06, 0xabfd0e274813ee2a, 0xac453343e6c2237d, 0xadc888e9910c28aa, 0xaf0407c3dde57677,
        0xb1c30d434cd55d72, 0xb250525941366bac, 0xb36ca4a2100b63e7, 0xb6119f90a5cc40c5, 0xb80d18f403d0cef3,
        0xb857afe485520e60, 0xbcb77b6c39c33ed5, 0xc020c0a151e2d9a1, 0xc028c200269b5e64, 0xc649e3553bbee62a,
        0xc85469ff46b57c83, 0xcabf7923ee992876, 0xcb07e66a25b548ea, 0xcff31dddf2d209ba, 0xd33ddea914d438da,
        0xd3ffe5bacf62170c, 0xd6ddb76210d393b7, 0xd9f8efe0abaf1626, 0xddc1c15c3b442ea8, 0xde9a09c83ee4f7d7,
        0xdf3d114b711f2446, 0xe227ec8bac2cb4e2, 0xe660346a2105c7de, 0xe8813e2fb753ad3b, 0xea1adba7632f91ab,
        0xf04888b5d1e4f179, 0xf0675c3a76ca69a5, 0xf0803b75cba967ab, 0xf2a85a9c7a69277f, 0xf49ab7d4248f2d9e,
        0xfb44cfbb228a37f5, 0xfdcf6784223a1042
    ]

    /// Only a missing translation in the sealed story can retain an original
    /// reviewed exception. Keep just those pairs which need the extra guard.
    /// This is runtime state, never decoded from a user script or a bookmark.
    struct Supplement: Sendable {
        private let project: String
        private let chinese: String
        private let japanese: String

        init?(project:String, line:Dialogue, text:String, recordings:Set<String>) {
            guard line.ja?.clean == nil, line.audioIdentity.isEmpty, line.nameJa?.clean == nil,
                  line.voice == nil, line.voiceChannel == nil, line.localSpeech == nil,
                  line.zh.clean != nil, let translation=text.clean else { return nil }
            let prose = NarrationKind.classify(line) == .prose
            guard !prose || "「『“\"【（(‘".contains(translation.first ?? " ") else { return nil }
            guard prose || NarrationCatalog.reviewed(line, in:project),
                  let key=SpeechPermit.destination(prefix:"nar1.\(project.utf8.count).\(project).c.",
                                                    id:line.id, text:line.zh),
                  recordings.contains(key) else { return nil }
            self.project=project
            chinese=line.zh
            japanese=text
        }

        fileprivate func matches(_ line:Dialogue, in active:String) -> Bool {
            guard project==active, line.audioIdentity.isEmpty, line.nameJa?.clean == nil,
                  line.voice == nil, line.voiceChannel == nil, line.localSpeech == nil,
                  let current=line.ja else { return false }
            return chinese.utf8.elementsEqual(line.zh.utf8) && japanese.utf8.elementsEqual(current.utf8)
        }
    }

    private static func reviewed(_ line:Dialogue, in project:String) -> Bool {
        let caption = [project, line.zh, line.ja ?? ""].joined(separator:"\0")
        guard let value = SpeechPermit.destination(prefix:"", id:line.id, text:caption),
              let stamp = UInt64(value.suffix(16), radix:16) else { return false }
        return reviewedProse.contains(stamp)
    }

    private func acceptsSupplement(_ line:Dialogue) -> Bool {
        supplements[line.id]?.matches(line, in:project) == true
    }

    /// Re-evaluate synthesis permission without carrying over installed takes.
    /// The Chinese reviewed exceptions remain recording-only.
    var unrecorded: Self {
        Self(project:project, keys:[], builtIn:true, supplements:supplements)
    }

    private func hasReviewedRecording(_ line: Dialogue, key: String, language: VoiceLanguage) -> Bool {
        guard (language == .ja ? recordedJapanese : recordings).contains(key),
              line.audioIdentity.isEmpty, line.nameJa?.clean == nil, line.voice?.clean == nil,
              line.voiceChannel == nil, line.localSpeech == nil else { return false }
        return Self.reviewed(line, in:project)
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
                  !script.contains("<"), !script.contains(">"),
                  NarrationPhrasing.readable(script) else { return nil }
            original = script
        }
        guard let key=SpeechPermit.destination(prefix:prefix + (language == .ja ? "j." : "c."),
                                               id:line.id, text:original) else { return nil }
        let quotedJapanese = language == .ja && "「『“\"【（(‘".contains(original.first ?? " ")
        if quotedJapanese || NarrationKind.classify(line) != .prose {
            guard hasReviewedRecording(line, key:key, language:language) ||
                  (acceptsSupplement(line) && (language == .ja || recordings.contains(key))) else { return nil }
        }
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
        guard let reference, let digest, let original, let caption = original.clean, caption.count <= 96, caption.utf8.count <= 512,
              !caption.contains("<"), !caption.contains(">") else { return nil }
        let permit = SpeechPermit(project:project, id:line.id, take:key, actor:Self.actor,
                                  caption:original, input:caption, sourceSHA256:digest)
        return Binding(take:key, reference:reference, permit:permit)
    }

    /// A live caller may discover that a previously indexed Files recording
    /// is gone. Ask the normal, unrecorded catalog for permission again. A
    /// recording-only exception must never become a local generation rule.
    func binding(for line: Dialogue, in activeProject: String, language: VoiceLanguage = .zh,
                 available: (String) -> Bool = { _ in true }) -> Binding? {
        guard activeProject == project, let entry = binding(for:line, language:language) else { return nil }
        guard entry.recorded, !available(entry.take) else { return entry }
        guard reference == EmbeddedSpeech.key, digest == EmbeddedSpeech.digest,
              NarrationKind.classify(line) == .prose || (language == .ja && acceptsSupplement(line))
        else { return nil }
        let builtIn = unrecorded
        guard let recovery = builtIn.binding(for:line, language:language),
              recovery.take == entry.take, recovery.reference == EmbeddedSpeech.key,
              recovery.permit?.sourceSHA256 == EmbeddedSpeech.digest else { return nil }
        return recovery
    }

    func identity(for line: Dialogue) -> String {
        if line.voice?.clean == nil,
           binding(for:line) != nil || (supportsJapanese && binding(for:line, language:.ja) != nil) {
            return Self.actor
        }
        return line.audioIdentity
    }
}
