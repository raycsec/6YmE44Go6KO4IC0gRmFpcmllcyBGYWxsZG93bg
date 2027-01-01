import Foundation
#if canImport(os)
import os
#elseif canImport(Synchronization)
import Synchronization
#endif

/// Zero is the live checkpoint. The legacy quick file (-1) remains readable.
/// Every new quick save occupies one ordinary numbered card, never a second copy.
struct SaveBank: Sendable {
    static let quick = -1
    static func latestQuick(in slots: [Int:Bookmark]) -> Int? {
        let newest = slots.lazy.filter { $0.key > 0 && $0.value.isQuickSave }.max { lhs, rhs in
            let a = lhs.value.quickOrder ?? 0, b = rhs.value.quickOrder ?? 0
            if a != b { return a < b }
            if lhs.value.timestamp != rhs.value.timestamp { return lhs.value.timestamp < rhs.value.timestamp }
            return lhs.key < rhs.key
        }
        return newest?.key ?? (slots[quick] == nil ? nil : quick)
    }

    static func nextQuickOrder(after latest: Bookmark?, now: Date) throws -> Int64 {
        let last = latest?.quickOrder ?? 0
        let micros = (now.timeIntervalSince1970 * 1_000_000).rounded(.down)
        guard last < Int64.max, micros.isFinite, micros < Double(Int64.max) else {
            throw ReaderError.outdated
        }
        return max(last + 1, Int64(max(1, micros)))
    }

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
        guard (try? ProfileStore.decode(Bookmark.self,from:data,at:file)) == nil else {
            throw ReaderError.outdated
        }
        let prefix="recovery-"+UUID().uuidString+"."
        // Park the fallback first. Otherwise a kill after moving a broken
        // primary can resurrect a stale checkpoint, and the next successful
        // write could discard that legacy file before it was inspected.
        if file.pathExtension == "ffdata",let old=try store.legacyFile(key(0)) {
            _=try Data(contentsOf:old,options:.mappedIfSafe)
            let backup=profile.storage.appendingPathComponent(prefix+old.pathExtension)
            try FileManager.default.moveItem(at:old,to:backup)
        }
        let parked=profile.storage.appendingPathComponent(prefix+file.pathExtension)
        try FileManager.default.moveItem(at:file,to:parked)
        return true
    }

    func read(_ id: Int) -> Bookmark? {
        guard id >= 0 || id == Self.quick else { return nil }
        return profile.read(Bookmark.self, from: key(id))
    }
    var disposableMenuCache: URL? { legacyMenuURL }

    func store(_ bookmark: Bookmark, at id: Int) throws {
        guard id >= 0 || id == Self.quick else { throw ReaderError.outdated }
        try profile.write(bookmark, to: key(id))
    }

    func erase(_ id: Int) throws {
        guard id >= 0 || id == Self.quick else { throw ReaderError.outdated }
        let legacy = id > 0 && FileManager.default.fileExists(atPath:store.legacyURL(key(id)).path)
        try store.remove(key(id))
        if legacy, let file = legacyMenuURL { LegacyMenuCache.discard(file) }
    }

    static func sameCard(_ item: Bookmark, _ expected: Bookmark) -> Bool {
        item.timestamp == expected.timestamp && item.checkpoint == expected.checkpoint &&
        item.cursor == expected.cursor && item.label == expected.label && item.comment == expected.comment &&
        item.textPage == expected.textPage && item.insertPosition == expected.insertPosition &&
        item.automatic == expected.automatic && item.quickOrder == expected.quickOrder &&
        item.galleryVisit == expected.galleryVisit && item.title == expected.title &&
        item.preview == expected.preview && item.place == expected.place
    }

    func rename(_ id: Int, label: String, matching expected: Bookmark? = nil) throws -> Bookmark {
        guard id > 0, var item = read(id) else { throw ReaderError.outdated }
        if let expected, !Self.sameCard(item,expected) { throw ReaderError.outdated }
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
        let quickOrder: Int64?
        var bookmark: Bookmark {
            Bookmark(cursor:cursor, trail:[], timestamp:timestamp, title:title, preview:preview,
                     label:label, place:place, automatic:automatic, checkpoint:checkpoint, textPage:textPage,
                     insertPosition:insertPosition, comment:comment, galleryVisit:galleryVisit, quickOrder:quickOrder)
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
        library(records:menuSummaries(cache:legacyMenuURL),
                visited:profile.read(Set<String>.self,from:"visited") ?? [],
                variants:profile.read(Set<String>.self,from:"seen-variants") ?? [],
                choices:profile.read(Set<String>.self,from:"selections") ?? [],
                tail:(try? readTail()) ?? [])
    }

    /// Transfers need the authoritative shared fields, not an entire menu of
    /// cards, the user's current page or the last-manual badge. The archive
    /// writer validates each complete bookmark as it streams it to disk.
    struct TransferLibrary {
        let memos: [Int:String]
        let visited: Set<String>
        let variants: Set<String>
        let choices: Set<String>
    }

    private struct InvalidPageNotes: LocalizedError {
        var errorDescription: String? { "存档页备注无法完整读取。操作未完成，原存档已保留。" }
    }

    func transferLibrary() throws -> TransferLibrary {
        let notes: [Int:String]
        do {
            notes = try store.read([Int:String].self, from:"page-notes") ?? [:]
            guard notes.allSatisfy({ (0...StageLayout.maxPage).contains($0.key) && $0.value.count <= 140 })
            else { throw InvalidPageNotes() }
        } catch { throw InvalidPageNotes() }
        let tail = try readTail()
        return try TransferLibrary(memos:notes,
            visited:(historyFile(Set<String>.self,"visited") ?? []).union(tail.compactMap(\.line)),
            variants:(historyFile(Set<String>.self,"seen-variants") ?? []).union(tail.compactMap(\.variant)),
            choices:historyFile(Set<String>.self,"selections") ?? [])
    }

    /// Match the existing menu's last numbered card without decoding every
    /// preceding slot. A damaged high slot stays on disk. A collision with
    /// that slot still aborts the whole import in SaveImport.commit().
    func lastReadableSlot(in slots: Set<Int>) -> Int {
        guard let highest = slots.max(), highest > 0 else { return 0 }
        func readable(_ id: Int) -> Bool { profile.read(Summary.self, from:key(id)) != nil }
        if readable(highest) { return highest }
        return slots.filter { $0 > 0 && $0 < highest }.sorted(by: >).first(where:readable) ?? 0
    }

    private func library(records:[Int:Bookmark], visited:Set<String>, variants:Set<String>,
                         choices:Set<String>, tail:[ReadMark]) -> Library {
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

    static func keepsArchive(_ stored:Bookmark, for live:Bookmark) -> Bool {
        stored.automatic==true && stored.cursor==live.cursor && stored.trail==live.trail &&
        stored.checkpoint==live.checkpoint && (live.checkpoint != nil || stored.timestamp==live.timestamp) &&
        stored.textPage==live.textPage && stored.insertPosition==live.insertPosition &&
        stored.galleryVisit==live.galleryVisit && stored.sceneStart==live.sceneStart &&
        stored.priorStarts==live.priorStarts
    }

    /// Archive before offering the launch choice. Reopening the choice or relaunching
    /// without reading farther cannot create several copies of one checkpoint.
    func archiveLatest(_ slots: inout [Int: Bookmark], excluding reserved:Int? = nil,
                       pending:[Int:UUID] = [:]) throws -> Int? {
        guard var live = slots[0] else { return nil }
        if let old = slots.first(where: { n, item in
            guard n > 0 && n != reserved && item.automatic == true else { return false }
            if let id = live.checkpoint {
                guard item.checkpoint==id else { return false }
            } else if item.timestamp != live.timestamp || item.cursor != live.cursor { return false }
            // A valid card summary does not guarantee that rollback data can
            // be loaded. Check only candidates for this specific checkpoint.
            guard let stored=read(n) else { return false }
            return Self.keepsArchive(stored, for:live)
        }) { return old.key }
        let next=try newSlot(in:slots,excluding:reserved,pending:pending)
        live.automatic = true
        try store(live, at: next)
        slots[next] = live.shortRecord
        return next
    }

    func newSlot(in slots:[Int:Bookmark], excluding reserved:Int? = nil,
                 pending:[Int:UUID] = [:]) throws -> Int {
        let high = max(0, slots.keys.max() ?? 0, pending.keys.max() ?? 0)
        let ceiling = StageLayout.maxPage * StageLayout.perPage + StageLayout.perPage
        let first = high < ceiling ? high + 1 : 1
        var next = first
        // A reserved or undecodable card can occupy the last slot without
        // appearing in this menu. Wrap once, just as for a visible last card.
        while next == reserved || pending[next] != nil || slots[next] != nil || occupied(next) {
            next = next < ceiling ? next + 1 : 1
            guard next != first else { throw ReaderError.outdated }
        }
        return next
    }
}

// MARK: - Launch catalogue

private extension SaveBank {
    struct MenuFile: Sendable {
        let id: Int
        let url: URL
        let legacy: Bool
    }

    struct MenuBatch: Sendable {
        var cards = [Int:Bookmark]()
        var updates = [Int:LegacyMenuCache.Entry]()
    }

    var legacyMenuURL: URL? {
        #if os(iOS)
        let project = profile.storage.lastPathComponent
        guard Story.validID(project) else { return nil }
        return FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first?
            .appendingPathComponent("menu-" + project + ".cache",isDirectory:false)
        #else
        // Portable test profiles must never share a machine-wide cache.
        return profile.storage.appendingPathComponent(".legacy-menu.cache",isDirectory:false)
        #endif
    }

    /// The serial profile writer owns the complete snapshot. Workers read
    /// disjoint immutable files and publish only completed, short records.
    func menuSummaries(cache: URL?) -> [Int:Bookmark] {
        let metadata: Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at:profile.storage,includingPropertiesForKeys:Array(metadata)
        ) else { return summaries() }
        var selected = [Int:MenuFile]()
        for file in files {
            let name = file.lastPathComponent
            guard name.hasPrefix("slot-") else { continue }
            let legacy = name.hasSuffix(".json")
            let suffix = legacy ? ".json" : ProfileStore.suffix
            // Never resurrect an older JSON when the newer file is unreadable.
            guard name.hasSuffix(suffix),
                  let id = Int(name.dropFirst(5).dropLast(suffix.count)), id > 0,
                  name == key(id) + suffix, !legacy || selected[id] == nil else { continue }
            selected[id] = MenuFile(id:id,url:file,legacy:legacy)
        }
        let rows = Array(selected.values)
        let legacyCount = rows.lazy.filter(\.legacy).count
        // Bound cache work, never the number of accessible slots. Binary
        // records already support efficient selective decoding.
        let indexURL = (128...8192).contains(legacyCount) ? cache : nil
        let previous = indexURL.map(LegacyMenuCache.load) ?? [:]
        let binary = Data("bplist00".utf8)
        let workers = Self.menuWorkers(rows.count)
        let largeRead = DispatchSemaphore(value:1)
        @Sendable func readBatch(_ lane: Int) -> MenuBatch {
            var result = MenuBatch()
            for i in stride(from:lane,to:rows.count,by:workers) {
                let item = rows[i]
                guard let info = try? item.url.resourceValues(forKeys:metadata),
                      info.isRegularFile == true, info.isSymbolicLink == false else { continue }
                // Do not decode several unusually large imported records at once.
                let large = (info.fileSize ?? Int.max) > 1_048_576
                if large { largeRead.wait() }
                defer { if large { largeRead.signal() } }
                guard let data = try? Data(contentsOf:item.url,options:.mappedIfSafe),
                      item.legacy || data.starts(with:binary) else { continue }
                let hash = indexURL != nil && item.legacy && !large ? try? SaveTransfer.checksum(data) : nil
                if let hash, let hit = previous[item.id], hit.stamp == hash {
                    result.cards[item.id] = hit.card
                } else if let card = try? ProfileStore.decode(Summary.self,from:data).bookmark {
                    result.cards[item.id] = card
                    if let hash { result.updates[item.id] = .init(stamp:hash,card:card) }
                }
            }
            return result
        }
        let batches = Self.readMenuBatches(workers:workers,readBatch)
        var records = [Int:Bookmark]()
        records.reserveCapacity(rows.count)
        for batch in batches { records.merge(batch.cards) { old,_ in old } }
        if let indexURL {
            var retained = previous.filter { selected[$0.key]?.legacy == true && records[$0.key] != nil }
            if retained.count != previous.count || batches.contains(where:{ !$0.updates.isEmpty }) {
                for batch in batches { retained.merge(batch.updates) { _,new in new } }
                LegacyMenuCache.publish(retained,to:indexURL)
            }
        } else if let cache { LegacyMenuCache.discard(cache) }
        records[0] = read(0)
        records[Self.quick] = profile.read(Summary.self,from:key(Self.quick))?.bookmark
        return records
    }

    static func menuWorkers(_ count: Int) -> Int {
        let process = ProcessInfo.processInfo
        #if os(iOS)
        if process.isLowPowerModeEnabled || process.thermalState == .serious ||
            process.thermalState == .critical { return 1 }
        #endif
        return max(1,min(4,process.activeProcessorCount-1,count/64))
    }

    static func readMenuBatches(workers: Int, _ read: @Sendable (Int) -> MenuBatch) -> [MenuBatch] {
        guard workers > 1 else { return [read(0)] }
        #if canImport(os)
        let results = OSAllocatedUnfairLock(initialState:[MenuBatch]())
        #elseif canImport(Synchronization)
        let results = Mutex([MenuBatch]())
        #endif
        #if canImport(os) || canImport(Synchronization)
        DispatchQueue.concurrentPerform(iterations:workers) { lane in
            let batch = read(lane)
            results.withLock { $0.append(batch) }
        }
        return results.withLock { $0 }
        #else
        return (0..<workers).map(read)
        #endif
    }
}

/// Discardable accelerator for large legacy collections. Every hit must
/// match the source bytes, even after a same-size, same-timestamp restore.
private struct LegacyMenuCache: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let stamp: Data
        let card: Bookmark
    }
    private struct Envelope: Codable {
        let bytes: Data
        let stamp: Data
    }
    let version: Int
    let entries: [Int:Entry]
    private static let limit = 16 * 1024 * 1024

    private static func regular(_ file: URL) -> Int? {
        guard let attrs = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink == false else { return nil }
        return attrs.fileSize
    }

    static func discard(_ file: URL) {
        if regular(file) != nil { try? FileManager.default.removeItem(at:file) }
    }

    static func load(_ file: URL) -> [Int:Entry] {
        guard let count = regular(file), count <= limit,
              let raw = try? Data(contentsOf:file), raw.count <= limit,
              raw.starts(with:Data("bplist00".utf8)),
              let box = try? ProfileStore.decode(Envelope.self,from:raw),
              (try? SaveTransfer.checksum(box.bytes)) == box.stamp,
              let index = try? JSONDecoder().decode(Self.self,from:box.bytes), index.version == 1,
              index.entries.allSatisfy({ id,item in
                  id > 0 && item.stamp.count == 32 && item.card.trail.isEmpty &&
                  item.card.sceneStart == nil && item.card.priorStarts == nil
              }) else { return [:] }
        return index.entries
    }

    static func publish(_ entries: [Int:Entry], to file: URL) {
        guard !entries.isEmpty else { discard(file); return }
        guard !FileManager.default.fileExists(atPath:file.path) || regular(file) != nil,
              let body = try? JSONEncoder().encode(Self(version:1,entries:entries)), body.count < limit,
              let stamp = try? SaveTransfer.checksum(body),
              let packed = try? ProfileStore.encode(Envelope(bytes:body,stamp:stamp)),
              packed.count <= limit else { discard(file); return }
        try? packed.write(to:file,options:.atomic)
    }
}
