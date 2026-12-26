import Foundation

/// Slot zero is a live checkpoint. Quick save has a separate namespace and cannot occupy
/// an ordinary number. Numbered saves are retained until explicitly overwritten or deleted.
struct SaveBank: Sendable {
    static let quick = -1
    static func slotName(_ slot: Int) -> String {
        switch slot {
        case quick: return "快速档"
        case 0: return "自动进度"
        default: return "存档 \(slot)"
        }
    }
    let profile: MediaPaths
    private func key(_ id: Int) -> String { id == Self.quick ? "quick" : "slot-\(id)" }

    private var store: ProfileStore { ProfileStore(root: profile.storage) }

    func occupied(_ id:Int) -> Bool {
        store.exists(key(id))
    }

    /// Only the absent live slot at the start of a session may need recovery.
    /// Verify read access first. A protected or inaccessible file is never
    /// treated as corrupt. No decoder fallback may silently replace its bytes.
    func preserveUnrecognizedLive() throws -> Bool {
        guard let file = try store.currentURL(key(0)) else { return false }
        let data=try Data(contentsOf:file)
        guard (try? ProfileStore.decode(Bookmark.self,from:data)) == nil else {
            throw ReaderError.outdated
        }
        let parked=profile.storage.appendingPathComponent("recovery-"+UUID().uuidString+"."+file.pathExtension)
        try FileManager.default.moveItem(at:file,to:parked)
        return true
    }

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
        try store.remove(key(id))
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
        let insertPosition: Int?
        let comment: String?
        let galleryVisit: Bool?
        var bookmark: Bookmark {
            Bookmark(cursor:cursor, trail:[], timestamp:timestamp, title:title, preview:preview,
                     label:label, place:place, automatic:automatic, checkpoint:checkpoint, textPage:textPage,
                     insertPosition:insertPosition, comment:comment, galleryVisit:galleryVisit)
        }
    }

    // The NEW badge records the last explicit manual write. On a legacy
    // profile only, recover it from timestamps. Deleting that slot must
    // never promote a different save to NEW when the reader restarts.
    static func legacyManual(_ slots: [Int:Bookmark]) -> Int? {
        slots.lazy.filter { $0.key > 0 && $0.value.automatic != true }
            .max { a,b in
                if a.value.timestamp == b.value.timestamp { return a.key < b.key }
                return a.value.timestamp < b.value.timestamp
            }?.key
    }
    func markManual(_ id: Int?) throws {
        try profile.write(id ?? 0,to:"last-manual")
    }
    private func manualBadge(in slots: [Int:Bookmark]) -> Int? {
        guard let id=profile.read(Int.self,from:"last-manual") else { return Self.legacyManual(slots) }
        guard id>0, let slot=slots[id], slot.automatic != true else { return nil }
        return id
    }

    func writeMemos(_ memos:[Int:String]) throws {
        let legal=memos.filter { (0...StageLayout.maxPage).contains($0.key) && $0.value.clean != nil }
        try profile.write(legal.mapValues { String($0.prefix(140)) },to:"page-notes")
    }

    /// One display event, written together even when a transition finishes
    /// after its checkpoint. A second visit may add a variant alone.
    struct ReadMark: Codable, Sendable, Equatable {
        let line: String?
        let variant: String?
        var valid: Bool { (line != nil || variant != nil) && line != "" && variant != "" }
    }
    static let readMarkLimit = 128
    static let readMarkFile = "read-tail"

    /// A damaged or inaccessible file is not an empty history. In particular,
    /// a failed read must not let a compaction or import truncate either set.
    private func historyFile<T:Decodable>(_ type:T.Type, _ key:String) throws -> T? {
        try store.read(type, from: key)
    }

    private func readTail() throws -> [ReadMark] {
        let tail = try historyFile([ReadMark].self,Self.readMarkFile) ?? []
        guard tail.count <= Self.readMarkLimit && tail.allSatisfy(\.valid)
        else { throw ReaderError.outdated }
        return tail
    }

    /// The serial profile writer owns all calls. Each base remains in the old
    /// set format. A crash after either replace leaves the complete tail on
    /// disk until both have succeeded, so replaying the union is idempotent.
    private func compactReadTail(_ tail:[ReadMark]) throws {
        guard !tail.isEmpty else { return }
        func merge(_ name:String, _ key:KeyPath<ReadMark,String?>) throws {
            let additions = tail.compactMap { $0[keyPath:key] }
            guard !additions.isEmpty else { return }
            var base = try historyFile(Set<String>.self,name) ?? []
            let original = base.count
            base.formUnion(additions)
            if base.count != original { try profile.write(base,to:name) }
        }
        try merge("visited",\.line)
        try merge("seen-variants",\.variant)
        try store.remove(Self.readMarkFile)
    }

    /// The pending list contains only events that have not been committed.
    /// Draining a backlog never expands the on-disk tail beyond the limit.
    func storeReadMarks(_ pending:inout [ReadMark], compact:Bool=false) throws {
        guard pending.allSatisfy(\.valid) else { throw ReaderError.outdated }
        var tail = try readTail()
        var consumed = 0
        defer { if consumed > 0 { pending.removeFirst(consumed) } }
        while true {
            if tail.count == Self.readMarkLimit {
                try compactReadTail(tail)
                tail.removeAll(keepingCapacity:true)
            }
            guard consumed < pending.count else { break }
            let count = min(Self.readMarkLimit-tail.count, pending.count-consumed)
            tail.append(contentsOf:pending[consumed..<(consumed+count)])
            try profile.write(tail,to:Self.readMarkFile)
            consumed += count
        }
        if compact { try compactReadTail(tail) }
    }

    struct Library {
        let slots: [Int:Bookmark]
        let memos: [Int:String]
        let recentManual: Int?
        let visited: Set<String>
        let variants: Set<String>
        let choices: Set<String>
        let page: Int
    }

    func library() -> Library {
        library(visited:profile.read(Set<String>.self,from:"visited") ?? [],
                variants:profile.read(Set<String>.self,from:"seen-variants") ?? [],
                choices:profile.read(Set<String>.self,from:"selections") ?? [],
                tail:(try? readTail()) ?? [])
    }

    func transferLibrary() throws -> Library {
        try library(visited:historyFile(Set<String>.self,"visited") ?? [],
                    variants:historyFile(Set<String>.self,"seen-variants") ?? [],
                    choices:historyFile(Set<String>.self,"selections") ?? [],
                    tail:readTail())
    }

    private func library(visited:Set<String>, variants:Set<String>, choices:Set<String>, tail:[ReadMark]) -> Library {
        let records=summaries()
        return Library(slots:records,
                memos:(profile.read([Int:String].self, from:"page-notes") ?? [:])
                    .filter { (0...StageLayout.maxPage).contains($0.key) },
                recentManual:manualBadge(in:records),
                visited:visited.union(tail.compactMap(\.line)),
                variants:variants.union(tail.compactMap(\.variant)),
                choices:choices,
                page:(profile.read(Int.self, from:"file-page") ?? 0).clamped(to:0...StageLayout.maxPage))
    }

    // Never reserve an entire chapter history in RAM for every slot. Only the opened
    // bookmark needs its rollback trail. Keep the directory itself authoritative.
    func summaries() -> [Int: Bookmark] {
        var slots: [Int: Bookmark] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: profile.storage.path)) ?? []
        for name in names where name.hasPrefix("slot-") {
            let suffix = name.hasSuffix(ProfileStore.suffix) ? ProfileStore.suffix : ".json"
            guard name.hasSuffix(suffix),
                  let i = Int(name.dropFirst(5).dropLast(suffix.count)), i >= 0,
                  name == key(i) + suffix, slots[i] == nil else { continue }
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
            if let id = live.checkpoint {
                guard item.checkpoint==id else { return false }
            } else if item.timestamp != live.timestamp || item.cursor != live.cursor { return false }
            // A valid card summary does not guarantee that rollback data can
            // be loaded. Check only candidates for this specific checkpoint.
            guard let stored=read(n), stored.automatic==true, stored.cursor==live.cursor,
                  stored.trail==live.trail, stored.checkpoint==live.checkpoint,
                  stored.textPage==live.textPage, stored.insertPosition==live.insertPosition,
                  stored.galleryVisit==live.galleryVisit, stored.sceneStart==live.sceneStart,
                  stored.priorStarts==live.priorStarts else { return false }
            return true
        }) { return old.key }
        let next=try newSlot(in:slots)
        live.automatic = true
        try store(live, at: next)
        slots[next] = live.shortRecord
        return next
    }

    func newSlot(in slots:[Int:Bookmark]) throws -> Int {
        let high = max(0, slots.keys.max() ?? 0)
        let ceiling = StageLayout.maxPage * StageLayout.perPage + StageLayout.perPage
        var next = high < ceiling ? high + 1 : 1
        // An unreadable old slot is also occupied.
        while slots[next] != nil || occupied(next) {
            guard next < ceiling else { throw ReaderError.outdated }
            next += 1
        }
        return next
    }
}
