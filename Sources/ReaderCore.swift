import Foundation

/// A checkpoint includes the entire branch state at a visible stop, not just the text index.
struct Cursor: Codable, Equatable {
    var pc: Int
    var flags: [Int: Int] = [:]
    var lineID: String?
    var choiceLabels: [String]? = nil
    var ended = false
    var unavailable: Bool? = nil
    var stopKey: Int? = nil
    var recall: RecallPosition? = nil
}

struct Bookmark: Codable {
    let cursor: Cursor
    let trail: [Cursor]
    let timestamp: Date
    let title: String
    let preview: String
    var label: String? = nil
    var place: String? = nil
    var automatic: Bool? = nil
    var checkpoint: UUID? = nil
    var textPage: Int? = nil
    var sceneStart: Cursor? = nil

    var shortRecord: Bookmark {
        Bookmark(cursor: cursor, trail: [], timestamp: timestamp, title: title,
                 preview: preview, label: label, place: place, automatic: automatic,
                 checkpoint: checkpoint, textPage: textPage)
    }

    private static let wallClock: DateFormatter = {
        let style = DateFormatter()
        style.locale = Locale(identifier: "en_US_POSIX")
        style.timeZone = .autoupdatingCurrent
        style.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return style
    }()
    var clockText: String { Self.wallClock.string(from: timestamp) }

    var displayName: String { label?.clean ?? clockText }
}

struct ReaderCore {
    let index: StoryIndex
    private(set) var cursor: Cursor
    private(set) var trail: [Cursor] = []
    private(set) var choices: [Choice] = []
    private(set) var sceneStart: Cursor?

    init(index: StoryIndex) throws {
        self.index = index
        cursor = Cursor(pc: index.firstPC)
        try start(at: index.firstPC)
    }

    var current: Dialogue? { index.line(cursor.lineID) }
    var scene: SceneBook? { index.scene(cursor.lineID) }
    var awaitingChoice: Bool { !choices.isEmpty }
    var finished: Bool { cursor.ended || cursor.unavailable == true }
    var currentRow: Int { cursor.lineID.flatMap { index.positions[$0]?.row } ?? 0 }

    mutating func start(at pc: Int, flags: [Int: Int] = [:]) throws {
        try resolve(Cursor(pc: pc, flags: flags))
        trail.removeAll()
        sceneStart = cursor
    }

    /// Presentation preferences are user choices. Keep them through a rewind
    /// without overwriting story variables or changing the active branch.
    mutating func applySettings(_ settings: [Int:Int]) {
        guard !settings.isEmpty else { return }
        let allowed = Set((index.story.toggles ?? []).map(\.flag))
        let updated = settings.filter { allowed.contains($0.key) }
        guard !updated.isEmpty else { return }
        cursor.flags.merge(updated, uniquingKeysWith: { _,new in new })
        sceneStart?.flags.merge(updated, uniquingKeysWith: { _,new in new })
        for i in trail.indices { trail[i].flags.merge(updated, uniquingKeysWith: { _,new in new }) }
    }

    mutating func start(recall id: String, settings: [Int:Int]) throws {
        guard let program=index.recalls[id], let start=program.ranges.first?.lowerBound else {
            throw ReaderError.target(id)
        }
        var entry = Cursor(pc:start,flags:settings.merging(program.item.flags) { _,value in value })
        entry.recall = RecallPosition(id:id)
        try resolve(entry)
        trail.removeAll(keepingCapacity:true)
        sceneStart = cursor
    }

    mutating func start(chapter id: String) throws {
        guard let pc = index.entries[id], let row = index.sceneNumbers[id],
              index.story.scenes[row].included else { throw ReaderError.target(id) }
        try start(at: pc)
    }

    mutating func advance(choice: Int? = nil) throws {
        if finished { return }
        let previous = cursor
        var next = previous
        if awaitingChoice {
            guard let choice, choices.indices.contains(choice) else { throw ReaderError.invalidSelection }
            next.pc = choices[choice].target
        } else {
            guard choice == nil else { throw ReaderError.invalidSelection }
            next.pc += 1
        }
        let original = scene?.id
        try resolve(next)
        if original != scene?.id { sceneStart = cursor }
        if previous.lineID != nil || previous.choiceLabels != nil {
            trail.append(previous)
            if trail.count > 120 { trail.removeFirst(trail.count - 120) }
        }
    }

    var preset: String? {
        guard awaitingChoice, index.program.indices.contains(cursor.pc) else { return nil }
        return index.program[cursor.pc].preset
    }
    func mark(for offset:Int) -> String { "\(cursor.stopKey ?? cursor.pc).\(offset)" }

    /// A preset can only choose between a matching pair of visible options.
    /// Dynamic choices from other works and all ending selections still pause.
    mutating func next(choice:Int?, preferences:Preferences) throws -> [String] {
        var work = self
        var selected: [String] = []
        if let choice { selected.append(work.mark(for:choice)) }
        try work.advance(choice:choice)
        for _ in 0..<64 {
            guard let key=work.preset, work.choices.count==2 else { break }
            let value=preferences.choice(key)
            guard work.choices.indices.contains(value) else { break }
            selected.append(work.mark(for:value))
            try work.advance(choice:value)
        }
        if selected.count > 64 { throw ReaderError.loop }
        self = work
        return selected
    }

    /// Seek on a private copy. Apply original flag operations, but never
    /// choose a direction for the player or unlock the intervening pages.
    mutating func navigate(_ action: ConfirmationKind) throws {
        guard let original = scene?.id else { throw ReaderError.outdated }
        var work = self
        if action == .rewind {
            if let start=sceneStart, index.scene(start.lineID)?.id==original {
                try work.restoreCursor(start)
            } else if let pc=index.entries[original] {
                try work.resolve(Cursor(pc:pc,flags:cursor.flags,recall:cursor.recall))
            } else { throw ReaderError.outdated }
            work.sceneStart=work.cursor
        } else {
            guard !awaitingChoice && !finished, [.cut,.jump,.warp].contains(action)
            else { throw ReaderError.outdated }
            var found=false
            for _ in 0..<min(250000,max(1,index.program.count*2)) {
                var next=work.cursor
                next.pc+=1
                let prior=work.scene?.id
                try work.resolve(next)
                if prior != work.scene?.id { work.sceneStart=work.cursor }
                if work.finished || work.awaitingChoice { found=true; break }
                if action == .jump && work.scene?.id != original { found=true; break }
                if action == .cut && work.scene?.id != original &&
                   (!index.hasInterludes || work.scene?.interlude == true) { found=true; break }
            }
            guard found else { throw ReaderError.loop }
        }
        // Make the navigation operation itself reversible using a single tap.
        work.trail.append(cursor)
        if work.trail.count>120 { work.trail.removeFirst(work.trail.count-120) }
        self=work
    }

    /// Speculation uses a cheap copy. Stop at a menu or chapter boundary
    /// without changing flags, unlocks, saves, the voice track or the live cursor.
    func upcomingFrame() -> FrameSpec? {
        var preview = self
        let visible = FrameSpec(current, flags:cursor.flags)
        for _ in 0..<5 {
            guard !preview.finished, !preview.awaitingChoice else { break }
            do { try preview.advance() } catch { break }
            guard !preview.finished, !preview.awaitingChoice, preview.scene?.id == scene?.id else { break }
            let next = FrameSpec(preview.current, flags:preview.cursor.flags)
            if next != visible { return next }
        }
        return nil
    }

    /// Roll back decisions together with the line, so replaying a branch is deterministic.
    mutating func rewind(to row: Int) throws {
        guard trail.indices.contains(row) else { throw ReaderError.outdated }
        try restoreCursor(trail[row])
        trail.removeSubrange(row...)
        if index.scene(sceneStart?.lineID)?.id != scene?.id {
            let sameChapter=trail.reversed().prefix { index.scene($0.lineID)?.id == scene?.id }
            sceneStart=sameChapter.last ?? cursor
        }
    }

    func snapshot() -> Bookmark {
        Bookmark(cursor: cursor, trail: trail, timestamp: Date(), title: scene?.displayTitle ?? "路线选择",
                 preview: current?.zh ?? choices.first?.label ?? "终章", place: current?.place, sceneStart:sceneStart)
    }

    mutating func restore(_ save: Bookmark) throws {
        try restoreCursor(save.cursor)
        trail = Array(save.trail.suffix(120))
        sceneStart = save.sceneStart ?? trail.reversed().prefix {
            index.scene($0.lineID)?.id == scene?.id
        }.last ?? cursor
    }

    private mutating func restoreCursor(_ saved: Cursor) throws {
        let program = index.program
        if let position=saved.recall {
            guard let sequence=index.recalls[position.id], let range=sequence.range(position) else {
                throw ReaderError.outdated
            }
            let pc: Int?
            if saved.choiceLabels != nil { pc=index.stopPC[saved.stopKey ?? saved.pc] ?? saved.pc }
            else { pc=saved.lineID.flatMap { index.initialPC[$0] } }
            guard let pc, range.contains(pc), !saved.ended, saved.unavailable != true else { throw ReaderError.outdated }
        }
        // Earlier builds recorded only the PC. Stable anchors allow restoring
        // even an open menu whose labels changed during translation.
        if saved.choiceLabels != nil || saved.ended || saved.unavailable == true,
           let pc=index.stopPC[saved.stopKey ?? saved.pc] {
            let op=program[pc]
            guard (saved.choiceLabels != nil && op.choices != nil) ||
                  (saved.ended && op.end == true) ||
                  (saved.unavailable == true && op.unavailable == true)
            else { throw ReaderError.outdated }
            var result=saved
            result.pc=pc
            try resolve(result)
            return
        }
        if program.indices.contains(saved.pc) {
            let op = program[saved.pc]
            if (saved.ended && op.end == true) || (saved.unavailable == true && op.unavailable == true) {
                cursor = saved
                choices = []
                return
            }
            if let labels = saved.choiceLabels, op.choices != nil {
                let options = Self.available(op.choices ?? [], flags: saved.flags)
                if !options.isEmpty && labels == options.map(\.label) {
                    cursor = saved
                    choices = options
                    return
                }
            } else if let key = saved.lineID, op.line == key {
                cursor = saved
                choices = []
                return
            }
        }
        guard saved.choiceLabels == nil && !saved.ended && saved.unavailable != true
        else { throw ReaderError.outdated }
        // Text and layout patches can move instruction offsets. Prefer the stable line ID.
        guard let key = saved.lineID, let pc = index.initialPC[key] else { throw ReaderError.outdated }
        var relocated = saved
        relocated.pc = pc
        try resolve(relocated)
    }

    static func available(_ items: [Choice], flags: [Int: Int]) -> [Choice] {
        items.filter { choice in (choice.tests ?? []).allSatisfy { $0.passes(flags) } }
    }

    /// Work on a copy. A malformed command cannot partially overwrite the active checkpoint.
    private mutating func resolve(_ start: Cursor) throws {
        var next = start
        next.ended = false
        next.unavailable = nil
        next.choiceLabels = nil
        next.stopKey = nil
        for _ in 0 ..< 32_768 {
            if var position = next.recall {
                guard let reel = index.recalls[position.id], let range = reel.range(position) else {
                    throw ReaderError.outdated
                }
                if !range.contains(next.pc) {
                    position.segment += 1
                    if let target=reel.range(position) {
                        next.recall = position
                        next.pc = target.lowerBound
                        continue
                    }
                    // Stop before any flags, menus, or lines of the main route.
                    next.ended = true
                    cursor = next
                    choices = []
                    return
                }
            }
            guard index.program.indices.contains(next.pc) else { throw ReaderError.target(String(next.pc)) }
            let op = index.program[next.pc]
            if let line = op.line {
                next.lineID = line
                cursor = next
                choices = []
                return
            }
            if let options = op.choices {
                let shown = Self.available(options, flags: next.flags)
                guard !shown.isEmpty else { throw ReaderError.operation(next.pc) }
                next.choiceLabels = shown.map(\.label)
                next.stopKey = op.stopKey
                cursor = next
                choices = shown
                return
            }
            if op.end == true || op.unavailable == true {
                next.unavailable = op.unavailable == true
                next.ended = op.unavailable != true
                next.stopKey = op.stopKey
                cursor = next
                choices = []
                return
            }
            if let flag = op.set, let value = op.value {
                next.flags[flag] = value
            } else if let flag = op.add, let value = op.value {
                let (newValue, overflow) = next.flags[flag, default: 0].addingReportingOverflow(value)
                guard !overflow else { throw ReaderError.operation(next.pc) }
                next.flags[flag] = newValue
            } else if let target = op.target {
                if (op.tests ?? []).allSatisfy({ $0.passes(next.flags) }) {
                    next.pc = target
                    continue
                }
            } else {
                throw ReaderError.operation(next.pc)
            }
            next.pc += 1
        }
        throw ReaderError.loop
    }
}

/// Slot zero is a live checkpoint. Quick save has a separate namespace and cannot occupy
/// an ordinary number. Numbered saves are retained until explicitly overwritten or deleted.
struct SaveBank: Sendable {
    static let quick = -1
    let profile: MediaPaths
    private func key(_ id: Int) -> String { id == Self.quick ? "quick" : "slot-\(id)" }

    func read(_ id: Int) -> Bookmark? {
        guard id >= 0 || id == Self.quick else { return nil }
        return profile.read(Bookmark.self, from: key(id))
    }

    func store(_ bookmark: Bookmark, at id: Int) throws {
        guard id >= 0 || id == Self.quick else { throw ReaderError.outdated }
        try profile.write(bookmark, to: key(id))
    }

    func erase(_ id: Int) throws {
        guard id >= 0 || id == Self.quick else { throw ReaderError.outdated }
        try FileManager.default.removeItem(at: profile.storage.appendingPathComponent(key(id)+".json"))
    }

    func rename(_ id: Int, label: String) throws -> Bookmark {
        guard id > 0, var item = read(id) else { throw ReaderError.outdated }
        item.label = label.clean.map { String($0.prefix(64)) }
        try store(item, at: id)
        return item.shortRecord
    }

    /// Decode only the top-level fields required for a save card. A 120-step
    /// rollback trail is decoded only for the live slot or the selected save.
    private struct Summary: Decodable {
        let cursor: Cursor
        let timestamp: Date
        let title: String
        let preview: String
        let label: String?
        let place: String?
        let automatic: Bool?
        let checkpoint: UUID?
        let textPage: Int?
        var bookmark: Bookmark {
            Bookmark(cursor:cursor, trail:[], timestamp:timestamp, title:title, preview:preview,
                     label:label, place:place, automatic:automatic, checkpoint:checkpoint, textPage:textPage)
        }
    }

    func writeMemos(_ memos:[Int:String]) throws {
        let legal=memos.filter { (0...StageLayout.maxPage).contains($0.key) && $0.value.clean != nil }
        try profile.write(legal.mapValues { String($0.prefix(140)) },to:"page-notes")
    }

    struct Library {
        let slots: [Int:Bookmark]
        let memos: [Int:String]
        let visited: Set<String>
        let variants: Set<String>
        let choices: Set<String>
        let page: Int
    }

    func library() -> Library {
        Library(slots:summaries(),
                memos:(profile.read([Int:String].self, from:"page-notes") ?? [:])
                    .filter { (0...StageLayout.maxPage).contains($0.key) },
                visited:profile.read(Set<String>.self, from:"visited") ?? [],
                variants:profile.read(Set<String>.self, from:"seen-variants") ?? [],
                choices:profile.read(Set<String>.self, from:"selections") ?? [],
                page:(profile.read(Int.self, from:"file-page") ?? 0).clamped(to:0...StageLayout.maxPage))
    }

    // Never reserve an entire chapter history in RAM for every slot. Only the opened
    // bookmark needs its rollback trail. Keep the directory itself authoritative.
    func summaries() -> [Int: Bookmark] {
        var slots: [Int: Bookmark] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: profile.storage.path)) ?? []
        for name in names where name.hasPrefix("slot-") && name.hasSuffix(".json") {
            guard let i = Int(name.dropFirst(5).dropLast(5)), i >= 0, name == key(i)+".json" else { continue }
            if i == 0 { slots[i] = read(i) }
            else { slots[i] = profile.read(Summary.self,from:key(i))?.bookmark }
        }
        slots[Self.quick] = profile.read(Summary.self,from:key(Self.quick))?.bookmark
        return slots
    }

    /// Archive before offering the launch choice. Reopening the choice or relaunching
    /// without reading farther cannot create several copies of one checkpoint.
    func archiveLatest(_ slots: inout [Int: Bookmark]) throws -> Int? {
        guard var live = slots[0] else { return nil }
        if let old = slots.first(where: { n, item in
            guard n > 0 && item.automatic == true else { return false }
            if let id = live.checkpoint { return item.checkpoint == id }
            return item.timestamp == live.timestamp && item.cursor == live.cursor
        }) { return old.key }
        let high = max(0, slots.keys.max() ?? 0)
        let ceiling = StageLayout.maxPage * StageLayout.perPage + StageLayout.perPage
        var next = high < ceiling ? high + 1 : 1
        // An unreadable old slot is also occupied.
        while FileManager.default.fileExists(atPath: profile.storage.appendingPathComponent(key(next)+".json").path) {
            guard next < ceiling else { throw ReaderError.outdated }
            next += 1
        }
        live.automatic = true
        try store(live, at: next)
        slots[next] = live.shortRecord
        return next
    }
}
