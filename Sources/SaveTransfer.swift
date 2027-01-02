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
                        priorStarts: prior, insertPosition: save.insertPosition, comment: save.comment, galleryVisit: save.galleryVisit,
                        quickOrder: save.quickOrder)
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


// MARK: - Offline resource modules (generated v1)
// 031781082bb1e0e05a624b659f151dd8db729ef1e6f7c91b1b3cd02378be9b9c
#if os(iOS)

// MARK: - AssetFiles
import Foundation
import Darwin

/// Private, backup-excluded storage. No player-provided document or import
/// location can be used as a staging tree or as a cleanup target.
struct AssetFiles {
    private let fm = FileManager.default
    let root: URL
    let current: URL
    let previous: URL
    let seed: URL
    let update: URL
    let trash: URL

    init(support: URL) throws {
        try AssetClone.makeDirectory(support)
        root = support.appendingPathComponent("FairiesAssetsV1", isDirectory: true)
        try AssetClone.makeDirectory(root, excludeFromBackup: true)
        current = root.appendingPathComponent("current", isDirectory: true)
        previous = root.appendingPathComponent("previous", isDirectory: true)
        seed = root.appendingPathComponent("seed", isDirectory: true)
        update = current.appendingPathComponent("update", isDirectory: true)
        trash = root.appendingPathComponent("retired", isDirectory: true)
    }

    func content(_ folder: URL) -> URL { folder.appendingPathComponent("Content", isDirectory: true) }
    func ready(_ folder: URL) -> URL { folder.appendingPathComponent("Ready.plist") }
    func index(_ folder: URL, _ hash: String) -> URL { folder.appendingPathComponent(hash + ".tsv") }

    /// Only absent paths are optional. Protected data, broken links, and I/O
    /// failures must never be mistaken for "no previous installation".
    static func status(_ url: URL, directory: Bool = false) throws -> Int64? {
        var s = stat()
        if Darwin.lstat(url.path, &s) != 0 {
            let e = errno
            if e == ENOENT { return nil }
            throw AssetFault.io(e)
        }
        let expected = mode_t(directory ? S_IFDIR : S_IFREG)
        guard s.st_mode & mode_t(S_IFMT) == expected, s.st_size >= 0 else { throw AssetFault.invalid }
        return Int64(s.st_size)
    }

    static func directory(_ url: URL) throws -> Bool {
        try status(url, directory: true) != nil
    }

    static func read(_ url: URL, limit: Int = AssetFormat.maxPlan) throws -> Data {
        guard let length = try status(url), length > 0, length <= Int64(limit) else { throw AssetFault.damaged }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard bytes.count == length else { throw AssetFault.damaged }
        return bytes
    }

    static func load<T: Decodable>(_ type: T.Type, _ file: URL) throws -> T {
        let data = try read(file)
        do { return try PropertyListDecoder().decode(type, from: data) }
        catch { throw AssetFault.damaged }
    }

    static func save<T: Encodable>(_ value: T, _ file: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(value).write(to: file, options: .atomic)
    }

    func seal(in folder: URL) throws -> AssetSeal? {
        guard try Self.directory(folder), try Self.status(ready(folder)) != nil else { return nil }
        let value = try Self.load(AssetSeal.self, ready(folder))
        guard value.valid, try Self.directory(content(folder)),
              try Self.status(index(folder, value.target)) == Int64(value.indexLength)
        else { throw AssetFault.damaged }
        return value
    }

    func catalog(_ seal: AssetSeal) throws -> AssetIndex {
        try catalog(seal, in: current)
    }

    private func catalog(_ seal: AssetSeal, in folder: URL) throws -> AssetIndex {
        guard seal.valid else { throw AssetFault.damaged }
        let data = try Self.read(index(folder, seal.target), limit: AssetFormat.maxIndex)
        let verified = try AssetIndex(data: data)
        guard AssetSeal(product: seal.product, install: seal.install, index: verified) == seal
        else { throw AssetFault.damaged }
        return verified
    }

    /// Remove only fixed private transaction roots. Rename first so an
    /// interruption while reclaiming directories cannot revive a transaction.
    func discard(_ directory: URL) throws {
        guard directory == previous || directory == seed || directory == update else { throw AssetFault.invalid }
        guard try Self.directory(directory) else { return }
        try collect()
        try move(directory, trash, directory: true)
        try collect()
    }

    /// Reject an otherwise valid store belonging to a different work. A
    /// damaged/unsealed private copy may still be repaired by the full app.
    func verifyProduct(_ product: String) throws {
        guard AssetFormat.products.contains(product) else { throw AssetFault.invalid }
        for folder in [current, previous, seed] {
            guard try Self.directory(folder) else { continue }
            let url = ready(folder)
            guard try Self.status(url) != nil else { continue }
            let value: AssetSeal
            do { value = try Self.load(AssetSeal.self, url) }
            catch AssetFault.damaged { continue }
            if value.valid && value.product != product { throw AssetFault.incompatible }
        }
    }

    /// Count metadata only. The second pass unlinks one entry at a time,
    /// then reclaims empty directories. A descriptor is held per level,
    /// never a list of all paths or a copy of any resource.
    private static func visitForRemoval(_ parent: Int32, _ name: String, device: dev_t,
                                        depth: Int = 0, deleting: Bool,
                                        file: (Int64) throws -> Void) throws {
        try Task.checkCancellation()
        guard depth < 96 else { throw AssetFault.invalid }
        let fd = Darwin.openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw AssetFault.io(errno) }
        guard let stream = fdopendir(fd) else {
            let code = errno
            Darwin.close(fd)
            throw AssetFault.io(code)
        }
        defer { closedir(stream) }
        var folder = stat()
        guard fstat(fd, &folder) == 0 else { throw AssetFault.io(errno) }
        guard folder.st_dev == device else { throw AssetFault.invalid }
        var removed = false
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let item = readdir(stream) else {
                guard errno == 0 else { throw AssetFault.io(errno) }
                guard deleting else { return }
                var check = stat()
                guard fstatat(parent, name, &check, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw AssetFault.io(errno)
                }
                guard check.st_dev == device, check.st_ino == folder.st_ino else { throw AssetFault.invalid }
                if unlinkat(parent, name, AT_REMOVEDIR) == 0 { return }
                // A directory cursor may skip siblings when entries disappear.
                // Only rewind if this pass actually removed something.
                guard errno == ENOTEMPTY, removed else { throw AssetFault.io(errno) }
                rewinddir(stream)
                removed = false
                continue
            }
            let count = Int(item.pointee.d_namlen)
            guard count > 0, count <= 255 else { throw AssetFault.invalid }
            let child = withUnsafePointer(to: &item.pointee.d_name) {
                String(validatingUTF8: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            guard let child, child.utf8.count == count else { throw AssetFault.invalid }
            if child == "." || child == ".." { continue }
            var entry = stat()
            guard fstatat(fd, child, &entry, AT_SYMLINK_NOFOLLOW) == 0 else { throw AssetFault.io(errno) }
            guard entry.st_dev == device else { throw AssetFault.invalid }
            switch entry.st_mode & mode_t(S_IFMT) {
            case mode_t(S_IFDIR):
                try visitForRemoval(fd, child, device: device, depth: depth + 1, deleting: deleting, file: file)
            case mode_t(S_IFREG):
                guard entry.st_size >= 0 else { throw AssetFault.invalid }
                if deleting, unlinkat(fd, child, 0) != 0 { throw AssetFault.io(errno) }
                try file(Int64(entry.st_size))
            default:
                throw AssetFault.invalid
            }
            removed = deleting
        }
    }

    /// Only full installations may retire a baseline. Never treat a progress
    /// snapshot as a deletion list. Recount the remaining files after a kill,
    /// including any directory already renamed by an older version.
    func clearPrepared(_ saved: AssetDirective, meter: AssetMeter) throws {
        guard !AssetDepot.incremental, saved.action == .removing else { throw AssetFault.incompatible }
        let path = try AssetClone.localPath(root)
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw AssetFault.io(errno) }
        defer { Darwin.close(fd) }
        var store = stat()
        guard fstat(fd, &store) == 0 else { throw AssetFault.io(errno) }
        let targets = try [trash, seed, previous, current].filter { try Self.directory($0) }
        var remaining = 0, remainingBytes: Int64 = 0
        meter.mark(.checking, 0, 0, 0, 0, 0)
        for target in targets {
            try Self.visitForRemoval(fd, target.lastPathComponent, device: store.st_dev, deleting: false) { n in
                guard n <= Int64.max - remainingBytes else { throw AssetFault.invalid }
                remaining += 1
                remainingBytes += n
                meter.mark(.checking, remaining, 0, remainingBytes, 0, 0)
            }
        }
        try Task.checkCancellation()
        let resume = saved.count >= remaining && saved.total >= remainingBytes
        let count = resume ? saved.count : remaining
        let bytes = resume ? saved.total : remainingBytes
        // The totals alone suffice for recovery. No per-file journal writes,
        // and a full volume must not prevent the user from reclaiming space.
        if !resume {
            try? AssetDirective.write(AssetDirective(.removing, count: count, total: bytes), in: self)
        }
        func report() {
            let done = count - remaining
            meter.mark(.removing, done, count, bytes - remainingBytes, bytes,
                       Double(done) / Double(max(1, count)))
        }
        report()
        for target in targets {
            try Task.checkCancellation()
            if target != trash { try move(target, trash, directory: true) }
            try Self.visitForRemoval(fd, trash.lastPathComponent, device: store.st_dev, deleting: true) { n in
                guard remaining > 0, remainingBytes >= n else { throw AssetFault.damaged }
                remaining -= 1
                remainingBytes -= n
                report()
            }
        }
        guard remaining == 0, remainingBytes == 0 else { throw AssetFault.damaged }
    }

    func collect() throws {
        if try Self.directory(trash) { try fm.removeItem(at: trash) }
    }

    func move(_ source: URL, _ destination: URL, directory: Bool = false) throws {
        guard source.path.hasPrefix(root.path + "/"), destination.path.hasPrefix(root.path + "/"),
              try Self.status(source, directory: directory) != nil,
              try Self.status(destination, directory: directory) == nil else { throw AssetFault.damaged }
        // Every move is within the same app data container, with a single
        // writer. Never let a higher-level copy fallback move gigabytes.
        guard Darwin.rename(source.path, destination.path) == 0 else { throw AssetFault.io(errno) }
    }

    /// Validate or create parents one component at a time. All operations here
    /// use entries already checked against a canonical AssetIndex.
    func directoryChain(_ base: URL, path: String, create: Bool) throws -> Bool {
        guard try Self.directory(base) else { return false }
        var directory = base
        for part in path.split(separator: "/").dropLast() {
            directory.appendPathComponent(String(part), isDirectory: true)
            if try !Self.directory(directory) {
                guard create else { return false }
                try AssetClone.makeDirectory(directory)
            }
        }
        return true
    }

    func contains(_ entry: AssetEntry, in folder: URL) throws -> Bool {
        guard try directoryChain(folder, path: entry.path, create: false),
              let length = try Self.status(folder.appendingPathComponent(entry.path)) else { return false }
        guard length == entry.bytes else { throw AssetFault.damaged }
        return true
    }

    func transfer(_ entry: AssetEntry, from: URL, to: URL) throws {
        guard try contains(entry, in: from),
              try directoryChain(to, path: entry.path, create: true) else { throw AssetFault.damaged }
        try move(from.appendingPathComponent(entry.path), to.appendingPathComponent(entry.path))
    }

    func prune(_ entries: [AssetEntry]) {
        // Always remove children before their common parent. A parent visited
        // while its second child still exists would otherwise survive forever.
        let base = content(current)
        var directories = Set<String>()
        for entry in entries {
            var parent = entry.path[...]
            while let slash = parent.lastIndex(of: "/") {
                parent = parent[..<slash]
                if !directories.insert(String(parent)).inserted { break }
            }
        }
        for name in directories.sorted(by: >) {
            // rmdir is intentionally nonrecursive. Never touch a live file.
            _ = Darwin.rmdir(base.appendingPathComponent(name, isDirectory: true).path)
        }
    }

    /// A new delta can arrive between sealing a full seed and publishing it.
    /// Only a complete, catalogued copy can become the next baseline. An
    /// unfinished seed belongs to a full bundle that no longer exists.
    func recoverSeed(for plan: AssetPlan, product: String) throws {
        guard try Self.directory(seed) else { return }
        if let completed = try seal(in: seed), completed.product == product,
           plan.target == completed.target || plan.bases.contains(completed.target) {
            _ = try catalog(completed, in: seed)
            try Task.checkCancellation()
            try commitFull()
        } else {
            try discard(seed)
        }
    }

    /// May run only after journal resolution. A crash can leave a new index
    /// before intent publication, or an old index just after its journal moved
    /// to retired. Walk only the control directory, never the Content tree.
    func collectMetadata(keeping live: AssetSeal) throws {
        guard try seal(in: current) == live,
              try Self.status(update.appendingPathComponent("Intent.plist")) == nil
        else { throw AssetFault.damaged }
        for name in try fm.contentsOfDirectory(atPath: current.path) {
            try Task.checkCancellation()
            if name == "Cursor.plist" {
                // Only the cursor from the published full seed, never the
                // checkpoint in an unfinished update or an in-progress seed.
                let cursor = current.appendingPathComponent(name)
                if try Self.status(cursor) != nil { try fm.removeItem(at: cursor) }
            } else if name.hasSuffix(".tsv") {
                let hash = String(name.dropLast(4))
                if hash != live.target && AssetFormat.isDigest(hash) {
                    try removeIndex(hash)
                }
            }
        }
    }

    func removeIndex(_ hash: String) throws {
        guard AssetFormat.isDigest(hash) else { throw AssetFault.invalid }
        let file = index(current, hash)
        if try Self.status(file) != nil { try fm.removeItem(at: file) }
    }

    func restoreFullIfNeeded() throws {
        try collect()
        guard try Self.directory(previous) else { return }
        if try !Self.directory(current) {
            try move(previous, current, directory: true)
        } else {
            guard try seal(in: current) != nil else { throw AssetFault.damaged }
            try discard(previous)
        }
    }

    func commitFull() throws {
        guard try seal(in: seed) != nil, try !Self.directory(previous) else { throw AssetFault.damaged }
        let replacing = try Self.directory(current)
        if replacing { try move(current, previous, directory: true) }
        do {
            try move(seed, current, directory: true)
        } catch {
            if replacing { try? move(previous, current, directory: true) }
            throw error
        }
        if replacing { try discard(previous) }
    }
}

// MARK: - AssetClone
import Foundation
import Darwin

/// A single writer owns the unpublished staging tree and rolls it back on any error.
/// Only the bundle's Content or an immutable private snapshot can supply file data.
struct AssetClone {
    private final class Directory {
        let fd: Int32
        let identity: stat

        init(_ descriptor: Int32, writable: Bool) throws {
            guard descriptor >= 0 else { throw AssetClone.failure(errno) }
            var info = stat()
            guard Darwin.fstat(descriptor, &info) == 0 else {
                let error = errno
                _ = Darwin.close(descriptor)
                throw AssetClone.failure(error)
            }
            guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
                  !writable || (info.st_uid == Darwin.geteuid() && info.st_mode & 0o700 == 0o700) else {
                _ = Darwin.close(descriptor)
                throw AssetFault.io(EACCES)
            }
            fd = descriptor
            identity = info
        }

        deinit { _ = Darwin.close(fd) }

        static func root(_ path: String, writable: Bool) throws -> Directory {
            let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY
            return try Directory(Darwin.open(path, flags), writable: writable)
        }

        /// name is exactly one component. Never traverse a link or inherit a directory mode from .app.
        func child(_ name: String, create: Bool) throws -> Directory {
            defer { withExtendedLifetime(self) {} }
            if create && Darwin.mkdirat(fd, name, 0o700) != 0 {
                let code = errno
                guard code == EEXIST else { throw AssetClone.failure(code) }
            }
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            let child = try Directory(Darwin.openat(fd, name, flags), writable: create)
            guard child.identity.st_dev == identity.st_dev else { throw AssetFault.invalid }
            return child
        }
    }

    private struct Pair {
        let source: Directory
        let destination: Directory
    }

    private let roots: Pair
    // Index order is by path. A single cached parent pair covers an entire run of siblings.
    private var cached: (name: String, pair: Pair)?

    private static func failure(_ code: Int32, cloning: Bool = false) -> AssetFault {
        if code == ENOSPC || code == EDQUOT { return .noSpace }
        if code == ELOOP || code == ENOTDIR { return .invalid }
        if cloning && canUseOtherMethod(code) { return .cloneUnavailable(code) }
        return .io(code)
    }

    private static func canUseOtherMethod(_ code: Int32) -> Bool {
        code == ENOTSUP || code == EOPNOTSUPP || code == EXDEV || code == ENOSYS ||
        code == EACCES || code == EPERM || code == EINVAL
    }

    fileprivate static func localPath(_ url: URL) throws -> String {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil else {
            throw AssetFault.invalid
        }
        var path = url.path
        // The system may supply /var or /private/var. Never resolve arbitrary input symlinks.
        if path.hasPrefix("/var/") { path = "/private" + path }
        if path.hasSuffix("/") { path.removeLast() }
        guard path.hasPrefix("/"), !path.utf8.contains(0),
              !path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw AssetFault.invalid
        }
        return path
    }

    private static func supportDirectory() throws -> String {
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw AssetFault.invalid
        }
        return try localPath(root)
    }

    private static func inStore(_ path: String, support: String) -> Bool {
        let store = support + "/FairiesAssetsV1"
        return path == store || path.hasPrefix(store + "/")
    }

    static func makeDirectory(_ url: URL, excludeFromBackup: Bool = false) throws {
        let path = try localPath(url)
        let support = try supportDirectory()
        guard inStore(path, support: support) || (path == support && !excludeFromBackup),
              let slash = path.lastIndex(of: "/") else { throw AssetFault.invalid }
        let parent = try Directory.root(String(path[..<slash]), writable: true)
        let name = String(path[path.index(after: slash)...])
        let folder = try parent.child(name, create: true)
        guard excludeFromBackup else { return }

        // Limit the backup flag to the private resource tree. Never mark all Application Support.
        try withExtendedLifetime(folder) {
            var target = URL(fileURLWithPath: path, isDirectory: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            do {
                try target.setResourceValues(values)
                let fresh = URL(fileURLWithPath: path, isDirectory: true)
                guard try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
                else { throw AssetFault.io(EIO) }
            } catch {
                throw AssetFault.io(EIO)
            }
            let current = try Directory.root(path, writable: true)
            guard current.identity.st_dev == folder.identity.st_dev,
                  current.identity.st_ino == folder.identity.st_ino else { throw AssetFault.invalid }
        }
    }

    init(from source: URL, to destination: URL) throws {
        let support = try Self.supportDirectory()
        let src = try Self.localPath(source), dst = try Self.localPath(destination)
        let bundleContent = try Self.localPath(Bundle.main.bundleURL) + "/Content"
        guard src == bundleContent || Self.inStore(src, support: support),
              Self.inStore(dst, support: support) else { throw AssetFault.invalid }
        let a = src.lowercased() + "/", b = dst.lowercased() + "/"
        guard !a.hasPrefix(b), !b.hasPrefix(a) else { throw AssetFault.invalid }
        roots = try Pair(source: Directory.root(src, writable: false),
                         destination: Directory.root(dst, writable: true))
    }

    private mutating func parents(_ prefix: Substring) throws -> Pair {
        if prefix.isEmpty { return roots }
        if let cached, cached.name == prefix { return cached.pair }
        var pair = roots
        for component in prefix.split(separator: "/") {
            let name = String(component)
            pair = try Pair(source: pair.source.child(name, create: false),
                            destination: pair.destination.child(name, create: true))
        }
        cached = (String(prefix), pair)
        return pair
    }

    mutating func share(_ path: String, bytes: Int64) throws {
        try AssetIndex.validate(path)
        guard bytes >= 0, bytes <= 16 * 1024 * 1024 * 1024 else { throw AssetFault.invalid }
        let slash = path.utf8.lastIndex(of: 47)
        let pair = try parents(path[..<(slash ?? path.startIndex)])
        let file = String(path[(slash.map { path.index(after: $0) } ?? path.startIndex)...])
        defer { withExtendedLifetime(pair) {} }
        try file.withCString { leaf in
            // Pin the actual source inode. A failed metadata lookup or open
            // is an I/O error, never permission to copy an unverified path.
            let input = Darwin.openat(pair.source.fd, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard input >= 0 else { throw Self.failure(errno) }
            defer { _ = Darwin.close(input) }
            var src = stat()
            guard Darwin.fstat(input, &src) == 0 else { throw Self.failure(errno) }
            guard src.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), src.st_size == bytes else {
                throw AssetFault.damaged
            }
            guard src.st_dev == pair.destination.identity.st_dev else {
                throw AssetFault.cloneUnavailable(EXDEV)
            }
            // Both operations require a real copy-on-write clone and fail
            // on an existing destination. Never use a hard link to the app.
            // An App Store or locally signed installation can be owned by a
            // different account. Ask APFS for an app-owned inode up front.
            let own = UInt32(CLONE_NOOWNERCOPY)
            if Darwin.fclonefileat(input, pair.destination.fd, leaf, own) != 0 {
                let first = errno
                guard Self.canUseOtherMethod(first) else { throw Self.failure(first) }
                if Darwin.fclonefileat(input, pair.destination.fd, leaf, 0) != 0 {
                    let second = errno
                    guard Self.canUseOtherMethod(second) else { throw Self.failure(second) }
                    let options = UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)
                    guard Darwin.clonefileat(pair.source.fd, leaf, pair.destination.fd, leaf, options) == 0 else {
                        throw Self.failure(errno, cloning: true)
                    }
                }
            }
            let fd = Darwin.openat(pair.destination.fd, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw Self.failure(errno) }
            defer { _ = Darwin.close(fd) }
            var dst = stat()
            guard Darwin.fstat(fd, &dst) == 0 else { throw Self.failure(errno) }
            guard dst.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), dst.st_size == bytes,
                  dst.st_dev == src.st_dev, dst.st_ino != src.st_ino, dst.st_nlink == 1 else {
                throw AssetFault.damaged
            }
        }
    }
}
#endif
// End of offline resource modules.
