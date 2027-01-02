import Foundation

/// Only human-editable copies live under Documents. Live checkpoints use a private directory.
struct ProfileDocuments: Sendable {
    enum Issue: LocalizedError {
        case invalid, foreign, changed, incomplete, tooLarge, duplicate, unsupported, occupied

        var errorDescription: String? {
            switch self {
            case .invalid: return "文件格式或数值有误，原文件和当前进度均已保留。"
            case .foreign: return "这份文件属于另一部作品。"
            case .changed: return "设置文件已在别处修改。重新载入设置后再试。"
            case .incomplete: return "文件尚未写完或已损坏，请重新选取完整的文件。"
            case .tooLarge: return "单条记录超过读取上限。"
            case .duplicate: return "备份中存在重复的存档位置。"
            case .unsupported: return "此文件的格式版本暂不受支持。"
            case .occupied: return "原位置已有文件，未覆盖任何存档。"
            }
        }
    }

    let project: String
    let root: URL
    let readerFeatures: ReaderFeatures
    var settingsURL: URL { root.appendingPathComponent("设置.json") }
    var exports: URL { root.appendingPathComponent("存档", isDirectory: true) }
    private let documents: URL

    init(paths: MediaPaths, project: String, readerFeatures: ReaderFeatures = ReaderFeatures()) throws {
        guard Story.validID(project), project != ".", project != ".." else { throw Issue.invalid }
        self.project = project
        self.readerFeatures = readerFeatures
        documents = paths.documents.standardizedFileURL
        root = documents.appendingPathComponent("游戏数据", isDirectory: true)
            .appendingPathComponent(project, isDirectory: true)
    }

    func prepare() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        for folder in [root.deletingLastPathComponent(), root, exports] {
            if !fm.fileExists(atPath: folder.path) {
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { throw Issue.invalid }
        }
        func install(_ name: String, _ text: @autoclosure () -> String) throws {
            let item = root.appendingPathComponent(name)
            func occupied(_ url: URL) -> Bool {
                fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
            }
            guard !occupied(item) else { return }
            try Self.access(item, writing: true) { url in
                guard !occupied(url) else { return }
                try Data(text().utf8).write(to: url, options: [.withoutOverwriting])
            }
        }
        try install("使用说明.txt", notes)
        // Earlier releases already installed a copy of 使用说明.txt. Keep the
        // player's existing file intact and deliver the new keys separately.
        try? install("语言与存储.txt", Self.languageAndStorage)
        // The notice remains in the binary even if Files is temporarily unavailable.
        // Failure to export this convenience copy must never block a save.
        try? install("开源许可.txt", Self.thirdPartyNotices)
    }

    /// File coordination may suspend. Call only on a background queue.
    static func access<T>(_ url: URL, writing: Bool, _ body: (URL) throws -> T) throws -> T {
        #if os(iOS) || os(macOS)
        let coordinator = NSFileCoordinator()
        var result: Result<T, Error>?
        var problem: NSError?
        if writing {
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &problem) { value in
                result = Result { try body(value) }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &problem) { value in
                result = Result { try body(value) }
            }
        }
        if let problem { throw problem }
        guard let result else { throw Issue.incomplete }
        return try result.get()
        #else
        return try body(url)
        #endif
    }

    private struct Document: Codable {
        let format: Int
        let project: String
        let settings: Preferences
    }

    struct Selection: Sendable {
        let value: Preferences
        let bytes: Data
    }

    func encode(_ preferences: Preferences, flags: [Int: Bool]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let full = preferences.expanded(flags: flags, features: readerFeatures)
        return try encoder.encode(Document(format: 1, project: project, settings: full))
    }

    private func read(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { throw Issue.invalid }
        guard let size = attrs.fileSize, size <= 4 * 1024 * 1024 else { throw Issue.tooLarge }
        return try Data(contentsOf: url)
    }

    /// Use known-good preferences when the document is absent. Preserve malformed edits for repair.
    func load(defaults: Preferences, flags: [Int: Bool], japanese: Bool) throws -> Selection {
        try prepare()
        let existing: Data? = FileManager.default.fileExists(atPath: settingsURL.path)
            ? try Self.access(settingsURL, writing: false) { try read($0) } : nil
        guard let existing else {
            var initial = defaults.configured(for:readerFeatures)
            initial.refreshLanguage(hasJapanese: japanese)
            let bytes = try publish(initial, flags: flags, replacing: nil)
            return Selection(value: initial, bytes: bytes)
        }
        guard let doc = try? JSONDecoder().decode(Document.self, from: existing) else { throw Issue.invalid }
        guard doc.format == 1 else { throw Issue.unsupported }
        guard doc.project == project else { throw Issue.foreign }
        var value = doc.settings
        try value.checkDocument(flags: flags, features:readerFeatures)
        value = value.configured(for:readerFeatures)
        value.sanitize(hasJapanese: japanese)
        return Selection(value: value, bytes: existing)
    }

    /// Compare and replace within the same coordinated access. A stale game session
    /// never overwrites a newer edit from the Files app or a text editor.
    func publish(_ prefs: Preferences, flags: [Int: Bool], replacing base: Data?,
                 willReplace: ((Data) throws -> Void)? = nil) throws -> Data {
        try prepare()
        let bytes = try encode(prefs, flags: flags)
        return try Self.access(settingsURL, writing: true) { url in
            guard try read(url) == base else { throw Issue.changed }
            try willReplace?(bytes)
            if bytes != base { try bytes.write(to: url, options: .atomic) }
            return bytes
        }
    }

    private static let languageAndStorage = """
    在 iOS「设置」中打开本应用，选择默认游戏语言。各作品首次使用时，菜单、字幕和配音都跟随它。选择双语时默认使用中文配音。
    在游戏内选定字幕或配音语言后，本作会分别记住这些选择。字幕开启「跟随默认游戏语言」、配音选回「跟随默认」后，相应选项才会再次跟随系统设置。
    在本作「设置.json」中，subtitles 可填 zh、ja 或 both。将 languageSource 设为 manual 可固定该值，
    设成与 subtitles 相同的值则跟随默认语言。启动时采纳有效的修改，其他作品的设置不变。

    在「资源管理」的「存储管理」查看和清理可移除副本及私有语音缓存。
    端侧生成的配音只缓存为文件，最多 3,000 条。容量上限根据可用空间和系统负载在 30–100 MB 间调整。清理时保留正在使用的配音、内置资源和存档。
    「文件」中本应用的 Models 文件夹用于模型源包，Content 用于扩展脚本包，游戏数据下的分作存档文件夹用于备份。
    """

    private static let thirdPartyNotices = """
    本应用的离线语音引擎改编自 TinyTrashLabs/gloam-voice-studio 的 QwenANE 组件。
    原始修订为 52fde7611153e251c08986c1a4326c7b7c794ac0。
    改动包括说话人向量、分句与语调处理、缓存、内存保护和平台适配。

    MIT License

    Copyright (c) 2026 TinyTrashLabs

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

    语音模型来源

    内置模型及独立导入包使用 TinyTrashLabs 转换的 Qwen/Qwen3-TTS-12Hz-0.6B-Base。
    其中 upMall 的四份固定尺寸模型描述来自 TinyTrashLabs 的 1.7B 转换包，使用与 0.6B 版本相同的原始权重。
    主解码、子码预测与两层文本投影的五份参数由官方 Qwen/Qwen3-TTS-12Hz-0.6B-Base 转换。
    官方参数修订为 5d83992436eae1d760afd27aff78a71d676296fc，主解码和子码使用 FP16，文本投影使用 FP32。
    该模型采用 Apache License 2.0。模型包内 LICENSE 和 README.md 保留原文。
    上述许可仅适用于各自的组件，不包含游戏的剧情、美术、音乐和录音。
    """

    private var notes: String {
        var help = [readerFeatures.independentConfirmations == nil
            ? "quickConfirmations    save 控制新增编号快速存档，load 控制快速读取。默认关闭确认"
            : "quickConfirmations    save 控制新增编号快速存档，load 控制快速读取。两项均独立于普通存读"]
        if readerFeatures.resumeAfterChoice != nil {
            help.append("gameSwitches.resumeAutomatic、resumeSkip    选择后是否继续自动阅读或按钮快进")
        }
        if readerFeatures.animations != nil {
            help.append("gameSwitches.animations    是否从下一段开始播放动画")
        }
        if readerFeatures.fades != nil {
            help.append("gameSwitches.fades    是否使用画面淡入淡出")
        }
        if readerFeatures.messageStyle != nil {
            help.append("gameValues.textPreset    原作文字速度 1 至 10 的整数，默认 7，第 10 档立即显示。自定时删去 textPreset，改用 textMS（每字 0 至 100 毫秒）。两项只能保留一项。autoMS 为配音结束后等待的毫秒数，范围 0 至 8500。")
        }
        if readerFeatures.countdown {
            help.append("gameSwitches.countdown    是否显示原作倒数提示。默认关闭。提示只出现在阅读界面，存图不包含提示。")
        }
        return """
    游戏数据

    进入 iOS「文件」的「我的 iPhone」或「我的 iPad」，在本应用的「游戏数据」中找到当前作品。
    先把游戏切到后台，用支持 JSON 的编辑器打开「设置.json」。保存后回到游戏，或在资源管理中重新载入。
    请用 UTF-8 保存，保留 format、project、引号和英文标点。数字与 true、false 不加引号。
    格式错误时游戏保留上次有效设置，不会覆盖你编辑的文件。移走该文件再回游戏可重新生成。
    更改画面输出、帧率、MetalFX、HDR 和性能显示请用系统「设置」内的应用页面。
    离线语音引擎使用的开源组件与许可见同目录的「开源许可.txt」。

    settings
    subtitles    zh 中文、ja 日文、both 双语。languageSource 为 manual 时仅本作使用此语言，跟随默认时与 subtitles 相同。
    voice    ja 日语、zh 中文。已有录音优先。中文未就绪时，有同句日语原声才会回退。
    在本机补配日语须有该句日文并符合生成条件。角色台词还需要匹配的同角色录音，旁白使用独立声线。
    textSize    字号 16 至 32
    face    song 宋体、hei 黑体、rounded 圆体
    useMarginText    true 边栏台词、false 画内台词
    speed    语音和自动播放速度 0.5 至 2
    volume、musicVolume、effectVolume    配音、配乐、音效音量，均为 0 至 1
    perSpeaker    每位角色的语言。actorGains 是独立音量。pitchOffsets 的调音单位为半音，范围 -4 至 4
    channelGains  原作配音声道 1 至 255 分别保存音量，取值 0 至 1。声道 0 使用 gameValues.others。actorGains 保留单独的角色微调。
    swipes、doubleTapAuto、holdSkip、skipUnread、haptics    滑动、双击自动、长按快进、跳过未读、触觉反馈
    gameSwitches    配音、字幕、操作和画面开关。gameValues 中 textMS、autoMS、insertMS 均为毫秒
    gameValues      margin 和 overlay 分别对应边栏和叠加。Frame 调底板，Border 调外框，Controls 调按钮
    decisions    选项预设。0 为第一项，1 为第二项，-1 为每次询问
    confirmations    各操作是否询问。toggles 是本作品的画面开关
    \(help.joined(separator:"\n"))
    installedFont    已选本机字体的 PostScript 名称。设备缺少该字体时沿用 face，选择内置字体可清除此项

    存档
    进入「资源管理」选择「导出存档」。复制存档文件夹中的 .vnsave 文件到另一设备或其他安全位置。
    在同一作品选择「导入存档」。导入只增加档位，保留当前进度和原有存档。最新进度和快速存档也会转成可读档位。
    「设置.json」需另行复制。升级前请将这两类文件备份到本应用文件夹之外。删除应用也可能删除应用内文件。
    """
    }
}

/// A slider publishes every value to the mixer. Persist a private snapshot once
/// the gesture settles, with a deadline for long, continuous adjustments.
/// Keep a single timer and the original project key. An explicit flush cancels
/// the timer before committing, so old callbacks cannot overwrite a new edit.
@MainActor
final class PreferencesWriteback {
    /// Store the exact source version beside the ordinary preference fields.
    /// Existing private decoders ignore the extra key. Files exports never
    /// receive this metadata and old records continue to prefer the document.
    private struct Receipt: Codable { let editableSources: [Data] }
    private struct Snapshot: Encodable {
        let value: Preferences
        let receipt: Receipt
        func encode(to encoder: Encoder) throws {
            try value.encode(to:encoder)
            try receipt.encode(to:encoder)
        }
    }

    static func sources(from data: Data?) -> [Data] {
        guard let data, let receipt = try? ProfileStore.decode(Receipt.self,from:data),
              (1...2).contains(receipt.editableSources.count),
              receipt.editableSources.allSatisfy({ $0.count == 32 }) else { return [] }
        return receipt.editableSources
    }

    private struct Change {
        let key: String
        let value: Preferences
        let limit: TimeInterval
        let deadline: TimeInterval
    }
    private let write: (String, Data) -> Void
    var sourcesForKey: ((String) -> [Data])?
    private var pending: Change?
    private var timer: Task<Void, Never>?

    init(write: @escaping (String, Data) -> Void = { UserDefaults.standard.set($1, forKey:$0) }) {
        self.write = write
    }

    func submit(_ value: Preferences, key: String, immediate: Bool = false) {
        if let pending, pending.key != key { flush() }
        let now = ProcessInfo.processInfo.systemUptime
        let limit = pending?.limit ?? now + 1
        pending = Change(key:key, value:value, limit:limit, deadline:min(limit, now + 0.16))
        if immediate || now >= limit { flush(); return }
        guard timer == nil else { return }
        timer = Task { [self] in
            while !Task.isCancelled, let change = pending {
                let delay = change.deadline - ProcessInfo.processInfo.systemUptime
                if delay <= 0 { flush(); return }
                do { try await Task.sleep(nanoseconds:UInt64(delay * 1_000_000_000)) }
                catch { return }
            }
        }
    }

    func flush() {
        timer?.cancel()
        timer = nil
        guard let change = pending else { return }
        pending = nil
        if let versions = sourcesForKey?(change.key), !versions.isEmpty,
           let data = try? ProfileStore.encode(Snapshot(value:change.value, receipt:Receipt(editableSources:versions))) {
            write(change.key, data)
            return
        }
        if let data = try? ProfileStore.encode(change.value) { write(change.key, data) }
    }
}

/// All mutations are isolated to a serial worker, independent of the checkpoint queue.
/// One short burst of slider updates results in a single coordinated write.
final class SettingsFile: @unchecked Sendable {
    private let queue = DispatchQueue(label: "reader.files.preferences", qos: .utility)
    private let docs: ProfileDocuments
    private let flags: [Int: Bool]
    private let japanese: Bool
    private var baseline: Data?
    private var pending: (value:Preferences, ticket:UInt64)?
    private var recovery: [Data]

    // Only the ticket and up to two SHA-256 digests cross queues. Never hold
    // this lock while encoding, waiting for a coordinator or touching storage.
    private let gate = NSLock()
    private var revision: UInt64 = 0
    private var versions = [Data]()
    private struct Superseded: Error {}

    var sources: [Data] {
        gate.lock(); defer { gate.unlock() }
        return versions.isEmpty ? recovery : versions
    }

    /// A failed cold open has not resolved whether the public file is still
    /// the version named by the private checkpoint. Keep those receipts
    /// through subsequent launches until a read or replacement succeeds.
    var unresolvedSources: [Data] {
        gate.lock(); defer { gate.unlock() }
        return recovery
    }

    private func ticket(advancing:Bool = false) -> UInt64 {
        gate.lock(); defer { gate.unlock() }
        if advancing { revision &+= 1 }
        return revision
    }

    /// A user can deliberately restore a backup with the same bytes as our
    /// previous baseline. Bind a settled receipt to that file's generation,
    /// not just its content. No file metadata leaves this worker.
    private func observedVersion(_ digest:Data) -> Data {
        guard let facts = try? FileManager.default.attributesOfItem(atPath:docs.settingsURL.path),
              let date = facts[.modificationDate] as? Date else { return digest }
        let node = (facts[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        var stamp = digest
        stamp.append(contentsOf:"\(node)/\(date.timeIntervalSinceReferenceDate.bitPattern)".utf8)
        #if os(Windows)
        // Foundation on NTFS can return the same low file index after a
        // replacement. A restored timestamp must not hide the new file.
        if let created = facts[.creationDate] as? Date {
            stamp.append(contentsOf:"/\(created.timeIntervalSinceReferenceDate.bitPattern)".utf8)
        }
        #endif
        return (try? SaveTransfer.checksum(stamp)) ?? digest
    }

    private func accept(_ data: Data, version: Data) {
        baseline = data
        // A valid first open may supersede an edit queued while the
        // document was inaccessible. Never replay it over a Files edit.
        pending = nil
        gate.lock()
        versions = [version]
        recovery = []
        gate.unlock()
    }

    init(_ docs: ProfileDocuments, flags: [Int: Bool], japanese: Bool, recovery:[Data] = []) {
        self.docs = docs
        self.flags = flags
        self.japanese = japanese
        self.recovery = recovery
    }

    private func load(_ fallback:Preferences, at start:UInt64) throws -> Preferences {
        let selection = try docs.load(defaults:fallback, flags:flags, japanese:japanese)
        let digest = try SaveTransfer.checksum(selection.bytes)
        let version = observedVersion(digest)
        // The second entry exists only while an atomic replacement is in
        // flight. Its destination file identity is not yet available.
        let receipts = unresolvedSources
        let restore = receipts.first == version || (receipts.count == 2 && receipts.last == digest)
        // An intervening Files edit wins. If a UI mutation raced a refresh,
        // do not let its stale snapshot acquire the newer document as its base.
        if baseline == nil && start != ticket() { throw Superseded() }
        if let baseline, selection.bytes != baseline, start != ticket() {
            throw ProfileDocuments.Issue.changed
        }
        if restore && selection.value != fallback,
           try docs.encode(selection.value,flags:flags) != docs.encode(fallback,flags:flags) {
            let bytes = try docs.publish(fallback,flags:flags,replacing:selection.bytes)
            accept(bytes,version:observedVersion(try SaveTransfer.checksum(bytes)))
            return fallback
        }
        accept(selection.bytes,version:version)
        return selection.value
    }

    func open(_ fallback: Preferences) async throws -> Preferences {
        let start = ticket()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    if pending != nil { try commit() }
                    continuation.resume(returning:try load(fallback,at:start))
                } catch ProfileDocuments.Issue.changed {
                    // An external edit raced the debounce. It wins if it is a valid document.
                    pending = nil
                    do {
                        continuation.resume(returning:try load(fallback,at:start))
                    } catch { continuation.resume(throwing: error) }
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func commit() throws {
        guard let pending, let baseline else { return }
        let previous = sources
        var published: Data?
        do {
            let bytes = try docs.publish(pending.value, flags:flags, replacing:baseline) { [self] data in
                let digest = try SaveTransfer.checksum(data)
                gate.lock(); defer { gate.unlock() }
                guard revision == pending.ticket else { throw Superseded() }
                // A newer private snapshot may land on either side of this
                // atomic replace. Only these two exact versions can be ours.
                published = digest
                if data != baseline { versions.append(digest) }
            }
            guard let published else { throw ProfileDocuments.Issue.incomplete }
            accept(bytes,version:observedVersion(published))
        } catch is Superseded {
            self.pending = nil
        } catch {
            gate.lock()
            versions = previous
            gate.unlock()
            // A transient error keeps the pending edit available for retry.
            throw error
        }
    }

    func flushPending() {
        queue.async { [self] in
            guard pending != nil else { return }
            do { try commit() }
            catch ProfileDocuments.Issue.changed { pending = nil }
            catch { /* The private copy remains available on a failed write. */ }
        }
    }

    func submit(_ value: Preferences,
                onError: @escaping @Sendable (String) -> Void) {
        let id = ticket(advancing:true)
        queue.async { [self] in
            guard id == ticket() else { return }
            pending = (value,id)
            queue.asyncAfter(deadline: .now() + 0.24) { [self] in
                guard id == ticket() else { return }
                do { try commit() }
                catch { onError(error.localizedDescription) }
            }
        }
    }
}


// MARK: - Offline resource modules (generated v1)
// 6bc11b08f9d2af2c18efd88bc5da18fd1a816d78e8d7edd3ce0ad095e0c13461
#if os(iOS)

// MARK: - AssetPreparation
import Foundation
import Darwin

/// Checkpoints cover completed clone batches only. An interrupted tail can be
/// replayed without reading the preceding media or storing a second full copy.
struct AssetPreparation {
    private struct Cursor: Codable {
        let owner: String
        let completed: Int
        let bytes: Int64
        var approval: AssetCopyOffer?
    }

    let files: AssetFiles
    let meter: AssetMeter
    let package: URL
    let owner: String
    var approval: AssetCopyOffer?

    /// Foundation can use APFS cloning itself. It can also fall back to a
    /// physical copy, so only call it after approval for this install.
    /// The single partial file lives outside Content and never becomes live.
    private func prepareSeparately(_ entry: AssetEntry, to destination: URL, temporary: URL) throws {
        let original = files.content(package).appendingPathComponent(entry.path)
        let fm = FileManager.default
        guard try AssetFiles.status(original) == entry.bytes,
              try AssetFiles.status(destination) == nil else { throw AssetFault.damaged }
        try Task.checkCancellation()
        var published = false
        defer { if !published { try? fm.removeItem(at: temporary) } }
        try fm.copyItem(at: original, to: temporary)
        let readback = try AssetIndex.file(temporary)
        guard readback.bytes == entry.bytes, readback.sha256 == entry.sha256 else {
            throw AssetFault.damaged
        }
        try Task.checkCancellation()
        try files.move(temporary, destination)
        published = true
    }

    func stage(_ entries: [AssetEntry], in folder: URL, full: Bool) throws {
        let marker = folder.appendingPathComponent("Cursor.plist")
        if try AssetFiles.directory(folder) {
            // A new product build must never resume an older install's cursor.
            let saved = try? AssetFiles.load(Cursor.self, marker)
            if saved?.owner != owner { try files.discard(folder) }
        }
        let inbox = files.content(folder)
        try AssetClone.makeDirectory(folder)
        try AssetClone.makeDirectory(inbox)
        let count = entries.count
        let bytes = entries.reduce(Int64(0)) { $0 + $1.bytes }
        let initial: Cursor
        let resuming = try AssetFiles.status(marker) != nil
        if resuming {
            initial = try AssetFiles.load(Cursor.self, marker)
            guard initial.owner == owner, (0...count).contains(initial.completed),
                  entries.prefix(initial.completed).reduce(Int64(0), { $0 + $1.bytes }) == initial.bytes
            else { throw AssetFault.damaged }
        } else {
            initial = Cursor(owner: owner, completed: 0, bytes: 0)
            try AssetFiles.save(initial, marker)
        }

        func publish(_ done: Int, _ length: Int64) {
            // APFS clone cost is primarily per-file. Payload verification also
            // streams the changed bytes, so large clips carry more weight.
            let byFile = Double(done) / Double(max(1, count))
            let byByte = bytes > 0 ? Double(length) / Double(bytes) : byFile
            let share = full ? byFile : (byFile + byByte) * 0.5
            let lower = full ? 0.06 : 0.14
            meter.mark(.preparing, done, count, length, bytes, lower + (full ? 0.90 : 0.61) * share)
        }

        var done = initial.completed
        var length = initial.bytes
        let temporary = folder.appendingPathComponent("Preparing.part")
        if try AssetFiles.status(temporary) != nil { try FileManager.default.removeItem(at: temporary) }
        let consent = initial.approval ?? approval
        if let consent {
            guard consent.covers(owner, done:done, count:count, bytes:bytes-length),
                  consent.remaining == entries.dropFirst(consent.completed).reduce(Int64(0), { $0 + $1.bytes })
            else { throw AssetFault.invalid }
            // Persist a one-install choice with the same cursor, so a
            // background expiration never makes the player repeat it.
            if initial.approval == nil {
                try AssetFiles.save(Cursor(owner:owner, completed:done, bytes:length, approval:consent), marker)
            }
        }
        publish(done, length)
        guard done < count else { return }
        var copier = try AssetClone(from: files.content(package), to: inbox)
        var checkpoint = done
        func persist() throws {
            if done > checkpoint {
                try AssetFiles.save(Cursor(owner: owner, completed: done, bytes: length, approval:consent), marker)
                checkpoint = done
            }
        }
        // On OS cancellation, flush just one small cursor, never a media file.
        defer { try? persist() }
        while done < count {
            try Task.checkCancellation()
            let entry = entries[done]
            try autoreleasepool {
                // At most one uncheckpointed group can survive termination.
                // Reuse any complete entry after checking its actual bytes.
                // Never overwrite a link or blindly trust a same-sized file.
                if resuming && done - initial.completed < 256,
                   try files.contains(entry, in: inbox) {
                    let path = inbox.appendingPathComponent(entry.path)
                    let checked = try AssetIndex.file(path)
                    if checked.bytes == entry.bytes && checked.sha256 == entry.sha256 { return }
                    try FileManager.default.removeItem(at: path)
                }
                do {
                    try copier.share(entry.path, bytes: entry.bytes)
                } catch AssetFault.cloneUnavailable(let code) {
                    guard consent != nil else {
                        try persist()
                        throw AssetFault.approval(AssetCopyOffer(owner:owner, completed:done,
                            remaining:bytes-length, files:count-done, code:code))
                    }
                    // Each file still gets its own chance to share blocks.
                    // Only this rejected entry can incur extra payload bytes.
                    try prepareSeparately(entry, to:inbox.appendingPathComponent(entry.path), temporary:temporary)
                    return
                }
                if !full {
                    let check = try AssetIndex.file(inbox.appendingPathComponent(entry.path))
                    guard check.bytes == entry.bytes, check.sha256 == entry.sha256 else {
                        throw AssetFault.damaged
                    }
                }
            }
            done += 1
            length += entry.bytes
            if done - checkpoint >= 256 || done == count { try persist() }
            publish(done, length)
        }
    }

    /// Re-signing or installing a full engine-only revision can move the app.
    /// Reuse only the already committed private tree with the same signed
    /// manifest. Check all names and lengths without reading media bodies.
    private func reusable(_ index: AssetIndex, mark: AssetSeal) throws -> Bool {
        guard try !AssetFiles.directory(files.update),
              let live = try files.seal(in: files.current),
              live.withInstall(owner) == mark,
              try AssetFiles.read(files.index(files.current, live.target),
                                  limit: AssetFormat.maxIndex) == index.data else { return false }
        let sizes = Dictionary(uniqueKeysWithValues: index.entries.map { ($0.path, $0.bytes) })
        _ = try AssetIndex.enumerate(files.content(files.current), matching: sizes) { n, bytes in
            meter.mark(.checking, n, mark.files, bytes, mark.bytes, 0.06 * Double(n) / Double(mark.files))
        }
        return true
    }

    /// A later complete edition can also reuse the existing store. A catalog
    /// with missing or inconsistent files is never used as a delta base.
    private func updateBase(for mark: AssetSeal, new: AssetIndex) throws -> (AssetSeal, AssetChanges)? {
        guard try !AssetFiles.directory(files.seed),
              let live = try files.seal(in: files.current), live.product == mark.product,
              live.target != mark.target else { return nil }
        let old = try files.catalog(live)
        let changes = try AssetChanges(old: old, new: new)
        let sizes = Dictionary(uniqueKeysWithValues: old.entries.map { ($0.path, $0.bytes) })
        _ = try AssetIndex.enumerate(files.content(files.current), matching:sizes) { n, bytes in
            meter.mark(.checking, n, live.files, bytes, live.bytes, 0.10 * Double(n) / Double(max(1, live.files)))
        }
        return (live, changes)
    }

    /// The release pipeline generates this index on the build host and verifies
    /// the *actual* Content members before publication. Signed app data and
    /// clonefileat let the device avoid rereading every audio/video byte.
    func seedFull(_ product: String) throws {
        let manifest = try AssetFiles.read(package.appendingPathComponent("FFSeed.tsv"), limit: AssetFormat.maxIndex)
        let index = try AssetIndex(data: manifest)
        let mark = AssetSeal(product: product, install: owner, index: index)
        let journal = AssetJournal(files: files, meter: meter, owner: owner)
        // Finish an interrupted move before inspecting or discarding staging.
        // A replacement full edition may still rebuild a damaged private tree.
        var settled = false
        do {
            try journal.resolve(nil, product: product)
            settled = true
        } catch AssetFault.damaged {
            // Rebuild from the signed bundle without touching the bad base.
        }
        try Task.checkCancellation()
        if settled, let live = try? files.seal(in:files.current), live.withInstall(owner) == mark {
            // A full edition may replace an interrupted newer full/delta
            // before it wrote an intent. The committed target is still live.
            try files.discard(files.update)
        }
        if settled, let (live, changes) = try? updateBase(for: mark, new: index) {
            try files.collectMetadata(keeping: live)
            try stage(changes.install, in: files.update, full: false)
            try journal.begin(from: live, new: index, changes: changes)
            return
        }
        try Task.checkCancellation()
        if (try? reusable(index, mark: mark)) == true {
            try Task.checkCancellation()
            try files.discard(files.seed)
            meter.mark(.finishing, mark.files, mark.files, mark.bytes, mark.bytes, 0.99)
            try AssetFiles.save(mark, files.ready(files.current))
            return
        }
        try Task.checkCancellation()
        try stage(index.entries, in: files.seed, full: true)
        try Task.checkCancellation()
        meter.mark(.finishing, mark.files, mark.files, mark.bytes, mark.bytes, 0.97)
        try index.data.write(to: files.index(files.seed, index.digest), options: .atomic)
        try AssetFiles.save(mark, files.ready(files.seed))
        try Task.checkCancellation()
        try files.commitFull()
    }
}

// MARK: - AssetJournal
import Foundation

/// The intent is durable before the first file move. The active seal is the
/// commit point. Only files in the two checked manifests can be moved.
/// If an application is replaced again mid-update, restore the prior paths
/// before using a different plan. The same plan instead continues in place.
struct AssetJournal {
    private struct Intent: Codable {
        let from: AssetSeal
        let to: AssetSeal
    }
    let files: AssetFiles
    let meter: AssetMeter
    let owner: String
    private var live: URL { files.content(files.current) }
    private var inbox: URL { files.content(files.update) }
    private var backup: URL { files.update.appendingPathComponent("old", isDirectory: true) }
    private var intentURL: URL { files.update.appendingPathComponent("Intent.plist") }
    private var undoURL: URL { files.update.appendingPathComponent("Undo.plist") }

    func resolve(_ plan: AssetPlan?, product: String) throws {
        guard try AssetFiles.directory(files.update),
              try AssetFiles.status(intentURL) != nil else { return }
        let intent = try AssetFiles.load(Intent.self, intentURL)
        let a = intent.from, b = intent.to
        guard a.valid, b.valid, a.product == b.product, a.target != b.target,
              let current = try files.seal(in: files.current) else { throw AssetFault.damaged }
        if current == b {
            // A previous executable may have published the seal before
            // pruning. The intent still protects both catalogs here.
            let changes = try AssetChanges(old: files.catalog(a), new: files.catalog(b))
            files.prune(changes.remove)
            try retire(outdated: a)
            return
        }
        guard current == a, try AssetFiles.directory(inbox), try AssetFiles.directory(backup) else {
            throw AssetFault.damaged
        }
        let changes = try AssetChanges(old: files.catalog(a), new: files.catalog(b))
        let reverting = try AssetFiles.status(undoURL) != nil
        let compatible = plan.map { $0.target == b.target && $0.bases.contains(a.target) }
            ?? !AssetDepot.incremental
        if compatible, !reverting, b.install == owner, b.product == product {
            try apply(intent, changes)
        } else {
            if !reverting { try AssetFiles.save(["rollback": true], undoURL) }
            try undo(intent, changes)
        }
    }

    func begin(from: AssetSeal, new: AssetIndex, changes: AssetChanges) throws {
        guard try files.seal(in: files.current) == from,
              from.target != new.digest, try AssetFiles.status(intentURL) == nil else {
            throw AssetFault.damaged
        }
        let to = AssetSeal(product: from.product, install: owner, index: new)
        let intent = Intent(from: from, to: to)
        try AssetClone.makeDirectory(backup)
        try new.data.write(to: files.index(files.current, new.digest), options: .atomic)
        try Task.checkCancellation()
        try AssetFiles.save(intent, intentURL)
        try apply(intent, changes)
    }

    private func apply(_ intent: Intent, _ changes: AssetChanges) throws {
        let n = changes.remove.count + changes.install.count
        let bytes = changes.install.reduce(Int64(0)) { $0 + $1.bytes }
        var count = 0
        func progress() {
            meter.mark(.applying, count, n, bytes, bytes,
                       0.75 + 0.23 * Double(count) / Double(max(1, n)))
        }
        progress()
        // Nothing is overwritten. A move is either visibly pending or
        // already in its destination, even across a process termination.
        for entry in changes.remove {
            try Task.checkCancellation()
            try autoreleasepool {
                if try !files.contains(entry, in: backup) {
                    try files.transfer(entry, from: live, to: backup)
                }
            }
            count += 1
            progress()
        }
        for entry in changes.install {
            try Task.checkCancellation()
            try autoreleasepool {
                if try files.contains(entry, in: inbox) {
                    try files.transfer(entry, from: inbox, to: live)
                } else if try !files.contains(entry, in: live) {
                    throw AssetFault.damaged
                }
            }
            count += 1
            progress()
        }
        try Task.checkCancellation()
        meter.mark(.finishing, n, n, bytes, bytes, 0.99)
        files.prune(changes.remove)
        try AssetFiles.save(intent.to, files.ready(files.current))
        try retire(outdated: intent.from)
    }

    private func undo(_ intent: Intent, _ changes: AssetChanges) throws {
        let total = changes.install.count + changes.remove.count
        var count = 0
        func tick() {
            meter.mark(.checking, count, total, 0, 0, 0.04 * Double(count) / Double(max(total, 1)))
        }
        tick()
        for entry in changes.install {
            try Task.checkCancellation()
            try autoreleasepool {
                if try !files.contains(entry, in: inbox) {
                    try files.transfer(entry, from: live, to: inbox)
                }
            }
            count += 1
            tick()
        }
        for entry in changes.remove {
            try Task.checkCancellation()
            try autoreleasepool {
                if try files.contains(entry, in: backup) {
                    try files.transfer(entry, from: backup, to: live)
                } else if try !files.contains(entry, in: live) {
                    throw AssetFault.damaged
                }
            }
            count += 1
            tick()
        }
        files.prune(changes.install)
        try retire(outdated: intent.to)
    }

    private func retire(outdated: AssetSeal) throws {
        try files.discard(files.update)
        try files.removeIndex(outdated.target)
    }
}

// MARK: - AssetDepot
import Foundation
import Darwin

/// The durable user decision is independent of the worker's transaction
/// cursor. UIKit expiration or a process kill must never overwrite a decision.
struct AssetDirective: Codable, Sendable {
    enum Action: String, Codable, Sendable { case paused, removing, disabled }
    let action: Action
    let done: Int
    let count: Int
    let bytes: Int64
    let total: Int64
    let fraction: Double
    let held: Bool?

    init(_ action: Action, done: Int = 0, count: Int = 0, bytes: Int64 = 0,
         total: Int64 = 0, fraction: Double = 0, held: Bool = false) {
        self.action = action
        self.done = done
        self.count = count
        self.bytes = bytes
        self.total = total
        self.fraction = fraction
        self.held = held ? true : nil
    }

    static func read(in files: AssetFiles) throws -> Self? {
        let file = files.root.appendingPathComponent("Preparation.plist")
        guard try AssetFiles.status(file) != nil else { return nil }
        let saved = try AssetFiles.load(Self.self, file)
        guard saved.done >= 0, saved.count >= 0, saved.bytes >= 0, saved.total >= 0,
              (0...1).contains(saved.fraction) else { throw AssetFault.damaged }
        return saved
    }

    static func write(_ decision: Self?, in files: AssetFiles) throws {
        let file = files.root.appendingPathComponent("Preparation.plist")
        let present = try AssetFiles.status(file) != nil
        if let decision { try AssetFiles.save(decision, file) }
        else if present { try FileManager.default.removeItem(at: file) }
    }
}

/// The full app reads signed content immediately. A delta opens the private
/// content tree only after the matching transaction commits.
enum AssetDepot {
    static let package = Bundle.main.resourceURL ?? Bundle.main.bundleURL
    private static let updateFolder = package.appendingPathComponent("FFUpdate", isDirectory: true)
    private static let edition = Bundle.main.infoDictionary ?? [:]
    static let incremental = edition["FFIncrementalVersion"] != nil ||
        FileManager.default.fileExists(atPath: updateFolder.path)
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first

    static var resources: URL {
        guard incremental else { return package }
        // An unavailable sandbox must not expose the incomplete bundle.
        return (support ?? package).appendingPathComponent("FairiesAssetsV1/current", isDirectory: true)
    }

    static func store() throws -> AssetFiles {
        guard let support, let product = edition["FFAssetProduct"] as? String,
              AssetFormat.products.contains(product) else { throw AssetFault.invalid }
        return try AssetFiles(support: support)
    }

    static func manifestForAudit() throws -> (Data, String) {
        guard let product = edition["FFAssetProduct"] as? String,
              AssetFormat.products.contains(product) else { throw AssetFault.invalid }
        let url = incremental ? updateFolder.appendingPathComponent("Index.tsv")
                              : package.appendingPathComponent("FFSeed.tsv")
        let data = try AssetFiles.read(url, limit: AssetFormat.maxIndex)
        if incremental {
            guard let version = edition["CFBundleShortVersionString"] as? String,
                  let build = edition["CFBundleVersion"] as? String,
                  let target = try plan(for:product, version:version, build:build),
                  let seal = try store().seal(in:resources), seal.product == product,
                  seal.target == target.target, seal.indexLength == data.count,
                  target.target == AssetFormat.digest(data),
                  try AssetFiles.read(resources.appendingPathComponent(seal.target + ".tsv"),
                                      limit:AssetFormat.maxIndex) == data else { throw AssetFault.damaged }
        }
        return (data, product)
    }

    static func directive() throws -> AssetDirective? {
        try AssetDirective.read(in: store())
    }

    static func decide(_ decision: AssetDirective?) throws {
        guard let product = edition["FFAssetProduct"] as? String else { throw AssetFault.invalid }
        let files = try store()
        // Never persist deletion intent into an unrelated application's store.
        try files.verifyProduct(product)
        try AssetDirective.write(decision, in: files)
    }

    static func clearPrepared(_ sink: @escaping @Sendable (AssetReading) -> Void) throws {
        guard !incremental, let product = edition["FFAssetProduct"] as? String,
              try AssetFiles.directory(package.appendingPathComponent("Content")),
              let size = try AssetFiles.status(package.appendingPathComponent("FFSeed.tsv")),
              size > 0 else { throw AssetFault.incompatible }
        let files = try store()
        guard let intent = try AssetDirective.read(in: files), intent.action == .removing,
              intent.held != true else { throw AssetFault.invalid }
        try files.verifyProduct(product)
        try files.clearPrepared(intent, meter: AssetMeter(sink))
        try AssetDirective.write(AssetDirective(.disabled), in: files)
    }

    private static func plan(for product: String, version: String, build: String) throws -> AssetPlan? {
        guard incremental else { return nil }
        guard AssetFormat.integer(edition["FFIncrementalVersion"]) == 1,
              try AssetFiles.directory(updateFolder),
              Set(try FileManager.default.contentsOfDirectory(atPath: updateFolder.path))
                == ["Index.tsv", "Plan.plist"] else { throw AssetFault.invalid }
        let data = try AssetFiles.read(updateFolder.appendingPathComponent("Plan.plist"))
        return try AssetPlan(data, product: product, version: version, build: build)
    }

    static func run(allowing approval: AssetCopyOffer? = nil,
                    _ sink: @escaping @Sendable (AssetReading) -> Void) throws {
        let meter = AssetMeter(sink)
        meter.mark(.checking, 0, 0, 0, 0, 0)
        guard let support, let product = edition["FFAssetProduct"] as? String,
              AssetFormat.products.contains(product),
              let version = edition["CFBundleShortVersionString"] as? String, !version.isEmpty,
              let build = edition["CFBundleVersion"] as? String, !build.isEmpty
        else { throw AssetFault.invalid }
        let files = try AssetFiles(support: support)
        try files.verifyProduct(product)
        try files.restoreFullIfNeeded()
        let plan = try plan(for: product, version: version, build: build)
        // Identify this install, not a user's signing profile or the absolute
        // location of a previous data container. Re-signing may change the ID.
        let id = [product, version, build, plan?.target ?? "full", package.standardizedFileURL.path]
        let owner = AssetFormat.digest(Data(id.joined(separator: "\n").utf8))
        let preparation = AssetPreparation(files: files, meter: meter, package: package, owner: owner,
                                            approval: approval)
        try Task.checkCancellation()
        guard let plan else {
            if let live = try? files.seal(in: files.current),
               live.install == owner, live.product == product,
               try !AssetFiles.directory(files.update) {
                try files.discard(files.seed)
                try files.collectMetadata(keeping: live)
                return
            }
            // A complete installation can recover even from a damaged older
            // ledger: it uses neither the old index nor any writable media.
            try preparation.seedFull(product)
            if let live = try files.seal(in: files.current) {
                try files.collectMetadata(keeping: live)
            }
            return
        }

        try files.recoverSeed(for: plan, product: product)
        let journal = AssetJournal(files: files, meter: meter, owner: owner)
        try journal.resolve(plan, product: product)
        guard let live = try files.seal(in: files.current) else { throw AssetFault.noBaseline }
        guard live.product == product else { throw AssetFault.incompatible }
        // The journal has committed or rolled back. A pure engine upgrade
        // must also collect staging left before a prior intent was written.
        if live.target == plan.target {
            try files.discard(files.update)
        }
        try files.collectMetadata(keeping: live)
        if live.install == owner && live.target == plan.target {
            guard live.files == plan.files, live.bytes == plan.bytes else { throw AssetFault.invalid }
            return
        }

        guard live.target == plan.target || plan.bases.contains(live.target) else {
            throw AssetFault.incompatible
        }
        let manifest = try AssetFiles.read(updateFolder.appendingPathComponent("Index.tsv"),
                                           limit: AssetFormat.maxIndex)
        if live.target == plan.target {
            // Pure engine upgrade. Only compare small manifests, never walk
            // or materialize the player's existing 20+ GB media tree.
            guard plan.files == live.files, plan.bytes == live.bytes, manifest.count == live.indexLength,
                  AssetFormat.digest(manifest) == live.target,
                  try AssetFiles.read(files.index(files.current, live.target), limit: AssetFormat.maxIndex)
                    == manifest else { throw AssetFault.damaged }
            if plan.payloadFiles == 0 {
                let directory = files.content(package)
                if try AssetFiles.directory(directory), try !AssetIndex.enumerate(directory).isEmpty {
                    throw AssetFault.invalid
                }
            } else {
                let new = try AssetIndex(data: manifest)
                try validatePayload(plan, index: new, required: [], meter: meter)
            }
            try Task.checkCancellation()
            meter.mark(.finishing, 1, 1, 0, 0, 0.99)
            // Copy only the seal. No data-directory lookup is cached across installations.
            try AssetFiles.save(live.withInstall(owner), files.ready(files.current))
            return
        }

        meter.mark(.checking, 0, 3, 0, 0, 0.04)
        let new = try AssetIndex(data: manifest)
        try plan.verify(new)
        meter.mark(.checking, 1, 3, 0, 0, 0.07)
        let changes = try AssetChanges(old: files.catalog(live), new: new)
        meter.mark(.checking, 2, 3, 0, 0, 0.11)
        try validatePayload(plan, index: new, required: changes.install, meter: meter)
        try preparation.stage(changes.install, in: files.update, full: false)
        try journal.begin(from: live, new: new, changes: changes)
    }

    /// A union payload may include entries needed only by a different
    /// supported base. Check its complete shape, but stage only the local diff.
    private static func validatePayload(_ plan: AssetPlan, index: AssetIndex,
                                        required: [AssetEntry], meter: AssetMeter) throws {
        let folder = package.appendingPathComponent("Content", isDirectory: true)
        let paths: [String]
        if try AssetFiles.directory(folder) {
            paths = try AssetIndex.enumerate(folder) { n, size in
                meter.mark(.checking, n, plan.payloadFiles, size, plan.payloadBytes,
                           0.11 + 0.02 * min(1, Double(n) / Double(max(plan.payloadFiles, 1))))
            }
        } else {
            paths = []
        }
        guard paths.count == plan.payloadFiles else { throw AssetFault.damaged }
        var item = 0, needed = 0
        var bytes: Int64 = 0
        for path in paths {
            try Task.checkCancellation()
            while item < index.entries.count && index.entries[item].path.utf8.lexicographicallyPrecedes(path.utf8) {
                item += 1
            }
            guard item < index.entries.count, index.entries[item].path == path else { throw AssetFault.invalid }
            let expected = index.entries[item].bytes
            let length = try autoreleasepool { try AssetFiles.status(folder.appendingPathComponent(path)) }
            guard length == expected else { throw AssetFault.damaged }
            if needed < required.count && required[needed].path == path { needed += 1 }
            bytes += expected
            item += 1
        }
        guard needed == required.count, bytes == plan.payloadBytes else { throw AssetFault.damaged }
    }
}

// MARK: - AssetAudit
/// One small receipt for the active resource tree. Its identity excludes the
/// executable, so engine-only updates keep the result. A bundle and a mutable
/// installation are different verification subjects even with the same index.
enum AssetAudit {
    enum Result: Equatable, Sendable { case idle, passed(Int, Int64) }

    private struct Record: Codable {
        let identity: String
        let completed: Int
        let bytes: Int64
        let verified: Bool
        private let checksum: String

        init(identity: String, completed: Int, bytes: Int64, verified: Bool) {
            self.identity = identity
            self.completed = completed
            self.bytes = bytes
            self.verified = verified
            checksum = Self.stamp(identity, completed, bytes, verified)
        }

        private static func stamp(_ identity: String, _ completed: Int, _ bytes: Int64, _ verified: Bool) -> String {
            AssetFormat.digest(Data("\(identity)\n\(completed)\n\(bytes)\n\(verified)".utf8))
        }

        var intact: Bool { checksum == Self.stamp(identity, completed, bytes, verified) }
    }

    private static func file() throws -> URL {
        try AssetDepot.store().root.appendingPathComponent("Integrity-v1.plist")
    }

    /// The coordinator calls this only after the active verifier has stopped.
    static func cancel() throws {
        let url = try file()
        if try AssetFiles.status(url) != nil { try FileManager.default.removeItem(at: url) }
    }

    static func run(fresh: Bool, _ sink: @escaping @Sendable (AssetReading) -> Void) throws -> Result {
        let url = try file()
        var saved: Record?
        if fresh {
            // Persist the user's recheck before reading any old result, even
            // if we are interrupted during the directory pass.
            try AssetFiles.save(Record(identity:"", completed:0, bytes:0, verified:false), url)
        } else {
            guard try AssetFiles.status(url) != nil else { return .idle }
            saved = try AssetFiles.load(Record.self, url)
        }
        do {
            return try verify(saved, at:url, sink)
        } catch is CancellationError {
            // Keep the cursor for system interruption. Explicit cancellation
            // is finalized by cancel() before the UI permits another request.
            throw CancellationError()
        } catch {
            try? cancel()
            throw error
        }
    }

    private static func verify(_ saved: Record?, at url: URL,
                               _ sink: @escaping @Sendable (AssetReading) -> Void) throws -> Result {
        let meter = AssetMeter(sink)
        let base = AssetDepot.resources.appendingPathComponent("Content", isDirectory:true)
        let (manifest, product) = try AssetDepot.manifestForAudit()
        let digest = AssetFormat.digest(manifest)
        let identity = product + (AssetDepot.incremental ? "/store/" : "/bundle/") + digest
        if let saved, !saved.intact { throw AssetFault.damaged }
        if let saved, !saved.identity.isEmpty {
            guard saved.identity == identity else {
                try cancel()
                return .idle
            }
            if saved.verified {
                guard saved.completed > 0, saved.bytes >= 0,
                      try AssetFiles.directory(base) else { throw AssetFault.damaged }
                return .passed(saved.completed, saved.bytes)
            }
        }

        try Task.checkCancellation()
        meter.mark(.checking, 0, 0, 0, 0, 0)
        let index = try AssetIndex(data:manifest)
        let count = index.entries.count
        let total = index.bytes
        var done = saved?.completed ?? 0
        var bytes = saved?.bytes ?? 0
        guard count > 0, (0...count).contains(done), bytes >= 0,
              index.entries.prefix(done).reduce(Int64(0), { $0 + $1.bytes }) == bytes else {
            throw AssetFault.damaged
        }

        func persist(_ verified: Bool = false) throws {
            try AssetFiles.save(Record(identity:identity, completed:done,
                                       bytes:bytes, verified:verified), url)
        }
        if saved?.identity != identity { try persist() }

        // Read directory entries without following links. The release and
        // runtime use identical UTF-8 paths, byte counts and SHA-256 digests.
        let sizes = Dictionary(uniqueKeysWithValues:index.entries.map { ($0.path, $0.bytes) })
        let paths = try AssetIndex.enumerate(base, matching:sizes) { n, size in
            meter.mark(.checking, n, count, size, total, 0.10 * Double(n) / Double(count))
        }
        guard paths.count == count,
              zip(index.entries, paths).allSatisfy({ $0.0.path.utf8.elementsEqual($0.1.utf8) })
        else { throw AssetFault.damaged }

        func report(_ partial: Int64 = 0) {
            // Give both file opens and large model shards meaningful weight.
            let share = 0.3 * Double(done) / Double(count)
                      + 0.7 * Double(bytes + partial) / Double(max(1, total))
            meter.mark(.preparing, done, count, bytes + partial, total, 0.10 + 0.89 * share)
        }

        var savedAt = done
        var savedBytes = bytes
        report()
        do {
            while done < count {
                try Task.checkCancellation()
                let entry = index.entries[done]
                let measured = try autoreleasepool {
                    try AssetIndex.file(base.appendingPathComponent(entry.path), progress:report)
                }
                guard measured.bytes == entry.bytes, measured.sha256 == entry.sha256 else {
                    throw AssetFault.damaged
                }
                done += 1
                bytes += entry.bytes
                report()
                if done - savedAt >= 1024 || bytes - savedBytes >= 256 * 1024 * 1024 {
                    try persist()
                    savedAt = done
                    savedBytes = bytes
                }
            }
            try Task.checkCancellation()
        } catch is CancellationError {
            if savedAt != done { try persist() }
            throw CancellationError()
        }
        guard bytes == total else { throw AssetFault.damaged }
        try persist(true)
        return .passed(count, total)
    }
}
#endif
// End of offline resource modules.
