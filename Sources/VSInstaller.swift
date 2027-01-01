#if canImport(CryptoKit)
import Foundation
import CryptoKit

/// The active Content snapshot is read-only for the entire reader session.
/// Resolve it on the speech queue, since the workshop can predate mounting.
/// Model import and cache directories never supply the application root.
struct BundledDialogueModel: Sendable {
    private let resolve: @Sendable () -> URL?
    var resources: URL? { resolve() }
    let required: Bool

    init(resources: URL?, required: Bool) {
        self.resolve = { resources }
        self.required = required
    }

    private init() {
        resolve = { AssetDepot.resources }
        required = EmbeddedSpeech.required
    }

    static var application: Self { Self() }

    func location() -> URL? {
        guard required, var path = resources, path.isFileURL,
              SharedModelStore.isDirectory(path) else { return nil }
        for component in ["Content","Models","Mandarin06"] {
            path.appendPathComponent(component,isDirectory:true)
            guard SharedModelStore.isDirectory(path) else { return nil }
        }
        return path
    }
}

/// Installs a single, read-only model revision on a private serial queue.
/// Paths, lengths, and digests come from the executable, never from the input.
/// A partial import survives suspension and is never visible to inference.
enum DialogueModelInstaller {
    enum Failure: Error, Equatable {
        case invalid, cancelled, truncated, digest, noSpace
    }
    enum Phase: Sendable { case checking, installing }
    typealias Progress = (Phase,Int) -> Void
    struct Entry {
        let path: String
        let size: Int
        let digest: String
    }

    static let entries: [Entry] = DialogueWeights.files.split(separator: "\n").compactMap { row in
        let fields = row.split(separator: " ")
        guard fields.count == 3, let size = Int(fields[1]), size > 0 else { return nil }
        return Entry(path: String(fields[2]), size: size, digest: String(fields[0]))
    }
    static let archiveSize = entries.reduce(DialogueWeights.header.count) { $0 + $1.size }
    static let id = DialogueWeights.fingerprint
    private static let layout: [String: Set<String>] = {
        var children: [String: Set<String>] = [:]
        for entry in entries {
            var prefix = ""
            for component in entry.path.split(separator: "/") {
                children[prefix, default: []].insert(String(component))
                prefix += String(component) + "/"
            }
        }
        return children
    }()

    private static func hex(_ h: SHA256) -> String {
        h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // FileHandle may autorelease a bridged NSData for every read. Draining
    // the GCD work item is too late: model construction runs in that same
    // operation. No Data (including a slice) can escape a chunk boundary.
    private static func consumeChunk(_ body: () throws -> Int) rethrows -> Int {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking:body)
        #else
        return try body()
        #endif
    }

    /// Read in bounded chunks. FileHandle can return short reads before EOF.
    private static func copyChecked(_ input: FileHandle, _ entry: Entry, into output: FileHandle?,
                                    progress:(Int)->Void, sealed:BundleCheck? = nil,
                                    cancelled: () -> Bool) throws {
        var hash = sealed?.hash ?? SHA256()
        let previous = sealed?.bytes ?? 0
        if previous > 0 { try input.seek(toOffset:UInt64(previous)) }
        var rest = entry.size - previous
        while rest > 0 {
            if cancelled() {
                sealed?.hash = hash
                sealed?.bytes = entry.size - rest
                throw Failure.cancelled
            }
            let count = try consumeChunk {
                guard let chunk = try input.read(upToCount:min(1 << 20, rest)), !chunk.isEmpty else {
                    throw Failure.truncated
                }
                hash.update(data:chunk)
                try output?.write(contentsOf:chunk)
                return chunk.count
            }
            rest -= count
            progress(entry.size-rest)
        }
        guard hex(hash) == entry.digest else { throw Failure.digest }
    }

    private static func valid(_ file: URL, _ entry: Entry, progress:(Int)->Void,
                              sealed:BundleCheck? = nil, cancelled: () -> Bool) throws -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
        guard attrs?[.type] as? FileAttributeType == .typeRegular,
              (attrs?[.size] as? NSNumber)?.intValue == entry.size else { return false }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        do {
            try copyChecked(input, entry, into: nil, progress:progress, sealed:sealed, cancelled:cancelled)
            return true
        } catch Failure.digest { return false }
          catch Failure.truncated { return false }
    }

    static func installed(in parent: URL) -> URL {
        parent.appendingPathComponent(id, isDirectory: true)
    }

    /// Validate every directory before following its children. A complete
    /// Core ML bundle must not contain files absent from the signed manifest.
    private static func matchesLayout(_ dir: URL, partial: Bool, prefix: String = "") -> Bool {
        let fm = FileManager.default
        guard SharedModelStore.isDirectory(dir), let allowed = layout[prefix],
              let names = try? fm.contentsOfDirectory(atPath: dir.path),
              partial || allowed.count == names.count else { return false }
        for name in names {
            guard allowed.contains(name) else { return false }
            let next = prefix + name + "/"
            let file = dir.appendingPathComponent(name)
            if layout[next] != nil {
                guard matchesLayout(file, partial: partial, prefix: next) else { return false }
            } else {
                guard let attrs = try? fm.attributesOfItem(atPath: file.path),
                      attrs[.type] as? FileAttributeType == .typeRegular else { return false }
            }
        }
        return true
    }

    /// Queue-confined. Only the verified read-only snapshot may continue a
    /// cancelled check. Nothing is persisted or passed to another process.
    final class BundleCheck {
        private let bundle: BundledDialogueModel
        private var identities: [VoiceCacheFiles.Signature] = []
        fileprivate var completed = 0
        fileprivate var bytes = 0
        fileprivate var hash = SHA256()

        init(_ bundle: BundledDialogueModel) { self.bundle = bundle }

        fileprivate func reset() {
            identities.removeAll()
            completed = 0
            bytes = 0
            hash = SHA256()
        }

        fileprivate func confirm(_ root: URL, starting: Bool) -> Bool {
            guard bundle.location() == root else { return false }
            var snapshot: [VoiceCacheFiles.Signature] = []
            snapshot.reserveCapacity(entries.count)
            for row in entries {
                guard let tag = VoiceCacheFiles.Signature(modelPart: root.appendingPathComponent(row.path)),
                      tag.size == row.size else { return false }
                snapshot.append(tag)
            }
            if snapshot == identities { return true }
            guard starting else { return false }
            reset()
            identities = snapshot
            return true
        }
    }

    static func verified(_ root: URL, resuming sealed: BundleCheck? = nil,
                         progress:Progress={_,_ in}, cancelled: () -> Bool) throws -> Bool {
        guard !cancelled() else { throw Failure.cancelled }
        var retain = false
        defer { if !retain { sealed?.reset() } }
        guard entries.count == 158, matchesLayout(root, partial: false),
              sealed?.confirm(root,starting:true) != false else { return false }
        var offset = DialogueWeights.header.count
        do {
            for (index,row) in entries.enumerated() {
                if index >= (sealed?.completed ?? 0) {
                    guard try valid(root.appendingPathComponent(row.path),row,
                                    progress:{ progress(.checking,offset+$0) },sealed:sealed,
                                    cancelled:cancelled) else { return false }
                    if let sealed {
                        sealed.completed = index + 1
                        sealed.bytes = 0
                        sealed.hash = SHA256()
                    }
                }
                offset += row.size
            }
            guard !cancelled() else { throw Failure.cancelled }
            guard sealed?.confirm(root,starting:false) != false else { return false }
            // A ticket can be withdrawn while the closing file identities are collected.
            // Keep the hash cursor only on cancellation, never on an identity mismatch.
            if sealed != nil && cancelled() { throw Failure.cancelled }
            return true
        } catch Failure.cancelled {
            retain = true
            throw Failure.cancelled
        }
    }

    /// Never replace a damaged group revision in place. A member that already
    /// installed this exact version privately can recover without its archive,
    /// but must prove every local digest again before opening the model.
    static func prepare(archive: URL?, local: URL, shared: SharedModelStore?,
                        personalRoot: URL? = nil,
                        inspecting:(URL?)->Void={_ in},
                        cancelled: () -> Bool) throws -> URL? {
        var inspected: URL?
        var rejected: Error?
        if let shared {
            do {
                if let root = try shared.open(archive:archive,inspecting:{ snapshot in
                    inspected = snapshot
                    inspecting(snapshot)
                },cancelled:cancelled) { return root }
            } catch Failure.cancelled { throw Failure.cancelled }
              catch { rejected = error }
        }
        guard !cancelled() else { throw Failure.cancelled }
        // A previous Files import belongs to this app's Application Support
        // folder, not to the legacy Weights cache. Playback may already have
        // selected that store, so compare the snapshot before hashing it.
        if let personalRoot,
           let personal = try? SharedModelStore.personal(at:personalRoot,create:false),
           let saved = personal.published(), saved.standardizedFileURL != inspected?.standardizedFileURL {
            if inspected == nil { inspecting(saved) }
            do {
                if try verified(saved,cancelled:cancelled) { return saved }
                if rejected == nil, archive == nil { rejected = Failure.digest }
            } catch Failure.cancelled { throw Failure.cancelled }
              catch { if rejected == nil, archive == nil { rejected = error } }
        }
        guard !cancelled() else { throw Failure.cancelled }
        if let rejected, archive == nil {
            let saved = installed(in:local)
            guard SharedModelStore.isDirectory(local), try verified(saved,cancelled:cancelled) else {
                throw rejected
            }
            return saved
        }
        if let fault = rejected as? Failure, fault == .digest || fault == .truncated {
            throw fault
        }
        guard let archive else { return nil }
        return try install(from: archive, in: local, cancelled: cancelled)
    }

    /// Caller owns the private cache root. It must never point to Documents or a file provider.
    static func install(from file: URL, in parent: URL, cancelled: () -> Bool = { false }) throws -> URL {
        try unpack(from: file, staging: parent.appendingPathComponent(id + ".importing", isDirectory: true),
                   final: installed(in: parent), cancelled: cancelled)
    }

    /// A shared writer owns only its scratch directory. Publication belongs to
    /// SharedModelStore so damaged or in-use generations are never overwritten.
    static func stage(from file: URL, in scratch: URL, progress:Progress={_,_ in},
                      cancelled: () -> Bool) throws {
        _ = try unpack(from: file, staging: scratch, final: nil, progress:progress, cancelled: cancelled)
    }

    static func hasSpace(_ available:Int64, for size:Int) -> Bool {
        size > 0 && available > 96 << 20 && available - (96 << 20) > Int64(size)
    }

    private static func unpack(from file: URL, staging temp: URL, final: URL?,
                               progress:Progress={_,_ in}, cancelled: () -> Bool) throws -> URL {
        let fm = FileManager.default
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              info.fileSize == archiveSize, entries.count == 158 else { throw Failure.invalid }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        guard try input.read(upToCount: DialogueWeights.header.count) == DialogueWeights.header else {
            throw Failure.invalid
        }
        guard !cancelled() else { throw Failure.cancelled }
        let parent = temp.deletingLastPathComponent()
        if final != nil { try fm.createDirectory(at: parent, withIntermediateDirectories: true) }
        guard SharedModelStore.isDirectory(parent) else { throw Failure.invalid }
        if let final, try verified(final, cancelled: cancelled) { return final }
        try SharedModelStore.ensureDirectory(temp)
        let free = try? fm.attributesOfFileSystem(forPath: temp.path)[.systemFreeSize] as? NSNumber
        var remaining = free?.int64Value ?? Int64.max
        let fragment = temp.appendingPathComponent(".import")
        if fm.fileExists(atPath: fragment.path) { try fm.removeItem(at: fragment) }
        guard matchesLayout(temp, partial: true) else { throw Failure.invalid }
        var offset = UInt64(DialogueWeights.header.count)
        for row in entries {
            if cancelled() { throw Failure.cancelled }
            let destination = temp.appendingPathComponent(row.path)
            if try valid(destination, row, progress:{ progress(.installing,Int(offset)+$0) },cancelled:cancelled) {
                offset += UInt64(row.size)
                try input.seek(toOffset: offset)
                continue
            }
            guard hasSpace(remaining,for:row.size) else { throw Failure.noSpace }
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: fragment, options: .withoutOverwriting)
            do {
                let output = try FileHandle(forWritingTo: fragment)
                defer { try? output.close() }
                try copyChecked(input,row,into:output,
                                progress:{ progress(.installing,Int(offset)+$0) },cancelled:cancelled)
                try output.synchronize()
            } catch {
                try? fm.removeItem(at: fragment)
                throw error
            }
            try fm.moveItem(at: fragment, to: destination)
            offset += UInt64(row.size)
            remaining -= Int64(row.size)
        }
        guard !cancelled() else { throw Failure.cancelled }
        guard try input.offset() == UInt64(archiveSize) else { throw Failure.truncated }
        guard matchesLayout(temp, partial: false) else { throw Failure.invalid }
        guard let final else { return temp }
        if fm.fileExists(atPath: final.path) {
            guard SharedModelStore.isDirectory(final) else { throw Failure.invalid }
            try fm.removeItem(at: final)
        }
        try fm.moveItem(at: temp, to: final)
        return final
    }
}
#endif
