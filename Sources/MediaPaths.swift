import Foundation

struct InstalledStory: Codable, Identifiable, Sendable {
    let id: String
    let title: String
    let chapterCount: Int
    let versions: [UUID]
    let usesFolder: Bool

    func folders(in storage: URL) -> [URL] {
        versions.map { storage.appendingPathComponent($0.uuidString, isDirectory: true) }
    }
}

struct StoryCatalog: Codable, Sendable {
    var selected: String?
    var works: [InstalledStory] = []
    var current: InstalledStory? { works.first { $0.id == selected } }
}

/// The app reads data only. Filenames in an imported script are never commands or URLs.
struct MediaPaths: Sendable {
    var files: FileManager { .default }
    let documents: URL
    let packaged: URL
    let storage: URL
    let installed: [URL]
    let catalog: StoryCatalog
    let usesFolder: Bool

    init(documents: URL, packaged: URL, storage: URL,
         catalog: StoryCatalog? = nil, folders: [URL]? = nil, usesFolder: Bool? = nil) {
        self.documents = documents
        self.packaged = packaged
        self.storage = storage
        let current = catalog ?? Self.catalog(in: storage)
        self.catalog = current
        self.installed = folders ?? current.current?.folders(in: storage) ?? []
        self.usesFolder = usesFolder ?? current.current?.usesFolder ?? true
    }

    static func application() throws -> MediaPaths {
        let files = FileManager.default
        let docs = try files.url(for: .documentDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true)
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        let bundle = AssetDepot.resources
        return MediaPaths(documents: docs, packaged: bundle.appendingPathComponent("Content"),
                          storage: support.appendingPathComponent("Reader", isDirectory: true))
    }

    var contentRoots: [URL] {
        if usesFolder {
            return installed + [documents.appendingPathComponent("Content"), documents, packaged]
        }
        return installed
    }

    func using(_ folders: [URL], usesFolder: Bool) -> MediaPaths {
        MediaPaths(documents: documents, packaged: packaged, storage: storage,
                   catalog: catalog, folders: folders, usesFolder: usesFolder)
    }

    func mounting(_ catalog: StoryCatalog) -> MediaPaths {
        MediaPaths(documents: documents, packaged: packaged, storage: storage, catalog: catalog)
    }

    static func catalog(in storage: URL) -> StoryCatalog {
        (try? ProfileStore(root: storage).read(StoryCatalog.self, from: "packages")) ?? StoryCatalog()
    }

    func activate(_ id: String?) throws -> (MediaPaths, StoryIndex) {
        var changed = catalog
        changed.selected = id
        if id != nil && changed.current == nil { throw ReaderError.foreignPatch }
        let next = mounting(changed)
        let index = try next.readStory()
        if let id, id != index.story.projectID { throw ReaderError.foreignPatch }
        _ = try ReaderCore(index: index)
        try write(changed, to: "packages")
        return (next, index)
    }

    var hasLooseStory: Bool {
        using([], usesFolder: true).asset("story.json") != nil
    }

    func saveArea(for project: String) -> MediaPaths {
        let folder = storage.appendingPathComponent("Saves", isDirectory: true)
        let safeID = Story.validID(project) ? project : "legacy"
        return MediaPaths(documents: documents, packaged: packaged,
                          storage: folder.appendingPathComponent(safeID, isDirectory: true),
                          catalog: StoryCatalog())
    }

    // Accept only local, relative media paths. Do not follow symlinks outside a content root.
    func asset(_ relative: String, roots: [URL]? = nil) -> URL? {
        guard !relative.isEmpty, relative.utf8.count < 1024,
              relative.rangeOfCharacter(from: .controlCharacters) == nil,
              !relative.contains("\\"), !relative.contains(":"),
              relative.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else { return nil }
        for root in roots ?? contentRoots {
            let file = root.appendingPathComponent(relative)
            var isDirectory: ObjCBool = false
            guard files.fileExists(atPath: file.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { continue }
            let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
            let resolvedFile = file.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedFile.path.hasPrefix(resolvedRoot.path + "/") else { continue }
            // A folder alias within this root can still point at the other language.
            if relative.hasPrefix("Voice/"), resolvedFile.path != resolvedRoot.path + "/" + relative { continue }
            return resolvedFile
        }
        return nil
    }

    static func validGraphic(_ path: String) -> Bool {
        let parts = path.split(separator:"/", omittingEmptySubsequences:false)
        return parts.first == "Art" && parts.count >= 2 && parts.count <= 8
            && !path.contains("\\") && !path.contains(":") && path.utf8.count <= 768
            && path.rangeOfCharacter(from:.controlCharacters) == nil
            && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
            && ["png","jpg","jpeg","webp","heic","grd"].contains((path as NSString).pathExtension.lowercased())
    }

    func graphic(_ path: String?) -> URL? {
        guard let path, Self.validGraphic(path) else { return nil }
        return asset(path)
    }

    static func validFilm(_ path: String) -> Bool {
        path.range(of: #"^Movie/[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}\.mp4$"#, options:.regularExpression) != nil
            && path.rangeOfCharacter(from:.controlCharacters) == nil
    }
    func film(_ path: String) -> URL? {
        guard Self.validFilm(path) else { return nil }
        return asset(path)
    }

    static func validBonus(_ path: String) -> Bool {
        path.range(of:#"^Bonus/[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}\.(?:m4a|wav)\z"#, options:.regularExpression) != nil
    }

    func bonus(_ key: String) -> URL? {
        // The cue describes the source take. Each content root may have
        // an AAC edition or an original WAV from an older user import.
        let compact = "Bonus/\(key).m4a"
        guard Self.validBonus(compact) else { return nil }
        for root in contentRoots {
            if let url = asset(compact,roots:[root]) ?? asset("Bonus/\(key).wav",roots:[root]) {
                return url
            }
        }
        return nil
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

    private func editableVoiceRoot(_ root: URL) -> Bool {
        root != packaged && !installed.contains(root)
    }

    private func hasVoiceBytes(_ file: URL) -> Bool {
        guard let info=try? files.attributesOfItem(atPath:file.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let size=info[.size] as? NSNumber else { return false }
        return size.int64Value > 0
    }

    /// Keep language priority above folder priority. Retain lower-priority
    /// copies when a user recording might still fail to decode. Do not reopen
    /// prior revisions underneath the first sealed version of a take.
    private func appendClips(_ key: String, language: VoiceLanguage, firstOnly: Bool, to result: inout [VoiceClip]) {
        guard (1...160).contains(key.utf8.count), key.utf8.allSatisfy({ byte in
            (48...57).contains(byte) || (65...90).contains(byte) ||
            (97...122).contains(byte) || byte == 45 || byte == 46 || byte == 95
        }) else { return }
        let name="Voice/\(language.rawValue)/\(key).m4a"
        for root in contentRoots {
            guard let url=asset(name,roots:[root]) else {
                // An invalid installed slot is a mask, never permission to revive an older take.
                if installed.contains(root), files.fileExists(atPath:root.appendingPathComponent(name).path) { return }
                continue
            }
            let editable=editableVoiceRoot(root)
            guard hasVoiceBytes(root.appendingPathComponent(name)) else {
                if editable { continue }
                return // An empty sealed override still masks earlier revisions.
            }
            let clip=VoiceClip(url:url,language:language)
            if !result.contains(clip) { result.append(clip) }
            if firstOnly || !editable { return }
        }
    }

    /// des1 timbre anchors are approved single-speaker Mandarin takes. Never
    /// try the other language if the named file is absent or has been masked.
    func roleClips(_ key:String) -> [VoiceClip] {
        clips(key,preferred:key.hasPrefix("des1.") ? .zh:.ja,allowJapaneseFallback:false)
    }

    func hasRoleReference(_ key: String) -> Bool {
        // Match VoiceCacheFiles.Signature(reference:), including override fallthrough.
        roleClips(key).contains { clip in
            guard let info = try? files.attributesOfItem(atPath:clip.url.path),
                  let size = info[.size] as? NSNumber else { return false }
            return (1...8_388_608).contains(size.intValue)
        }
    }

    func voiceClip(_ key: String, language: VoiceLanguage) -> VoiceClip? {
        var result=[VoiceClip]()
        appendClips(key,language:language,firstOnly:true,to:&result)
        return result.first
    }

    func clips(_ key: String?, preferred: VoiceLanguage, allowJapaneseFallback: Bool = true) -> [VoiceClip] {
        guard let key else { return [] }
        var result=[VoiceClip]()
        appendClips(key,language:preferred,firstOnly:false,to:&result)
        if allowJapaneseFallback && preferred == .zh { appendClips(key,language:.ja,firstOnly:false,to:&result) }
        return result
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
        var decoded: Story
        do {
            decoded = try StoryDecoder.decode(data)
        } catch let issue as ReaderError {
            throw issue
        } catch {
            throw ContentError.invalid
        }
        var editable=Set<String>()
        let zh=chineseVoiceKeys { editable.insert($0) }
        let ja=japaneseNarrationKeys { editable.insert($0) }
        let authored = usesFolder && EmbeddedSpeech.required &&
            asset("story.json",roots:[packaged])?.path == file.path
        let supplements = try applyTranslations(to:&decoded, authored:authored, recordings:zh)
        let sources=VoiceSources(installed:installed,bundle:usesFolder ? packaged:nil,editable:editable)
        return try StoryIndex(story:decoded,chineseClips:zh,japaneseNarrationClips:ja,
                              voiceSources:sources,supplements:supplements)
    }

    /// The story index owns the set of recorded takes. A known take can
    /// skip a UI file lookup only for the same sealed content roots. Files
    /// entries always recheck the live path, as does actual playback.
    struct VoiceSources: Sendable {
        fileprivate let installed:[URL]
        fileprivate let bundle:URL?
        var castTable:URL? { bundle?.appendingPathComponent("Voice/CastReferences.tsv") }
        fileprivate let editable:Set<String>

        /// Display hints only. A new index owns a fresh set. No media is
        /// opened, and checking a row again never starts one task per frame.
        @MainActor final class VisibleRecordings {
            struct Item: Hashable, Sendable {
                let key: String
                let language: VoiceLanguage
            }
            private var documents: URL?
            private var answers: [Item:Bool] = [:]
            // A transient miss while the device is locked or a file is
            // protected cannot permanently hide Replay on this screen.
            // Recheck only on demand. No timers and no main-thread I/O.
            private var missingUntil: [Item:TimeInterval] = [:]
            private var pending: [Item:UInt64] = [:]
            private var revision: UInt64 = 0
            private var job: Task<Void,Never>?

            nonisolated init() {}
            deinit { job?.cancel() }

            func reset() {
                job?.cancel()
                job = nil
                pending.removeAll()
                answers.removeAll()
                missingUntil.removeAll()
                documents = nil
            }

            private func remember(_ item:Item,_ present:Bool?) {
                pending[item]=nil
                answers[item]=present
                missingUntil[item] = present == false ? ProcessInfo.processInfo.systemUptime+1 : nil
            }

            func settle(_ key:String, language:VoiceLanguage, paths:MediaPaths, present:Bool?) {
                guard documents == paths.documents else { return }
                let item=Item(key:key, language:language)
                guard pending[item] != nil || answers[item] != nil else { return }
                remember(item,present)
            }

            func presence(_ key:String, language:VoiceLanguage, paths:MediaPaths,
                          actual:Bool? = nil, changed:@escaping @MainActor () -> Void) -> Bool {
                if paths.documents != documents {
                    reset()
                    documents = paths.documents
                }
                let item=Item(key:key, language:language)
                if let actual {
                    remember(item,actual)
                    return actual
                }
                if answers[item] == true { return true }
                if let until=missingUntil[item], ProcessInfo.processInfo.systemUptime<until { return false }
                // Keep a previous negative hidden until the recheck really
                // succeeds. Only the first lookup may be optimistic.
                let hint=answers[item] ?? true
                guard pending[item] == nil else { return hint }
                revision &+= 1
                pending[item]=revision
                guard job == nil else { return hint }
                job=Task { [weak self] in
                    defer { if !Task.isCancelled { self?.job=nil } }
                    await Task.yield()
                    while !Task.isCancelled, let batch=self.map({ Array($0.pending.prefix(32)) }), !batch.isEmpty {
                        let absent=await Task.detached(priority:.utility) {
                            Set(batch.compactMap { item, _ in
                                paths.voiceClip(item.key,language:item.language)==nil ? item:nil
                            })
                        }.value
                        guard let self, !Task.isCancelled else { return }
                        var update=false
                        for (key,token) in batch where self.pending[key]==token {
                            let present = !absent.contains(key)
                            update = update || (self.answers[key] ?? true) != present
                            self.remember(key,present)
                        }
                        if update { changed() }
                    }
                }
                return hint
            }
        }
        let visible = VisibleRecordings()

        func reusable(_ known:String, in paths:MediaPaths) -> Bool {
            installed == paths.installed && bundle == (paths.usesFolder ? paths.packaged:nil) &&
                !editable.contains(known)
        }

        // A superseded installation must use the same priority and
        // sealed-version boundary as playback, even for empty overrides.
        func presence(of known:String, language:VoiceLanguage, in paths:MediaPaths) -> Bool? {
            guard reusable(known,in:paths) else { return nil }
            guard !installed.isEmpty else { return bundle != nil }
            return paths.voiceClip(known,language:language) != nil
        }
    }

    private func chineseVoiceKeys(_ mark:(String)->Void = { _ in }) -> Set<String> {
        voiceKeys(in:"Voice/zh",prefix:"",mark:mark)
    }

    private func japaneseNarrationKeys(_ mark:(String)->Void = { _ in }) -> Set<String> {
        // Enumerate once. Original clips already come from their explicit story keys.
        voiceKeys(in:"Voice/ja",prefix:"nar1.",also:"des1.",mark:mark)
    }

    private func voiceKeys(in directory:String,prefix:String,also:String? = nil,mark:(String)->Void = { _ in }) -> Set<String> {
        var keys = Set<String>()
        for root in contentRoots {
            let folder = root.appendingPathComponent(directory, isDirectory:true)
            let parent = root.resolvingSymlinksInPath().standardizedFileURL
            let resolved = folder.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path == parent.path + "/" + directory,
                  let names = try? files.contentsOfDirectory(atPath: resolved.path) else { continue }
            // Packaged and installed content was verified before activation.
            // Only the two editable Files roots can contain partial user copies.
            let editable = editableVoiceRoot(root)
            for name in names where name.hasSuffix(".m4a") {
                guard prefix.isEmpty || name.hasPrefix(prefix) || also.map({ name.hasPrefix($0) }) == true else { continue }
                if editable, !hasVoiceBytes(resolved.appendingPathComponent(name)) { continue }
                let key=String(name.dropLast(4))
                if editable { mark(key) }
                keys.insert(key)
            }
        }
        return keys
    }

    private struct Translation: Decodable {
        struct Edit: Decodable { let text: String?; let name: String? }
        let lines: [String: Edit]?
        let titles: [String: String]?
        struct RouteEdit: Decodable { let title: String?; let detail: String? }
        let routes: [String: [String: RouteEdit]]?
        let choices: [String: String]?
    }

    /// Translate labels without replacing the original keys used in bookmarks,
    /// script conditions, menu order or jump targets. Keep authored readings.
    private static func localizeChoices(_ labels: [String: String], in story: inout Story) throws {
        guard !labels.isEmpty, labels.allSatisfy({ key, value in
            key.clean != nil && key.utf8.count <= 512 && value.clean != nil && value.utf8.count <= 512
        }) else { throw ReaderError.invalidLocale("choices") }
        var unused = Set(labels.keys)
        func japanese(_ label: String, _ current: String?) -> String? {
            guard let value = labels[label] else { return current }
            unused.remove(label)
            return current?.clean == nil ? value : current
        }
        func translated(_ source: [Choice]) -> [Choice] {
            source.map { row in
                var copy = row
                copy.labelJa = japanese(row.label, row.labelJa)
                return copy
            }
        }
        for i in story.scenes.indices {
            guard var rows = story.scenes[i].choices else { continue }
            for j in rows.indices {
                let row = rows[j]
                rows[j].labelJa = japanese(row.label, row.labelJa)
            }
            story.scenes[i].choices = rows
        }
        if let indices = story.flow?.code.indices {
            for pc in indices {
                guard case let .menu(rows, preset, stop)? = story.flow?.code[pc] else { continue }
                story.flow?.code[pc] = .menu(translated(rows), preset: preset, stop: stop)
            }
        }
        if var menus = story.flow?.legacyMenus {
            for i in menus.indices {
                let row = menus[i]
                menus[i] = SavedMenu(stopKey: row.stopKey, choices: translated(row.choices))
            }
            story.flow?.legacyMenus = menus
        }
        guard unused.isEmpty else { throw ReaderError.invalidLocale("choices") }
    }

    /// Merge patches per field, oldest first. A newer name edit does not discard an older text edit.
    private func applyTranslations(to story: inout Story, authored:Bool,
                                   recordings:Set<String>) throws -> [String:NarrationCatalog.Supplement] {
        var supplements: [String:NarrationCatalog.Supplement] = [:]
        var edits: [(URL, Bool, Bool)] = []
        for root in contentRoots.reversed() {
            for language in ["zh", "ja"] {
                // The bundled Japanese additions address only this packaged
                // story. An imported story can reuse IDs for unrelated lines.
                if language == "ja", root == packaged, EmbeddedSpeech.required, !authored { continue }
                if let url = asset("Locales/\(language).json", roots: [root]) {
                    edits.append((url, language == "ja", authored && root == packaged))
                }
            }
        }
        guard !edits.isEmpty else { return [:] }
        var rows: [String: Address] = [:]
        var chapters: [String: Int] = [:]
        for (si, scene) in story.scenes.enumerated() where scene.included {
            chapters[scene.id] = si
            for (row, line) in scene.lines.enumerated() {
                rows[line.id] = Address(scene: si, row: row)
            }
        }
        let project = story.projectID
        for (url, japanese, sealed) in edits {
            let attrs = try files.attributesOfItem(atPath: url.path)
            guard let bytes = attrs[.size] as? NSNumber, bytes.intValue < 64 * 1024 * 1024 else {
                throw ContentError.tooLarge
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let changes = try JSONDecoder().decode(Translation.self, from: data)
            guard changes.titles?.isEmpty == false || changes.lines?.isEmpty == false
                    || changes.routes?.isEmpty == false || changes.choices?.isEmpty == false else {
                throw ReaderError.invalidLocale(url.lastPathComponent)
            }
            if let labels = changes.choices {
                guard japanese else { throw ReaderError.invalidLocale("choices") }
                try Self.localizeChoices(labels, in: &story)
            }
            for (key, title) in changes.titles ?? [:] {
                guard let si = chapters[key], title.clean != nil else { throw ReaderError.invalidLocale(key) }
                if japanese { story.scenes[si].titleJa = title }
                else { story.scenes[si].title = title }
            }
            // A translated caption must not change a route ID, conditions,
            // branch targets, choice offsets or the original bookmark text.
            for (sceneID, edits) in changes.routes ?? [:] {
                guard japanese, !edits.isEmpty, let si = chapters[sceneID],
                      var routes = story.scenes[si].routes, edits.count <= routes.count else {
                    throw ReaderError.invalidLocale(sceneID)
                }
                var applied = 0
                for i in routes.indices {
                    let id = routes[i].id
                    guard let edit = edits[id] else { continue }
                    guard edit.title != nil || edit.detail != nil else { throw ReaderError.invalidLocale(id) }
                    if let title = edit.title {
                        guard title.clean != nil, title.utf8.count <= 1024 else { throw ReaderError.invalidLocale(id) }
                        routes[i].titleJa = title
                    }
                    if let detail = edit.detail {
                        guard detail.clean != nil, detail.utf8.count <= 8192 else { throw ReaderError.invalidLocale(id) }
                        routes[i].detailJa = detail
                    }
                    applied += 1
                }
                guard applied == edits.count else { throw ReaderError.invalidLocale(sceneID) }
                story.scenes[si].routes = routes
            }
            for (key, change) in changes.lines ?? [:] {
                guard let address = rows[key], change.text != nil || change.name != nil else {
                    throw ReaderError.invalidLocale(key)
                }
                let si = address.scene
                let ri = address.row
                if let text = change.text {
                    guard text.clean != nil else { throw ReaderError.invalidLocale(key) }
                    if japanese {
                        if sealed, let pair=NarrationCatalog.Supplement(project:project,
                                line:story.scenes[si].lines[ri],text:text,recordings:recordings) {
                            supplements[key]=pair
                        }
                        story.scenes[si].lines[ri].replaceJapanese(text)
                    } else { story.scenes[si].lines[ri].zh = text }
                }
                if let name = change.name {
                    guard name.clean != nil else { throw ReaderError.invalidLocale(key) }
                    if japanese { story.scenes[si].lines[ri].nameJa = name }
                    else { story.scenes[si].lines[ri].name = name }
                }
            }
        }
        return supplements
    }

    /// Small, independent, atomically replaced save files. One damaged slot never wipes the others.
    func read<T: Decodable>(_ type: T.Type, from key: String) -> T? {
        try? ProfileStore(root: storage).read(type, from: key)
    }

    func write<T: Codable>(_ value: T, to key: String) throws {
        try ProfileStore(root: storage).write(value, to: key)
    }
}
