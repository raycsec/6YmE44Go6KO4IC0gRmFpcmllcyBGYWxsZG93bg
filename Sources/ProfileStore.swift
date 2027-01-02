import Foundation

/// Private records use a small, versioned binary property list. The envelope
/// supports scalar values (e.g. a page number) and partial bookmark decoding.
/// Files exposed for editing or interchange have their own independent codecs.
struct ProfileStore: Sendable {
    let root: URL
    static let suffix = ".ffdata"
    private static let header = Data("bplist00".utf8)
    private struct Record<Value: Encodable>: Encodable {
        let version = 1
        let value: Value
    }
    private struct Contents<Value: Decodable>: Decodable {
        let version: Int
        let value: Value
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(Record(value: value))
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        if data.starts(with: header) {
            let record = try PropertyListDecoder().decode(Contents<T>.self, from: data)
            guard record.version == 1 else { throw ProfileDocuments.Issue.unsupported }
            return record.value
        }
        return try JSONDecoder().decode(type, from: data)
    }

    static func validKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.count <= 160 && key.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    // These paths only receive application-defined keys. Read/write methods
    // reject any other key before touching the file system.
    func url(_ key: String) -> URL { root.appendingPathComponent(key + Self.suffix) }
    func legacyURL(_ key: String) -> URL { root.appendingPathComponent(key + ".json") }

    func exists(_ key: String) -> Bool {
        guard Self.validKey(key) else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: url(key).path) || fm.fileExists(atPath: legacyURL(key).path)
    }

    private func regular(_ file: URL) throws -> Bool {
        do {
            let v = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard v.isRegularFile == true, v.isSymbolicLink != true else { throw ProfileDocuments.Issue.invalid }
            return true
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile {
            return false
        }
    }

    /// An unreadable, damaged or newer record must not resurrect stale data.
    /// The old format is considered only if the new file is genuinely absent.
    func currentURL(_ key: String) throws -> URL? {
        guard Self.validKey(key) else { throw ProfileDocuments.Issue.invalid }
        if try regular(url(key)) { return url(key) }
        return try legacyFile(key)
    }

    /// Used when parking a damaged current file that shadows a second save.
    /// Follow the same regular-file policy even for the inactive legacy name.
    func legacyFile(_ key:String) throws -> URL? {
        guard Self.validKey(key) else { throw ProfileDocuments.Issue.invalid }
        let old = legacyURL(key)
        return try regular(old) ? old : nil
    }

    func read<T: Decodable>(_ type: T.Type, from key: String) throws -> T? {
        guard let source = try currentURL(key) else { return nil }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        return try Self.decode(type,from:data,at:source)
    }

    /// Normal reads and recovery must agree on which bytes are valid for a
    /// particular filename. File access failures stay outside this check.
    static func decode<T:Decodable>(_ type:T.Type,from data:Data,at source:URL) throws -> T {
        if source.pathExtension == "ffdata" && !data.starts(with: Self.header) {
            throw ProfileDocuments.Issue.invalid
        }
        return try Self.decode(type, from: data)
    }

    /// Preserve unrecognized old data. A power loss before cleanup leaves
    /// both files, with the complete new record always taking precedence.
    func discardLegacy<T: Decodable>(_ type: T.Type, key: String) {
        guard Self.validKey(key) else { return }
        let old = legacyURL(key)
        guard FileManager.default.fileExists(atPath: old.path),
              (try? regular(old)) == true, (try? regular(url(key))) == true,
              let bytes = try? Data(contentsOf: old),
              (try? JSONDecoder().decode(type, from: bytes)) != nil else { return }
        try? FileManager.default.removeItem(at: old)
    }

    func write<T: Codable>(_ value: T, to key: String) throws {
        guard Self.validKey(key) else { throw ProfileDocuments.Issue.invalid }
        let data = try Self.encode(value)
        let fm = FileManager.default
        if !fm.fileExists(atPath: root.path) { try fm.createDirectory(at: root, withIntermediateDirectories: true) }
        let dest = url(key)
        if fm.fileExists(atPath: dest.path) { _ = try regular(dest) }
        try data.write(to: dest, options: .atomic)
        discardLegacy(T.self, key: key)
    }

    func remove(_ key: String) throws {
        guard Self.validKey(key) else { throw ProfileDocuments.Issue.invalid }
        // Delete the fallback first so interruption can never resurrect it.
        let old = legacyURL(key), current = url(key)
        let hasNew = try regular(current)
        let hasOld = try regular(old)
        guard hasNew || hasOld else { throw CocoaError(.fileNoSuchFile) }
        if hasOld { try FileManager.default.removeItem(at: old) }
        if hasNew { try FileManager.default.removeItem(at: current) }
    }
}

// MARK: - Offline resource modules (generated v1)
// 21888f0ef587bf4f5e9d51bda1a6c0fb4ecab413aa26388f91da861e4deb4002
#if os(iOS)

// MARK: - AssetFormat
import Foundation
import CryptoKit
import CoreFoundation
import Darwin

/// Permission to materialize bytes is specific to one installation and to
/// the unpaid tail shown to the player. It never becomes a global preference.
struct AssetCopyOffer: Codable, Equatable, Sendable {
    let owner: String
    let completed: Int
    let remaining: Int64
    let files: Int
    let code: Int32

    func covers(_ install: String, done: Int, count: Int, bytes: Int64) -> Bool {
        owner == install && completed >= 0 && completed <= done &&
        files == count - completed && bytes >= 0 && bytes <= remaining
    }
}

enum AssetFault: Error, Equatable, Sendable {
    case invalid, damaged, noBaseline, noSpace, cloneUnavailable(Int32)
    case approval(AssetCopyOffer)
    case io(Int32), incompatible, busy, paused

    static func mapped(_ error: Error) -> Self {
        if let fault = error as? Self { return fault }
        if error is CancellationError { return .paused }
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, e.code == NSFileWriteOutOfSpaceError { return .noSpace }
        if e.domain == NSPOSIXErrorDomain {
            let code = Int32(clamping: e.code)
            return code == ENOSPC || code == EDQUOT ? .noSpace : .io(code)
        }
        return .io(EIO)
    }
}

enum AssetStep: Equatable, Sendable {
    case checking, preparing, applying, finishing, removing
}

struct AssetReading: Sendable {
    let step: AssetStep
    let done: Int
    let files: Int
    let written: Int64
    let bytes: Int64
    let fraction: Double
}

/// Report only visible changes to the main actor. Disk queues never wait on UI work.
final class AssetMeter {
    private let publish: @Sendable (AssetReading) -> Void
    private var last: UInt64 = 0
    private var peak: Double = 0
    private var previous: AssetStep?

    init(_ sink: @escaping @Sendable (AssetReading) -> Void) { publish = sink }

    func mark(_ step: AssetStep, _ done: Int, _ total: Int,
              _ written: Int64, _ bytes: Int64, _ fraction: Double) {
        let time = DispatchTime.now().uptimeNanoseconds
        guard previous != step || time &- last >= 120_000_000 || (total > 0 && done == total) else { return }
        last = time
        previous = step
        peak = max(peak, min(0.9999, fraction))
        publish(AssetReading(step: step, done: done, files: total,
                             written: written, bytes: bytes, fraction: peak))
    }
}

enum AssetFormat {
    static let maxIndex = 128 << 20
    static let maxPlan = 1 << 20
    static let products: Set<String> = [
        "FairiesFalldown", "Empress", "Gale", "EasternTurmoil", "IronAndNakedCollection"
    ]

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    // NSNumber bridging must not turn schema=true or a float into schema=1.
    static func integer(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              ["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString: n.objCType)),
              n.int64Value >= 0 else { return nil }
        return n.int64Value
    }
}

/// Only the binary and metadata are executed from the newly installed bundle.
/// All resource locations are relative to the signed product's Content root.
struct AssetPlan {
    let target: String
    let bases: Set<String>
    let files: Int
    let bytes: Int64
    let payloadFiles: Int
    let payloadBytes: Int64

    init(_ data: Data, product: String, version: String, build: String) throws {
        let list = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let keys: Set<String> = ["schema", "product", "version", "build", "target",
                                 "files", "bytes", "bases", "payloadFiles", "payloadBytes"]
        guard let p = list as? [String: Any], Set(p.keys) == keys,
              AssetFormat.integer(p["schema"]) == 1,
              p["product"] as? String == product, p["version"] as? String == version,
              p["build"] as? String == build,
              let to = p["target"] as? String, AssetFormat.isDigest(to),
              let from = p["bases"] as? [String], (1...4096).contains(from.count),
              from.allSatisfy(AssetFormat.isDigest), from == from.sorted(), Set(from).count == from.count,
              let count = AssetFormat.integer(p["files"]), count > 0, count <= 400_000,
              let size = AssetFormat.integer(p["bytes"]), size <= (256 << 30),
              let changed = AssetFormat.integer(p["payloadFiles"]), changed <= count,
              let length = AssetFormat.integer(p["payloadBytes"]), length <= size,
              changed > 0 || length == 0 else { throw AssetFault.invalid }
        target = to
        bases = Set(from)
        files = Int(count)
        bytes = size
        payloadFiles = Int(changed)
        payloadBytes = length
    }

    func verify(_ index: AssetIndex) throws {
        guard index.digest == target, index.entries.count == files, index.bytes == bytes
        else { throw AssetFault.damaged }
    }
}

struct AssetSeal: Codable, Equatable, Sendable {
    let schema: Int
    let product: String
    private(set) var install: String
    let target: String
    let files: Int
    let bytes: Int64
    let indexLength: Int

    init(product: String, install: String, index: AssetIndex) {
        self.schema = 1
        self.product = product
        self.install = install
        target = index.digest
        files = index.entries.count
        bytes = index.bytes
        indexLength = index.data.count
    }

    func withInstall(_ token: String) -> Self {
        var result = self
        result.install = token
        return result
    }

    var valid: Bool {
        schema == 1 && AssetFormat.products.contains(product)
            && AssetFormat.isDigest(install) && AssetFormat.isDigest(target)
            && (1...400_000).contains(files) && (0...(Int64(256) << 30)).contains(bytes)
            && (1...AssetFormat.maxIndex).contains(indexLength)
    }
}

/// Two already-canonical lists allow a linear diff with memory proportional
/// to the changes. A multi-base delta can contain files this device already has.
struct AssetChanges {
    let remove: [AssetEntry]
    let install: [AssetEntry]

    init(old: AssetIndex, new: AssetIndex) throws {
        try AssetIndex.requireCompatible(old, new)
        var drop = [AssetEntry](), take = [AssetEntry]()
        var i = 0, j = 0
        while i < old.entries.count || j < new.entries.count {
            if (i + j) & 1023 == 0 { try Task.checkCancellation() }
            if i == old.entries.count {
                take.append(new.entries[j]); j += 1
            } else if j == new.entries.count {
                drop.append(old.entries[i]); i += 1
            } else {
                let a = old.entries[i], b = new.entries[j]
                if a.path == b.path {
                    if a != b { drop.append(a); take.append(b) }
                    i += 1; j += 1
                } else if a.path.utf8.lexicographicallyPrecedes(b.path.utf8) {
                    drop.append(a); i += 1
                } else {
                    take.append(b); j += 1
                }
            }
        }
        remove = drop
        install = take
    }
}

// MARK: - AssetIndex
import Foundation
import CryptoKit
import Darwin

struct AssetEntry: Equatable, Sendable {
    let path: String
    let bytes: Int64
    let sha256: String
}

/// Canonical manifest for a Content tree. Paths are compared bytewise, never
/// in the user's locale. No URL or media buffer is retained by an entry.
struct AssetIndex: Sendable {
    let entries: [AssetEntry]
    let digest: String
    let bytes: Int64
    let data: Data

    private static let fileLimit: Int64 = 16 << 30
    private static let totalLimit: Int64 = 256 << 30
    private static let indexLimit = 128 << 20
    private static let entryLimit = 400_000
    private static let pathLimit = 768
    private static let hex = Array("0123456789abcdef".utf8)

    private static func encoded(_ digest: SHA256.Digest) -> String {
        var result = [UInt8]()
        result.reserveCapacity(64)
        for byte in digest {
            result.append(hex[Int(byte >> 4)])
            result.append(hex[Int(byte & 15)])
        }
        return String(decoding: result, as: UTF8.self)
    }

    static func validate(_ path: String) throws {
        guard !path.isEmpty, path.utf8.count <= pathLimit else { throw AssetFault.invalid }
        var width = 0, depth = 1
        var last: UInt8 = 0
        for c in path.utf8 {
            switch c {
            case 47: // separator
                guard width > 0, depth < 32, last != 32, last != 46 else { throw AssetFault.invalid }
                depth += 1
                width = 0
            case 32, 43, 45, 46, 48...57, 65...90, 95, 97...122:
                guard width < 255, width != 0 || c != 32 else { throw AssetFault.invalid }
                width += 1
            default:
                throw AssetFault.invalid
            }
            last = c
        }
        // This also rejects "." and "..", including as the last component.
        guard width > 0, last != 32, last != 46 else { throw AssetFault.invalid }
    }

    // Group each directory with its descendants even when '+', space, '-'
    // or '.' would ordinarily sort before '/'. Keep the index itself in the
    // original ASCII order. The scratch space is one array of integer offsets,
    // not a set containing all 32 possible prefixes for every asset.
    @inline(__always) private static func folded(_ c: UInt8) -> UInt8 {
        if c == 47 { return 0 }
        return c >= 65 && c <= 90 ? c + 32 : c
    }

    private static func foldedLess(_ left: String, _ right: String) -> Bool {
        var b = right.utf8.makeIterator()
        for x in left.utf8 {
            guard let y = b.next() else { return false }
            if x != y {
                let p = folded(x), q = folded(y)
                if p != q { return p < q }
            }
        }
        return b.next() != nil
    }

    private static func conflict(_ left: String, _ right: String) -> Bool {
        var b = right.utf8.makeIterator()
        var changedCase = false
        for x in left.utf8 {
            guard let y = b.next() else { return x == 47 }
            if x != y {
                if folded(x) != folded(y) { return false }
                changedCase = true
            } else if x == 47 && changedCase {
                return true // different spellings of the same directory
            }
        }
        guard let next = b.next() else { return true }
        return next == 47 // a file also serves as a directory
    }

    /// v1 can replace file contents but cannot safely reuse a path as a
    /// different kind of node, or change its case on a case-folding volume.
    /// A shared name cannot conflict with anything in either valid index:
    /// it was already checked in both. Sort only the symmetric difference.
    static func requireCompatible(_ base: AssetIndex, _ target: AssetIndex) throws {
        let left = base.entries, right = target.entries
        var i = 0, j = 0, removed = 0
        // At most 400,000 entries on either side. A complemented index
        // denotes a target path, so no strings or entries need to be copied.
        var changes: [Int32] = []
        while i < left.count || j < right.count {
            if (i + j) & 1023 < 2 { try Task.checkCancellation() }
            if i < left.count, j < right.count, left[i].path == right[j].path {
                i += 1
                j += 1
            } else if j == right.count ||
                        (i < left.count && left[i].path.utf8.lexicographicallyPrecedes(right[j].path.utf8)) {
                changes.append(Int32(i))
                removed += 1
                i += 1
            } else {
                changes.append(~Int32(j))
                j += 1
            }
        }
        guard removed > 0, removed < changes.count else { return }
        func path(_ code: Int32) -> String {
            code < 0 ? right[Int(~code)].path : left[Int(code)].path
        }
        changes.sort { foldedLess(path($0), path($1)) }
        try Task.checkCancellation()
        for k in 1..<changes.count {
            if k & 1023 == 0 { try Task.checkCancellation() }
            let a = changes[k - 1], b = changes[k]
            if (a < 0) != (b < 0), conflict(path(a), path(b)) { throw AssetFault.incompatible }
        }
    }

    /// Check untrusted parsed records and newly computed entries identically.
    /// Incremental writes cannot exceed the manifest cap even temporarily.
    private static func check(_ entries: [AssetEntry], emit: ((AssetEntry, String) -> Void)?) throws -> Int64 {
        guard !entries.isEmpty, entries.count <= entryLimit else { throw AssetFault.invalid }
        var previous = ""
        var length = 0
        var total: Int64 = 0
        for (offset, entry) in entries.enumerated() {
            if offset & 1023 == 0 { try Task.checkCancellation() }
            try validate(entry.path)
            guard previous.utf8.lexicographicallyPrecedes(entry.path.utf8),
                  entry.bytes >= 0, entry.bytes <= fileLimit, entry.bytes <= totalLimit - total,
                  entry.sha256.utf8.count == 64,
                  entry.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { throw AssetFault.invalid }
            total += entry.bytes
            let count = String(entry.bytes)
            length += 67 + count.utf8.count + entry.path.utf8.count
            guard length <= indexLimit else { throw AssetFault.invalid }
            emit?(entry, count)
            previous = entry.path
        }
        var order = Array(entries.indices)
        order.sort { foldedLess(entries[$0].path, entries[$1].path) }
        for i in 1..<order.count {
            if i & 1023 == 0 { try Task.checkCancellation() }
            if conflict(entries[order[i - 1]].path, entries[order[i]].path) { throw AssetFault.invalid }
        }
        return total
    }

    init(entries: [AssetEntry]) throws {
        guard !entries.isEmpty, entries.count <= Self.entryLimit else { throw AssetFault.invalid }
        var buffer = Data()
        buffer.reserveCapacity(entries.count * 112)
        let count = try Self.check(entries) { entry, decimal in
            buffer.append(contentsOf: entry.sha256.utf8)
            buffer.append(9)
            buffer.append(contentsOf: decimal.utf8)
            buffer.append(9)
            buffer.append(contentsOf: entry.path.utf8)
            buffer.append(10)
        }
        self.entries = entries
        bytes = count
        data = buffer
        digest = Self.encoded(SHA256.hash(data: buffer))
    }

    init(data: Data) throws {
        guard !data.isEmpty, data.count <= Self.indexLimit else { throw AssetFault.invalid }
        var parsed: [AssetEntry] = []
        parsed.reserveCapacity(min(Self.entryLimit, data.count / 112))
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let input = raw.bindMemory(to: UInt8.self)
            var position = 0
            while position < input.count {
                if parsed.count & 1023 == 0 { try Task.checkCancellation() }
                guard parsed.count < Self.entryLimit, input.count - position >= 69,
                      input[position + 64] == 9 else { throw AssetFault.invalid }
                let hash = String(decoding: input[position..<(position + 64)], as: UTF8.self)
                position += 65
                let begin = position
                var size: Int64 = 0
                while position < input.count && input[position] != 9 {
                    let c = input[position]
                    guard c >= 48, c <= 57, position == begin || input[begin] != 48 else { throw AssetFault.invalid }
                    size = size * 10 + Int64(c - 48)
                    guard size <= Self.fileLimit else { throw AssetFault.invalid }
                    position += 1
                }
                guard position > begin, position < input.count else { throw AssetFault.invalid }
                position += 1
                let start = position
                while position < input.count && input[position] != 10 {
                    guard position - start < Self.pathLimit else { throw AssetFault.invalid }
                    position += 1
                }
                guard position > start, position < input.count else { throw AssetFault.invalid }
                let path = String(decoding: input[start..<position], as: UTF8.self)
                parsed.append(AssetEntry(path: path, bytes: size, sha256: hash))
                position += 1
            }
        }
        bytes = try Self.check(parsed, emit: nil)
        entries = parsed
        self.data = data
        digest = Self.encoded(SHA256.hash(data: data))
    }

    // Only the system alias of the application container is normalized.
    // Never follow a link supplied by a resource pack or a previous install.
    private static func openURL(_ url: URL, directory: Bool) throws -> Int32 {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil else {
            throw AssetFault.invalid
        }
        var path = url.path
        if directory, path.hasSuffix("/") { path.removeLast() }
        guard path.hasPrefix("/"), !path.hasSuffix("/"), !path.utf8.contains(0), !path.contains("//"),
              !path.contains("/../"), !path.contains("/./"), !path.hasSuffix("/.."), !path.hasSuffix("/.")
        else { throw AssetFault.invalid }
        if path.hasPrefix("/var/") { path = "/private" + path }
        // Darwin rejects combining O_NOFOLLOW_ANY with O_NOFOLLOW.
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK
        let fd = Darwin.open(path, directory ? flags | O_DIRECTORY : flags)
        guard fd >= 0 else { throw AssetFault.io(errno) }
        return fd
    }

    private static func status(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw AssetFault.io(errno) }
        return info
    }

    private static func unchanged(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode == b.st_mode &&
        a.st_size == b.st_size && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec &&
        a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec &&
        a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }

    /// A partial package may have an empty Content directory. Empty complete
    /// indexes are rejected by both initializers. Enumeration never hashes.
    static func enumerate(_ root: URL, matching sizes: [String: Int64]? = nil,
                          tick: ((Int, Int64) -> Void)? = nil) throws -> [String] {
        try Task.checkCancellation()
        var paths: [String] = []
        var size: Int64 = 0
        var length = 0
        // The callee consumes each descriptor, including on fdopendir failure.
        func walk(_ fd: Int32, prefix: String, expected: stat?) throws {
            guard let stream = fdopendir(fd) else {
                let error = errno
                Darwin.close(fd)
                throw AssetFault.io(error)
            }
            defer { closedir(stream) }
            let start = try status(fd)
            if let expected, !unchanged(start, expected) { throw AssetFault.damaged }
            var names = Set<String>()
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let item = readdir(stream) else {
                    if errno != 0 { throw AssetFault.io(errno) }
                    break
                }
                let count = Int(item.pointee.d_namlen)
                guard count > 0, count <= 255 else { throw AssetFault.invalid }
                let name = withUnsafePointer(to: &item.pointee.d_name) { pointer in
                    let raw = UnsafeRawPointer(pointer).assumingMemoryBound(to: UInt8.self)
                    return String(decoding: UnsafeBufferPointer(start: raw, count: count), as: UTF8.self)
                }
                if name == "." || name == ".." { continue }
                let path = prefix + name
                try validate(path)
                guard names.insert(name.lowercased()).inserted else { throw AssetFault.invalid }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw AssetFault.io(errno) }
                guard info.st_dev == start.st_dev else { throw AssetFault.invalid }
                switch info.st_mode & mode_t(S_IFMT) {
                case mode_t(S_IFDIR):
                    let child = openat(fd, name, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
                    guard child >= 0 else { throw AssetFault.io(errno) }
                    try walk(child, prefix: path + "/", expected: info)
                case mode_t(S_IFREG):
                    let n = Int64(info.st_size)
                    if let sizes, sizes[path] != n { throw AssetFault.damaged }
                    guard paths.count < entryLimit, n >= 0, n <= fileLimit, n <= totalLimit - size else {
                        throw AssetFault.invalid
                    }
                    size += n
                    length += 67 + String(n).utf8.count + path.utf8.count
                    guard length <= indexLimit else { throw AssetFault.invalid }
                    paths.append(path)
                    if paths.count & 1023 == 0 { tick?(paths.count, size) }
                default:
                    throw AssetFault.invalid
                }
            }
            guard unchanged(start, try status(fd)) else { throw AssetFault.damaged }
        }
        try walk(openURL(root, directory: true), prefix: "", expected: nil)
        if let sizes, sizes.count != paths.count { throw AssetFault.damaged }
        paths.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        try Task.checkCancellation()
        tick?(paths.count, size)
        return paths
    }

    /// Read at most 1 MiB at a time, including for the largest model shard.
    /// No FileHandle, autoreleased NSData or mapped media survives a call.
    static func file(_ url: URL, progress: ((Int64) -> Void)? = nil) throws -> (bytes: Int64, sha256: String) {
        try Task.checkCancellation()
        let fd = try autoreleasepool { try openURL(url, directory: false) }
        defer { Darwin.close(fd) }
        let start = try status(fd)
        let size = Int64(start.st_size)
        guard start.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), size >= 0, size <= fileLimit else {
            throw AssetFault.invalid
        }
        let capacity = max(1, min(1 << 20, Int(size)))
        let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity, alignment: 64)
        defer { scratch.deallocate() }
        guard let buffer = scratch.baseAddress else { throw AssetFault.io(ENOMEM) }
        var hash = SHA256()
        var read: Int64 = 0
        while read < size {
            try Task.checkCancellation()
            let count = Darwin.read(fd, buffer, min(capacity, Int(size - read)))
            if count < 0 {
                if errno == EINTR { continue }
                throw AssetFault.io(errno)
            }
            guard count > 0 else { throw AssetFault.damaged }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
            read += Int64(count)
            if read < size { progress?(read) }
        }
        guard unchanged(start, try status(fd)) else { throw AssetFault.damaged }
        return (read, encoded(hash.finalize()))
    }
}
#endif
// End of offline resource modules.
