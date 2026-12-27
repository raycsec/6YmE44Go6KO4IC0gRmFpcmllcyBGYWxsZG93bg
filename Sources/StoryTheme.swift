import Foundation

/// Optional, data-only staff messages. Coordinates refer to the original
/// 1280 by 720 plate and three-state buttons have a 256 by 240 cell.
struct StaffMenuSpec: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        enum Kind: String, Decodable, Sendable { case message, hint }
        let kind: Kind
        let button: String
        let page: String
        let x: Int
        let y: Int
    }
    let music: String
    let entry: String
    let background: String
    let back: String
    let exit: String
    let rows: [Int]
    let items: [Item]

    func valid(sprites: [String:String], tracks: [String]) -> Bool {
        guard !music.isEmpty, tracks.contains(music),
              (1...3).contains(rows.count), rows.allSatisfy({ (1...5).contains($0) }),
              rows.reduce(0,+) == items.count else { return false }
        let keys = [entry,background,back,exit] + items.flatMap { [$0.button,$0.page] }
        guard Set(keys).count == keys.count,
              keys.allSatisfy({ !$0.isEmpty && sprites[$0]?.isEmpty == false }) else { return false }
        var index=0, top=0
        for count in rows {
            let y=items[index].y
            guard y >= top, y <= 480 else { return false }
            var left=0
            for item in items[index..<(index+count)] {
                guard item.x >= left, item.x <= 1024, item.y == y,
                      y >= 72 || item.x + 256 <= 1112 else { return false }
                left=item.x+256
            }
            index+=count
            top=y+240
        }
        return true
    }
}

/// Per-title capabilities. Presence opts in. Empty objects keep the engine's
/// existing fallback when a title's original default has not been confirmed.
struct ReaderFeatures: Decodable, Sendable, Equatable {
    struct Confirmations: Decodable, Sendable, Equatable {
        var save: Bool?
        var load: Bool?
        var quickSave: Bool?
        var quickLoad: Bool?
    }
    struct Continuation: Decodable, Sendable, Equatable {
        var automatic: Bool?
        var skip: Bool?
    }
    struct Switch: Decodable, Sendable, Equatable {
        var initial: Bool?
    }
    var independentConfirmations: Confirmations?
    var forceSkipUnread: Bool?
    var messageWindowKeys: Bool?
    var resumeAfterChoice: Continuation?
    var animations: Switch?
    var fades: Switch?
    // Derived from a verified source counter, never a user-supplied switch.
    fileprivate(set) var countdown = false
    /// Only titles with an authored MESSAGEWINDOW profile opt into these
    /// initial values. Existing reader documents retain their layout values.
    struct MessageStyle: Sendable, Equatable {
        let opacity: Double
        let readRGB: UInt32
        static let third = Self(opacity:Double(0xd9)/255,readRGB:0xff00ff)
    }
    fileprivate(set) var messageStyle: MessageStyle?
    private enum CodingKeys: String, CodingKey {
        case independentConfirmations, forceSkipUnread, messageWindowKeys, resumeAfterChoice, animations, fades
    }

    /// Resolve derived capabilities here rather than exposing writable flags
    /// in the wire format or attaching title-specific defaults to the VM.
    func resolved(for story: Story, hasAnimation: Bool) -> ReaderFeatures {
        var result = self
        if !hasAnimation { result.animations = nil }
        let third = story.theme?.thirdInterface == true
        result.messageStyle = third ? .third : nil
        result.countdown = third && story.performance?.indicator != nil
        return result
    }

    enum Option: String, CaseIterable, Sendable {
        case resumeAutomatic, resumeSkip, animations, fades, countdown
        var fallback: Bool { self == .animations || self == .fades }
    }
    func initial(_ option: Option) -> Bool? {
        switch option {
        case .resumeAutomatic: return resumeAfterChoice.map { $0.automatic ?? option.fallback }
        case .resumeSkip: return resumeAfterChoice.map { $0.skip ?? option.fallback }
        case .animations: return animations.map { $0.initial ?? option.fallback }
        case .fades: return fades.map { $0.initial ?? option.fallback }
        case .countdown: return countdown ? false : nil
        }
    }
}

/// Authoring positions refer to the original design grid. The replacement
/// bitmap may be much larger. A translated caption never alters either file.
struct PictureText: Decodable, Sendable {
    enum Ink:String, Decodable, Sendable { case gold, ivory, pink, lime, navy, black, white, glow, magenta, chartreuse, rose }
    struct Line:Decodable, Sendable {
        let box:[Int]
        let zh:String
        let ja:String
        let size:Int
        let ink:Ink
        var centered:Bool?
        var slanted:Bool?

        func valid(_ width:Int, _ height:Int) -> Bool {
            guard box.count == 4, (0..<width).contains(box[0]), (0..<height).contains(box[1]),
                  (1...width).contains(box[2]), (1...height).contains(box[3]),
                  box[0]+box[2] <= width, box[1]+box[3] <= height,
                  (6...512).contains(size), max(zh.utf8.count,ja.utf8.count)<=4096 else { return false }
            return !zh.isEmpty && !ja.isEmpty
        }
    }
    let background:String
    let width:Int
    let height:Int
    let lines:[Line]
    var originalJapanese:Bool?
    var originalLogo:Bool?
    var logoHeight:Int?
    /// Authored signatures that stay in the original script in every language.
    /// The backing plate never contains them, including in exports.
    var signatures:[[Int]]?

    private func fits(_ box:[Int]) -> Bool {
        guard box.count==4, (1...width).contains(box[2]), (1...height).contains(box[3]) else { return false }
        return (0...(width-box[2])).contains(box[0]) && (0...(height-box[3])).contains(box[1])
    }

    static func valid(_ table:[String:PictureText]?, sprites:[String:String]) -> Bool {
        guard let table else { return true }
        guard table.count<=512 else { return false }
        guard sprites.count - Set(table.values.map(\.background)).count <= 768 else { return false }
        var total=0
        for (key,entry) in table {
            guard !key.isEmpty, sprites[key].map(MediaPaths.validGraphic) == true,
                  entry.background.hasPrefix("plate_"), table[entry.background] == nil,
                  let path=sprites[entry.background], path.hasPrefix("Art/UI/Pages/"),
                  MediaPaths.validGraphic(path),
                  (1...16384).contains(entry.width), (1...16384).contains(entry.height),
                  entry.logoHeight.map({ (1..<entry.height).contains($0) }) ?? true,
                  entry.lines.count <= 512,
                  (entry.signatures?.count ?? 0) <= 128,
                  entry.signatures?.allSatisfy(entry.fits) != false,
                  entry.lines.allSatisfy({ $0.valid(entry.width,entry.height) }) else { return false }
            total+=entry.lines.count + (entry.signatures?.count ?? 0)
            if total>8192 { return false }
        }
        return true
    }
}

/// A translation placed outside the image while the original lettering is
/// inseparable. It is never a background asset or counted as a clean plate.
struct PictureNote: Decodable, Sendable {
    let zh: String
    let ja: String
    var byline: String?

    static func valid(_ notes:[String:PictureNote]?, theme:ThemeSpec) -> Bool {
        guard let notes else { return true }
        guard notes.count <= 512 else { return false }
        return notes.allSatisfy { key, note in
            !key.isEmpty && theme.sprites?[key] != nil && theme.pictureText?[key] == nil &&
            [note.zh,note.ja].allSatisfy { $0.clean != nil && $0.utf8.count <= 384 } &&
            (note.byline.map { $0.clean != nil && $0.utf8.count <= 192 } ?? true)
        }
    }

    func value(_ language:SubtitleLanguage) -> String {
        let heading=language.ui(zh,ja)
        guard let byline else { return heading }
        return heading + "\n" + byline
    }
}

enum MediaPalette: String, Decodable, Sendable { case silver, rose, sea, brass }

struct ThemeSpec: Decodable {
    var mediaPalette: MediaPalette?
    var readerFeatures: ReaderFeatures?
    var mobileInterface: String?
    var thirdInterface: Bool { style == "original" && mobileInterface == "third" }
    /// Decoding and display must resolve the same key, even in a pack
    /// containing only the authored titleArt field and no sprite alias.
    var resolvedSprites: [String:String] {
        var result = sprites ?? [:]
        if let titleArt { result["title"] = titleArt }
        if !thirdInterface {
            for (id, path) in [("dialogue", messageArt), ("slots", slotArt),
                               ("new", stripArt), ("selTop", choiceArt)] {
                if let path { result[id] = path }
            }
        }
        return result
    }
    var staffMenu: StaffMenuSpec?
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
    var pictureText: [String:PictureText]?
    var pictureNotes: [String:PictureNote]?
    var presentation: CardPresentation?
    var insertPlans: [String:InsertPlan]?
    var navigation: NavigationTable?
    // Books with chapter entries and no authored important markers must
    // not advertise a distinct jump to an unmarked story beat.
    var usesChapterNavigation: Bool { thirdInterface && navigation == nil }
    var backdropLabels: [String]?
    // Picker art only. These paths never become layers in a rendered scene.
    var backdropIndex: [String:String]?
    var pictureIndex: [String:String]?
    var guide: [GuidePage]?
    var settingsHelp: [SettingsHint]?
    var intro: IntroFilm?
    var cast: [PortraitSet]?
    var portraitAtlas: PortraitAtlas?
    var mix: InitialMix?
    var sampleEffect: String?
    /// A short confirmation cue for the third title's six original menu actions.
    var titleEffect: String?
    /// An ordered list of original launch takes. Repetitions are weights.
    var launchVoices: [String]?
    var launchTiming: LaunchTiming?
    var voicePreview: String?
    var extrasBgm: String?
    var creditsBgm: String?
    var pictures: [PicturePlate]?
    var galleryToggles: [ScriptSetting]?
    var sharedGalleryFlags: [Int]?
    var recallGalleryFlags: [Int]?
    var controls: ControlAtlas?
    var sourceLayers: [String]?
    var sourceLayerIndex: [String:String]?
    var sourceLayerOriginals: [String:String]?
    var archiveCards: [ArchiveCard]?
    var archiveCompositions: [ArchiveComposition]?
    var listening: [ListeningClip]?
    var standingShift: Double?
    var centreFront: Bool?
    var choicePrompts: [String:[String]]?
    var recalls: [RecallItem]?
    var recallDelayMS: Int?
}

struct NavigationTable: Decodable, Sendable {
    /// Indices are executable program counters, including tests and assignments.
    let paragraph:Set<Int>
    let important:Set<Int>
    let cancelSkip:Set<Int>
    let rewind:[Int:String]
    let exceptFrom:[Int:Int]
    /// Scenes entered through a main-story command that disables manual
    /// save/load and long jumps. Independent entry bypasses that command.
    let endingLocks:Set<String>?

    func valid(_ code:[Instruction], entries:[String:Int]) -> Bool {
        guard !paragraph.isEmpty, paragraph==Set(entries.values),
              (endingLocks ?? []).isSubset(of:entries.keys),
              Set(rewind.values).count==rewind.count,
              rewind.values.allSatisfy({ $0.clean != nil && $0.utf8.count<=256 && entries[$0] != nil }),
              [paragraph,important,cancelSkip,Set(rewind.keys)].allSatisfy({ pcs in
                  pcs.allSatisfy({ code.indices.contains($0) })
              }) else { return false }
        for (pc,source) in exceptFrom {
            guard rewind[pc] != nil, code.indices.contains(source), code[source].target==pc else { return false }
        }
        return true
    }
}

/// A score fade after the last page can be paused independently of device uptime.
struct CreditFade: Equatable, Sendable {
    let duration: TimeInterval
    private(set) var remaining: TimeInterval
    private var since: TimeInterval?

    init(milliseconds: Int) {
        duration = Double(min(120000,max(0,milliseconds))) / 1000
        remaining = duration
    }

    mutating func resume(at now: TimeInterval) -> TimeInterval {
        if since == nil, remaining > 0 { since = now }
        return remaining
    }

    mutating func pause(at now: TimeInterval) {
        if let since { remaining = max(0, remaining - max(0, now-since)) }
        since = nil
    }

    mutating func finish() { remaining = 0; since = nil }
    var running:Bool { since != nil }
    var fraction: Double { duration > 0 ? remaining / duration : 0 }
}

struct CardPresentation: Decodable, Sendable {
    let fadeMS: Int
    let openingMS: [Int]
    let creditsMS: [Int]
    let creditEdges: [String:[String]]
    let creditEndKeys: [String:[Int]]
    var musicFadeMS: Int?
    func duration(opening: Bool) -> Int {
        let values=opening ? openingMS : creditsMS
        let tail = opening ? 0 : (musicFadeMS ?? 0)
        return values.reduce(0,+) + max(0,2*values.count - (opening ? 1 : 0))*fadeMS + tail
    }
    func eligible(_ cursor: Cursor) -> Bool {
        guard !cursor.ended, cursor.recall==nil, cursor.unavailable != true, cursor.atWait != true,
              let id=cursor.lineID, cursor.choiceLabels==nil else { return false }
        return creditEdges[id] != nil || creditEndKeys[id] != nil
    }
    func crosses(_ previous: Cursor, _ destination: Cursor) -> Bool {
        guard eligible(previous), let id=previous.lineID,
              destination.recall==nil, destination.unavailable != true else { return false }
        if destination.ended {
            guard let key=destination.stopKey else { return false }
            return creditEndKeys[id]?.contains(key)==true
        }
        guard let line=destination.lineID else { return false }
        return creditEdges[id]?.contains(line)==true
    }
}

/// Sprite names belong to the current story. Only indices into its own art,
/// chapters and pose tables are accepted. There is no embedded script.
struct ControlAtlas: Decodable, Sendable {
    struct Position: Decodable, Sendable, Hashable {
        let actorIndex: Int
        let poseIndex: Int
    }
    struct Selection: Decodable, Sendable {
        let normal: [Position]
        let large: [Position]
    }
    struct Alternative: Decodable, Sendable {
        let slot: String
        let flag: Int
    }
    /// Original per-title progress persists independently of story variables.
    /// Its markers share the append-only selection history but cannot match
    /// the numeric "stop.choice" keys of a menu.
    struct Unlock: Decodable, Sendable {
        let flag: Int
        var from: String?
        var to: String?
        var stopKeys: [Int]?
        var marker: String { "@control.\(flag)" }
        func matches(_ origin: Cursor, _ next: Cursor) -> Bool {
            guard !origin.ended, origin.recall == nil, next.recall == nil, !origin.independent,
                  origin.atWait != true, origin.unavailable != true, next.unavailable != true else { return false }
            if let stopKeys, let stop = next.stopKey { return next.ended && stopKeys.contains(stop) }
            guard let from, let to else { return false }
            return !next.ended && origin.lineID==from && next.lineID==to
        }
    }
    /// Original title selector available only after the configured completion event.
    /// Areas are measured in the source canvas. Selection is a local preview until confirmation.
    struct LaunchChoice: Decodable, Sendable {
        struct Entry: Decodable, Sendable {
            let label, plate, active: String
            let area: [Int]
        }
        let gate, flag, width, height: Int
        let items: [Entry]
        let confirm: [Int]
        func validates(_ sprites: [String:String]) -> Bool {
            guard (1...999_999_999).contains(gate), (1...999_999_999).contains(flag), gate != flag,
                  (1...8192).contains(width), (1...8192).contains(height), (2...16).contains(items.count)
            else { return false }
            func inside(_ a: [Int]) -> Bool {
                a.count == 4 && (0..<width).contains(a[0]) && (0..<height).contains(a[1])
                && (1...width-a[0]).contains(a[2]) && (1...height-a[1]).contains(a[3])
            }
            guard inside(confirm), items.allSatisfy({ entry in
                inside(entry.area) && entry.label.clean != nil && entry.label.count <= 80
                && sprites[entry.plate].map(MediaPaths.validGraphic) == true
                && sprites[entry.active].map(MediaPaths.validGraphic) == true
            }) else { return false }
            let rectangles = items.map { $0.area } + [confirm]
            for i in rectangles.indices {
                let left = rectangles[i]
                for right in rectangles.dropFirst(i + 1) {
                    if left[0] < right[0] + right[2] && right[0] < left[0] + left[2] &&
                        left[1] < right[1] + right[3] && right[1] < left[1] + left[3] { return false }
                }
            }
            return true
        }
        func apply(_ index: Int, unlocked: Set<Int>, to flags: inout [Int:Int]) -> Bool {
            guard unlocked.contains(gate), items.indices.contains(index) else { return false }
            flags[gate] = 1
            flags[flag] = index
            return true
        }
    }
    struct PictureEvent: Decodable, Sendable {
        var regular: String?
        var matching: String?
        var flag: Int?
        var value: Int?

        func marker(flags: [Int:Int]) -> String? {
            let matches = flag.map { flags[$0,default:0] == value } ?? false
            return (matches ? matching : regular).map { "@picture." + $0 }
        }
    }
    struct PictureCount: Decodable, Sendable {
        struct Part: Decodable, Sendable {
            let key: String
            let indices: [Int]
            var steps: [Int]?
            var marker: String { "@picture." + key }
        }
        let position: Int
        let groups: [Part]
    }
    struct PictureGroup: Decodable, Sendable {
        let title: String
        let slot: String
        let cards: [[Int]]
        var progress: [PictureCount]?
        var indices: [Int] { cards.flatMap { $0 } }
    }
    /// An authored picture can be shown and replaced before the next line.
    /// Match the actual register writes, including repeated pictures with
    /// different source identities, instead of guessing from the stopped frame.
    struct PictureRegister: Decodable, Sendable {
        let flag: Int
        let keys: [String]
        func marker(value: Int) -> String? {
            guard value > 0, value <= keys.count else { return nil }
            return "@picture." + keys[value - 1]
        }
        var markers: Set<String> { Set(keys.map { "@picture." + $0 }) }

        func valid(in code: [Instruction]) -> Bool {
            var assigned = Set<Int>()
            for op in code {
                if op.add == flag { return false }
                guard op.set == flag else { continue }
                guard let value = op.value, (0...keys.count).contains(value) else { return false }
                if value > 0 { assigned.insert(value) }
            }
            return assigned.count == keys.count
        }
    }
    let cells: [String:Int]
    /// Single-state width and height before the three source states are joined.
    var sizes: [String:[Int]]?
    var alternatives: [String:Alternative]?
    var unlocks: [Unlock]?
    var launchChoice: LaunchChoice?
    var recallGroupSizes: [Int]?
    var standing: [Selection]?
    struct Hair: Decodable, Sendable {
        let actorIndex: Int
        let poseIndex: Int
        let hairPoseIndex: Int
    }
    var standingHair: [Hair]?
    var standingBackgrounds: [[Int]]?
    var standingExpressions: [[Int]]?
    var posePageSize: Int?
    var expressionPageSize: Int?
    var pictures: [PictureGroup]?
    var pictureMarks: [String:PictureEvent]?
    var pictureRegister: PictureRegister?
    var recallModeFlag: Int?
    var tipsReturn: [Int]?

    func key(_ base: String, with flags: Set<Int>) -> String {
        guard let other=alternatives?[base], flags.contains(other.flag) else { return base }
        return other.slot
    }
    func valid(in theme: ThemeSpec) -> Bool {
        let sprites=theme.sprites ?? [:]
        if let tipsReturn {
            guard tipsReturn.count == 4, tipsReturn[0]>=0, tipsReturn[1]>=0,
                  tipsReturn[0]<tipsReturn[2], tipsReturn[1]<tipsReturn[3],
                  tipsReturn[2]<=1280, tipsReturn[3]<=720,
                  let plain=sprites["chronicleTips"], let pressed=sprites["chronicleTipsActive"],
                  plain != pressed, MediaPaths.validGraphic(plain), MediaPaths.validGraphic(pressed)
            else { return false }
        }
        if let recallModeFlag {
            guard (1...999_999_999).contains(recallModeFlag), theme.recalls?.isEmpty==false,
                  pictureRegister?.flag != recallModeFlag else { return false }
        }
        if theme.thirdInterface {
            guard let sizes, sizes.count == cells.count,
                  cells.allSatisfy({ key, count in
                      guard count == 3, let size=sizes[key], size.count == 2 else { return false }
                      return (1...2730).contains(size[0]) && (1...8192).contains(size[1])
                          && size[0]*3*size[1] < 16_000_000
                  }) else { return false }
        }
        guard cells.count<=768, (unlocks?.count ?? 0)<=768, (standing?.count ?? 0)<=512,
              cells.allSatisfy({ key, count in
            key.clean != nil && [1,3,4].contains(count) && sprites[key].map(MediaPaths.validGraphic)==true
        }) else { return false }
        for (key,other) in alternatives ?? [:] {
            guard cells[key] != nil, cells[key]==cells[other.slot], alternatives?[other.slot]==nil,
                  (0...999_999_999).contains(other.flag) else { return false }
        }
        var flags=Set((alternatives ?? [:]).values.map(\.flag))
        if let launchChoice {
            guard launchChoice.validates(sprites),
                  unlocks?.contains(where:{ $0.flag == launchChoice.gate && $0.stopKeys != nil }) == true
            else { return false }
            flags.insert(launchChoice.gate)
        }
        for unlock in unlocks ?? [] {
            guard flags.contains(unlock.flag) else { return false }
            if let ends=unlock.stopKeys {
                guard !ends.isEmpty, ends.count<=4096, Set(ends).count==ends.count, ends.allSatisfy({ $0>=0 }),
                      unlock.from==nil && unlock.to==nil else { return false }
            } else if unlock.from?.clean == nil || unlock.to?.clean == nil { return false }
        }
        let items=theme.recalls ?? []
        if let sizes=recallGroupSizes {
            var offset=0
            var names=Set<String>()
            for (i,count) in sizes.enumerated() {
                guard (1...4096).contains(count), offset+count<=items.count,
                      cells["recallGroup_\(i)"] != nil || cells["galleryGroup_\(i)"] != nil,
                      names.insert(items[offset].group).inserted else { return false }
                for row in offset..<(offset+count) {
                    guard items[row].group == items[offset].group, cells["recallRow_\(row)"] != nil else { return false }
                }
                offset += count
            }
            guard offset==items.count else { return false }
        }
        let cast=theme.cast ?? []
        guard (1...128).contains(posePageSize ?? 10), (1...128).contains(expressionPageSize ?? 28),
              (standingHair?.count ?? 0)<=32768, (standingBackgrounds?.count ?? 0)<=4096 else { return false }
        var paired=Set<Position>()
        for option in standingHair ?? [] {
            guard cast.indices.contains(option.actorIndex),
                  cast[option.actorIndex].poses.indices.contains(option.poseIndex),
                  cast[option.actorIndex].poses.indices.contains(option.hairPoseIndex),
                  option.poseIndex != option.hairPoseIndex,
                  paired.insert(Position(actorIndex:option.actorIndex,poseIndex:option.poseIndex)).inserted else { return false }
        }
        for page in standingBackgrounds ?? [] {
            guard !page.isEmpty, page.count<=128,
                  page.allSatisfy({ theme.backdrops?.indices.contains($0)==true }) else { return false }
        }
        if let pages=standingBackgrounds {
            guard pages.flatMap({ $0 }).sorted()==Array((theme.backdrops ?? []).indices) else { return false }
        }
        if let order=standingExpressions {
            guard order.count==cast.count else { return false }
            for i in order.indices where order[i].sorted() != Array(cast[i].faces.indices) { return false }
        }
        for (i,list) in (standing ?? []).enumerated() {
            guard cells["standingGroup_\(i)"] != nil else { return false }
            for set in [list.normal,list.large] {
                guard set.count<=4096 && set.allSatisfy({ pos in
                    cast.indices.contains(pos.actorIndex) && cast[pos.actorIndex].poses.indices.contains(pos.poseIndex)
                }) else { return false }
            }
        }
        let count=theme.pictures?.count ?? 0
        guard (pictures?.count ?? 0)<=256 else { return false }
        if let register=pictureRegister {
            guard theme.thirdInterface, register.flag == 60126, (1...32768).contains(count),
                  register.keys.count == count, Set(register.keys).count == count,
                  pictureMarks?.isEmpty != false else { return false }
        }
        var collectionKeys = Set<String>()
        var pageSlots = Set<String>()
        for group in pictures ?? [] {
            let indices = group.indices
            if pictureRegister != nil {
                guard group.slot.clean != nil, group.slot.utf8.count<=96,
                      pageSlots.insert(group.slot).inserted, group.progress != nil else { return false }
            } else if cells[group.slot] == nil { return false }
            guard group.title.clean != nil, group.title.count<=96,
                  !indices.isEmpty, group.cards.allSatisfy({ !$0.isEmpty }),
                  indices.count<=count, indices.allSatisfy({ (0..<count).contains($0) }),
                  Set(indices).count==indices.count else { return false }
            guard let progress=group.progress else { continue }
            guard progress.count == group.cards.count, progress.count <= 20 else { return false }
            var occupied = Set<Int>()
            for (card, expected) in zip(progress,group.cards) {
                guard (0..<20).contains(card.position), occupied.insert(card.position).inserted,
                      !card.groups.isEmpty, card.groups.count <= expected.count else { return false }
                var owner = [Int:String](), order = [Int](), size = 0
                for part in card.groups {
                    guard part.key.utf8.count == 16,
                          part.key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                          collectionKeys.insert(part.key).inserted, !part.indices.isEmpty,
                          part.indices.count <= 32768 - size else { return false }
                    if let register=pictureRegister {
                        guard part.indices.count==1, let i=part.indices.first,
                              register.keys.indices.contains(i), register.keys[i]==part.key,
                              part.steps == nil else { return false }
                    }
                    size += part.indices.count
                    if let steps=part.steps {
                        guard steps.count==part.indices.count, let plates=theme.pictures else { return false }
                        var totals=[Int:Int]()
                        for (i,length) in zip(part.indices,steps) {
                            guard plates.indices.contains(i),(0...64).contains(length) else { return false }
                            totals[i,default:0]+=length
                        }
                        for (i,length) in totals where length != (plates[i].details?.count ?? 0) { return false }
                    }
                    for i in part.indices {
                        if let key=owner[i] {
                            guard key == part.key else { return false }
                        } else { owner[i]=part.key; order.append(i) }
                    }
                }
                guard order == expected else { return false }
            }
        }
        let grants = pictureMarks ?? [:]
        guard grants.count <= 250_000 else { return false }
        if let register=pictureRegister { return Set(register.keys)==collectionKeys }
        if !collectionKeys.isEmpty {
            guard sprites["galleryPending"] != nil,
                  (0..<20).allSatisfy({ sprites["galleryClosed_\($0)"] != nil &&
                                        sprites["galleryCounter_\($0)"] != nil }) else { return false }
        }
        var reached = Set<String>()
        for event in grants.values {
            guard event.regular != nil || event.matching != nil else { return false }
            if let flag=event.flag, let value=event.value {
                guard (-999999999...999999999).contains(flag),
                      (-999999999...999999999).contains(value) else { return false }
            } else if event.flag != nil || event.value != nil || event.matching != nil { return false }
            if let key=event.regular { reached.insert(key) }
            if let key=event.matching { reached.insert(key) }
        }
        return reached == collectionKeys
    }
}
