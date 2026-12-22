import Foundation

/// Pure data structures. Content never contains native code, TJS, or executable expressions.
struct Story: Decodable {
    let id: String?
    let title: String?
    let subtitle: String?
    let start: String?
    var scenes: [SceneBook]
    let flow: Flow?
    let toggles: [ScriptSetting]?
    let theme: ThemeSpec?
    let canvas: CanvasSpec?
    var stageSize: CanvasSpec { canvas ?? .standard }

    /// The album can preview optional artwork independently from story choices.
    /// Only toggles are applied when the player resumes a save.
    var documentSwitches: [ScriptSetting] { (toggles ?? []) + (theme?.galleryToggles ?? []) }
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

struct ThemeSpec: Decodable {
    let style: String?
    let titleArt: String?
    let messageArt: String?
    let slotArt: String?
    let stripArt: String?
    let choiceArt: String?
    let titleBgm: String?
    let menu: [String: String]?
    let sprites: [String: String]?
    let backdrops: [String]?
    let tracks: [String]?
    var cover: CoverProfile?
    var creditPages: [String]?
    var backdropLabels: [String]?
    // Picker art only. These paths never become layers in a rendered scene.
    var backdropIndex: [String:String]?
    var pictureIndex: [String:String]?
    var guide: [GuidePage]?
    var intro: IntroFilm?
    var cast: [PortraitSet]?
    var mix: InitialMix?
    var sampleEffect: String?
    var extrasBgm: String?
    var creditsBgm: String?
    var pictures: [PicturePlate]?
    var galleryToggles: [ScriptSetting]?
    var sharedGalleryFlags: [Int]?
    var sourceLayers: [String]?
    var listening: [ListeningClip]?
    var standingShift: Double?
    var centreFront: Bool?
    var choicePrompts: [String:[String]]?
    var recalls: [RecallItem]?
}

/// Replays reuse the book's compiled instructions. Only the entry flags and
/// bounded chapter calls differ. No separate script interpreter is involved.
struct RecallItem: Decodable, Identifiable, Sendable {
    let id: String
    let group: String
    let number: Int
    let chapters: [String]
    let flags: [Int:Int]
}
struct RecallPosition: Codable, Equatable, Sendable {
    let id: String
    var segment = 0
}
struct RecallProgram: Sendable {
    let item: RecallItem
    let ranges: [ClosedRange<Int>]
    func range(_ position: RecallPosition) -> ClosedRange<Int>? {
        guard position.id == item.id, ranges.indices.contains(position.segment) else { return nil }
        return ranges[position.segment]
    }
}

/// Published source takes live outside the voice lookup for a dialogue.
/// They can never be substituted for an actor or for an unrelated scene.
struct ListeningClip: Decodable, Sendable, Identifiable {
    enum Kind: String, Decodable, Sendable, CaseIterable {
        case startup, sample, take, effect
        var label: String {
            switch self {
            case .startup: return "开场语音"
            case .sample: return "角色试听"
            case .take: return "其他录音"
            case .effect: return "音效"
            }
        }
    }
    let key: String
    let title: String
    let kind: Kind
    let ms: Int
    /// Channel zero belongs to the shared group, never to an individual actor.
    var sampleChannel: Int?
    var id: String { key }
    var valid: Bool {
        key.range(of:#"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}\z"#,options:.regularExpression) != nil &&
        title.clean != nil && title.count <= 140 && (1...3600000).contains(ms) &&
        (sampleChannel.map { kind == .sample && (0...255).contains($0) } ?? true)
    }
}

/// A catalogue page is a real art composition, independent of a save point.
/// It may refer to layers that are not visible during a dialogue stop.
struct PicturePlate: Decodable, Sendable {
    let bg: String?
    let layers: [ArtLayer]?
    var details: [Detail]?

    /// These are manually stepped catalogue overlays. Reading progress and
    /// the timed sequence in the script are independent of this cursor.
    struct Detail: Decodable, Sendable {
        let layers: [ArtLayer]
        var dim: Bool?
        var valid: Bool {
            (1...24).contains(layers.count) &&
            layers.allSatisfy { $0.valid && MediaPaths.validGraphic($0.path) }
        }
    }

    var valid: Bool {
        (bg?.clean != nil || layers?.isEmpty == false)
            && (details.map { (1...64).contains($0.count) && $0.allSatisfy(\.valid) } ?? true)
            && (layers?.count ?? 0) <= 100 && (layers ?? []).allSatisfy(\.valid)
    }
    func frame(flags: [Int:Int]) -> FrameSpec {
        var art: [ArtLayer] = []
        for var item in layers ?? [] where (item.tests ?? []).allSatisfy({ $0.passes(flags) }) {
            item.tests = nil
            art.append(item)
        }
        return FrameSpec(base:bg,art:art)
    }
}

struct InitialMix: Decodable, Sendable {
    let speech: Double
    let effects: Double
    let music: Double
    var valid: Bool { [speech,effects,music].allSatisfy { $0.isFinite && (0...1).contains($0) } }
}

/// Proportions of the composition inside the original title artwork.
struct CoverProfile: Decodable, Sendable {
    let top: Double
    let width: Double
    let caption: Double
    let left: Double
    var valid: Bool {
        (0.25...0.70).contains(top) && (0.36...0.96).contains(width)
            && (0...top).contains(caption) && left >= 0 && left + width <= 1
    }
}

struct GuidePage: Decodable, Sendable {
    let title: String
    let body: String
}

struct IntroFilm: Decodable, Sendable {
    let path: String
    var cues: [Cue]?
    struct Cue: Decodable, Sendable {
        let start: Double
        let end: Double
        let text: String
    }
    var valid: Bool {
        guard MediaPaths.validFilm(path), (cues?.count ?? 0) <= 4096 else { return false }
        var previous: Double = 0
        for cue in cues ?? [] {
            guard cue.start >= previous, cue.end > cue.start, cue.end <= 86400,
                  cue.text.clean != nil, cue.text.utf8.count <= 4096 else { return false }
            previous = cue.end
        }
        return true
    }
    func caption(at time: Double) -> String? {
        guard let cues else { return nil }
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if cues[mid].end <= time { lo = mid + 1 } else { hi = mid }
        }
        guard lo < cues.count, cues[lo].start <= time else { return nil }
        return cues[lo].text
    }
}

struct PortraitSet: Decodable, Sendable {
    struct Piece: Decodable, Sendable {
        let name: String
        let path: String
        var preview: String?

        var valid: Bool {
            name.clean != nil && MediaPaths.validGraphic(path) &&
                (preview.map(MediaPaths.validGraphic) ?? true)
        }
    }
    let name: String
    let poses: [Piece]
    let faces: [Piece]
    func frame(background: String?, pose: Int, face: Int) -> FrameSpec {
        var art: [ArtLayer] = []
        if poses.indices.contains(pose) { art.append(ArtLayer(path:poses[pose].path)) }
        if faces.indices.contains(face) { art.append(ArtLayer(path:faces[face].path)) }
        return FrameSpec(base: background, art: art)
    }
}

struct ScriptSetting: Decodable, Identifiable {
    let flag: Int
    let label: String
    let enabled: Bool
    var id: Int { flag }
}

struct SceneBook: Decodable, Identifiable {
    let id: String
    var title: String
    var titleJa: String?
    var section: String?
    /// Marks an original optional scene, independent of its localized section title.
    var interlude: Bool?
    var lines: [Dialogue]
    let next: String?
    let choices: [ChapterChoice]?
    let available: Bool?
    var included: Bool { available != false }
    var displayTitle: String { title.clean ?? id.uppercased() }
    func title(in language: SubtitleLanguage) -> String {
        language == .ja ? (titleJa?.clean ?? displayTitle) : displayTitle
    }
}

struct ChapterChoice: Decodable {
    let label: String
    let target: String
}

struct Dialogue: Decodable, Identifiable {
    let id: String
    var name: String?
    var nameJa: String?
    var zh: String
    var ja: String?
    let voice: String?
    var voiceRole: String?
    var voiceChannel: Int?
    var localSpeech: SpeechPermit?
    /// Opaque layer-8 color active at this authored stop, in sRGB.
    var screenColor: Int?
    var audioIdentity: String { voiceRole?.clean ?? speaker }
    let se: String?
    let bgm: String?
    let bg: String?
    let layers: [ArtLayer]?
    let variant: ArtVariant?
    let place: String?
    let effect: String?
    var insert: FrameSequence?

    var speaker: String { name?.clean ?? nameJa?.clean ?? "" }
    func speaker(in language: SubtitleLanguage) -> String {
        language == .ja ? (nameJa?.clean ?? speaker) : speaker
    }

    func primary(in language: SubtitleLanguage) -> String {
        language == .ja ? (ja?.clean ?? zh) : (zh.clean ?? ja ?? "")
    }

    func secondary(in language: SubtitleLanguage) -> String? {
        guard language == .both, let text = ja?.clean, text != zh, zh.clean != nil else { return nil }
        return text
    }
}

extension String {
    var clean: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

struct ArtLayer: Decodable, Equatable, Hashable, Sendable {
    let path: String
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    var tests: [FlagTest]?
    var valid: Bool {
        guard (tests?.count ?? 0) <= 16, (tests ?? []).allSatisfy(\.valid),
              [x,y,width,height].compactMap({ $0 }).allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }),
              (width ?? 1) > 0, (height ?? 1) > 0 else { return false }
        return true
    }
}

struct FrameSequence: Decodable, Sendable {
    struct Step: Decodable, Sendable {
        let layers: [ArtLayer]
        let milliseconds: Int
    }
    let flag: Int?
    let steps: [Step]
    var valid: Bool {
        !steps.isEmpty && steps.count <= 64 && steps.allSatisfy {
            (40...12000).contains($0.milliseconds) && (1...24).contains($0.layers.count)
                && $0.layers.allSatisfy(\.valid)
        }
    }
}

struct ArtVariant: Decodable {
    let flag: Int
    let value: Int
    var clear: Bool?
    let bg: String?
    let layers: [ArtLayer]?
}

struct FrameSpec: Hashable, Sendable {
    let bg: String?
    let layers: [ArtLayer]
    // Index in the final draw order, including an optional background.
    private(set) var shadeBefore: Int? = nil

    func detail(_ step: PicturePlate.Detail, flags: [Int:Int]) -> FrameSpec? {
        var overlay: [ArtLayer] = []
        for var layer in step.layers where (layer.tests ?? []).allSatisfy({ $0.passes(flags) }) {
            layer.tests = nil
            overlay.append(layer)
        }
        guard !overlay.isEmpty else { return nil }
        var result = FrameSpec(base: bg, art: layers + overlay)
        if step.dim == true { result.shadeBefore = layers.count + (bg == nil ? 0 : 1) }
        return result
    }

    init(background: String) {
        bg = background
        layers = []
    }

    init(base: String?, art: [ArtLayer]) {
        bg = base
        layers = art
    }

    init(_ line: Dialogue?, flags: [Int: Int], step: Int? = nil) {
        // Screen fades are authoritative even between two lines with the
        // same underlying background. Never expose an obscured image to
        // thumbnails, history, Photos or speculative texture loading.
        if line?.screenColor != nil {
            bg = nil
            layers = []
            return
        }
        let alternate = line?.variant.flatMap { flags[$0.flag, default:0] == $0.value ? $0 : nil }
        bg = alternate?.clear == true ? nil : (alternate?.bg ?? line?.bg)
        var list = alternate?.layers ?? line?.layers ?? []
        if let step, let insert = line?.insert, insert.steps.indices.contains(step),
           insert.flag.map({flags[$0, default:0] == 1}) ?? true {
            list += insert.steps[step].layers
        }
        // Remove the predicates after resolution so equivalent pictures share one cache key.
        if list.contains(where: { $0.tests != nil }) {
            layers = list.compactMap { layer in
                guard let tests = layer.tests else { return layer }
                guard tests.allSatisfy({ $0.passes(flags) }) else { return nil }
                var item = layer
                item.tests = nil
                return item
            }
        } else { layers = list }
    }
}

/// Gallery navigation is stable even when a picture has many face layers.
enum PlateNavigation {
    struct Cursor: Equatable, Sendable {
        let page: Int
        let detail: Int  // zero selects the base illustration
    }

    /// Keep overlays associated with the resolved composition, not a page
    /// number that can disappear when conditional art is deduplicated.
    static func sequences(_ catalogue: [PicturePlate], flags: [Int:Int]) -> [FrameSpec:[FrameSpec]] {
        var result = [FrameSpec:[FrameSpec]]()
        for plate in catalogue {
            if Task.isCancelled { return [:] }
            guard let steps = plate.details else { continue }
            let base = plate.frame(flags:flags)
            let sequence = steps.compactMap { base.detail($0, flags:flags) }
            if !sequence.isEmpty, result[base] == nil { result[base] = sequence }
        }
        return result
    }

    static func advance(in values: [FrameSpec], details: [FrameSpec:[FrameSpec]],
                        from cursor: Cursor, step: Int, skip: Bool) -> Cursor? {
        guard values.indices.contains(cursor.page), step == -1 || step == 1 else { return nil }
        let count = details[values[cursor.page]]?.count ?? 0
        guard (0...count).contains(cursor.detail) else { return nil }
        if !skip, (0...count).contains(cursor.detail+step) {
            return Cursor(page:cursor.page,detail:cursor.detail+step)
        }
        guard let page = next(in:values,from:cursor.page,step:step,skipExpressions:skip) else { return nil }
        let last = step < 0 && !skip ? details[values[page]]?.count ?? 0 : 0
        return Cursor(page:page,detail:last)
    }

    /// A source index is a table of shortcuts. Selecting a group keeps the
    /// full-resolution frame and the complete sequence of its variations.
    static func shortcuts(_ frames: [FrameSpec], thumbnails: [String:String]) -> [Int] {
        guard !thumbnails.isEmpty else { return [] }
        var seen = Set<String>()
        return frames.indices.filter { n in
            guard let path = frames[n].bg, thumbnails[path] != nil else { return false }
            return seen.insert(path).inserted
        }
    }

    static func next(in values:[FrameSpec], from page:Int, step:Int, skipExpressions:Bool) -> Int? {
        guard values.indices.contains(page), step == -1 || step == 1 else { return nil }
        let base = values[page].bg ?? values[page].layers.first?.path
        var target = page + step
        while values.indices.contains(target) {
            guard skipExpressions, let base else { return target }
            let candidate = values[target].bg ?? values[target].layers.first?.path
            if candidate != base { return target }
            target += step
        }
        return nil
    }
}

extension Dialogue {
    /// Preserve only the flags which actually affect this picture. A gallery
    /// entry must never inherit a later route's outfit or story state.
    var artFlags: [Int] {
        if variant == nil && insert == nil && layers?.contains(where: { $0.tests != nil }) != true { return [] }
        var keys = Set<Int>()
        if let variant { keys.insert(variant.flag) }
        for layer in (layers ?? []) + (variant?.layers ?? []) {
            for test in layer.tests ?? [] { keys.insert(test.flag) }
        }
        if let insert {
            if let flag = insert.flag { keys.insert(flag) }
            for step in insert.steps {
                for layer in step.layers {
                    for test in layer.tests ?? [] { keys.insert(test.flag) }
                }
            }
        }
        return keys.sorted()
    }
    func frameRecord(flags: [Int:Int]) -> String? {
        let keys = artFlags
        guard !keys.isEmpty else { return nil }
        let fields = keys.map { "\($0)=\(flags[$0,default:0])" }.joined(separator:",")
        return fields + ":" + id
    }
}

struct FrameHistory {
    private var data: [String:[[Int:Int]]] = [:]
    init(_ records: Set<String>, index: StoryIndex) {
        for item in records.sorted() {
            let fields = item.split(separator:":",maxSplits:1)
            guard fields.count == 2 else { continue }
            let id = String(fields[1])
            guard let row = index.line(id) else { continue }
            if let variant = row.variant, fields[0]=="alt" || fields[0]=="base" {
                let value = fields[0]=="alt" ? variant.value : (variant.value == 0 ? 1 : 0)
                data[id, default:[]].append([variant.flag:value])
                continue
            }
            var flags: [Int:Int] = [:]
            for term in fields[0].split(separator:",") {
                let pair = term.split(separator:"=",maxSplits:1)
                if pair.count==2, let key = Int(pair[0]), let value = Int(pair[1]) {
                    flags[key]=value
                }
            }
            if !flags.isEmpty { data[id,default:[]].append(flags) }
        }
    }
    func states(for id: String) -> [[Int:Int]] { data[id] ?? [[:]] }
}

struct Flow: Decodable {
    let start: Int
    let additional: Int?
    let entries: [String: Int]
    let code: [Instruction]
    /// An old bookmark may have been saved at a selector now handled by script tests.
    /// These are compiled outside the normal entry, jump and recall address space.
    var legacyMenus: [SavedMenu]?
}

struct SavedMenu: Decodable {
    let stopKey: Int
    let choices: [Choice]
}

struct Instruction: Decodable {
    var line: String?
    var choices: [Choice]?
    var preset: String?
    /// Stable key for a choice or final stop when a script update moves its PC.
    var stopKey: Int?
    var set: Int?
    var add: Int?
    var value: Int?
    var target: Int?
    var tests: [FlagTest]?
    var end: Bool?
    var unavailable: Bool?
}

struct Choice: Decodable, Equatable {
    let label: String
    let target: Int
    var tests: [FlagTest]? = nil
}

struct FlagTest: Decodable, Hashable, Sendable {
    let flag: Int
    let op: String
    let value: Int

    var valid: Bool { ["==","!=",">","<",">=","<="].contains(op) }

    func passes(_ flags: [Int: Int]) -> Bool {
        let actual = flags[flag, default: 0]
        switch op {
        case "==": return actual == value
        case "!=": return actual != value
        case ">":  return actual > value
        case "<":  return actual < value
        case ">=": return actual >= value
        case "<=": return actual <= value
        default:   return false
        }
    }
}

enum ReaderError: LocalizedError {
    case empty, duplicate(String), target(String), line(String), operation(Int), loop, outdated, invalidSelection
    case invalidID, invalidCanvas, foreignPatch, invalidLocale(String)
    var errorDescription: String? {
        switch self {
        case .empty: return "当前故事没有可读的章节。"
        case .duplicate(let id): return "编号 \(id) 在故事中重复出现。"
        case .target(let id): return "找不到这个故事分支的目标位置（\(id)）。"
        case .line(let id): return "缺少台词 \(id)。请检查故事文件版本。"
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

/// Immutable lookup tables. Script order and reading order are intentionally independent.
final class StoryIndex: Sendable {
    let story: Story
    let positions: [String: Address]
    let sceneNumbers: [String: Int]
    let speakers: [String]
    let samples: [String: String]
    let chineseSamples: [String: String]
    let chineseClips: Set<String>
    let sourceCount: Int
    let availableCount: Int
    let sections: [String]
    let hasJapanese: Bool
    let speechKeys: Set<String>
    let program: [Instruction]
    let presetNames: [String]
    let channelSamples: [ListeningClip]
    let referenceClips: [String:ListeningClip]
    let firstPC: Int
    let additionalPC: Int?
    let entries: [String: Int]
    let initialPC: [String: Int]
    let stopPC: [Int: Int]
    let recalls: [String:RecallProgram]
    let recallGroups: [String]
    let hasInterludes: Bool

    init(story: Story, chineseClips: Set<String> = []) throws {
        guard story.stageSize.valid else { throw ReaderError.invalidCanvas }
        if let theme = story.theme {
            let shared = Set((story.toggles ?? []).map(\.flag))
            let stored = story.documentSwitches
            let galleryBases = Set((theme.pictures ?? []).compactMap(\.bg))
            let backgrounds = Set(theme.backdrops ?? [])
            func validPicker(_ map: [String:String]?, for group: Set<String>) -> Bool {
                guard let map else { return true }
                return map.count <= group.count && map.allSatisfy {
                    group.contains($0.key) && MediaPaths.validGraphic($0.value)
                }
            }
            guard validPicker(theme.pictureIndex, for:galleryBases),
                  validPicker(theme.backdropIndex, for:backgrounds),
                  (theme.cast ?? []).allSatisfy({ $0.poses.allSatisfy(\.valid) && $0.faces.allSatisfy(\.valid) })
            else { throw ReaderError.invalidCanvas }
            let library = theme.listening ?? []
            guard library.count <= 32768, library.allSatisfy(\.valid),
                  Set(library.map(\.key)).count == library.count else { throw ReaderError.invalidCanvas }
            guard stored.count <= 256, Set(stored.map(\.flag)).count == stored.count,
                  stored.allSatisfy({ $0.label.clean != nil && $0.label.count <= 96 }),
                  (theme.sharedGalleryFlags ?? []).allSatisfy(shared.contains),
                  (theme.sourceLayers?.count ?? 0) <= 32768,
                  (theme.sourceLayers ?? []).allSatisfy(MediaPaths.validGraphic),
                  theme.cover?.valid != false, theme.intro?.valid != false, theme.mix?.valid != false,
                  (theme.guide?.count ?? 0) <= 64,
                  (theme.creditPages?.count ?? 0) <= 256,
                  (theme.creditPages ?? []).allSatisfy({ theme.sprites?[$0] != nil }),
                  (theme.backdropLabels == nil || theme.backdropLabels?.count == theme.backdrops?.count),
                  (0...0.5).contains(theme.standingShift ?? 0.25),
                  (theme.choicePrompts?.count ?? 0) <= 128,
                  (theme.choicePrompts ?? [:]).values.allSatisfy({ $0.count == 3 && $0.allSatisfy { $0.clean != nil } }),
                  (theme.pictures?.count ?? 0) <= 32768,
                  (theme.pictures ?? []).allSatisfy(\.valid),
                  (theme.cast?.count ?? 0) <= 512,
                  (theme.cast ?? []).allSatisfy({ !$0.poses.isEmpty && $0.poses.count <= 512 && $0.faces.count <= 512 })
            else { throw ReaderError.invalidCanvas }
        }
        guard Story.validID(story.projectID) else { throw ReaderError.invalidID }
        guard let first = story.scenes.first else { throw ReaderError.empty }
        var addresses: [String: Address] = [:]
        var sceneIDs: [String: Int] = [:]
        var names = Set<String>()
        var samples: [String: String] = [:]
        var identities: [Int:Set<String>] = [:]
        var chineseSamples: [String: String] = [:]
        var spoken = Set<String>()
        var japanese = 0
        var available = 0
        for (si, scene) in story.scenes.enumerated() {
            guard sceneIDs.updateValue(si, forKey: scene.id) == nil else {
                throw ReaderError.duplicate(scene.id)
            }
            if !scene.included { continue }
            available += 1
            for (row, line) in scene.lines.enumerated() {
                guard line.insert?.valid != false,
                      (0...0xFFFFFF).contains(line.screenColor ?? 0) else { throw ReaderError.invalidCanvas }
                for layers in [line.layers, line.variant?.layers] {
                    if let layers {
                        guard layers.count <= 100, layers.allSatisfy(\.valid) else { throw ReaderError.invalidCanvas }
                    }
                }
                let addr = Address(scene: si, row: row)
                guard addresses.updateValue(addr, forKey: line.id) == nil else {
                    throw ReaderError.duplicate(line.id)
                }
                if let channel = line.voiceChannel, !(0...255).contains(channel) {
                    throw ReaderError.line(line.id)
                }
                if let voice = line.voice?.clean {
                    spoken.insert(voice)
                    if !line.audioIdentity.isEmpty {
                        names.insert(line.audioIdentity)
                        if let channel = line.voiceChannel, channel > 0 {
                            identities[channel, default: []].insert(line.audioIdentity)
                        }
                        if samples[line.audioIdentity] == nil { samples[line.audioIdentity] = line.id }
                        if chineseSamples[line.audioIdentity] == nil, chineseClips.contains(voice) {
                            chineseSamples[line.audioIdentity] = line.id
                        }
                    }
                }
                if line.ja?.clean != nil { japanese += 1 }
            }
        }
        guard !addresses.isEmpty else { throw ReaderError.empty }
        var byChannel = [Int:ListeningClip]()
        var byRole = [String:ListeningClip]()
        for clip in story.theme?.listening ?? [] {
            guard let channel = clip.sampleChannel else { continue }
            guard byChannel.updateValue(clip, forKey:channel) == nil else { throw ReaderError.invalidCanvas }
            if channel > 0 {
                guard identities[channel] == Set([clip.title]),
                      byRole.updateValue(clip, forKey:clip.title) == nil else { throw ReaderError.invalidCanvas }
            }
        }
        referenceClips = byRole
        channelSamples = byChannel.keys.sorted().compactMap { byChannel[$0] }

        let flow = story.flow
        var code = flow?.code ?? []
        var jumps = flow?.entries ?? [:]
        var appendChapters: [SceneBook] = []
        var tail = code.count
        // Stand-alone chapters remain readable even if the main route never visits them.
        for scene in story.scenes where scene.included && jumps[scene.id] == nil {
            jumps[scene.id] = tail
            tail += scene.lines.count + 1
            appendChapters.append(scene)
        }
        for scene in appendChapters {
            for line in scene.lines { code.append(Instruction(line: line.id)) }
            if let choices = scene.choices, !choices.isEmpty {
                let converted = try choices.map { choice -> Choice in
                    guard let target = jumps[choice.target] else { throw ReaderError.target(choice.target) }
                    return Choice(label: choice.label, target: target)
                }
                code.append(Instruction(choices: converted))
            } else if let next = scene.next?.clean {
                guard let pc = jumps[next] else { throw ReaderError.target(next) }
                code.append(Instruction(target: pc))
            } else {
                code.append(Instruction(end: true))
            }
        }

        guard let entry = flow?.start ?? jumps[story.start ?? first.id] else {
            throw ReaderError.target(story.start ?? first.id)
        }
        let valid = code.indices
        guard valid.contains(entry) else { throw ReaderError.target(String(entry)) }
        if let pc = flow?.additional, !valid.contains(pc) { throw ReaderError.target(String(pc)) }
        for (id, pc) in jumps where !valid.contains(pc) { throw ReaderError.target(id) }
        var linePCs: [String: Int] = [:]
        var stopPCs: [Int: Int] = [:]
        for (pc, op) in code.enumerated() {
            if let key = op.stopKey {
                guard key >= 0, op.choices != nil || op.end == true || op.unavailable == true,
                      stopPCs.updateValue(pc, forKey:key) == nil else { throw ReaderError.operation(pc) }
            }
            if let id = op.line {
                guard addresses[id] != nil else { throw ReaderError.line(id) }
                if linePCs[id] == nil { linePCs[id] = pc }
            } else if let options = op.choices {
                guard !options.isEmpty, options.count <= 64 else { throw ReaderError.operation(pc) }
                if let preset = op.preset {
                    guard options.count == 2, !preset.isEmpty, preset.utf8.count <= 64 else { throw ReaderError.operation(pc) }
                }
                guard options.allSatisfy({ valid.contains($0.target) }) else {
                    throw ReaderError.operation(pc)
                }
            } else if let target = op.target {
                guard valid.contains(target) else { throw ReaderError.target(String(target)) }
            } else if op.set != nil || op.add != nil {
                guard op.value != nil else { throw ReaderError.operation(pc) }
            } else if op.end != true && op.unavailable != true {
                throw ReaderError.operation(pc)
            }
        }
        let migration = flow?.legacyMenus ?? []
        guard migration.count <= 128 else { throw ReaderError.operation(code.count) }
        // A normal execution may never fall through to an archived save point.
        if !migration.isEmpty {
            guard let last = code.last, last.line == nil, last.set == nil, last.add == nil,
                  last.end == true || last.unavailable == true || last.choices != nil ||
                    (last.target != nil && (last.tests ?? []).isEmpty) else {
                throw ReaderError.operation(code.count)
            }
        }
        for menu in migration {
            guard menu.stopKey >= 0, stopPCs[menu.stopKey] == nil,
                  (1...64).contains(menu.choices.count),
                  menu.choices.allSatisfy({ valid.contains($0.target) && $0.label.clean != nil &&
                      $0.label.utf8.count <= 512 && $0.tests == nil }) else {
                throw ReaderError.operation(code.count)
            }
            stopPCs[menu.stopKey] = code.count
            code.append(Instruction(choices: menu.choices, stopKey: menu.stopKey))
        }
        let listing = story.theme?.recalls ?? []
        guard listing.count <= 4096 else { throw ReaderError.operation(0) }
        let reserved = Set(story.documentSwitches.map(\.flag))
        var compiled = [String:RecallProgram]()
        var groups = [String]()
        var groupSet = Set<String>()
        var ends = [String:Int]()
        var beginnings = [String:Int]()
        var previousScene: String?
        var split = Set<String>()
        if !listing.isEmpty {
            for (pc,op) in code.enumerated() {
                guard let id=op.line, let address=addresses[id] else { continue }
                let section=story.scenes[address.scene].id
                if section != previousScene && ends[section] != nil { split.insert(section) }
                if beginnings[section] == nil { beginnings[section] = pc }
                ends[section] = pc
                previousScene = section
            }
        }
        for route in listing {
            guard Story.validID(route.id), compiled[route.id] == nil,
                  route.group.clean != nil, route.group.count <= 64, (1...4096).contains(route.number),
                  (1...16).contains(route.chapters.count), route.flags.count <= 64,
                  route.flags.allSatisfy({ (0...999_999_999).contains($0.key) && !reserved.contains($0.key)
                      && (-1_000_000...1_000_000).contains($0.value) }) else { throw ReaderError.operation(0) }
            let ranges = try route.chapters.map { section -> ClosedRange<Int> in
                guard let start=jumps[section], let first=beginnings[section], let end=ends[section],
                      start<=first, first<=end, !split.contains(section),
                      !code[start..<first].contains(where:{ $0.line != nil }) else { throw ReaderError.target(section) }
                return start...end
            }
            compiled[route.id] = RecallProgram(item:route,ranges:ranges)
            if groupSet.insert(route.group).inserted { groups.append(route.group) }
        }
        recalls = compiled
        recallGroups = groups
        self.story = story
        positions = addresses
        sceneNumbers = sceneIDs
        speakers = names.sorted()
        self.samples = samples
        self.chineseSamples = chineseSamples
        self.chineseClips = chineseClips.intersection(spoken)
        sourceCount = japanese
        availableCount = available
        var labels: [String] = []
        for scene in story.scenes where scene.included {
            if let name = scene.section?.clean, !labels.contains(name), labels.count < 12 { labels.append(name) }
        }
        sections=labels
        hasJapanese = japanese > 0
        speechKeys = spoken
        firstPC = entry
        additionalPC = flow?.additional
        initialPC = linePCs
        stopPC = stopPCs
        hasInterludes = story.scenes.contains { $0.included && $0.interlude == true }
        presetNames = Set(code.compactMap(\.preset)).sorted()
        program = code
        entries = jumps
    }

    func line(_ id: String?) -> Dialogue? {
        guard let id, let address = positions[id] else { return nil }
        return story.scenes[address.scene].lines[address.row]
    }

    func scene(_ id: String?) -> SceneBook? {
        guard let id, let address = positions[id] else { return nil }
        return story.scenes[address.scene]
    }
}

extension StoryIndex {
    /// Catalogue, backgrounds and read history are separate sets. Grid
    /// navigation never has to walk all of the dialogue on the main thread.
    func album(_ section: Int, read: Set<String>, history: Set<String>,
               settings: [Int:Int], catalogue: [PicturePlate]? = nil) -> [FrameSpec] {
        if section == 0 || section == 3 {
            let paths = section == 3 ? story.theme?.sourceLayers : story.theme?.backdrops
            return (paths ?? []).map { FrameSpec(background:$0) }
        }
        var frames: [FrameSpec] = []
        var unique = Set<FrameSpec>()
        func add(_ spec: FrameSpec) {
            if spec.bg == nil && spec.layers.isEmpty { return }
            if unique.insert(spec).inserted { frames.append(spec) }
        }
        if section == 2 {
            for picture in catalogue ?? story.theme?.pictures ?? [] {
                if Task.isCancelled { return [] }
                add(picture.frame(flags:settings))
            }
        } else {
            let marks = FrameHistory(history,index:self)
            for chapter in story.scenes where chapter.included {
                if Task.isCancelled { return [] }
                for line in chapter.lines where read.contains(line.id) {
                    for flags in marks.states(for:line.id) {
                        add(FrameSpec(line,flags:flags))
                        if let motion = line.insert {
                            for i in motion.steps.indices { add(FrameSpec(line,flags:flags,step:i)) }
                        }
                    }
                }
            }
        }
        return frames
    }
}
