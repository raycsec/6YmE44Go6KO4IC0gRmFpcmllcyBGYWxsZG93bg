import Foundation
#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(Crypto)
import Crypto
#elseif os(Windows)
import WinSDK
#endif

/// A versioned, length-independent stream of JSON records. Exporting thousands
/// of bookmarks retains at most one rollback trail at once.
struct SaveTransfer {
    typealias Issue = ProfileDocuments.Issue
    let docs: ProfileDocuments
    let bank: SaveBank
    let index: StoryIndex
    private var fm: FileManager { .default }
    private static let lineLimit = 32 * 1024 * 1024

    private enum ExportIssue: LocalizedError {
        case unreadable(Int, legacy: Bool)
        case directory, oversized, empty

        var errorDescription: String? {
            switch self {
            case .unreadable(let slot, let legacy):
                let label = (legacy ? "旧版" : "") + SaveBank.slotName(slot)
                return "“\(label)”已损坏、无法读取或与本作不兼容。未导出不完整的备份，原存档已保留。"
            case .directory:
                return "存档目录有无效编号或内容已变化。操作未完成，原存档已保留。"
            case .oversized:
                return "备份中有单条记录达到或超过 32 MiB，无法重新导入。未生成备份，原存档已保留。"
            case .empty:
                return "本作还没有可导出的存档。"
            }
        }
    }

    private struct Header: Codable {
        let format: Int
        let project: String
        let count: Int
        let visited: Set<String>
        let variants: Set<String>
        let choices: Set<String>
        let memos: [Int: String]
    }
    // A restore creates a new local file even when every saved field is
    // identical. This extra key stays on disk only. Ordinary Bookmark reads,
    // exports and cloud payloads ignore it and keep the original checkpoint.
    struct ImportedCard: Codable {
        let value: Bookmark
        let revision: Foundation.UUID?
        private enum Key: String, CodingKey { case localImportRevision }

        init(_ card: Bookmark) { value=card; revision=Foundation.UUID() }
        init(from decoder: Decoder) throws {
            value=try Bookmark(from:decoder)
            revision=try decoder.container(keyedBy:Key.self).decodeIfPresent(Foundation.UUID.self,forKey:.localImportRevision)
        }
        func encode(to encoder: Encoder) throws {
            try value.encode(to:encoder)
            var box=encoder.container(keyedBy:Key.self)
            try box.encodeIfPresent(revision,forKey:.localImportRevision)
        }
    }

    private struct Entry: Codable {
        let slot: Int
        let bookmark: Bookmark
    }
    private struct End: Codable { let saved: Int }

    init(paths: MediaPaths, index: StoryIndex) throws {
        docs = try ProfileDocuments(paths: paths, project: index.story.projectID)
        bank = SaveBank(profile: paths.saveArea(for: index.story.projectID))
        self.index = index
    }

    /// Enumerate actual names once per snapshot, including legacy and
    /// shadowed saves. A failed directory read is never an empty profile.
    private func slotNumbers() throws -> Set<Int> {
        let names: [String]
        do { names = try fm.contentsOfDirectory(atPath: bank.profile.storage.path) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { return [] }
        var slots = Set<Int>()
        let maxSlot = StageLayout.maxPage * StageLayout.perPage + StageLayout.perPage
        for name in names {
            let suffix = name.hasSuffix(ProfileStore.suffix) ? ProfileStore.suffix : ".json"
            guard name.hasSuffix(suffix) else { continue }
            let key = name.dropLast(suffix.count)
            if key == "quick" { slots.insert(SaveBank.quick); continue }
            guard key.hasPrefix("slot-") else { continue }
            guard let slot = Int(key.dropFirst(5)), (0...maxSlot).contains(slot),
                  key == "slot-\(slot)" else { throw ExportIssue.directory }
            slots.insert(slot)
        }
        return slots
    }

    private func unreadable(_ slot: Int) -> ExportIssue {
        let key = slot == SaveBank.quick ? "quick" : "slot-\(slot)"
        let store = ProfileStore(root: bank.profile.storage)
        let legacy = !fm.fileExists(atPath: store.url(key).path) && fm.fileExists(atPath: store.legacyURL(key).path)
        return .unreadable(slot, legacy: legacy)
    }

    // The writer never holds this lock over I/O. Once it claims the final
    // move, even a delayed cancellation must leave the actual outcome intact.
    final class ExportRequest: @unchecked Sendable {
        struct Cancelled: Error {}
        private enum Phase { case writing, cancelled, publishing }
        private let lock=NSLock()
        private var phase:Phase = .writing

        func cancel() -> Bool {
            lock.withLock {
                guard phase == .writing else { return false }
                phase = .cancelled
                return true
            }
        }

        fileprivate func check(publish:Bool=false) throws {
            try lock.withLock {
                if phase == .cancelled { throw Cancelled() }
                guard phase == .writing else { throw Issue.occupied }
                if publish { phase = .publishing }
            }
        }
    }

    /// The caller serializes with all writes to the active SaveBank.
    func export(request:ExportRequest?=nil) throws -> URL {
        try request?.check()
        try Self.recover(in: bank.profile)
        try docs.prepare()
        return try archive(to:docs.exports,includeLibrary:true,request:request)
    }

    /// The Settings export contains only the existing slot records and the
    /// minimal compatible header. Never read unrelated progress or page notes.
    /// The caller owns a fresh private directory until the file picker returns.
    func exportSlotsOnly(to directory: URL) throws -> URL {
        try Self.recover(in: bank.profile)
        let info=try directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true,
              try fm.contentsOfDirectory(atPath:directory.path).isEmpty else { throw Issue.invalid }
        return try archive(to:directory,includeLibrary:false)
    }

    private func archive(to directory: URL,includeLibrary: Bool,request:ExportRequest?=nil) throws -> URL {
        try request?.check()
        let expected = try slotNumbers()
        let slots = expected.sorted()
        let header: Header
        if includeLibrary {
            let library = try bank.transferLibrary()
            header = Header(format: 1, project: docs.project, count: slots.count,
                            visited: library.visited, variants: library.variants,
                            choices: library.choices.subtracting([GalleryLedger.fullAccess]), memos: library.memos)
        } else {
            guard !slots.isEmpty else { throw ExportIssue.empty }
            header = Header(format:1, project:docs.project, count:slots.count,
                            visited:[], variants:[], choices:[], memos:[:])
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let id = Foundation.UUID().uuidString
        let name = formatter.string(from: Date()) + " " + id.prefix(8) + ".vnsave"
        let target = directory.appendingPathComponent(name)
        let temp = fm.temporaryDirectory.appendingPathComponent(id + ".saving")
        guard fm.createFile(atPath: temp.path, contents: nil) else { throw Issue.incomplete }
        defer { if fm.fileExists(atPath: temp.path) { try? fm.removeItem(at: temp) } }
        let file = try FileHandle(forWritingTo: temp)
        let encoder = JSONEncoder()
        func write<T: Encodable>(_ item: T) throws {
            var line = try encoder.encode(item)
            guard line.count < Self.lineLimit else { throw ExportIssue.oversized }
            line.append(10)
            try file.write(contentsOf: line)
        }
        do {
            try write(header)
            var reader = try ReaderCore(index: index)
            for slot in slots {
                try request?.check()
                guard let item = bank.read(slot) else { throw unreadable(slot) }
                // A valid card summary can conceal an unreadable rollback
                // trail or stale anchors. Use the same checks as import.
                do { _ = try checked(item, reader: &reader) }
                catch { throw unreadable(slot) }
                try write(Entry(slot: slot, bookmark: item))
            }
            try request?.check()
            guard try slotNumbers() == expected else { throw ExportIssue.directory }
            try write(End(saved: slots.count))
            try file.close()
        } catch {
            try? file.close()
            throw error
        }
        try request?.check()
        try ProfileDocuments.access(target, writing: true) { url in
            guard !fm.fileExists(atPath: url.path) else { throw Issue.occupied }
            try request?.check(publish:true)
            try fm.moveItem(at: temp, to: url)
        }
        return target
    }

    private static func lines(_ url: URL, consume: (Data) throws -> Void) throws {
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        var pending = Data()
        while let block = try source.read(upToCount: 256 * 1024), !block.isEmpty {
            var start = block.startIndex
            for i in block.indices where block[i] == 10 {
                guard pending.count + i - start < lineLimit else { throw Issue.tooLarge }
                pending.append(block[start..<i])
                guard !pending.isEmpty else { throw Issue.invalid }
                try consume(pending)
                pending.removeAll(keepingCapacity: true)
                start = i + 1
            }
            pending.append(block[start...])
            guard pending.count < lineLimit else { throw Issue.tooLarge }
        }
        guard pending.isEmpty else { throw Issue.incomplete }
    }

    /// Re-resolve every anchor, including history and chapter restart. Never
    /// trust raw program counters supplied by a different release.
    func checked(_ save: Bookmark, reader: inout ReaderCore) throws -> Bookmark {
        guard save.trail.count <= ReaderCore.historyLimit, (save.priorStarts?.count ?? 0) <= save.trail.count,
              (0...1_000_000).contains(save.textPage ?? 0),
              save.timestamp.timeIntervalSince1970.isFinite,
              abs(save.timestamp.timeIntervalSince1970) < 100_000_000_000,
              save.title.utf8.count <= 4096, save.preview.utf8.count <= 262_144,
              (save.label?.count ?? 0) <= 64, (save.place?.utf8.count ?? 0) <= 4096,
              (save.comment?.count ?? 0) <= Bookmark.commentLimit
        else { throw Issue.invalid }
        func anchor(_ old: Cursor) throws -> Cursor {
            guard old.flags.count <= 4096, (old.choiceLabels?.count ?? 0) <= 256,
                  old.lineID.map({ index.positions[$0] != nil }) ?? true else { throw Issue.invalid }
            let step = Bookmark(cursor: old, trail: [], timestamp: save.timestamp, title: "", preview: "")
            try reader.restore(step)
            return reader.cursor
        }
        let head = try anchor(save.cursor)
        if let position=save.insertPosition {
            guard let id=head.lineID, head.atWait != true, !head.ended, head.choiceLabels==nil,
                  index.insertFrame(id,flags:head.flags,position:position) != nil else { throw Issue.invalid }
        }
        let trail = try save.trail.map(anchor)
        let origin = try save.sceneStart.map(anchor)
        let prior = try save.priorStarts?.mapValues(anchor)
        for (row, start) in prior ?? [:] {
            guard trail.indices.contains(row), start.recall == trail[row].recall,
                  index.scene(start.lineID)?.id == index.scene(trail[row].lineID)?.id
            else { throw Issue.invalid }
        }
        return Bookmark(cursor: head, trail: trail, timestamp: save.timestamp, title: save.title,
                        preview: save.preview, label: save.label, place: save.place, automatic: save.automatic,
                        checkpoint: save.checkpoint, textPage: save.textPage, sceneStart: origin,
                        priorStarts: prior, insertPosition: save.insertPosition, comment: save.comment, galleryVisit: save.galleryVisit)
    }

    /// Run on the profile's serial writer before opening the save directory.
    static func recover(in profile: MediaPaths) throws {
        try SaveImport(root: profile.storage).recover()
    }

    /// Private sync records and offline imports use the same platform SHA-256.
    static func checksum(_ bytes: Data) throws -> Data { try SaveImport.digest(bytes) }

    func restore(from url: URL) throws -> Int {
        var batch = SaveImport(root: bank.profile.storage)
        try batch.recover()
        do {
            try batch.begin()
            let count = try stageArchive(url, into: &batch)
            try batch.commit()
            return count
        } catch {
            // Recovery is idempotent even if this rollback is itself interrupted.
            try batch.recover()
            throw error
        }
    }

    /// Stage the entire import first. No active bookmark is replaced, including
    /// automatic and quick saves. Imported archives begin on a fresh page.
    private func stageArchive(_ url: URL, into batch: inout SaveImport) throws -> Int {
        // Include the latest atomic display events in both unions. The
        // original tail survives a failed import as well as an interrupted
        // one. Subsequent compaction can safely encounter the same IDs.
        let existing = try bank.transferLibrary()
        // An annotated page belongs to the user even after its last save is
        // deleted. Keep the imported page and its note together on a new page.
        let lastMemo = existing.memos.keys.max().flatMap { StageLayout.slot($0, 0) } ?? 0
        let last = max(lastMemo, bank.lastReadableSlot(in: try slotNumbers()))
        let pageSize = StageLayout.perPage
        let maxSlot = StageLayout.maxPage * pageSize + pageSize
        let appendPage = last == 0 ? 0 : (last - 1) / pageSize + 1
        guard appendPage <= StageLayout.maxPage else { throw Issue.occupied }
        let start = appendPage * pageSize
        var top = start
        var reader = try ReaderCore(index: index)
        var header: Header?
        var sources = Set<Int>()
        var special = [String]()
        var finished = false
        let decoder = JSONDecoder()
        func stage(_ bookmark: Bookmark, at slot: Int) throws {
            guard slot > 0, slot <= maxSlot else { throw Issue.invalid }
            try batch.stage(ImportedCard(bookmark), key: "slot-\(slot)")
            top = max(top, slot)
        }
        try ProfileDocuments.access(url, writing: false) { source in
            try Self.lines(source) { data in
                guard !finished else { throw Issue.invalid }
                guard let first = header else {
                    let item = try decoder.decode(Header.self, from: data)
                    guard item.format == 1 else { throw Issue.unsupported }
                    guard item.project == docs.project else { throw Issue.foreign }
                    guard item.count >= 0, item.count <= maxSlot - start,
                          item.memos.allSatisfy({ (0...StageLayout.maxPage-appendPage).contains($0.key)
                            && $0.value.count <= 140 }) else { throw Issue.invalid }
                    header = item
                    return
                }
                if sources.count == first.count {
                    guard try decoder.decode(End.self, from: data).saved == first.count else { throw Issue.incomplete }
                    finished = true
                    return
                }
                let entry = try decoder.decode(Entry.self, from: data)
                guard sources.insert(entry.slot).inserted else { throw Issue.duplicate }
                guard entry.slot >= SaveBank.quick, entry.slot <= maxSlot - start else { throw Issue.invalid }
                let item = try checked(entry.bookmark, reader: &reader)
                if entry.slot <= 0 {
                    let key = entry.slot == 0 ? "live" : "quick"
                    try ProfileStore.encode(item).write(to: batch.staging.url(key), options: .withoutOverwriting)
                    special.append(key)
                } else {
                    try stage(item, at: start + entry.slot)
                }
            }
        }
        guard let header, finished else { throw Issue.incomplete }
        for key in special {
            guard top < maxSlot else { throw Issue.occupied }
            guard let item = try batch.staging.read(Bookmark.self, from: key) else { throw Issue.incomplete }
            try stage(item, at: top + 1)
            try fm.removeItem(at: batch.staging.url(key))
        }

        var notes = existing.memos
        for (page, text) in header.memos {
            guard notes.updateValue(text, forKey: appendPage + page) == nil else { throw Issue.occupied }
        }
        try batch.stage(notes, key: "page-notes")
        try batch.stage(existing.visited.union(header.visited.filter { index.positions[$0] != nil }), key: "visited")
        try batch.stage(existing.variants.union(header.variants), key: "seen-variants")
        // Treat each input independently so a migration marker in one
        // history cannot suppress earned pages in the other.
        let localMarks = GalleryLedger.recover(index,read:existing.visited,history:existing.variants,
                                               saved:existing.choices)
        let importedMarks = GalleryLedger.recover(index,read:header.visited,history:header.variants,
                                                  saved:header.choices)
        // Keep this device's access mode when merging a progress archive.
        let earned=header.choices.subtracting([GalleryLedger.fullAccess])
        try batch.stage(existing.choices.union(earned).union(localMarks).union(importedMarks),
                        key: "selections")
        return sources.count
    }
}

/// A profile-local undo journal, serialized by the same writer as the save
/// bank. Only the four small metadata files can have predecessors. The
/// imported cards themselves are renamed, never copied or backed up.
private struct SaveImport {
    typealias Issue = ProfileDocuments.Issue
    private static let fields = ["page-notes", "visited", "seen-variants", "selections"]
    private let store: ProfileStore
    let staging: ProfileStore
    private let id = Foundation.UUID()
    private var baseline = [String: Original]()
    private var changes = [Change]()
    private var fm: FileManager { .default }

    private struct Stamp: Codable, Equatable {
        let volume: UInt64
        let file: UInt64
        let digest: Data
    }

    private struct Original: Codable, Equatable {
        let current: Stamp?
        let legacy: Stamp?
    }

    private struct Change: Codable {
        let key: String
        let incoming: Stamp
        let original: Original?
    }

    private struct Plan: Codable {
        let id: Foundation.UUID
        let project: String
        let changes: [Change]
    }

    init(root: URL) {
        store = ProfileStore(root: root)
        staging = ProfileStore(root: root.appendingPathComponent(".save-import-v1", isDirectory: true))
    }

    private func attributes(_ url: URL) throws -> [FileAttributeKey: Any]? {
        do { return try fm.attributesOfItem(atPath: url.path) }
        catch let e as CocoaError where e.code == .fileNoSuchFile || e.code == .fileReadNoSuchFile { return nil }
    }

    /// Validate the private profile and the transaction directory themselves,
    /// not just their contents. A missing directory is normal on first launch.
    private func hasStaging() throws -> Bool {
        let saves = store.root.deletingLastPathComponent()
        for directory in [saves.deletingLastPathComponent(), saves, store.root, staging.root] {
            guard let attrs = try attributes(directory) else { return false }
            guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw Issue.invalid }
        }
        return true
    }

    private func regular(_ url: URL) throws -> Bool {
        guard let attrs = try attributes(url) else { return false }
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw Issue.invalid }
        return true
    }

    /// A replacement with identical bytes is still a different file. An edit
    /// in place can retain both its inode and its size.
    private func stamp(_ url: URL, bytes: Data? = nil) throws -> Stamp? {
        guard let attrs = try attributes(url) else { return nil }
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let volume = attrs[.systemNumber] as? NSNumber,
              let file = attrs[.systemFileNumber] as? NSNumber else { throw Issue.invalid }
        let data = try bytes ?? Data(contentsOf: url, options: .mappedIfSafe)
        return Stamp(volume: volume.uint64Value, file: file.uint64Value, digest: try Self.digest(data))
    }

    fileprivate static func digest(_ data: Data) throws -> Data {
        #if canImport(CryptoKit) || canImport(Crypto)
        return Data(SHA256.hash(data: data))
        #elseif os(Windows)
        // The desktop verification target uses the system's CNG provider.
        var provider: BCRYPT_ALG_HANDLE?
        let status = Array("SHA256".utf16 + [0]).withUnsafeBufferPointer { name in
            BCryptOpenAlgorithmProvider(&provider, name.baseAddress, nil, 0)
        }
        guard status == 0, let provider else { throw Issue.unsupported }
        defer { BCryptCloseAlgorithmProvider(provider, 0) }
        guard let size = UInt32(exactly: data.count) else { throw Issue.tooLarge }
        var source = data, result = Data(count: 32)
        let hashed = source.withUnsafeMutableBytes { input in
            result.withUnsafeMutableBytes { output in
                BCryptHash(provider, nil, 0, input.bindMemory(to: UInt8.self).baseAddress,
                           size, output.bindMemory(to: UInt8.self).baseAddress, UInt32(output.count))
            }
        }
        guard hashed == 0 else { throw Issue.invalid }
        return result
        #else
        throw Issue.unsupported
        #endif
    }

    private func original(_ key: String) throws -> Original {
        try Original(current: stamp(store.url(key)), legacy: stamp(store.legacyURL(key)))
    }

    private static func isCard(_ key: String) -> Bool {
        guard key.hasPrefix("slot-"), let slot = Int(key.dropFirst(5)), slot > 0,
              (slot - 1) / StageLayout.perPage <= StageLayout.maxPage else { return false }
        return key == "slot-\(slot)"
    }

    mutating func begin() throws {
        guard try !hasStaging() else { throw Issue.occupied }
        try fm.createDirectory(at: store.root, withIntermediateDirectories: true)
        try fm.createDirectory(at: staging.root, withIntermediateDirectories: false)
        guard try hasStaging() else { throw Issue.invalid }
        try ProfileStore.encode(id).write(to: staging.url("owner"), options: .withoutOverwriting)
        // Freeze identities before transferLibrary() validates and reads the
        // metadata. Commit compares them again before replacing each file.
        for key in Self.fields {
            baseline[key] = try original(key)
        }
    }

    mutating func stage<T: Encodable>(_ value: T, key: String) throws {
        guard baseline[key] != nil || Self.isCard(key) else { throw Issue.invalid }
        let path = staging.url(key)
        let data = try ProfileStore.encode(value)
        try data.write(to: path, options: .withoutOverwriting)
        guard let incoming = try stamp(path, bytes: data) else { throw Issue.incomplete }
        changes.append(Change(key: key, incoming: incoming, original: baseline[key]))
    }

    func commit() throws {
        let plan = Plan(id: id, project: store.root.lastPathComponent, changes: changes)
        let draft = staging.url("draft"), undo = staging.url("undo")
        let contents = try ProfileStore.encode(plan)
        try contents.write(to: draft, options: .withoutOverwriting)
        try ProfileStore.encode(Self.digest(contents)).write(to: staging.url("seal"), options: .withoutOverwriting)
        // No active files have moved until the whole undo record is visible.
        try fm.moveItem(at: draft, to: undo)
        for change in changes {
            let key = change.key
            let target = store.url(key)
            guard try stamp(staging.url(key)) == change.incoming else { throw Issue.invalid }
            if let first = change.original {
                guard try original(key) == first else { throw Issue.occupied }
                if first.current != nil {
                    try fm.moveItem(at: target, to: staging.url("prior-" + key))
                }
            } else {
                guard try attributes(target) == nil, try attributes(store.legacyURL(key)) == nil else {
                    throw Issue.occupied
                }
            }
            try fm.moveItem(at: staging.url(key), to: target)
        }
        // All files are now visible. A process death after this rename may
        // leave cleanup to the next launch, but cannot undo a valid import.
        try fm.moveItem(at: undo, to: staging.url("done"))
        try? finish(plan)
    }

    private func load(_ file: URL, owner: Foundation.UUID) throws -> Plan {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.starts(with: "bplist00".utf8), try regular(staging.url("seal")),
              let seal = try staging.read(Data.self, from: "seal"), try Self.digest(data) == seal else {
            throw Issue.invalid
        }
        let plan = try ProfileStore.decode(Plan.self, from: data)
        guard plan.id == owner, plan.project == store.root.lastPathComponent,
              plan.changes.suffix(Self.fields.count).map(\.key) == Self.fields else { throw Issue.invalid }
        var seen = Set<String>()
        for item in plan.changes {
            guard seen.insert(item.key).inserted, item.incoming.digest.count == 32,
                  item.original == nil ? Self.isCard(item.key) : Self.fields.contains(item.key) else {
                throw Issue.invalid
            }
        }
        return plan
    }

    func recover() throws {
        guard try hasStaging() else { return }
        let files = try fm.contentsOfDirectory(atPath: staging.root.path)
        // The process can be killed during creation of the ownership record
        // itself. With no other entry, the active library cannot have changed.
        let ownerURL = staging.url("owner")
        if files.isEmpty || files == [ownerURL.lastPathComponent] {
            if try regular(ownerURL) { try fm.removeItem(at: ownerURL) }
            try fm.removeItem(at: staging.root)
            return
        }
        guard try regular(ownerURL),
              let owner = try staging.read(Foundation.UUID.self, from: "owner") else { throw Issue.invalid }
        let undo = staging.url("undo"), done = staging.url("done")
        if try regular(done) {
            guard try !regular(undo) else { throw Issue.invalid }
            try finish(load(done, owner: owner))
            return
        }
        if try regular(undo) {
            let plan = try load(undo, owner: owner)
            for item in plan.changes.reversed() {
                let live = store.url(item.key), staged = staging.url(item.key)
                // If the source remains, the move did not occur. Never delete
                // an unrelated save that has since claimed the same number.
                if try !regular(staged), try stamp(live) == item.incoming {
                    try fm.moveItem(at: live, to: staged)
                }
                guard let original = item.original?.current else { continue }
                let prior = staging.url("prior-" + item.key)
                if let existing = try stamp(prior) {
                    if existing == original, try attributes(live) == nil {
                        try fm.moveItem(at: prior, to: live)
                    } else {
                        // Keep both an external edit and the pre-import bytes.
                        let saved = store.url("recovery-\(owner.uuidString)-\(item.key)")
                        try fm.moveItem(at: prior, to: saved)
                    }
                }
            }
            try fm.removeItem(at: undo)
        }
        try clearStaging()
    }

    private func finish(_ plan: Plan) throws {
        for item in plan.changes.suffix(Self.fields.count) {
            let key = item.key
            let stillCurrent = try stamp(store.url(key)) == item.incoming
            if let previous = item.original?.current {
                let backup = staging.url("prior-" + key)
                if let existing = try stamp(backup) {
                    if stillCurrent && existing == previous { try fm.removeItem(at: backup) }
                    else { try fm.moveItem(at: backup, to: store.url("recovery-\(plan.id.uuidString)-\(key)")) }
                }
            }
            if stillCurrent, let legacy = item.original?.legacy, try stamp(store.legacyURL(key)) == legacy {
                if key == "page-notes" { store.discardLegacy([Int: String].self, key: key) }
                else { store.discardLegacy(Set<String>.self, key: key) }
            }
        }
        try fm.removeItem(at: staging.url("done"))
        try clearStaging()
    }

    private func clearStaging() throws {
        // Even a damaged transaction cannot nominate arbitrary files for deletion.
        for name in try fm.contentsOfDirectory(atPath: staging.root.path) {
            let key = String(name.dropLast(ProfileStore.suffix.count))
            guard name == key + ProfileStore.suffix,
                  Self.fields.contains(key) || Self.isCard(key) || ["owner", "draft", "seal", "live", "quick"].contains(key),
                  try regular(staging.url(key)) else { throw Issue.invalid }
            if key != "owner" { try fm.removeItem(at: staging.url(key)) }
        }
        try fm.removeItem(at: staging.url("owner"))
        guard try fm.contentsOfDirectory(atPath: staging.root.path).isEmpty else { throw Issue.invalid }
        try fm.removeItem(at: staging.root)
    }
}

