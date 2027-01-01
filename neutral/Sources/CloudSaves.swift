import Foundation
#if os(iOS)
import Network
#endif

/// Resolve the same application's container only. This is purely local. An
/// identifier is neither evidence of a grant nor permission to probe iCloud.
enum CloudSaveContainer {
    static func name(bundle:String?,configured:Any?) -> String? {
        guard let bundle,!bundle.isEmpty,
              !bundle.hasPrefix("."), !bundle.hasSuffix("."), !bundle.contains(".."),
              bundle.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0==45 || $0==46
              }) else { return nil }
        let expected="iCloud."+bundle
        if let configured, (configured as? String) != expected { return nil }
        return expected
    }
}

/// All cloud IO is behind this seam. No iCloud calls occur in the local
/// persistence layer or when testing with temporary, synthetic profiles.
protocol CloudSaveTransport: Sendable {
    func checkAccess() throws
    func names() throws -> [String]
    func fetch(_ name: String) throws -> CloudSaveLedger.Packet
    // Return only once the provider confirms this version. Staging a file in
    // the local ubiquity container alone is not sufficient to clear dirty.
    func publish(_ packet: CloudSaveLedger.Packet) throws
}

enum CloudSaveUpload: Error {
    case waiting, failed

    static func confirm(uploaded: Bool?, uploading: Bool?, conflict: Bool?, failed: Bool) throws {
        if conflict == true { throw CloudSaveLedger.Fault.conflict }
        if failed { throw Self.failed }
        guard uploaded == true, uploading != true else { throw Self.waiting }
    }
}

/// One incoming card is reserved until its local slot transaction has
/// finished. Only the main actor may release or supersede that reservation.
/// Progress supplies a thread-safe cancellation bit to the checkpoint queue.
@MainActor
final class CloudSaveDelivery {
    nonisolated let key: Int
    private nonisolated let cancellation = Progress(totalUnitCount:1)
    private(set) var superseded = false

    init(_ key:Int) { self.key = key }
    nonisolated func cancel() { cancellation.cancel() }
    func replace() { superseded = true; cancel() }

    func commit(_ files:CloudSaveLedger.Local, plan:CloudSaveLedger.Plan, on writer:DispatchQueue,
                authorize:@escaping @Sendable () throws -> Void) async throws {
        guard plan.key == key, key > 0 else { throw CloudSaveLedger.Fault.invalid }
        let state = cancellation
        try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation { (reply:CheckedContinuation<Void,Error>) in
                writer.async {
                    reply.resume(with:Result {
                        try files.commit(plan) {
                            guard !state.isCancelled else { throw CloudSaveLedger.Fault.pending }
                            try authorize()
                        }
                    })
                }
            }
        },onCancel:{ state.cancel() })
    }
}

actor CloudSaveWorker {
    typealias Ledger = CloudSaveLedger
    typealias Apply = @MainActor @Sendable (Ledger.Local, Ledger.Plan) async throws -> Void
    struct Request: Sendable {
        var changed = Set<Ledger.Key>()
        var erased = Set<Ledger.Key>()
        var names = Set<String>()
        var localInventory = false
        var remoteInventory = false
        var empty: Bool {
            changed.isEmpty && erased.isEmpty && names.isEmpty && !localInventory && !remoteInventory
        }
        mutating func merge(_ other: Self) {
            changed.formUnion(other.changed)
            erased.formUnion(other.erased)
            names.formUnion(other.names)
            localInventory = localInventory || other.localInventory
            remoteInventory = remoteInventory || other.remoteInventory
        }
    }
    struct Report: Sendable {
        var published = 0
        var applied = 0
        var failed = 0
        var pendingLink = false
        var waiting = 0
        var awaitingUpload = 0
        var uploadError = false
        var conflict = false
        var retry = Request()

        var needsRetry: Bool { failed > 0 || waiting > 0 || pendingLink || !retry.empty }
        var confirmed: Bool { !needsRetry && (published > 0 || applied > 0) }
    }

    private var ledger: Ledger
    private let writer: DispatchQueue
    private let remote: any CloudSaveTransport
    private var ready = false
    private var busy = false

    init(paths: MediaPaths, index: StoryIndex, account: String, writer: DispatchQueue,
         remote: any CloudSaveTransport) throws {
        self.writer = writer
        self.remote = remote
        ledger = try Ledger(paths:paths,index:index,account:account)
    }

    func run(_ request: Request, apply: Apply) async throws -> Report {
        guard !busy else { throw Ledger.Fault.pending }
        busy=true
        defer { busy=false }
        try Task.checkCancellation()
        try remote.checkAccess()
        // Fence already queued checkpoint writes, without waiting on the main actor.
        writer.sync {}
        var report=Report()
        var keys = request.changed
        if !ready || request.localInventory {
            ready=false
            let files=ledger.files
            try writer.sync { try files.prepare() }
            try ledger.prepare(alreadyRecovered:true)
            keys.formUnion(try ledger.localKeys())
            ready=true
        }
        for key in request.erased {
            try Task.checkCancellation()
            do {
                try ledger.erased(key)
                keys.insert(key)
            } catch {
                // Retrying a successful erase after slot reuse would retire
                // the new lineage. Only replay the operation that failed.
                report.failed += 1
                report.retry.erased.insert(key)
                keys.remove(key)
            }
        }
        for key in keys {
            try Task.checkCancellation()
            do { try ledger.observe(key) }
            catch {
                report.failed += 1
                report.retry.changed.insert(key)
            }
        }
        var names = request.names
        var completeInventory = false
        if request.remoteInventory {
            do {
                names.formUnion(try remote.names())
                completeInventory = true
            }
            catch Ledger.Fault.account { throw Ledger.Fault.account }
            catch Ledger.Fault.disabled { throw Ledger.Fault.disabled }
            catch is CancellationError { throw CancellationError() }
            catch {
                report.failed += 1
                report.retry.remoteInventory=true
            }
        }
        let incoming=names.sorted()
        // A targeted notification may omit a later writer. Build the index
        // once, only if the ledger finds an exact local import to adopt.
        // Group filenames, never whole save packets.
        let transport = remote
        var byIdentity: [Substring:[String]]?
        func hasSuccessor(_ head: Ledger.Head) throws -> Bool {
            try Task.checkCancellation()
            if byIdentity == nil {
                let inventory = completeInventory ? names : try names.union(transport.names())
                byIdentity = Dictionary(grouping: inventory) { $0.prefix(36) }
            }
            let identity = head.identity.uuidString[...]
            for other in byIdentity?[identity] ?? [] where other != head.filename {
                try Task.checkCancellation()
                let peer = try transport.fetch(other).head
                if peer.covers(head) && !head.covers(peer) { return true }
            }
            try transport.checkAccess()
            return false
        }
        for (position,name) in incoming.enumerated() {
            try Task.checkCancellation()
            var candidate:Ledger.Key?
            do {
                let packet = try remote.fetch(name)
                guard let plan=try ledger.receive(packet, superseded:hasSuccessor) else { continue }
                candidate=plan.key
                try remote.checkAccess()
                try Task.checkCancellation()
                try await apply(ledger.files,plan)
                ledger.committed(plan)
                report.applied += 1
            } catch is Ledger.IncompleteLink {
                // The card was installed. Finish its intent before another
                // packet or an outbound write can modify this lineage.
                report.failed += 1
                report.pendingLink=true
                ready=false
            } catch Ledger.Fault.changed {
                report.waiting += 1
                report.retry.names.insert(name)
                if let candidate { report.retry.changed.insert(candidate) }
                else {
                    // receive() can detect an unobserved local edit before
                    // returning a destination. Re-read it on the next pass.
                    report.retry.localInventory=true
                }
                if ledger.files.ledger.exists("applying") { ready=false }
            } catch Ledger.Fault.pending {
                report.waiting += 1
                report.retry.names.insert(name)
            } catch Ledger.Fault.account { throw Ledger.Fault.account }
            catch Ledger.Fault.disabled { throw Ledger.Fault.disabled }
            catch is CancellationError { throw CancellationError() }
            catch {
                if case Ledger.Fault.conflict = error { report.conflict = true }
                report.failed += 1
                report.retry.names.insert(name)
                if ledger.files.ledger.exists("applying") { ready=false }
            }
            if !ready {
                // A targeted update may be the only notice for the rest
                // of this batch. Preserve every name not yet processed.
                report.retry.localInventory=true
                report.retry.names.formUnion(incoming[position...])
                return report
            }
        }
        for id in ledger.pending {
            try Task.checkCancellation()
            do {
                guard let packet = try ledger.packet(id) else { continue }
                try remote.checkAccess()
                try remote.publish(packet)
                try remote.checkAccess()
                // Fence a delayed upload against a reopened session's first ledger read.
                try writer.sync {
                    try Task.checkCancellation()
                    try ledger.acknowledge(packet.head)
                }
                report.published += 1
            } catch Ledger.Fault.account { throw Ledger.Fault.account }
            catch Ledger.Fault.disabled { throw Ledger.Fault.disabled }
            catch is CancellationError { throw CancellationError() }
            catch CloudSaveUpload.waiting {
                report.awaitingUpload += 1
                report.waiting += 1
            }
            catch CloudSaveUpload.failed {
                report.uploadError = true
                report.failed += 1
            }
            catch Ledger.Fault.conflict {
                report.conflict = true
                report.failed += 1
            }
            catch Ledger.Fault.pending { report.waiting += 1 }
            catch Ledger.Fault.changed {
                report.waiting += 1
                if let key=ledger.pendingKey(id) { report.retry.changed.insert(key) }
            }
            catch { report.failed += 1 }
        }
        return report
    }
}

#if os(iOS)
/// The native container is private app data, never a public Documents folder.
/// Access is attempted only after the system setting has been enabled.
private struct AppleSaveTransport: CloudSaveTransport {
    typealias Ledger = CloudSaveLedger
    let account: String
    let project: String
    let directory: URL

    static var container: String? {
        CloudSaveContainer.name(bundle:Bundle.main.bundleIdentifier,
            configured:Bundle.main.object(forInfoDictionaryKey:"ReaderCloudContainer"))
    }

    private static func tag(_ bytes: Data) throws -> String {
        try SaveTransfer.checksum(bytes).map { String(format:"%02x",$0) }.joined()
    }
    static func currentAccount() throws -> String {
        guard let token=FileManager.default.ubiquityIdentityToken else { throw Ledger.Fault.account }
        // Keep only a local comparison tag. Never send account tokens or
        // personal identifiers to other devices or to any diagnostic log.
        return try tag(NSKeyedArchiver.archivedData(withRootObject:token,requiringSecureCoding:false))
    }
    fileprivate static func authorize(_ account: String) throws {
        try Task.checkCancellation()
        guard UserDefaults.standard.bool(forKey:CloudSaves.setting) else { throw Ledger.Fault.disabled }
        guard try currentAccount()==account else { throw Ledger.Fault.account }
    }
    static func open(account: String, project: String) throws -> Self {
        guard let container else { throw Ledger.Fault.unavailable }
        try authorize(account)
        let fm=FileManager.default
        guard var folder=fm.url(forUbiquityContainerIdentifier:container) else { throw Ledger.Fault.unavailable }
        for part in ["ReaderSaves-v1",try tag(Data(project.utf8))] {
            try authorize(account)
            folder=folder.appendingPathComponent(part,isDirectory:true)
            if !fm.fileExists(atPath:folder.path) {
                try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            }
            let metadata=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard metadata.isDirectory==true, metadata.isSymbolicLink != true else { throw Ledger.Fault.invalid }
        }
        return Self(account:account,project:project,directory:folder)
    }
    func checkAccess() throws {
        try Self.authorize(account)
    }

    static func normalized(_ candidate: String) -> String? {
        var name=candidate
        if name.first==".", name.hasSuffix(".icloud") {
            name=String(name.dropFirst().dropLast(7))
        }
        guard name.hasSuffix(".ffcloud"), name.utf8.count == 81 else { return nil }
        let parts=name.dropLast(8)
        guard let first=UUID(uuidString:String(parts.prefix(36))),
              let second=UUID(uuidString:String(parts.suffix(36))),
              name == first.uuidString + "-" + second.uuidString + ".ffcloud" else { return nil }
        return name
    }

    func names() throws -> [String] {
        try checkAccess()
        return try FileManager.default.contentsOfDirectory(atPath:directory.path).compactMap(Self.normalized)
    }

    private func coordinate<T>(_ name: String, writing: Bool, _ action: (URL) throws -> T) throws -> T {
        try checkAccess()
        guard Self.normalized(name)==name else { throw Ledger.Fault.invalid }
        let file=directory.appendingPathComponent(name)
        var issue:NSError?
        var outcome:Result<T,Error>?
        let coordinator=NSFileCoordinator(filePresenter:nil)
        func access(_ url:URL) {
            outcome=Result {
                try checkAccess()
                guard url.standardizedFileURL==file.standardizedFileURL else { throw Ledger.Fault.invalid }
                if NSFileVersion.unresolvedConflictVersionsOfItem(at:url)?.isEmpty==false {
                    // A restored installation wrote the same stream. Preserve
                    // every version; never discard a physical iCloud conflict.
                    throw Ledger.Fault.conflict
                }
                return try action(url)
            }
        }
        if writing { coordinator.coordinate(writingItemAt:file,options:.forReplacing,error:&issue,byAccessor:access) }
        else { coordinator.coordinate(readingItemAt:file,options:[],error:&issue,byAccessor:access) }
        if let issue { throw issue }
        guard let outcome else { throw Ledger.Fault.unavailable }
        return try outcome.get()
    }

    private func existing(_ url: URL) throws -> Ledger.Packet? {
        let values:URLResourceValues
        do {
            values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,
                                                    .ubiquitousItemDownloadingStatusKey])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        if let status=values.ubiquitousItemDownloadingStatus, status != .current {
            try FileManager.default.startDownloadingUbiquitousItem(at:url)
            throw Ledger.Fault.pending
        }
        guard values.isRegularFile==true, values.isSymbolicLink != true,
              let size=values.fileSize, size<=Ledger.maxBytes else { throw Ledger.Fault.invalid }
        return try Ledger.Packet.decode(Data(contentsOf:url),name:url.lastPathComponent,project:project)
    }
    func fetch(_ name: String) throws -> Ledger.Packet {
        try checkAccess()
        guard Self.normalized(name)==name else { throw Ledger.Fault.invalid }
        let url=directory.appendingPathComponent(name)
        // Avoid holding file coordination while a placeholder needs network IO.
        if let status=try? url.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
           status != .current {
            try FileManager.default.startDownloadingUbiquitousItem(at:url)
            throw Ledger.Fault.pending
        }
        return try coordinate(name,writing:false) { file in
            guard let packet=try existing(file) else { throw Ledger.Fault.pending }
            return packet
        }
    }
    func publish(_ packet: Ledger.Packet) throws {
        guard packet.project == project else { throw Ledger.Fault.invalid }
        try coordinate(packet.head.filename,writing:true) { file in
            if let old=try existing(file) {
                if old.head == packet.head { return }
                guard packet.head.covers(old.head), !old.head.covers(packet.head) else { throw Ledger.Fault.conflict }
            }
            let bytes=try packet.encode()
            try checkAccess()
            try bytes.write(to:file,options:.atomic)
        }
        // Do not wait inside NSFileCoordinator. The iCloud daemon needs its
        // own coordinated read to upload. Observe a fresh URL once, then let
        // the metadata query or the bounded retry timer deliver the next pass.
        try checkAccess()
        let file=directory.appendingPathComponent(packet.head.filename)
        let attributes=try file.resourceValues(forKeys:[
            .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
            .ubiquitousItemUploadingErrorKey, .ubiquitousItemHasUnresolvedConflictsKey
        ])
        try CloudSaveUpload.confirm(uploaded:attributes.ubiquitousItemIsUploaded,
                                    uploading:attributes.ubiquitousItemIsUploading,
                                    conflict:attributes.ubiquitousItemHasUnresolvedConflicts,
                                    failed:attributes.ubiquitousItemUploadingError != nil)
    }
}

/// Only this small display snapshot crosses into SwiftUI. Account tags, slot
/// identifiers and user-created text never appear in either settings surface.
struct CloudSaveStatus: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case local, disabled, invalidContainer, accountChanged, noIdentity, unavailable
        case checking, queued, offline, uploading, uploadError, conflict
        case retrying, waiting, complete, noChanges

        var enabled: Bool {
            switch self {
            case .local, .disabled, .invalidContainer, .accountChanged, .noIdentity: return false
            default: return true
            }
        }
        func title(_ language: SubtitleLanguage) -> String {
            switch self {
            case .local: return language.ui("仅本机","この端末のみ")
            case .disabled: return language.ui("已关闭","オフ")
            case .invalidContainer: return language.ui("容器不匹配","コンテナ不一致")
            case .accountChanged: return language.ui("请确认账户","アカウントを確認")
            case .noIdentity: return language.ui("无法确认账户","アカウントを確認できません")
            case .unavailable: return language.ui("请检查云盘权限","アクセス権を確認")
            case .checking: return language.ui("正在同步","同期中")
            case .queued: return language.ui("等待自动同步","自動同期待ち")
            case .offline: return language.ui("等待联网","接続待ち")
            case .uploading: return language.ui("等待上传确认","アップロード確認中")
            case .uploadError: return language.ui("上传待重试","アップロード再試行待ち")
            case .conflict: return language.ui("版本冲突","バージョンの競合")
            case .retrying: return language.ui("等待重试","再試行待ち")
            case .waiting: return language.ui("等待下载或写入","受信・書き込み待ち")
            case .complete: return language.ui("同步完成","同期完了")
            case .noChanges: return language.ui("未发现新变更","新しい変更なし")
            }
        }
    }
    let phase: Phase
    let detail: String
    let japanese: String?
    let lastSync: Date?
    let checked: Date?

    init(_ detail: String, _ japanese: String? = nil, phase: Phase = .local,
         lastSync: Date? = nil, checked: Date? = nil) {
        self.phase=phase
        self.detail=detail
        self.japanese=japanese
        self.lastSync=lastSync
        self.checked=checked
    }
    static func timestamp(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute().second())
    }
}

extension SubtitleLanguage {
    func cloudNotice(_ state: CloudSaveStatus) -> String {
        let detail=state.japanese.map { ui(state.detail,$0) } ?? notice(state.detail)
        guard state.phase.enabled else { return detail }
        let last=CloudSaveStatus.timestamp(state.lastSync)
        var lines=[detail, ui("上次同步　"+last,"前回の同期　"+last)]
        if let checked=state.checked, checked != state.lastSync {
            let stamp=CloudSaveStatus.timestamp(checked)
            lines.append(ui("最近检查　"+stamp,"最終確認　"+stamp))
        }
        return lines.joined(separator:"\n")
    }
}

@MainActor
final class CloudSaves: NSObject {
    typealias Key = CloudSaveLedger.Key
    typealias Update = @MainActor (_ available: Bool, _ enabled: Bool, _ status: CloudSaveStatus) -> Void
    typealias Apply = @MainActor @Sendable (CloudSaveLedger.Local, CloudSaveLedger.Plan,
                                            @escaping @Sendable () throws -> Void) async throws -> Void
    private let paths: MediaPaths
    private let index: StoryIndex
    private let writer: DispatchQueue
    private let apply: Apply
    private let update: Update
    private var session: CloudSaveWorker?
    private var account: String?
    private var generation = UUID()
    private var timer: Task<Void,Never>?
    private var timerDeadline: DispatchTime?
    private var running: Task<Void,Never>?
    private var next = CloudSaveWorker.Request()
    private var retry = CloudSaveWorker.Request()
    private var backoff = 12
    private var active = true
    private var retired = false
    private var query: NSMetadataQuery?
    private var folder: URL?
    private var monitor: NWPathMonitor?
    private var offline=false
    private var lastCheck: Date?
    private var lastSync: Date?
    private var historyKey: String? {
        // account is an opaque local tag. Project IDs are validated at load.
        account.map { "cloud-save-sync-v1."+$0+"."+index.story.projectID }
    }
    nonisolated fileprivate static let setting="ReaderCloudSavesEnabled"
    private var approvedAccount: String { "cloud-saves-account-v1" }
    private var available: Bool { AppleSaveTransport.container != nil }

    init(paths: MediaPaths, index: StoryIndex, writer: DispatchQueue,
         apply: @escaping Apply, update: @escaping Update) {
        self.paths=paths
        self.index=index
        self.writer=writer
        self.apply=apply
        self.update=update
        super.init()
    }

    private func show(_ phase: CloudSaveStatus.Phase, _ message: String, _ japanese: String? = nil) {
        let state=CloudSaveStatus(message,japanese,phase:phase,lastSync:lastSync,checked:lastCheck)
        let language: SubtitleLanguage = Bundle.main.preferredLocalizations.first?.hasPrefix("ja")==true ? .ja : .zh
        let settings=UserDefaults.standard
        func assign(_ value: String, to key: String) {
            if settings.string(forKey:key) != value { settings.set(value,forKey:key) }
        }
        // The system pane displays the mounted work only. Its two read-only
        // snapshots are not the authority for the next work or account.
        assign(phase.title(language),to:"ReaderCloudSaveStatus")
        assign(CloudSaveStatus.timestamp(state.lastSync),to:"ReaderCloudSaveLastSync")
        update(available,phase.enabled,state)
    }

    private func queued() {
        if offline {
            show(.offline,"存档已保留在本机，联网后自动同步。","セーブは端末に保存済みです。接続後、自動で同期します。")
        } else {
            show(.queued,"本机进度有更新，即将自动同步。","端末の進行状況が更新されました。まもなく自動で同期します。")
        }
    }

    /// Settings.app is the only opt-in surface. Never infer consent from
    /// an existing iCloud folder or a previous user's credentials.
    func start() {
        guard !retired else { return }
        let settings=UserDefaults.standard
        let enabled=settings.bool(forKey:Self.setting)
        guard available else {
            if account != nil { disconnect() }
            if enabled { settings.set(false,forKey:Self.setting) }
            show(.invalidContainer,"本作的 iCloud 容器与应用标识不匹配，存档仅保存在本机。")
            return
        }
        guard enabled else {
            if account != nil { disconnect() }
            settings.removeObject(forKey:approvedAccount)
            show(.disabled,"同步已关闭。可在系统设置开启，届时会检查本作的 iCloud 访问权限。")
            return
        }
        guard let current=try? AppleSaveTransport.currentAccount() else {
            switchedAccount(missingIdentity:true)
            return
        }
        if let approved=settings.string(forKey:approvedAccount), approved != current {
            switchedAccount()
            return
        }
        if let account {
            if account != current { switchedAccount() }
            return
        }
        settings.set(current,forKey:approvedAccount)
        begin(current)
    }
    // Only the owner stops a mounted project permanently. A foreground
    // notification can arrive while the next project's profile is loading.
    func stop() {
        retired=true
        disconnect()
    }
    private func disconnect() {
        generation=UUID()
        timer?.cancel()
        timer=nil
        timerDeadline=nil
        running?.cancel()
        running=nil
        NotificationCenter.default.removeObserver(self)
        query?.stop()
        query=nil
        monitor?.cancel()
        monitor=nil
        offline=false
        lastCheck=nil
        lastSync=nil
        folder=nil
        session=nil
        account=nil
        next = .init()
        retry = .init()
        backoff=12
    }
    private func begin(_ current: String) {
        account=current
        if let historyKey { lastSync=UserDefaults.standard.object(forKey:historyKey) as? Date }
        NotificationCenter.default.addObserver(self,selector:#selector(identityChanged),
                                              name:.NSUbiquityIdentityDidChange,object:nil)
        watchConnection()
        request()
    }

    private func watchConnection() {
        let ticket=generation
        let network=NWPathMonitor()
        network.pathUpdateHandler={ [weak self] path in
            let online=path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.generation == ticket, !self.retired else { return }
                self.connectionChanged(online:online)
            }
        }
        monitor=network
        network.start(queue:DispatchQueue(label:"reader.saves.connectivity",qos:.utility))
    }

    private func connectionChanged(online: Bool) {
        let disconnected = !online
        guard account != nil, offline != disconnected else { return }
        offline=disconnected
        // A viable route is only a signal to retry. The provider still
        // needs to authorize and confirm every pending upload.
        if online {
            backoff=12
            next.remoteInventory=true
            schedule(after:0)
        } else {
            queued()
        }
    }

    private func switchedAccount(missingIdentity: Bool = false) {
        disconnect()
        UserDefaults.standard.set(false,forKey:Self.setting)
        UserDefaults.standard.removeObject(forKey:approvedAccount)
        if missingIdentity {
            show(.noIdentity,
                 "未能确认 iCloud 账户，存档保留在本机。请检查账户登录、iCloud 云盘及签名中的 iCloud 权限，再到系统设置重新开启同步。",
                 "iCloudアカウントを確認できません。セーブは端末に残ります。サインイン、iCloud Drive、署名のiCloud権限を確認し、システム設定で同期を再度オンにしてください。")
            return
        }
        show(.accountChanged,"iCloud 账户已变化或不可用。请确认登录账户及 iCloud 云盘后，在系统设置重新开启。")
    }
    @objc nonisolated private func identityChanged() {
        Task { @MainActor [weak self] in
            guard let self, self.account != nil else { return }
            self.start()
        }
    }
    private func watch(_ url: URL) {
        folder=url.standardizedFileURL
        let watcher=NSMetadataQuery()
        watcher.searchScopes=[NSMetadataQueryUbiquitousDataScope]
        watcher.predicate=NSPredicate(format:"%K ENDSWITH %@",NSMetadataItemFSNameKey,".ffcloud")
        watcher.notificationBatchingInterval=2
        NotificationCenter.default.addObserver(self,selector:#selector(changedFiles(_:)),
                                              name:.NSMetadataQueryDidUpdate,object:watcher)
        NotificationCenter.default.addObserver(self,selector:#selector(changedFiles(_:)),
                                              name:.NSMetadataQueryDidFinishGathering,object:watcher)
        query=watcher
        _=watcher.start()
    }
    @objc private func changedFiles(_ note: Notification) {
        guard let query, query === (note.object as? NSMetadataQuery), let folder, account != nil else { return }
        if note.name == .NSMetadataQueryDidFinishGathering {
            next.remoteInventory=true
        } else {
            for key in [NSMetadataQueryUpdateAddedItemsKey,NSMetadataQueryUpdateChangedItemsKey] {
                for item in note.userInfo?[key] as? [NSMetadataItem] ?? [] {
                    guard let url=item.value(forAttribute:NSMetadataItemURLKey) as? URL,
                          url.deletingLastPathComponent().standardizedFileURL==folder,
                          let name=AppleSaveTransport.normalized(url.lastPathComponent) else { continue }
                    next.names.insert(name)
                }
            }
        }
        if !next.empty { schedule(after:1) }
    }

    func changed(_ key: Key, erased: Bool = false) {
        guard account != nil else { return }
        let first=next.changed.isEmpty
        next.changed.insert(key)
        if erased { next.erased.insert(key) }
        if first, running == nil { queued() }
        // Continuous reading never postpones a flush indefinitely.
        schedule(after:3)
    }
    func request() {
        guard account != nil else { return }
        next.localInventory=true
        next.remoteInventory=true
        schedule(after:0)
    }
    func foreground(_ value: Bool) {
        active=value
        if value {
            let hadAccount = account != nil
            start()
            if !hadAccount { return } // begin already requests both inventories
        }
        guard account != nil else { return }
        if value {
            next.remoteInventory=true
            schedule(after:0)
        } else {
            timer?.cancel()
            timer=nil
            timerDeadline=nil
            // The local journal is authoritative if iOS suspends this task.
            if !next.empty { launch() }
        }
    }
    private func schedule(after seconds:Int) {
        guard active, account != nil, running == nil else { return }
        // Ordinary edits and provider events may bring a long retry forward,
        // but a steady stream of page turns must never keep pushing it back.
        let deadline=DispatchTime.now() + .seconds(seconds)
        if let timerDeadline, seconds>0, timerDeadline <= deadline { return }
        timer?.cancel()
        timer=nil
        timerDeadline=nil
        if seconds == 0 { launch(); return }
        timerDeadline=deadline
        timer=Task { [weak self] in
            do { try await Task.sleep(nanoseconds:UInt64(seconds)*1_000_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.timerDeadline==deadline else { return }
            self.timer=nil
            self.timerDeadline=nil
            self.launch()
        }
    }
    private func launch() {
        guard let account, running == nil else { return }
        let ticket=generation
        var work=next
        work.merge(retry)
        next = .init()
        retry = .init()
        if !offline { show(.checking,"正在检查本作的 iCloud 存档…") }
        running=Task { [weak self] in
            guard let self else { return }
            var again=false
            defer {
                if generation == ticket {
                    running=nil
                    if !next.empty { schedule(after:2) }
                    else if again {
                        schedule(after:backoff)
                        backoff=min(backoff*2,180)
                    } else { backoff=12 }
                }
            }
            do {
                if session == nil {
                    let project=index.story.projectID
                    let opening=Task.detached(priority:.utility) {
                        try AppleSaveTransport.open(account:account,project:project)
                    }
                    let remote=try await withTaskCancellationHandler(operation:{ try await opening.value },
                                                                    onCancel:{ opening.cancel() })
                    guard generation == ticket, !Task.isCancelled else { return }
                    session=try CloudSaveWorker(paths:paths,index:index,account:account,writer:writer,remote:remote)
                    watch(remote.directory)
                }
                guard let session else { return }
                let report=try await session.run(work,apply:{ [weak self] files,plan in
                    guard UserDefaults.standard.bool(forKey:Self.setting) else { throw CloudSaveLedger.Fault.disabled }
                    guard let self, self.generation==ticket, self.account==account, !Task.isCancelled else {
                        throw CloudSaveLedger.Fault.account
                    }
                    guard !self.next.changed.contains(plan.key) else { throw CloudSaveLedger.Fault.changed }
                    try await self.apply(files,plan) { try AppleSaveTransport.authorize(account) }
                })
                guard generation == ticket, !Task.isCancelled else { return }
                try AppleSaveTransport.authorize(account)
                retry=report.retry
                again=report.needsRetry
                finish(report)
            } catch {
                guard generation==ticket, !Task.isCancelled else { return }
                lastCheck=Date()
                switch error {
                case CloudSaveLedger.Fault.disabled:
                    disconnect()
                    start()
                case CloudSaveLedger.Fault.account: switchedAccount()
                case CloudSaveLedger.Fault.unavailable where session == nil:
                    // A signed-in user may temporarily have no container.
                    // Preserve their opt-in. Never carry it across identities.
                    retry.merge(work)
                    again=true
                    if offline { queued() }
                    else {
                        show(.unavailable,
                             "无法访问 iCloud 云盘，已保留本机存档，将自动重试。请核对云盘开关、签名权限和容器。",
                             "iCloud Driveにアクセスできません。セーブは端末に残し、自動で再試行します。設定、署名の権限、コンテナをご確認ください。")
                    }
                default:
                    retry.merge(work)
                    again=true
                    if offline { queued() }
                    else { show(.retrying,"暂时无法同步，已保留本机进度，稍后自动重试。") }
                }
            }
        }
    }

    private func finish(_ report: CloudSaveWorker.Report) {
        let now=Date()
        lastCheck=now
        if report.confirmed, let historyKey {
            lastSync=now
            UserDefaults.standard.set(now,forKey:historyKey)
        }
        if report.conflict {
            show(.conflict,"iCloud 中有冲突版本，已保留各份存档。解决冲突后会自动重试。",
                 "iCloudに競合するバージョンがあります。各セーブを保持し、解決後に自動で再試行します。")
        } else if offline {
            queued()
        } else if report.uploadError {
            show(.uploadError,"iCloud 上传失败。请检查网络和云盘空间，存档已保留，将自动重试。",
                 "iCloudへの送信に失敗しました。接続と空き容量をご確認ください。セーブを保持して自動で再試行します。")
        } else if report.pendingLink {
            show(.retrying,"暂时无法同步，已保留本机进度，稍后自动重试。")
        } else if report.failed > 0 {
            show(.retrying,"有 \(report.failed) 项暂时无法校验或写入，原档已保留，将自动重试。")
        } else if report.awaitingUpload > 0 {
            show(.uploading,"\(report.awaitingUpload) 项存档正在等待 iCloud 确认上传，稍后自动检查。",
                 "\(report.awaitingUpload) 件のセーブがiCloudの送信確認待ちです。自動で再確認します。")
        } else if report.waiting > 0 {
            show(.waiting,"还有 \(report.waiting) 项等待下载或本机写入，将自动重试。")
        } else if !next.changed.isEmpty {
            queued()
        } else if report.confirmed {
            show(.complete,"同步完成。已上传 \(report.published) 项，已接收 \(report.applied) 项。",
                 "同期しました。送信 \(report.published) 件、受信 \(report.applied) 件。")
        } else {
            show(.noChanges,"当前未发现新变更，传输进度由 iCloud 管理。")
        }
    }
}
#endif
