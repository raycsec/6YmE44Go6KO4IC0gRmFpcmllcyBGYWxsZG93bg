#if canImport(CryptoKit)
import Foundation

/// Only immutable, manifest-pinned weights belong here. User documents, prompts,
/// recordings, generated clips and settings never leave their app's container.
struct SharedModelStore: Sendable {
    private let container: URL
    private let revision: String

    /// The Files picker can install one persistent copy even on a re-signed
    /// device. Keep its mapped files outside user-editable Documents.
    static func personal(at root:URL, create:Bool) throws -> Self? {
        if create {
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        }
        guard root.isFileURL, isDirectory(root) else { return nil }
        return Self(container:root, revision:DialogueModelInstaller.id)
    }

    static func personalRoot() -> URL? {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first
    }

    static func playbackStore() -> Self? {
        let group = application()
        if group?.published() != nil { return group }
        if let root = personalRoot(), let app = try? personal(at:root,create:false), app.published() != nil {
            return app
        }
        return group
    }

    /// An unconfigured or re-signed app must remain usable without App Groups.
    static func application() -> SharedModelStore? {
        #if os(iOS)
        let identifier = Bundle.main.object(forInfoDictionaryKey: "DialogueModelAppGroup") as? String
        return configured(identifier, revision: DialogueModelInstaller.id) {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }
        #else
        return nil
        #endif
    }

    static func configured(_ identifier: String?, revision: String,
                           lookup: (String) -> URL?) -> Self? {
        guard let identifier, identifier.utf8.count <= 255,
              identifier.range(of: #"^group(?:\.[A-Za-z0-9][A-Za-z0-9-]*)+\z"#, options: .regularExpression) != nil,
              revision == DialogueModelInstaller.id,
              revision.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil,
              let root = lookup(identifier), root.isFileURL, isDirectory(root) else { return nil }
        return Self(container: root, revision: revision)
    }

    /// attributesOfItem examines the link itself, unlike fileExists(isDirectory:).
    static func isDirectory(_ url: URL) -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attrs?[.type] as? FileAttributeType == .typeDirectory
    }

    /// Never create a child before checking its parent. Separate callers can race
    /// to create a directory, but none may cross a substituted link or file.
    static func ensureDirectory(_ url: URL) throws {
        if isDirectory(url) { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } catch {
            guard isDirectory(url) else { throw error }
        }
        guard isDirectory(url) else { throw DialogueModelInstaller.Failure.invalid }
    }

    private func directory(create: Bool) throws -> URL? {
        guard Self.isDirectory(container) else { throw DialogueModelInstaller.Failure.invalid }
        var dir = container
        for name in ["ReaderVoiceWeights", revision] {
            dir.appendPathComponent(name, isDirectory: true)
            if create { try Self.ensureDirectory(dir) }
            guard Self.isDirectory(dir) else { return nil }
        }
        #if os(iOS)
        if create {
            // A re-importable model should neither fill a device backup nor be
            // evicted merely because the original archive is no longer present.
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try dir.setResourceValues(attributes)
        }
        #endif
        return dir
    }

    /// A published generation is immutable, including while another app has
    /// Core ML mappings open. Repair publishes a new generation beside the old.
    private func latest(in dir: URL) throws -> (number: UInt64, url: URL)? {
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let latest = names.compactMap { name -> UInt64? in
            guard name.hasPrefix("ready-"), let index = UInt64(name.dropFirst(6)),
                  name == "ready-\(index)" else { return nil }
            return index
        }.max()
        guard let latest else { return nil }
        let path = dir.appendingPathComponent("ready-\(latest)", isDirectory: true)
        guard Self.isDirectory(path) else { throw DialogueModelInstaller.Failure.invalid }
        return (latest, path)
    }

    /// Metadata only, enough to show detection. First use always verifies content.
    func published() -> URL? {
        guard let dir = try? directory(create: false) else { return nil }
        return try? latest(in: dir)?.url
    }

    /// Called exclusively on the speech utility queue. Read-only consumers do
    /// not hold a coordinator or require their own copy of the input archive.
    func open(archive: URL?, progress:DialogueModelInstaller.Progress={_,_ in},
              inspecting:(URL?)->Void={_ in},
              cancelled: () -> Bool) throws -> URL? {
        if cancelled() { throw DialogueModelInstaller.Failure.cancelled }
        let previous = published()
        // The publisher may repair the revision while this reader hashes it.
        // Any failure belongs to this snapshot, never to a later publication.
        inspecting(previous)
        if let previous, try DialogueModelInstaller.verified(previous, progress:progress, cancelled: cancelled) {
            return previous
        }
        guard let archive else {
            if previous != nil { throw DialogueModelInstaller.Failure.digest }
            return nil
        }
        guard let dir = try directory(create: true) else { throw DialogueModelInstaller.Failure.invalid }
        #if canImport(Darwin)
        // Serialize writers from every app in the signed group. Readers only
        // use completed generations, so a suspended import never hides a model.
        var coordinationError: NSError?
        var outcome: Result<URL, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: dir, options: .forMerging, error: &coordinationError) { target in
            outcome = Result {
                guard target.standardizedFileURL.path == dir.standardizedFileURL.path else {
                    throw DialogueModelInstaller.Failure.invalid
                }
                return try publish(archive, in: dir, previous: previous, progress:progress, cancelled: cancelled)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw DialogueModelInstaller.Failure.invalid }
        return try outcome.get()
        #else
        return try publish(archive, in: dir, previous: previous, progress:progress, cancelled: cancelled)
        #endif
    }

    private func publish(_ archive: URL, in dir: URL, previous: URL?,
                         progress:DialogueModelInstaller.Progress, cancelled: () -> Bool) throws -> URL {
        guard try directory(create: false) == dir else { throw DialogueModelInstaller.Failure.invalid }
        if cancelled() { throw DialogueModelInstaller.Failure.cancelled }
        let current = try latest(in: dir)
        if let current, current.url != previous,
           try DialogueModelInstaller.verified(current.url, progress:progress,cancelled: cancelled) {
            return current.url
        }
        let index = current?.number ?? 0
        guard index < UInt64.max else { throw DialogueModelInstaller.Failure.invalid }
        let final = dir.appendingPathComponent("ready-\(index + 1)", isDirectory: true)
        #if canImport(Darwin)
        // A coordinator-protected workspace can resume an interrupted import.
        let scratch = dir.appendingPathComponent(".incoming", isDirectory: true)
        try Self.ensureDirectory(scratch)
        #else
        // Hosts without NSFileCoordinator never share a staging directory.
        let scratch = dir.appendingPathComponent(".incoming-" + UUID().uuidString.prefix(16), isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        #endif
        try DialogueModelInstaller.stage(from: archive, in: scratch, progress:progress, cancelled: cancelled)
        guard !cancelled() else { throw DialogueModelInstaller.Failure.cancelled }
        guard try directory(create: false) == dir, Self.isDirectory(scratch) else {
            throw DialogueModelInstaller.Failure.invalid
        }
        do {
            // Same-volume rename of a complete directory is our publication point.
            try FileManager.default.moveItem(at: scratch, to: final)
        } catch {
            // A concurrent publisher may already have won. Never replace it.
            guard Self.isDirectory(final),
                  try DialogueModelInstaller.verified(final, progress:progress,cancelled: cancelled) else { throw error }
        }
        return final
    }
}
#endif
