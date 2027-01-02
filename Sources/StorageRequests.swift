import Foundation

/// Storage categories are local to a single review. Never consume old
/// Settings.bundle flags, including ones left set across an app update.
enum StorageRequest: Hashable, Sendable {
    case caches, models, packages, saves

    /// Never convert an old Settings switch into a pending destructive action.
    /// Discard the four obsolete booleans on upgrade, even when switching back
    /// to a release that still reads these defaults.
    static func retireLegacyRequests(in defaults:UserDefaults = .standard) {
        for key in ["ReaderRequestClearCaches", "ReaderRequestClearModels",
                    "ReaderRequestClearPackages", "ReaderRequestExportSaves"]
        where defaults.object(forKey:key) != nil {
            defaults.removeObject(forKey:key)
        }
    }
}

/// App Intents navigate to the same UI as the in-game buttons. Keep a single
/// cold-start destination in memory, never a persisted approval or selection.
enum ReaderStorageDestination: Equatable, Sendable {
    case manage, cache, export, files(ReaderFolder)
    case importModel(URL, page:UUID, sheet:UInt64)

    var categories: Set<StorageRequest> {
        switch self {
        case .manage: return [.caches, .models, .packages]
        case .cache: return [.caches]
        case .export: return [.saves]
        case .files, .importModel: return []
        }
    }

    static let requested = Notification.Name("ReaderStorageDestination")
    @MainActor private(set) static var pending: Self?

    @MainActor func open() {
        Self.pending = self
        NotificationCenter.default.post(name: Self.requested, object: nil)
    }

    @MainActor static func consume() { pending = nil }
}

/// Public exchange directories only. Live save journals, compiled models
/// and the cache are private, never mirrored into Documents for browsing.
enum ReaderFolder: String, Sendable {
    case models = "ffmodel", scripts = "ffpack", saves = "vnsave"

    func accepts(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && url.pathExtension.lowercased() == rawValue
    }

    func directory(in inventory: StorageInventory, createMissing: Bool = true) throws -> URL {
        let fm = FileManager.default
        let project = inventory.project
        guard Story.validID(project), project != ".", project != "..",
              inventory.paths.documents.isFileURL else { throw StorageInventory.Issue.unsafe }
        let pieces: [String]
        switch self {
        case .models: pieces = ["Models"]
        case .scripts: pieces = ["Content"]
        case .saves: pieces = ["游戏数据", project, "存档"]
        }
        // Only create a missing direct child of an already trusted directory.
        // A link in Documents must never authorize navigating to Library.
        var folder = inventory.paths.documents.standardizedFileURL
        guard try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw StorageInventory.Issue.unsafe }
        var expected = folder.resolvingSymlinksInPath()
        for piece in pieces {
            let target = folder.appendingPathComponent(piece, isDirectory: true)
            guard target.standardizedFileURL.deletingLastPathComponent().path == folder.path,
                  (try? fm.destinationOfSymbolicLink(atPath: target.path)) == nil
            else { throw StorageInventory.Issue.unsafe }
            if !fm.fileExists(atPath: target.path) {
                guard createMissing else { throw StorageInventory.Issue.changed }
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
            }
            let attrs = try fm.attributesOfItem(atPath: target.path)
            expected = expected.appendingPathComponent(piece, isDirectory:true)
            guard attrs[.type] as? FileAttributeType == .typeDirectory,
                  target.resolvingSymlinksInPath().path == expected.path
            else { throw StorageInventory.Issue.unsafe }
            folder = target
        }
        return folder
    }
}

/// Keep this handle alive until the system picker has dismissed. The only
/// disposable file is a newly written, private copy under a random directory.
final class StorageExportCopy: Identifiable, Sendable {
    let id: UUID
    let url: URL
    init(_ transfer: SaveTransfer) throws {
        let token=UUID()
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("SaveExport-"+token.uuidString,
                                                                            isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        do {
            url=try transfer.exportSlotsOnly(to:root)
            id=token
        } catch {
            if (try? FileManager.default.contentsOfDirectory(atPath:root.path).isEmpty)==true {
                try? FileManager.default.removeItem(at:root)
            }
            throw error
        }
    }
    deinit {
        let fm=FileManager.default
        let root=url.deletingLastPathComponent()
        guard root.lastPathComponent=="SaveExport-"+id.uuidString,
              (try? fm.destinationOfSymbolicLink(atPath:root.path))==nil else { return }
        try? fm.removeItem(at:url)
        if (try? fm.contentsOfDirectory(atPath:root.path).isEmpty)==true { try? fm.removeItem(at:root) }
    }
}

/// One owner on the serial maintenance lane. Only inactive, catalogued package
/// copies are eligible. No enumeration of Documents, iCloud, shared containers,
/// unrelated UUID folders, or the packaged game is permitted.
struct StorageInventory: Sendable {
    struct Work: Identifiable, Sendable {
        let id: String
        let title: String
        let bytes: Int64
        fileprivate let folders: [Version]
    }
    struct Snapshot: Sendable {
        var works: [Work] = []
        var blocked = 0
        var saveCount = 0
        var savedBytes: Int64 = 0
        var cachedBytes: Int64 = 0
        var hasMenuCache: Bool { cache != nil }
        var retiredBytes: Int64 { retired.reduce(0) { $0 + $1.stamp.bytes } }
        var retiredCount: Int { retired.count }
        fileprivate var retired: [Version] = []
        fileprivate var cache: Stamp?
        fileprivate var catalog: StoryCatalog?
    }
    struct Removal: Sendable {
        let paths: MediaPaths
        let removedBytes: Int64
        let pending: Int
    }
    enum Issue: LocalizedError {
        case changed, unsafe
        var errorDescription: String? {
            switch self {
            case .changed: return "本机的作品目录或文件已变化，请重新检查。"
            case .unsafe: return "无法安全确认这些文件的归属，已保留相关文件。"
            }
        }
    }

    fileprivate struct Stamp: Codable, Equatable, Sendable {
        var bytes: Int64 = 0
        var count: Int = 0
        var identity: UInt64 = 0
        var generation: Date?
        var newest: Date?
    }
    fileprivate struct Version: Codable, Sendable {
        let uuid: UUID
        let stamp: Stamp
    }
    private let journal = "retired-packages"
    let paths: MediaPaths
    let project: String
    private var fm: FileManager { .default }
    private var registry: ProfileStore { ProfileStore(root: paths.storage) }
    private var bank: SaveBank { SaveBank(profile: paths.saveArea(for: project)) }

    private func folder(_ id: UUID, retired: Bool = false) -> URL {
        paths.storage.appendingPathComponent((retired ? "retired-" : "") + id.uuidString, isDirectory: true)
    }

    private func stamp(_ url: URL, directory: Bool) throws -> Stamp {
        let attributes = try fm.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == (directory ? .typeDirectory : .typeRegular),
              (try? fm.destinationOfSymbolicLink(atPath: url.path)) == nil else { throw Issue.unsafe }
        var result = Stamp(identity: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
                           generation: attributes[.creationDate] as? Date,
                           newest: attributes[.modificationDate] as? Date)
        if !directory {
            guard let size = attributes[.size] as? NSNumber, size.int64Value >= 0 else { throw Issue.unsafe }
            result.bytes = size.int64Value
            result.count = 1
            return result
        }
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey,
                                         .fileSizeKey, .contentModificationDateKey]
        var failure: Error?
        guard let items = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                                       errorHandler: { _,error in failure=error; return false }) else {
            throw Issue.unsafe
        }
        for case let file as URL in items {
            try Task.checkCancellation()
            let values = try file.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true else { throw Issue.unsafe }
            if let modified = values.contentModificationDate, modified > (result.newest ?? .distantPast) {
                result.newest = modified
            }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true, let size = values.fileSize,
                  size >= 0, result.bytes <= Int64.max - Int64(size) else { throw Issue.unsafe }
            result.count += 1
            result.bytes += Int64(size)
        }
        if let failure { throw failure }
        return result
    }

    private func catalog() throws -> StoryCatalog {
        if fm.fileExists(atPath: paths.storage.path) {
            let values = try paths.storage.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw Issue.unsafe }
        }
        let catalog = try registry.read(StoryCatalog.self, from: "packages") ?? StoryCatalog()
        guard Set(catalog.works.map(\.id)).count == catalog.works.count,
              catalog.selected == nil || catalog.current != nil,
              catalog.works.allSatisfy({ Story.validID($0.id) && $0.id != "." && $0.id != ".." })
        else { throw Issue.unsafe }
        return catalog
    }

    private func matches(_ a: StoryCatalog, _ b: StoryCatalog) -> Bool {
        guard a.selected == b.selected, a.works.count == b.works.count else { return false }
        return zip(a.works,b.works).allSatisfy { lhs,rhs in
            lhs.id == rhs.id && lhs.versions == rhs.versions && lhs.usesFolder == rhs.usesFolder &&
                lhs.title == rhs.title && lhs.chapterCount == rhs.chapterCount
        }
    }

    private func installedIDs() -> Set<UUID> {
        guard paths.bundledID == nil else { return [] }
        return Set(paths.installed.compactMap { UUID(uuidString: $0.lastPathComponent) })
    }

    /// A retired version can be retried only by a new foreground confirmation.
    /// A crash before registry commit leaves it referenced and ineligible.
    private func retired(in catalog: StoryCatalog) throws -> [Version] {
        let prior = try registry.read([Version].self, from: journal) ?? []
        let retained = Set(catalog.works.flatMap(\.versions)).union(installedIDs())
        var result = [Version]()
        var seen = Set<UUID>()
        for entry in prior where !retained.contains(entry.uuid) {
            guard seen.insert(entry.uuid).inserted else { throw Issue.unsafe }
            let original=folder(entry.uuid), moved=folder(entry.uuid,retired:true)
            let inTrash=fm.fileExists(atPath:moved.path)
            if inTrash && fm.fileExists(atPath:original.path) { throw Issue.changed }
            let current=inTrash ? moved : original
            guard fm.fileExists(atPath:current.path) else { continue }
            let check=try stamp(current,directory:true)
            // A partially removed private trash folder may have changed size.
            // Its directory itself must still be the one that was moved.
            guard check == entry.stamp ||
                    (inTrash && check.identity != 0 && check.identity == entry.stamp.identity &&
                     check.generation == entry.stamp.generation && check.bytes <= entry.stamp.bytes)
            else { throw Issue.changed }
            result.append(Version(uuid:entry.uuid,stamp:check))
        }
        return result
    }

    // A cancellable worker owns enumeration, never the UI actor. The
    // second pass adds optional imports without rescanning saves or caches.
    func measure(_ requests: Set<StorageRequest>, startingWith initial: Snapshot = Snapshot()) async throws -> Snapshot {
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try inspect(requests, startingWith: initial)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }

    func inspect(_ requests: Set<StorageRequest>, startingWith initial: Snapshot = Snapshot()) throws -> Snapshot {
        var snapshot=initial
        if requests.contains(.saves) {
            let root=bank.profile.storage
            if fm.fileExists(atPath:root.path) {
                let values=try root.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { throw Issue.unsafe }
                let store=ProfileStore(root:root)
                var keys=Set<String>()
                for name in try fm.contentsOfDirectory(atPath:root.path) {
                    try Task.checkCancellation()
                    let suffix=name.hasSuffix(ProfileStore.suffix) ? ProfileStore.suffix : ".json"
                    guard name.hasSuffix(suffix) else { continue }
                    let key=String(name.dropLast(suffix.count))
                    guard key=="quick" || key.hasPrefix("slot-") else { continue }
                    guard keys.insert(key).inserted, let file=try store.currentURL(key) else { continue }
                    snapshot.savedBytes += try stamp(file,directory:false).bytes
                    snapshot.saveCount += 1
                }
            }
        }
        if requests.contains(.caches), let cache=bank.disposableMenuCache, fm.fileExists(atPath:cache.path) {
            if let record=try? stamp(cache,directory:false) {
                snapshot.cache=record
                snapshot.cachedBytes=record.bytes
            } else { snapshot.blocked += 1 }
        }
        guard requests.contains(.packages) else { return snapshot }
        let catalog=try catalog()
        guard matches(catalog,paths.catalog) else { throw Issue.changed }
        snapshot.catalog=catalog
        snapshot.retired=try retired(in:catalog)
        let live=installedIDs()
        let usage=Dictionary(grouping:catalog.works.flatMap(\.versions),by:{$0})
        for work in catalog.works where work.id != project && (paths.bundledID != nil || work.id != catalog.selected) {
            guard !work.versions.isEmpty, work.versions.allSatisfy({ !live.contains($0) && usage[$0]?.count == 1 })
            else { snapshot.blocked += 1; continue }
            do {
                var versions=[Version]()
                for uuid in work.versions {
                    try Task.checkCancellation()
                    guard !fm.fileExists(atPath:folder(uuid,retired:true).path) else { throw Issue.changed }
                    versions.append(Version(uuid:uuid,stamp:try stamp(folder(uuid),directory:true)))
                }
                let bytes=versions.reduce(Int64(0)) { $0+$1.stamp.bytes }
                snapshot.works.append(Work(id:work.id,title:work.title,bytes:bytes,folders:versions))
            } catch is CancellationError { throw CancellationError() }
            catch { snapshot.blocked += 1 }
        }
        return snapshot
    }

    func clearCache(_ snapshot: Snapshot) throws -> Int64 {
        guard let expected=snapshot.cache, let file=bank.disposableMenuCache else { return 0 }
        guard try stamp(file,directory:false)==expected else { throw Issue.changed }
        try fm.removeItem(at:file)
        return expected.bytes
    }

    /// Validate the entire selection before committing. The atomic catalog
    /// write makes uninstallation durable before any package byte is removed.
    /// An interrupted reclaim leaves an explicit, bounded list for the next
    /// confirmation. Every cleanup target is derived from a UUID in that list.
    func remove(_ selected: Set<String>, leftovers: Bool, using snapshot: Snapshot) throws -> Removal {
        guard let before=snapshot.catalog, matches(try catalog(),before),
              selected.isSubset(of:Set(snapshot.works.map(\.id))) else { throw Issue.changed }
        let previous=try retired(in:before)
        guard previous.map(\.uuid) == snapshot.retired.map(\.uuid),
              previous.map(\.stamp) == snapshot.retired.map(\.stamp) else { throw Issue.changed }
        let versions=snapshot.works.filter { selected.contains($0.id) }.flatMap(\.folders)
        for part in versions {
            guard try stamp(folder(part.uuid),directory:true)==part.stamp else { throw Issue.changed }
        }
        var updated=before
        updated.works.removeAll { selected.contains($0.id) }
        if let old = updated.selected, selected.contains(old) { updated.selected = nil }
        let keep=Set(updated.works.flatMap(\.versions)).union(installedIDs())
        let approved=versions + (leftovers ? previous : [])
        guard approved.allSatisfy({ !keep.contains($0.uuid) }) else { throw Issue.unsafe }
        guard !approved.isEmpty else { return Removal(paths:paths,removedBytes:0,pending:0) }
        try registry.write(previous+versions,to:journal)
        guard matches(try catalog(),before) else { throw Issue.changed }
        if !versions.isEmpty { try registry.write(updated,to:"packages") }
        var removed:Int64=0
        var remaining=leftovers ? [] : previous
        var failed=0
        for entry in approved {
            do {
                guard matches(try catalog(),updated) else { throw Issue.changed }
                let original=folder(entry.uuid), moved=folder(entry.uuid,retired:true)
                if fm.fileExists(atPath:original.path) {
                    guard !fm.fileExists(atPath:moved.path), try stamp(original,directory:true)==entry.stamp
                    else { throw Issue.changed }
                    try fm.moveItem(at:original,to:moved)
                } else {
                    guard try stamp(moved,directory:true)==entry.stamp else { throw Issue.changed }
                }
                try fm.removeItem(at:moved)
                removed += entry.stamp.bytes
            } catch { remaining.append(entry); failed += 1 }
        }
        // The original durable list is also valid after an interrupted prune.
        if remaining.isEmpty { try? registry.remove(journal) }
        else { try? registry.write(remaining,to:journal) }
        return Removal(paths:paths.afterPackageCleanup(updated),removedBytes:removed,pending:failed)
    }
}
