import Foundation

/// One-based opening card and a cue offset measured after the card fades in.
/// Missing timing preserves the older projects' existing presentation.
struct LaunchTiming: Decodable, Sendable {
    let card: Int
    let delayMS: Int
    let holdsMS: [Int]
    var valid: Bool {
        (1...32).contains(holdsMS.count) && (1...holdsMS.count).contains(card) &&
        holdsMS.allSatisfy { (1...120000).contains($0) } &&
        (0..<holdsMS[card-1]).contains(delayMS)
    }
}

/// Published source takes live outside the voice lookup for a dialogue.
/// They can never be substituted for an actor or for an unrelated scene.
struct ListeningClip: Decodable, Sendable, Identifiable {
    /// Older titles keep library recordings under SE. An explicit Japanese
    /// source is never resolved against SE or a translated replacement.
    enum Source: String, Decodable, Sendable {
        case effect, voiceJA, bonusWAV
    }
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
    /// The stable title remains the mixer key, including before a name is revealed.
    struct ProgressLabel: Decodable, Sendable {
        let flag: Int
        let initial, revealed: String
        var valid: Bool {
            (1...999_999_999).contains(flag) && initial != revealed &&
            [initial, revealed].allSatisfy { $0.clean == $0 && !$0.isEmpty && $0.count <= 96 }
        }
        func text(in flags: Set<Int>) -> String { flags.contains(flag) ? revealed : initial }
    }
    var progressLabel: ProgressLabel?
    var source: Source?
    var librarySource: Source { source ?? .effect }
    var id: String { key }
    var valid: Bool {
        key.range(of:#"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}\z"#,options:.regularExpression) != nil &&
        title.clean != nil && title.count <= 140 && (1...3600000).contains(ms) &&
        (progressLabel.map { $0.valid && (sampleChannel ?? 0) > 0 && kind == .sample } ?? true) &&
        (kind != .effect || librarySource == .effect) &&
        (librarySource != .bonusWAV || (kind == .take && sampleChannel == nil)) &&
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
    struct Restored: Decodable, Sendable {
        let sha256: String
        let bytes: Int
        let factor: Double
    }
    var master: Double?
    /// Flat channel tables have no extra legacy gender bus above the groups.
    var independentChannels: Bool?
    var restored: [String:Restored]?
    var valid: Bool {
        let main = master ?? 1
        guard main > 0, [speech,effects,music,main].allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              (restored?.count ?? 0) <= 4096 else { return false }
        return (restored ?? [:]).allSatisfy { key, item in
            key.range(of:#"^(BGM|SE)/[a-zA-Z0-9_.-]{1,160}\.m4a$"#,options:.regularExpression) != nil &&
            !key.contains("\n") && item.bytes > 0 && item.bytes <= 536870912 &&
            item.factor.isFinite && item.factor > 0 && item.factor <= 8 && item.factor * main <= 1 &&
            item.sha256.utf8.count == 64 && item.sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }
    func gain(for key: String?, verifiedDigest: String?) -> Double {
        let base = master ?? 1
        guard let key, let entry = restored?[key], entry.sha256 == verifiedDigest else { return base }
        return base * entry.factor
    }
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

struct SettingsHint: Decodable, Sendable, Identifiable {
    let section: Int
    let key: String
    let title: String
    let body: String
    var id: String { key }
    var sourceLabel: String { "hintText_" + key }
    var sourceControl: String { "hintControl_" + key }

    struct Display: Sendable {
        let key, title, body, sourceLabel, sourceControl: String
        let sourcePlate: String?
    }

    /// Resolve only the exact original channel. Other settings may share its title.
    func display(for clip: ListeningClip?, flags: Set<Int>) -> Display {
        guard let clip, clip.title == title, section == 0, clip.kind == .sample,
              let channel = clip.sampleChannel, channel > 0, key == "reference-gain-\(channel)",
              let label = clip.progressLabel else {
            return Display(key:key, title:title, body:body, sourceLabel:sourceLabel,
                           sourceControl:sourceControl, sourcePlate:nil)
        }
        let active = flags.contains(label.flag)
        return Display(key:key, title:label.text(in:flags), body:body,
                       sourceLabel:active ? "hintTextAlt_" + key : sourceLabel,
                       sourceControl:active ? "hintControlAlt_" + key : sourceControl,
                       sourcePlate:active ? "hintPlateAlt_" + key : nil)
    }

    static func valid(_ hints: [SettingsHint]?) -> Bool {
        guard let hints else { return true }
        guard hints.count <= 128, Set(hints.map(\.key)).count == hints.count else { return false }
        return hints.allSatisfy { hint in
            (-1...6).contains(hint.section) && hint.key.clean != nil && hint.key.count <= 96 &&
            hint.title.clean != nil && hint.title.count <= 96 && hint.body.clean != nil && hint.body.count <= 512
        }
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

/// Standalone art from the original distribution. Its pixel dimensions need
/// not match the story canvas, and it never takes the place of a scene layer.
struct ArchiveCard: Decodable, Sendable {
    let group: String
    let title: String
    let path: String
    let width: Int
    let height: Int
    var canvas: CanvasSpec { CanvasSpec(width:width, height:height) }
    var valid: Bool {
        canvas.valid && group.clean != nil && group.count <= 64 &&
            title.clean != nil && title.count <= 120 && MediaPaths.validGraphic(path)
    }
}

/// A source-declared drawing in bottom-to-top order. It references existing
/// independent cards and cannot affect the player's flags or unlock ledger.
struct ArchiveComposition: Decodable, Sendable {
    let title: String
    let group: String
    let paths: [String]

    var frame: FrameSpec {
        FrameSpec(base:paths.first, art:paths.dropFirst().map { ArtLayer(path:$0) })
    }

    func label(in cards: [String:ArchiveCard]) -> ArchiveCard? {
        guard let path = paths.first, let base = cards[path] else { return nil }
        return ArchiveCard(group:group, title:title, path:path, width:base.width, height:base.height)
    }

    static func valid(_ drawings:[Self], cards:[ArchiveCard]) -> Bool {
        guard !drawings.isEmpty else { return true }
        guard drawings.count <= 4096 else { return false }
        let groups = Set(cards.map(\.group))
        let items = Dictionary(cards.map { ($0.path, $0) }, uniquingKeysWith:{ first,_ in first })
        var unique = Set<[String]>()
        guard items.count == cards.count else { return false }
        for row in drawings {
            guard (2...12).contains(row.paths.count), !groups.contains(row.group),
                  let base=row.label(in:items), base.valid,
                  Set(row.paths).count == row.paths.count, unique.insert(row.paths).inserted,
                  row.paths.allSatisfy({ path in
                      guard let item=items[path] else { return false }
                      return item.width==base.width && item.height==base.height
                  }) else { return false }
        }
        return true
    }
}

/// Each pose names the expression pages actually reachable from its own
/// selector. IDs refer to one deduplicated plane bank even for repeated
/// buttons. Resolving a slot only touches the two planes to be displayed.
struct PortraitAtlas: Decodable, Sendable {
    struct Pose: Decodable, Sendable {
        let body: Int
        let alternate: Int?
        let faces: [Int]
        let sheets: [Int]
        let retained: [Int]?
        let scripted: [Int]?
        /// Trailing buttons that select an empty slot in the original menu.
        /// Keep their indices separate from real plane references.
        let clearActions: [Int]?
        var actionCount: Int { faces.count + (clearActions?.count ?? 0) }

        init(body:Int, alternate:Int?, faces:[Int], sheets:[Int], retained:[Int]?,
             scripted:[Int]?, clearActions:[Int]? = nil) {
            self.body=body
            self.alternate=alternate
            self.faces=faces
            self.sheets=sheets
            self.retained=retained
            self.scripted=scripted
            self.clearActions=clearActions
        }

        private enum CodingKeys:String,CodingKey {
            case body, alternate, faces, sheets, retained, scripted, clearActions
        }
        init(from decoder:Decoder) throws {
            let c=try decoder.container(keyedBy:CodingKeys.self)
            body=try c.decode(Int.self,forKey:.body)
            alternate=try c.decodeIfPresent(Int.self,forKey:.alternate)
            faces=try c.decode([Int].self,forKey:.faces)
            sheets=try c.decode([Int].self,forKey:.sheets)
            retained=try c.decodeIfPresent([Int].self,forKey:.retained)
            scripted=try c.decodeIfPresent([Int].self,forKey:.scripted)
            clearActions=c.contains(.clearActions) ? try c.decode([Int].self,forKey:.clearActions) : nil
        }
        var extraCount: Int { (retained?.count ?? 0) + (scripted?.count ?? 0) }
        func extra(_ index:Int) -> Int? {
            guard index >= 0, index < extraCount else { return nil }
            let count = retained?.count ?? 0
            return index < count ? retained?[index] : scripted?[index-count]
        }
    }
    struct Variant: Decodable, Sendable {
        let poses: [Pose]
        let sheets: [Int]
    }
    struct Group: Decodable, Sendable {
        let name: String
        let variants: [Variant]
    }
    let planes: [String]
    let sheets: [[Int]]
    let home: [Int]
    let backgrounds: [Int]
    let groups: [Group]
    let standby: Int
    let displayFlag: Int

    func valid(in theme: ThemeSpec) -> Bool {
        let count = theme.backdrops?.count ?? 0
        guard theme.thirdInterface, theme.cast?.isEmpty != false,
              theme.sharedGalleryFlags?.contains(displayFlag) == true,
              (1...4096).contains(count), (1...32768).contains(planes.count),
              planes.allSatisfy(MediaPaths.validGraphic), Set(planes).count == planes.count,
              (1...1024).contains(sheets.count), (1...32).contains(groups.count)
        else { return false }
        var used = Set<Int>(), active = Set<Int>()
        func plane(_ i:Int) -> Bool {
            guard planes.indices.contains(i) else { return false }
            used.insert(i)
            return true
        }
        func pages(_ ids:[Int], _ expected:Int) -> Bool {
            guard ids.count == expected, ids.allSatisfy(sheets.indices.contains) else { return false }
            active.formUnion(ids)
            return true
        }
        guard plane(standby), sheets.allSatisfy({ $0.count == 2 && $0.allSatisfy(plane) }),
              pages(home,2), pages(backgrounds,(count+24)/25) else { return false }
        for group in groups {
            guard group.name.clean != nil, group.name.count <= 96, group.variants.count == 2 else { return false }
            for variant in group.variants {
                guard pages(variant.sheets,2), (1...10).contains(variant.poses.count) else { return false }
                for pose in variant.poses {
                    guard plane(pose.body), pose.alternate.map(plane) != false,
                          !pose.faces.isEmpty, (1...84).contains(pose.actionCount),
                          pages(pose.sheets,(pose.actionCount+27)/28),
                          pose.faces.allSatisfy(plane) else { return false }
                    if let clear=pose.clearActions {
                        guard !clear.isEmpty, clear.elementsEqual(pose.faces.count..<pose.actionCount)
                        else { return false }
                    }
                    var known = Set(pose.faces)
                    for section in [pose.retained,pose.scripted] {
                        guard let section else { continue }
                        guard section.count <= 512 else { return false }
                        for i in section where !plane(i) || !known.insert(i).inserted { return false }
                    }
                }
            }
        }
        return active.count == sheets.count && used.count == planes.count
    }
}

struct PortraitSet: Decodable, Sendable {
    struct Piece: Decodable, Sendable {
        let name: String
        let path: String
        var preview: String?
        /// Some original pickers change the face sample with the selected pose.
        var posePreviews: [String:String]?

        var valid: Bool {
            name.clean != nil && MediaPaths.validGraphic(path) &&
                (preview.map(MediaPaths.validGraphic) ?? true)
        }
    }
    let name: String
    let poses: [Piece]
    let faces: [Piece]
    var valid: Bool {
        poses.allSatisfy { $0.valid && $0.posePreviews == nil } &&
            faces.allSatisfy { face in
                face.valid && (face.posePreviews ?? [:]).allSatisfy { key, value in
                    guard let i = Int(key), String(i) == key, poses.indices.contains(i) else { return false }
                    return MediaPaths.validGraphic(value)
                }
            }
    }
    func facePreview(_ index: Int, pose: Int) -> String? {
        guard faces.indices.contains(index) else { return nil }
        return faces[index].posePreviews?[String(pose)] ?? faces[index].preview
    }
    func frame(background: String?, pose: Int, face: Int) -> FrameSpec {
        var art: [ArtLayer] = []
        if poses.indices.contains(pose) { art.append(ArtLayer(path:poses[pose].path)) }
        if faces.indices.contains(face) { art.append(ArtLayer(path:faces[face].path)) }
        return FrameSpec(base: background, art: art)
    }
}
