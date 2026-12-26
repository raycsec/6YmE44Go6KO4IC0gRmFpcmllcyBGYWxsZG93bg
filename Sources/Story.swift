import Foundation

/// Pure data structures. Content never contains native code, TJS, or executable expressions.
struct Story: Decodable {
    let id: String?
    let title: String?
    let subtitle: String?
    let start: String?
    var scenes: [SceneBook]
    var flow: Flow?
    let toggles: [ScriptSetting]?
    let theme: ThemeSpec?
    let canvas: CanvasSpec?
    var performance: StageTable?
    /// Equivalent authored stops can share the prior-read indication. Their
    /// stable IDs remain separate everywhere that records actual navigation.
    var sharedReadGroups: [[String]]?
    var stageSize: CanvasSpec { canvas ?? .standard }

    /// The album can preview optional artwork independently from story choices.
    /// Only toggles are applied when the player resumes a save.
    var documentSwitches: [ScriptSetting] { (toggles ?? []) + (theme?.galleryToggles ?? []) }
    /// The original replay controller copies only its declared inputs before the
    /// first instruction. Subsequent in-script assignments belong to the visit.
    var recallSwitches: [ScriptSetting] {
        let extra = Set(theme?.recallGalleryFlags ?? [])
        return (toggles ?? []) + (theme?.galleryToggles ?? []).filter { extra.contains($0.flag) }
    }
    var catalogueSwitches: [ScriptSetting] {
        guard let custom = theme?.galleryToggles else { return toggles ?? [] }
        let shared = Set(theme?.sharedGalleryFlags ?? [])
        return (toggles ?? []).filter { shared.contains($0.flag) } + custom
    }

    static func validID(_ id: String) -> Bool {
        id.range(of: #"^[a-z0-9][a-z0-9._-]{0,95}$"#, options: .regularExpression) != nil
            && !id.contains("\n")
    }

    /// Implicit IDs are only for early examples. Authors should specify a stable explicit story.id.
    var projectID: String {
        if let id { return id }
        let identity = (title ?? "") + "|" + scenes.map(\.id).joined(separator: "|")
        var value: UInt64 = 14695981039346656037
        for byte in identity.utf8 { value = (value ^ UInt64(byte)) &* 1099511628211 }
        return "legacy-" + String(value, radix: 16)
    }
}

struct ScriptSetting: Decodable, Identifiable {
    let flag: Int
    let label: String
    let enabled: Bool
    var id: Int { flag }
}

/// Choice and route captions are display text. Keep the original Chinese
/// label untouched for existing bookmarks and selection history.
private func caption(_ label: String, japanese: String?, in language: SubtitleLanguage) -> String {
    guard language != .zh, let translation = japanese?.clean else { return label }
    if language == .ja || label.clean == nil { return translation }
    return translation == label.clean ? label : label + "\n" + translation
}

/// A reproducible scene path. Choice keys survive edits to earlier chapters.
/// Offsets are indices in the visible list after all conditions are evaluated.
struct ChapterRoute: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let detail: String
    var titleJa: String?
    var detailJa: String?
    let count: Int
    let flags: [Int:Int]
    let choices: [Int:Int]
    let nextScene: String?
    // A catalogue path may include consecutive in-script calls. A source
    // entry is a stable line id inside the first block, never an arbitrary PC.
    var children: [String]?
    var entryLine: String?
}

extension ChapterRoute {
    func title(in language: SubtitleLanguage) -> String { caption(title, japanese:titleJa, in:language) }
    func detail(in language: SubtitleLanguage) -> String { caption(detail, japanese:detailJa, in:language) }
    func matchesDirectory(_ query: String) -> Bool {
        title.localizedCaseInsensitiveContains(query) || detail.localizedCaseInsensitiveContains(query)
            || titleJa?.localizedCaseInsensitiveContains(query) == true
            || detailJa?.localizedCaseInsensitiveContains(query) == true
    }
}

/// Source notes never have a program counter, so reading one cannot advance
/// the main story, trigger a gallery unlock, or move a bookmark.
struct OriginalPage: Decodable, Identifiable, Sendable {
    let id: String
    let position: Int
    let name: String?
    let zh: String
}

struct SceneBook: Decodable, Identifiable {
    let id: String
    var title: String
    var titleJa: String?
    var section: String?
    /// Marks an original optional scene, independent of its localized section title.
    var interlude: Bool?
    var lines: [Dialogue]
    var routes: [ChapterRoute]?
    var originalPages: [OriginalPage]?
    /// Final fade belongs to the outgoing edge, after the last click.
    var closing: [String:StageCommand]?
    var recallClosing: [String:StageCommand]?
    let next: String?
    let choices: [ChapterChoice]?
    let available: Bool?
    var included: Bool { available != false }
    var displayTitle: String { title.clean ?? id.uppercased() }
    func title(in language: SubtitleLanguage) -> String {
        language == .ja ? (titleJa?.clean ?? displayTitle) : displayTitle
    }

    /// The end card has room for both languages. Keep compact labels and
    /// stored bookmark titles on their original single-line representation.
    func endingTitle(in language: SubtitleLanguage) -> String {
        caption(title.clean ?? "", japanese:titleJa, in:language).clean ?? displayTitle
    }
}

struct ChapterChoice: Decodable {
    let label: String
    let target: String
    var labelJa: String?
    func matchesDirectory(_ query: String) -> Bool {
        label.localizedCaseInsensitiveContains(query) || labelJa?.localizedCaseInsensitiveContains(query) == true
    }
}

struct Dialogue: Decodable, Identifiable {
    let id: String
    var name: String?
    var nameJa: String?
    var zh: String
    var ja: String?
    var rubyJa: [RubyJa]?
    let voice: String?
    var voiceRole: String?
    var voiceChannel: Int?
    var localSpeech: SpeechPermit?
    /// Opaque layer-8 color active at this authored stop, in sRGB.
    var screenColor: Int?
    var audioIdentity: String { voiceRole?.clean ?? speaker }

    /// Compare the installed page after applying user translations. A changed
    /// line must stop read-only skip, even when its source marked it as shared.
    /// The stage table is project-wide and assigned by StoryIndex.line.
    func matchesReadPage(_ other: Dialogue) -> Bool {
        guard name == other.name, nameJa == other.nameJa, zh == other.zh, ja == other.ja,
              rubyJa == other.rubyJa, voice == other.voice, voiceRole == other.voiceRole,
              voiceChannel == other.voiceChannel, localSpeech == other.localSpeech,
              se == other.se, bgm == other.bgm, place == other.place, effect == other.effect,
              screenColor == other.screenColor, bg == other.bg, layers == other.layers,
              variant == other.variant, insert == other.insert, waitBefore == other.waitBefore,
              transitions == other.transitions, stageSounds == other.stageSounds else { return false }
        return true
    }
    var se: String?
    var bgm: String?
    let bg: String?
    let layers: [ArtLayer]?
    let variant: ArtVariant?
    let place: String?
    let effect: String?
    var insert: FrameSequence?
    var waitBefore: PageWait?
    var transitions: [StageCommand]?
    var stageSounds: [StageSoundRoute]?
    var stageTable: StageTable?

    /// A bookmark opens on the caption, after a transient effect whose
    /// original end point precedes that caption. Do not restart it on load.
    var captionEffect:String? {
        guard let routes = stageSounds, se?.clean != nil else { return se }
        let ended = routes.allSatisfy { route in
            route.cues.last(where:{ !$0.op.music })?.op == .stopse
        }
        return ended ? "" : se
    }

    func waitingFrame() -> Dialogue? {
        guard let waitBefore else { return nil }
        return Dialogue(id:id, zh:"", voice:nil, screenColor:screenColor,
                        se:waitBefore.stopEffect ? "" : nil, bgm:bgm, bg:bg,
                        layers:layers, variant:variant, place:place, effect:nil)
    }

    var speaker: String { name?.clean ?? nameJa?.clean ?? "" }
    func speaker(in language: SubtitleLanguage) -> String {
        language == .ja ? (nameJa?.clean ?? speaker) : speaker
    }

    func primary(in language: SubtitleLanguage) -> String {
        language == .ja ? (ja?.clean ?? zh) : (zh.clean ?? ja ?? "")
    }

    func secondary(in language: SubtitleLanguage) -> String? {
        guard language == .both, let text = ja?.clean, let chinese = zh.clean, text != chinese else { return nil }
        return text
    }

    func ruby(in language: SubtitleLanguage) -> RubyCaption? {
        guard language != .zh, let annotations = rubyJa, !annotations.isEmpty,
              let source = ja, let japanese = source.clean else { return nil }
        let paired = secondary(in:language)
        let text = paired ?? primary(in:language)
        guard text.clean == japanese else { return nil }
        return RubyCaption(source:source,text:text,secondary:paired != nil,annotations:annotations)
    }

    /// A text-only localization edit cannot safely reuse the old UTF-16 ranges.
    mutating func replaceJapanese(_ text: String) {
        if ja?.utf16.elementsEqual(text.utf16) != true { rubyJa = nil }
        ja = text
    }
}

extension String {
    private static let surroundingSpace = CharacterSet.whitespacesAndNewlines

    var clean: String? {
        guard let first = unicodeScalars.first, let last = unicodeScalars.last else { return nil }
        if !Self.surroundingSpace.contains(first), !Self.surroundingSpace.contains(last) { return self }
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

struct Choice: Decodable, Equatable, Sendable {
    let label: String
    let target: Int
    var tests: [FlagTest]? = nil
    var labelJa: String?
    func label(in language: SubtitleLanguage) -> String { caption(label, japanese:labelJa, in:language) }
}

enum ReaderError: LocalizedError {
    case empty, duplicate(String), target(String), line(String), operation(Int), loop, outdated, invalidSelection
    case invalidID, invalidCanvas, foreignPatch, invalidLocale(String)
    case script(Int, Instruction.Fault)
    var errorDescription: String? {
        switch self {
        case .empty: return "当前故事没有可读的章节。"
        case .duplicate(let id): return "编号 \(id) 在故事中重复出现。"
        case .target(let id): return "找不到这个故事分支的目标位置（\(id)）。"
        case .line(let id): return "缺少台词 \(id)。请检查故事文件版本。"
        case .script(let pc, let problem): return "故事指令 \(pc) 无效（\(problem.rawValue)）。"
        case .operation(let pc): return "故事指令 \(pc) 无法识别。请检查故事文件版本。"
        case .loop: return "连续执行的故事指令过多。已暂停，请从章节目录重新进入。"
        case .outdated: return "这个存档所在的段落已经变动，请从目录重新选择章节。"
        case .invalidSelection: return "这个选项目前不可用。"
        case .invalidCanvas: return "作品画布或图层尺寸不受支持。"
        case .invalidID: return "作品 ID 无效。请使用小写字母、数字、句点、下划线和短横线。"
        case .foreignPatch: return "更新包与作品 ID 不一致。未更改现有内容，请确认已导入对应作品的完整包。"
        case .invalidLocale(let id): return "语言更新包含无效的台词或章节（\(id)）。请检查包版本。"
        }
    }
}

struct Address {
    let scene: Int
    let row: Int
}
