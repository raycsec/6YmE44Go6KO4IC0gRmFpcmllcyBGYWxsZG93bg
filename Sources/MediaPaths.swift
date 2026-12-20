import Foundation

/// The app reads data only. Filenames in an imported script are never commands or URLs.
struct MediaPaths: Sendable {
    let files: FileManager
    let documents: URL
    let packaged: URL
    let storage: URL
    let installed: [URL]

    init(documents: URL, packaged: URL, storage: URL, files: FileManager = .default, installed: [URL]? = nil) {
        self.documents = documents
        self.packaged = packaged
        self.storage = storage
        self.files = files
        self.installed = installed ?? Self.activeFolders(in: storage)
    }

    static func application() throws -> MediaPaths {
        let files = FileManager.default
        let docs = try files.url(for: .documentDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true)
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        let bundle = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        return MediaPaths(documents: docs, packaged: bundle.appendingPathComponent("Content"),
                          storage: support.appendingPathComponent("Reader", isDirectory: true))
    }

    var contentRoots: [URL] {
        installed + [documents.appendingPathComponent("Content"), documents, packaged]
    }

    func using(_ folders: [URL]) -> MediaPaths {
        MediaPaths(documents: documents, packaged: packaged, storage: storage, files: files, installed: folders)
    }

    static func activeFolders(in storage: URL) -> [URL] {
        guard let data = try? Data(contentsOf: storage.appendingPathComponent("packages.json")),
              let ids = try? JSONDecoder().decode([UUID].self, from: data) else { return [] }
        return ids.map { storage.appendingPathComponent($0.uuidString, isDirectory: true) }
    }

    // Accept only local, relative media paths. Do not follow symlinks outside a content root.
    func asset(_ relative: String) -> URL? {
        guard !relative.isEmpty, relative.utf8.count < 1024,
              relative.rangeOfCharacter(from: .controlCharacters) == nil,
              !relative.contains("\\"), !relative.contains(":"),
              relative.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else { return nil }
        for root in contentRoots {
            let file = root.appendingPathComponent(relative)
            var isDirectory: ObjCBool = false
            guard files.fileExists(atPath: file.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { continue }
            let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
            let resolvedFile = file.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedFile.path.hasPrefix(resolvedRoot.path + "/") else { continue }
            return resolvedFile
        }
        return nil
    }

    func graphic(_ path: String?) -> URL? {
        guard let path, path.hasPrefix("Art/"),
              ["png", "jpg", "jpeg", "webp", "heic"].contains((path as NSString).pathExtension.lowercased())
        else { return nil }
        return asset(path)
    }

    func effect(_ key: String?) -> URL? {
        guard let key = key?.clean, !key.contains("/") else { return nil }
        return asset("SE/\(key).m4a")
    }

    func backgroundTrack(_ key: String?) -> URL? {
        guard let key = key?.clean, !key.contains("/") else { return nil }
        return asset("BGM/\(key).m4a")
    }

    struct VoiceClip: Equatable {
        let url: URL
        let language: VoiceLanguage
    }

    func clips(_ key: String?, preferred: VoiceLanguage) -> [VoiceClip] {
        guard let key, key.range(of: #"^[a-zA-Z0-9_.-]{1,160}$"#, options: .regularExpression) != nil
        else { return [] }
        let order: [VoiceLanguage] = preferred == .zh ? [.zh, .ja] : [.ja]
        return order.compactMap { language in
            guard let url = asset("Voice/\(language.rawValue)/\(key).m4a") else { return nil }
            return VoiceClip(url: url, language: language)
        }
    }

    enum ContentError: LocalizedError {
        case missing, invalid, tooLarge
        var errorDescription: String? {
            switch self {
            case .missing:
                return "找不到 story.json。请把配套的 Content 文件夹放到此应用的“文件”目录中。"
            case .invalid:
                return "无法解析 story.json。请检查文件是否完整，或移走刚导入的版本后重试。"
            case .tooLarge:
                return "故事文件过大，请检查导入的 story.json。"
            }
        }
    }

    func readStory() throws -> StoryIndex {
        guard let file = asset("story.json") else { throw ContentError.missing }
        let size = try files.attributesOfItem(atPath: file.path)[.size] as? NSNumber
        guard (size?.intValue ?? 0) <= 192 * 1024 * 1024 else { throw ContentError.tooLarge }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let decoded: Story
        do {
            decoded = try JSONDecoder().decode(Story.self, from: data)
        } catch {
            throw ContentError.invalid
        }
        return try StoryIndex(story: decoded)
    }

    /// Small, independent, atomically replaced save files. One damaged slot never wipes the others.
    func read<T: Decodable>(_ type: T.Type, from key: String) -> T? {
        let path = storage.appendingPathComponent(key + ".json")
        guard let data = try? Data(contentsOf: path) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func write<T: Encodable>(_ value: T, to key: String) throws {
        let data = try JSONEncoder().encode(value)
        try files.createDirectory(at: storage, withIntermediateDirectories: true)
        try data.write(to: storage.appendingPathComponent(key + ".json"), options: .atomic)
    }
}
