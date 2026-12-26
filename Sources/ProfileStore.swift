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
