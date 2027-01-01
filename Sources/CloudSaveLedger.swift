import Foundation

/// Private, single-writer save streams. The payload type is intentionally
/// restricted to one Bookmark. No catalogue, settings, read history, page
/// notes, media, model files or paths enter this format.
struct CloudSaveLedger {
    enum Fault: Error {
        case account, disabled, invalid, changed, conflict, tooLarge, pending, unavailable
    }
    /// The new card (or its deletion) is already visible to local reads.
    /// The retry must finish the journal, never repeat the card mutation.
    struct IncompleteLink: Error { let cause: any Error }
    typealias Key = Int
    static let maxBytes = 32 * 1024 * 1024
    private static let binary = Data("bplist00".utf8)
    private static let maxSequence = Int.max / 2
    private static let ceiling = StageLayout.maxPage * StageLayout.perPage + StageLayout.perPage
    private static func legal(_ key: Key) -> Bool { (SaveBank.quick...ceiling).contains(key) }

    /// A stable logical ID survives moves and renames. Each binding has a
    /// separate writer, so concurrent edits can retain independent descendants
    /// even after two branches of the same save meet on one device.
    struct Head: Codable, Equatable, Sendable {
        let identity: UUID
        let writer: UUID
        let change: UUID
        let clock: [String:Int]
        let source: Key
        let deleted: Bool

        func covers(_ other: Self) -> Bool {
            identity == other.identity &&
                other.clock.allSatisfy { (clock[$0.key] ?? 0) >= $0.value }
        }
        var valid: Bool {
            guard legal(source), !clock.isEmpty, clock.count <= 1024, clock[writer.uuidString] != nil
            else { return false }
            return clock.allSatisfy {
                UUID(uuidString:$0.key)?.uuidString == $0.key && (1...maxSequence).contains($0.value)
            }
        }
        var filename: String { identity.uuidString + "-" + writer.uuidString + ".ffcloud" }
    }

    struct Packet: Codable, Sendable {
        let project: String
        let head: Head
        let value: Bookmark?
        private struct Envelope: Codable {
            let bytes: Data
            let checksum: Data
        }
        func encode() throws -> Data {
            let bytes = try ProfileStore.encode(self)
            guard bytes.count <= maxBytes else { throw Fault.tooLarge }
            let result = try ProfileStore.encode(Envelope(bytes:bytes,checksum:SaveTransfer.checksum(bytes)))
            guard result.count <= maxBytes else { throw Fault.tooLarge }
            return result
        }
        static func decode(_ data: Data, name: String, project: String) throws -> Self {
            guard data.count <= maxBytes, data.starts(with:binary) else { throw Fault.invalid }
            let box = try ProfileStore.decode(Envelope.self,from:data)
            guard box.bytes.starts(with:binary), try SaveTransfer.checksum(box.bytes) == box.checksum else {
                throw Fault.invalid
            }
            let packet = try ProfileStore.decode(Self.self,from:box.bytes)
            guard packet.project == project, packet.head.filename == name, packet.head.valid,
                  packet.head.deleted == (packet.value == nil) else { throw Fault.invalid }
            return packet
        }
    }

    struct Link: Codable, Sendable {
        let id: UUID
        var head: Head
        var key: Key?
        var stamp: Data?
        var checkpoint: UUID?
        var dirty: Bool
        var name: String { "link-" + id.uuidString }
        var valid: Bool {
            guard head.valid, !dirty || id == head.writer else { return false }
            if let key { return legal(key) && !head.deleted && stamp?.count == 32 }
            return stamp == nil && (!dirty || head.deleted)
        }
    }
    struct Plan: Sendable {
        // Same slot numbers and identical card digests occur in other works.
        fileprivate let origin: Local
        let key: Key
        let before: Data?
        let after: Link
        let value: Bookmark?
        let card: Data?
    }

    let project: String
    let files: Local
    private let transfer: SaveTransfer
    private var links = [UUID:Link]()
    private var byKey = [Key:UUID]()
    private var byIdentity = [UUID:Set<UUID>]()
    private var byCheckpoint = [UUID:Set<UUID>]()
    private(set) var pending = Set<UUID>()
    // Only a previously untracked local import can join an identical
    // remote stream. A second cloud identity can outlive the first one.
    private var unsubmitted = Set<UUID>()
    private var nextSlot = 1

    init(paths: MediaPaths, index: StoryIndex, account: String) throws {
        guard ProfileStore.validKey(account) else { throw Fault.account }
        transfer = try SaveTransfer(paths:paths,index:index)
        project = index.story.projectID
        let base = transfer.bank.profile.storage
        files = Local(storage: ProfileStore(root:base),
                      ledger: ProfileStore(root:base.appendingPathComponent(".icloud-" + account, isDirectory:true)))
    }

    /// This handle is used on the checkpoint queue only for recovery and
    /// the final compare-before-replace transaction. No cloud IO is involved.
    struct Local: Sendable {
        let storage: ProfileStore
        let ledger: ProfileStore
        private var fm: FileManager { .default }
        private func cardKey(_ n:Int) -> String { n == SaveBank.quick ? "quick" : "slot-\(n)" }

        func prepare() throws {
            for folder in [storage.root,ledger.root] {
                if !fm.fileExists(atPath:folder.path) {
                    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
                }
                let values = try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { throw Fault.invalid }
            }
            #if os(iOS)
            var root=ledger.root
            var flags=URLResourceValues()
            flags.isExcludedFromBackup=true
            try root.setResourceValues(flags)
            #endif
            try recover()
        }

        /// Old JSON may be read only when the corresponding new file is
        /// genuinely absent. A broken or inaccessible save is not a deletion.
        func snapshot(_ key: Key) throws -> (bytes: Data?, stamp: Data?) {
            guard legal(key) else { throw Fault.invalid }
            guard let file=try storage.currentURL(cardKey(key)) else { return (nil,nil) }
            let attributes=try file.resourceValues(forKeys:[.fileSizeKey])
            guard let count=attributes.fileSize, count<=maxBytes else { throw Fault.tooLarge }
            let bytes=try Data(contentsOf:file)
            guard bytes.count<=maxBytes, file.pathExtension=="json" || bytes.starts(with:binary)
            else { throw Fault.invalid }
            return (bytes,try SaveTransfer.checksum(bytes))
        }

        func isFree(_ n: Int) throws -> Bool { try storage.currentURL(cardKey(n)) == nil }

        /// Exactly one local intent at a time. A process death between
        /// replacing a card and committing its link is recovered by its
        /// digest. Intervening writes are never rolled back or deleted.
        private struct Intent: Codable {
            let key: Key
            let after: Link
            var draft: String { "incoming-" + after.head.change.uuidString }
        }
        private func recover() throws {
            guard let intent=try ledger.read(Intent.self,from:"applying") else { return }
            guard intent.key>0, legal(intent.key), intent.after.valid,
                  intent.after.key == (intent.after.head.deleted ? nil : intent.key) else { throw Fault.invalid }
            // Never remove an unrelated file, even after a power interruption.
            // A draft is published atomically, so only its exact bytes qualify.
            if let draft=try ledger.currentURL(intent.draft), draft == ledger.url(intent.draft),
               let expected=intent.after.stamp,
               let count=try draft.resourceValues(forKeys:[.fileSizeKey]).fileSize, count<=maxBytes,
               try SaveTransfer.checksum(Data(contentsOf:draft)) == expected {
                try fm.removeItem(at:draft)
            }
            if try snapshot(intent.key).stamp == intent.after.stamp {
                try ledger.write(intent.after,to:intent.after.name)
            }
            try ledger.remove("applying")
        }

        func commit(_ plan: Plan, validate:() throws -> Void = {}) throws {
            guard plan.origin.storage.root == storage.root, plan.origin.ledger.root == ledger.root
            else { throw Fault.invalid }
            let key=plan.key
            try validate()
            guard key>0, legal(key), plan.after.valid, !ledger.exists("applying"),
                  try snapshot(key).stamp == plan.before else { throw Fault.changed }
            let name=cardKey(key)
            let intent=Intent(key:key,after:plan.after)
            guard try ledger.currentURL(intent.draft)==nil else { throw Fault.conflict }
            try validate()
            try ledger.write(intent,to:"applying")
            func confirm() throws {
                do {
                    try validate()
                    // An existing file can change while authorization is in progress.
                    // New slots already use an exclusive move.
                    if let before=plan.before, try snapshot(key).stamp != before { throw Fault.changed }
                } catch {
                    // No visible slot has been replaced yet. Discard only a
                    // draft whose exact bytes belong to this transaction.
                    try recover()
                    throw error
                }
            }
            if let bytes=plan.card {
                if plan.before == nil {
                    // .withoutOverwriting by itself can expose a partial file
                    // after a kill. Stage on the same private volume, then move
                    // exclusively. An intervening new slot must stay intact.
                    let draft=ledger.url(intent.draft)
                    try bytes.write(to:draft,options:.atomic)
                    guard try storage.currentURL(name)==nil else { throw Fault.changed }
                    try confirm()
                    try fm.moveItem(at:draft,to:storage.url(name))
                } else {
                    try confirm()
                    try bytes.write(to:storage.url(name),options:.atomic)
                }
                storage.discardLegacy(Bookmark.self,key:name)
            } else {
                try confirm()
                try storage.remove(name)
            }
            // Past the atomic slot change we must finish the journal, even
            // if the owner disappears. It belongs to this profile and account.
            do {
                try ledger.write(plan.after,to:plan.after.name)
                try ledger.remove("applying")
            } catch {
                throw IncompleteLink(cause:error)
            }
        }
    }

    mutating func prepare(alreadyRecovered:Bool=false) throws {
        if !alreadyRecovered { try files.prepare() }
        links.removeAll()
        byKey.removeAll()
        byIdentity.removeAll()
        byCheckpoint.removeAll()
        pending.removeAll()
        unsubmitted.removeAll()
        nextSlot = 1
        for file in try FileManager.default.contentsOfDirectory(atPath:files.ledger.root.path) {
            guard file.hasPrefix("link-"), file.hasSuffix(ProfileStore.suffix) else { continue }
            let key=String(file.dropLast(ProfileStore.suffix.count))
            guard let link=try files.ledger.read(Link.self,from:key), key==link.name, link.valid else {
                throw Fault.invalid
            }
            if let key=link.key, byKey[key] != nil { throw Fault.invalid }
            record(link)
        }
    }

    private mutating func record(_ link: Link) {
        if let old=links[link.id] {
            unsubmitted.remove(old.id)
            if old.head.identity != link.head.identity {
                byIdentity[old.head.identity]?.remove(old.id)
                if byIdentity[old.head.identity]?.isEmpty == true { byIdentity[old.head.identity]=nil }
            }
            if let key=old.key { byKey[key]=nil }
            if let id=old.checkpoint {
                byCheckpoint[id]?.remove(old.id)
                if byCheckpoint[id]?.isEmpty == true { byCheckpoint[id]=nil }
            }
        }
        links[link.id]=link
        if let key=link.key {
            byKey[key]=link.id
            if key >= nextSlot { nextSlot=key < Self.ceiling ? key+1 : 1 }
        }
        byIdentity[link.head.identity,default:[]].insert(link.id)
        if let id=link.checkpoint { byCheckpoint[id,default:[]].insert(link.id) }
        if link.dirty { pending.insert(link.id) }
        else { pending.remove(link.id) }
    }

    private mutating func persist(_ link: Link) throws {
        try files.ledger.write(link,to:link.name)
        record(link)
    }

    private static func edited(_ id: UUID, key: Key, old: Head?, deleted: Bool) throws -> Head {
        var vector=old?.clock ?? [:]
        guard vector[id.uuidString,default:0]<maxSequence else { throw Fault.invalid }
        vector[id.uuidString,default:0]+=1
        let result=Head(identity:old?.identity ?? UUID(),writer:id,change:UUID(),clock:vector,
                        source:key,deleted:deleted)
        guard result.valid else { throw Fault.invalid }
        return result
    }

    mutating func observe(_ key: Key) throws {
        var previous=byKey[key].flatMap { links[$0] }
        let snapshot=try files.snapshot(key)
        guard snapshot.stamp != previous?.stamp else { return }
        let slot=try snapshot.bytes.map { try ProfileStore.decode(SaveTransfer.ImportedCard.self,from:$0) }
        // The old slot may have been erased while synchronization was off.
        // Detach the imported copy before accepting a successor to the old slot.
        if key>0, previous != nil, slot?.revision != nil {
            try erased(key)
            previous=nil
        }
        let card=slot?.value
        let id=previous?.id ?? UUID()
        let next=try Self.edited(id,key:key,old:previous?.head,deleted:card == nil)
        try persist(Link(id:id,head:next,key:card == nil ? nil : key,stamp:snapshot.stamp,
                         checkpoint:card?.checkpoint,dirty:true))
        if previous == nil { unsubmitted.insert(id) }
    }

    private func checked(_ item: Bookmark) throws -> Bookmark {
        var reader=try ReaderCore(index:transfer.index)
        return try transfer.checked(item,reader:&reader)
    }

    mutating func packet(_ id: UUID) throws -> Packet? {
        guard let link=links[id], link.dirty else { return nil }
        // A failed acknowledgement need not mean the upload failed.
        unsubmitted.remove(id)
        var value: Bookmark?
        if let key=link.key {
            let snapshot=try files.snapshot(key)
            guard let data=snapshot.bytes, snapshot.stamp==link.stamp else { throw Fault.changed }
            value=try checked(ProfileStore.decode(Bookmark.self,from:data))
        }
        guard link.head.deleted == (value == nil) else { throw Fault.invalid }
        return Packet(project:project,head:link.head,value:value)
    }

    mutating func acknowledge(_ head: Head) throws {
        guard var link=links[head.writer], link.dirty, link.head==head else { return }
        link.dirty=false
        try persist(link)
    }

    private func freeKey(for source: Key) throws -> Key {
        if source>0, byKey[source]==nil, try files.isFree(source) { return source }
        var candidate=nextSlot
        while try byKey[candidate] != nil || !files.isFree(candidate) {
            candidate=candidate < Self.ceiling ? candidate+1 : 1
            guard candidate != nextSlot else { throw Fault.conflict }
        }
        return candidate
    }

    /// Manual re-import can give the same exported checkpoint a new slot.
    /// Deduplicate only exact ordinary cards, never two matching names or
    /// an archived card and the live progress it must outlast.
    private func duplicate(_ card: Bookmark, source: Key, localOnly: Bool = true) throws -> Link? {
        guard source>0, !localOnly || !unsubmitted.isEmpty, let id=card.checkpoint else { return nil }
        for key in byCheckpoint[id] ?? [] {
            guard !localOnly || unsubmitted.contains(key), let link=links[key], link.head.source>0, let location=link.key,
                  location>0 else { continue }
            let snapshot=try files.snapshot(location)
            guard snapshot.stamp==link.stamp, let bytes=snapshot.bytes else { throw Fault.changed }
            let old=try ProfileStore.decode(Bookmark.self,from:bytes)
            if card.cursor == old.cursor && card.trail == old.trail &&
               card.timestamp == old.timestamp && card.title == old.title &&
               card.preview == old.preview && card.label == old.label && card.place == old.place &&
               card.automatic == old.automatic && card.textPage == old.textPage &&
               card.sceneStart == old.sceneStart && card.priorStarts == old.priorStarts &&
               card.insertPosition == old.insertPosition && card.comment == old.comment &&
               card.galleryVisit == old.galleryVisit && card.quickOrder == old.quickOrder { return link }
        }
        return nil
    }

    // Older clients dropped an exact, independent replacement before the
    // previous stream's tombstone arrived. Only revisit a detached live
    // packet with a remote retirement of that number and no local erasure.
    private func lostReplacement(_ link: Link) -> Bool {
        guard link.key == nil, !link.dirty, !link.head.deleted, link.head.source>0,
              link.checkpoint == nil, link.id != link.head.writer else { return false }
        var retired=false
        for prior in links.values where prior.head.deleted && prior.head.source == link.head.source {
            if prior.id == prior.head.writer { return false }
            retired=true
        }
        return retired
    }

    /// A causal successor may update a mirror, concurrent peers retain their
    /// own ordinary cards. No incoming payload may write either active slot.
    mutating func receive(_ packet: Packet, superseded: (Head) throws -> Bool = { _ in false }) throws -> Plan? {
        let head=packet.head
        guard packet.project==project, head.valid, head.deleted == (packet.value == nil) else { throw Fault.invalid }
        let known=(byIdentity[head.identity] ?? []).compactMap { links[$0] }
        if let match=known.first(where:{ $0.head.covers(head) }) {
            if head.covers(match.head), head.change != match.head.change { throw Fault.conflict }
            guard known.count==1, match.head==head, lostReplacement(match) else { return nil }
        }
        let value=try packet.value.map(checked)
        let candidates=known.filter { head.covers($0.head) && ($0.key ?? 1)>0 }
        guard candidates.count<=1 else { throw Fault.conflict }
        let old=candidates.first
        var next=Link(id:old?.id ?? UUID(),head:head,key:nil,stamp:nil,checkpoint:nil,dirty:false)
        if old?.key == nil {
            if head.deleted { try persist(next); return nil }
            if old?.head==head, let value,
               try duplicate(value,source:head.source,localOnly:false) != nil { return nil }
            if old == nil, let value, var imported=try duplicate(value,source:head.source) {
                // A manual restore can match a retired writer byte-for-byte.
                // Leave it independent when another writer already advanced
                // that stream, or its deletion would erase the restored slot.
                guard try !superseded(head) else { return nil }
                // Keep its local slot. Future edits and tombstones must refer
                // to the cloud lineage instead of a permanently detached copy.
                imported.head=head
                imported.dirty=false
                try persist(imported)
                return nil
            }
        }
        let key=try old?.key ?? freeKey(for:head.source)
        guard key>0, try files.snapshot(key).stamp == old?.stamp else { throw Fault.changed }
        var cardBytes:Data?
        if let value {
            let bytes=try ProfileStore.encode(value)
            guard bytes.count<=Self.maxBytes else { throw Fault.tooLarge }
            cardBytes=bytes
            next.key=key
            next.checkpoint=value.checkpoint
            next.stamp=try SaveTransfer.checksum(bytes)
        }
        return Plan(origin:files,key:key,before:old?.stamp,after:next,value:value,card:cardBytes)
    }

    mutating func committed(_ plan: Plan) { record(plan.after) }

    func pendingKey(_ id: UUID) -> Key? { links[id]?.key }

    /// An offline delete may be followed by immediate reuse of the number.
    /// Close the old lineage before looking at the new card.
    mutating func erased(_ key: Key) throws {
        guard let id=byKey[key], let previous=links[id] else { return }
        let head=try Self.edited(id,key:key,old:previous.head,deleted:true)
        try persist(Link(id:id,head:head,key:nil,stamp:nil,checkpoint:nil,dirty:true))
    }

    /// Inventory only during enable, cold recovery or explicit backup import.
    /// Ordinary page turns feed a coalesced set of dirty slot numbers.
    func localKeys() throws -> Set<Key> {
        var keys=Set(byKey.keys)
        for name in try FileManager.default.contentsOfDirectory(atPath:files.storage.root.path) {
            let suffix=name.hasSuffix(ProfileStore.suffix) ? ProfileStore.suffix : ".json"
            guard name.hasSuffix(suffix) else { continue }
            let key=name.dropLast(suffix.count)
            if key=="quick" { keys.insert(SaveBank.quick); continue }
            guard key.hasPrefix("slot-"), let n=Int(key.dropFirst(5)), n>=0,
                  key=="slot-\(n)", Self.legal(n) else { continue }
            keys.insert(n)
        }
        return keys
    }
}
