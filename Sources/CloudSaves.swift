import Foundation
#if os(iOS)
import Network
import UIKit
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

/// Counts refer to items inspected in one phase. A successful coordinated
/// write and provider confirmation are deliberately different observations.
struct CloudSaveProgress: Equatable, Sendable {
    enum Stage: Equatable, Sendable { case local, receiving, sending }
    let stage: Stage
    let completed: Int
    let total: Int
    let submitted: Int
    let confirmed: Int

    struct Meter {
        private var last:TimeInterval=0
        mutating func sample(_ stage:Stage,_ done:Int,_ total:Int,
                             _ submitted:Int=0,_ confirmed:Int=0) -> CloudSaveProgress? {
            guard total>0 else { return nil }
            let now=ProcessInfo.processInfo.systemUptime
            guard done==0 || done==total || now-last >= 0.2 else { return nil }
            last=now
            return CloudSaveProgress(stage:stage,completed:done,total:total,submitted:submitted,confirmed:confirmed)
        }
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
        var submitted = 0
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

    typealias ProgressSink = @MainActor @Sendable (CloudSaveProgress) -> Void

    func run(_ request: Request, progress: ProgressSink? = nil, apply: Apply) async throws -> Report {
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
        var meter=CloudSaveProgress.Meter()
        for (offset,key) in keys.enumerated() {
            if let sample=meter.sample(.local,offset,keys.count) { await progress?(sample) }
            try Task.checkCancellation()
            do { try ledger.observe(key) }
            catch {
                report.failed += 1
                report.retry.changed.insert(key)
            }
        }
        if let sample=meter.sample(.local,keys.count,keys.count) { await progress?(sample) }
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
            if let sample=meter.sample(.receiving,position,incoming.count) { await progress?(sample) }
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
        if let sample=meter.sample(.receiving,incoming.count,incoming.count) { await progress?(sample) }
        let pending=ledger.pending
        for (offset,id) in pending.enumerated() {
            if let sample=meter.sample(.sending,offset,pending.count,report.submitted,report.published) {
                await progress?(sample)
            }
            try Task.checkCancellation()
            do {
                guard let packet = try ledger.packet(id) else { continue }
                try remote.checkAccess()
                try remote.publish(packet)
                report.submitted += 1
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
                report.submitted += 1
                report.awaitingUpload += 1
                report.waiting += 1
            }
            catch CloudSaveUpload.failed {
                report.submitted += 1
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
        if let sample=meter.sample(.sending,pending.count,pending.count,report.submitted,report.published) {
            await progress?(sample)
        }
        return report
    }
}

#if os(iOS)
/// A worker keeps a single account and sync mode. Revocation also reaches a
/// coordinator or local writer already waiting outside the original Task.
private struct CloudSavePermission: Sendable {
    let account: String
    let automatic: Bool
    private let cancellation=Progress(totalUnitCount:1)
    init(account:String,automatic:Bool) {
        self.account=account
        self.automatic=automatic
    }
    func revoke() { cancellation.cancel() }
    func authorize() throws {
        try Task.checkCancellation()
        guard !cancellation.isCancelled, CloudSaves.enabled, CloudSaves.autoSetting == automatic else {
            throw CloudSaveLedger.Fault.disabled
        }
        guard try AppleSaveTransport.currentAccount()==account else { throw CloudSaveLedger.Fault.account }
    }
}

/// The native container is private app data, never a public Documents folder.
/// Access is attempted only after the system setting has been enabled.
private struct AppleSaveTransport: CloudSaveTransport {
    typealias Ledger = CloudSaveLedger
    let grant: CloudSavePermission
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
    static func open(grant: CloudSavePermission, project: String) throws -> Self {
        guard let container else { throw Ledger.Fault.unavailable }
        try grant.authorize()
        let fm=FileManager.default
        guard var folder=fm.url(forUbiquityContainerIdentifier:container) else { throw Ledger.Fault.unavailable }
        for part in ["ReaderSaves-v1",try tag(Data(project.utf8))] {
            try grant.authorize()
            folder=folder.appendingPathComponent(part,isDirectory:true)
            if !fm.fileExists(atPath:folder.path) {
                try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            }
            let metadata=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard metadata.isDirectory==true, metadata.isSymbolicLink != true else { throw Ledger.Fault.invalid }
        }
        return Self(grant:grant,project:project,directory:folder)
    }
    func checkAccess() throws {
        try grant.authorize()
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

extension CloudSaveProgress {
    func title(_ language:SubtitleLanguage) -> String {
        switch stage {
        case .local: return language.ui("检查本机","端末を確認")
        case .receiving: return language.ui("检查云端","クラウドを確認")
        case .sending: return language.ui("上传中","送信中")
        }
    }
    func summary(_ language:SubtitleLanguage) -> String {
        let number="\(completed)/\(total)"
        let zh=title(.zh)+" "+number
        let ja=title(.ja)+" "+number
        guard stage == .sending else { return language.ui(zh,ja) }
        return language.ui(zh+" · 已提交 \(submitted)，已确认 \(confirmed)",
                           ja+" · 引き渡し済み \(submitted)、確認済み \(confirmed)")
    }
}

/// Only this small display snapshot crosses into SwiftUI. Account tags, slot
/// identifiers and user-created text never appear in either settings surface.
struct CloudSaveStatus: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case local, disabled, invalidContainer, accountChanged, noIdentity, unavailable
        case checking, queued, offline, uploading, uploadError, conflict
        case retrying, waiting, complete, noChanges
        case manual, manualPending, manualFailed, background, deferred, verifying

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
            case .queued: return language.ui("等待上传","アップロード待ち")
            case .offline: return language.ui("等待联网","接続待ち")
            case .uploading: return language.ui("等待上传确认","アップロード確認中")
            case .uploadError: return language.ui("上传失败","アップロード失敗")
            case .conflict: return language.ui("版本冲突","バージョンの競合")
            case .retrying: return language.ui("同步失败，等待重试","同期失敗・再試行待ち")
            case .waiting: return language.ui("等待下载或写入","受信・書き込み待ち")
            case .complete: return language.ui("同步完成","同期完了")
            case .noChanges: return language.ui("已是最新","最新の状態")
            case .manual: return language.ui("仅手动同步","手動同期のみ")
            case .manualPending: return language.ui("等待手动同步","手動同期待ち")
            case .manualFailed: return language.ui("同步失败","同期失敗")
            case .verifying: return language.ui("等待核对","確認待ち")
            case .background: return language.ui("正在后台同步","バックグラウンド同期中")
            case .deferred: return language.ui("等待回到游戏","ゲームの再開待ち")
            }
        }
    }
    let phase: Phase
    let detail: String
    let japanese: String?
    let lastSync: Date?
    let checked: Date?
    let progress: CloudSaveProgress?
    let automatic: Bool
    var busy: Bool { phase == .checking || phase == .background }

    init(_ detail: String, _ japanese: String? = nil, phase: Phase = .local,
         lastSync: Date? = nil, checked: Date? = nil,
         progress: CloudSaveProgress? = nil, automatic: Bool = true) {
        self.phase=phase
        self.detail=detail
        self.japanese=japanese
        self.lastSync=lastSync
        self.checked=checked
        self.progress=progress
        self.automatic=automatic
    }
    static func timestamp(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute().second())
    }
}

extension SubtitleLanguage {
    func cloudDetail(_ state: CloudSaveStatus) -> String {
        state.japanese.map { ui(state.detail,$0) } ?? notice(state.detail)
    }
    func cloudNotice(_ state: CloudSaveStatus) -> String {
        let detail=cloudDetail(state)
        guard state.phase.enabled else { return detail }
        let last=CloudSaveStatus.timestamp(state.lastSync)
        var lines=[detail, ui("上次同步　"+last,"前回の同期　"+last)]
        if let progress=state.progress { lines.insert(progress.summary(self),at:1) }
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
    private var grant: CloudSavePermission?
    private var account: String? { grant?.account }
    private var automatic=true
    private var manualPending=false
    private var draining: Task<Void,Never>?
    private var grace=UIBackgroundTaskIdentifier.invalid
    private var backgroundVisit: UUID?
    private var backgroundPass=false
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
    private var pathKnown=false
    private var phase: CloudSaveStatus.Phase = .local
    private var lastCheck: Date?
    private var lastSync: Date?
    private var historyKey: String? {
        // account is an opaque local tag. Project IDs are validated at load.
        account.map { "cloud-save-sync-v1."+$0+"."+index.story.projectID }
    }
    nonisolated fileprivate static let setting="ReaderCloudSavesEnabled"
    nonisolated fileprivate static let autoKey="ReaderCloudAutoSync"
    nonisolated private static let checkKey="ReaderCloudCheckNow"
    nonisolated fileprivate static var enabled: Bool {
        UserDefaults.standard.object(forKey:setting) as? Bool == true
    }
    nonisolated fileprivate static var autoSetting: Bool {
        guard let value=UserDefaults.standard.object(forKey:autoKey) else { return true }
        return value as? Bool == true
    }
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

    private func show(_ phase: CloudSaveStatus.Phase, _ message: String, _ japanese: String? = nil,
                      progress: CloudSaveProgress? = nil) {
        self.phase=phase
        let state=CloudSaveStatus(message,japanese,phase:phase,lastSync:phase.enabled ? lastSync:nil,
                                  checked:phase.enabled ? lastCheck:nil,progress:progress,automatic:automatic)
        let language: SubtitleLanguage = Bundle.main.preferredLocalizations.first?.hasPrefix("ja")==true ? .ja : .zh
        let settings=UserDefaults.standard
        func assign(_ value: String, to key: String) {
            if settings.string(forKey:key) != value { settings.set(value,forKey:key) }
        }
        // Settings.app shows a short snapshot for the mounted work only.
        let label=progress.map { $0.title(language)+" "+String($0.completed)+"/"+String($0.total) }
        assign(label ?? phase.title(language),to:"ReaderCloudSaveStatus")
        assign(CloudSaveStatus.timestamp(state.checked),to:"ReaderCloudSaveLastCheck")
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

    /// Read only when mounted or explicitly requested. All settings are shared
    /// by the collection, but a request belongs to this account and work.
    func setEnabled(_ value: Bool) {
        guard active, !retired else { return }
        let settings=UserDefaults.standard
        if !value { settings.removeObject(forKey:Self.checkKey) }
        settings.set(value,forKey:Self.setting)
        start()
    }
    func setAutomatic(_ value: Bool) {
        guard active, !retired, account != nil, Self.enabled else { return }
        UserDefaults.standard.set(value,forKey:Self.autoKey)
        start()
    }
    func start(manual:Bool=false) {
        guard active, !retired else { return }
        let settings=UserDefaults.standard
        let checked=settings.object(forKey:Self.checkKey) as? Bool == true
        // A one-shot request never survives rejection, logout or a disabled
        // switch to start an upload when another work is selected later.
        if checked { settings.set(false,forKey:Self.checkKey) }
        let requested = manual || checked
        let desired=Self.autoSetting
        if automatic != desired {
            if account != nil { disconnect() }
            automatic=desired
        }
        guard available else {
            if account != nil { disconnect() }
            if Self.enabled { settings.set(false,forKey:Self.setting) }
            show(.invalidContainer,"本作的 iCloud 容器与应用标识不匹配，存档仅保存在本机。")
            return
        }
        guard Self.enabled else {
            if account != nil { disconnect() }
            settings.removeObject(forKey:approvedAccount)
            show(.disabled,"iCloud 存档同步已关闭。存档保留在本机。","iCloudセーブ同期はオフです。セーブはこの端末に保持されます。")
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
            guard account == current else { switchedAccount(); return }
            if requested { request(manual:true) }
            return
        }
        settings.set(current,forKey:approvedAccount)
        begin(current)
        if requested || automatic { request(manual:requested) }
        else { manualStandby() }
    }
    private func manualStandby() {
        show(.manual,"自动同步已关闭，可手动检查并同步本作存档。",
             "自動同期はオフです。この作品のセーブを手動で確認・同期できます。")
    }
    private func manualChanges() {
        show(.manualPending,"本作在本机有新的存档变更，请手动同步。",
             "端末上でこの作品のセーブが変更されました。手動で同期してください。")
    }
    private func manualOffline() {
        show(.offline,"网络不可用，存档保留在本机。联网后请手动同步。",
             "オフラインです。セーブは端末に保持されています。接続後に手動で同期してください。")
    }
    private func currentStatus() {
        if !pathKnown {
            show(.verifying,"正在确认网络连接，尚未核实云端状态。","ネットワーク接続を確認中です。クラウドの状態は未確認です。")
        } else if offline {
            if automatic { queued() } else { manualOffline() }
        } else {
            show(.noChanges,"已核对本作存档，当前没有待同步的变更。","この作品のセーブを確認しました。現在、同期待ちの変更はありません。")
        }
    }
    private func manualRetry() {
        show(.manualFailed,"本机存档已保留。请检查云盘和网络后手动重试。",
             "セーブは端末に保持されています。iCloud Driveと接続を確認し、手動で再試行してください。")
    }
    func stop() {
        retired=true
        disconnect()
    }
    private func cancelTimer() {
        timer?.cancel()
        timer=nil
        timerDeadline=nil
    }
    private func disconnect() {
        generation=UUID()
        grant?.revoke()
        grant=nil
        cancelTimer()
        if let task=running {
            task.cancel()
            draining=task
            running=nil
        }
        manualPending=false
        endGrace()
        NotificationCenter.default.removeObserver(self)
        query?.stop()
        query=nil
        monitor?.cancel()
        monitor=nil
        offline=false
        pathKnown=false
        lastCheck=nil
        lastSync=nil
        folder=nil
        session=nil
        next = .init()
        retry = .init()
        backoff=12
    }
    private func begin(_ current:String) {
        grant=CloudSavePermission(account:current,automatic:automatic)
        if let historyKey {
            lastSync=UserDefaults.standard.object(forKey:historyKey) as? Date
            lastCheck=UserDefaults.standard.object(forKey:historyKey+".check") as? Date
        }
        NotificationCenter.default.addObserver(self,selector:#selector(identityChanged),
                                              name:.NSUbiquityIdentityDidChange,object:nil)
        watchConnection()
    }
    private func recordCheck(_ now:Date) {
        lastCheck=now
        if let historyKey { UserDefaults.standard.set(now,forKey:historyKey+".check") }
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
        guard account != nil, !pathKnown || offline != disconnected else { return }
        let initial = !pathKnown
        pathKnown=true
        offline=disconnected
        if initial, online {
            // A cached directory may look unchanged before NWPathMonitor has
            // emitted its first path. Never report it as fresh while offline.
            if phase == .verifying, running == nil, next.empty, retry.empty { currentStatus() }
            return
        }
        guard automatic else {
            // A route change in manual mode must not launch a transaction.
            guard running == nil else { return }
            if online, phase == .offline {
                show(.manualPending,"网络已恢复，请手动检查本作存档。","接続が回復しました。手動でセーブを確認してください。")
            } else if !online, phase == .complete || phase == .noChanges || phase == .verifying {
                manualOffline()
            }
            return
        }
        // A viable route is only a signal to retry. The provider still
        // needs to authorize and confirm every pending upload.
        if online {
            backoff=12
            next.remoteInventory=true
            schedule(after:0)
        } else if running == nil {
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

    func changed(_ key:Key, erased:Bool=false) {
        guard account != nil else { return }
        let first=next.changed.isEmpty
        next.changed.insert(key)
        if erased { next.erased.insert(key) }
        guard automatic else {
            if first, running == nil { manualChanges() }
            return
        }
        if first, running == nil { queued() }
        schedule(after:3)
    }

    /// Imports and manual checks both need a full inventory. Only an explicit
    /// check is permitted to start a transaction in manual mode.
    func request(manual:Bool=false) {
        guard account != nil else { return }
        next.localInventory=true
        next.remoteInventory=true
        if manual && active { manualPending=true }
        if !automatic && !manualPending && running == nil { manualChanges(); return }
        schedule(after:0)
    }
    func foreground(_ value:Bool) {
        let wasActive=active
        active=value
        if value {
            endGrace()
            let previous=generation
            let connected=account != nil
            let wasRunning=running != nil
            start()
            guard connected, account != nil, previous == generation, automatic,
                  wasRunning || running == nil else { return }
            next.remoteInventory=true
            schedule(after:0)
            return
        }
        guard wasActive, account != nil else { return }
        let pending=running != nil || timer != nil || !next.empty || !retry.empty
        cancelTimer()
        guard pending else { return }
        guard automatic, Self.enabled, Self.autoSetting else {
            if running != nil { deferUntilForeground() }
            return
        }
        // Only lend time for the pending batch and one coalesced local flush.
        // Once the coordinated writes return the provider owns the file data.
        let visit=UUID()
        backgroundVisit=visit
        let app=UIApplication.shared
        let token=app.beginBackgroundTask(withName:"Save sync handoff") { [weak self] in
            guard let self, self.backgroundVisit==visit else { return }
            self.deferUntilForeground()
        }
        guard backgroundVisit==visit else {
            if token != .invalid { app.endBackgroundTask(token) }
            return
        }
        grace=token
        guard token != .invalid else { deferUntilForeground(); return }
        if running == nil { launch() }
        else { backgroundStatus() }
    }
    private func backgroundStatus() {
        show(.background,"正在后台将待同步的存档交给 iCloud。","バックグラウンドでセーブをiCloudに引き渡しています。")
    }
    private func endGrace() {
        backgroundVisit=nil
        backgroundPass=false
        guard grace != .invalid else { return }
        let token=grace
        grace = .invalid
        UIApplication.shared.endBackgroundTask(token)
    }
    private func deferUntilForeground() {
        // A revoked worker cannot acknowledge a stale transfer. The next mount
        // reads the durable local ledger and checks the provider afresh.
        let sync=lastSync, check=lastCheck
        disconnect()
        lastSync=sync
        lastCheck=check
        if !Self.enabled {
            show(.disabled,"iCloud 存档同步已关闭。","iCloudセーブ同期はオフです。")
        } else if automatic && Self.autoSetting {
            show(.deferred,"已保留本机存档，回到游戏后继续检查同步结果。",
                 "セーブは端末に保持されています。ゲームに戻ると同期結果を確認します。")
        } else {
            show(.manualPending,"同步已暂停，存档保留在本机。回到游戏后请手动检查。",
                 "同期を中断しました。端末にセーブを保持しています。再開後に手動で確認してください。")
        }
    }

    private func schedule(after seconds:Int) {
        guard active, account != nil, running == nil, automatic || manualPending else { return }
        // Cap debounce at the first requested deadline, including offline retry.
        let deadline=DispatchTime.now() + .seconds(seconds)
        if let timerDeadline, seconds>0, timerDeadline <= deadline { return }
        cancelTimer()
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
    private func settle(repeating again:Bool) {
        running=nil
        if !active {
            // If a foreground job was in flight the final checkpoint may have
            // arrived behind its barrier. Never poll iCloud in the background.
            if grace != .invalid, !backgroundPass, automatic,
               !next.changed.isEmpty || next.localInventory {
                launch()
            } else { endGrace() }
        } else if manualPending { schedule(after:0) }
        else if !next.empty { schedule(after:2) }
        else if again && automatic {
            schedule(after:backoff)
            backoff=min(backoff*2,180)
        } else { backoff=12 }
    }

    private func launch() {
        guard let grant, running == nil, !retired, automatic || manualPending else { return }
        guard Self.enabled, Self.autoSetting == automatic else {
            if active { start() } else { deferUntilForeground() }
            return
        }
        if !active {
            guard automatic, grace != .invalid, !backgroundPass else { endGrace(); return }
            backgroundPass=true
        }
        let ticket=generation, previous=draining, account=grant.account
        draining=nil
        manualPending=false
        var work=next
        work.merge(retry)
        next = .init()
        retry = .init()
        if active { show(.checking,"正在检查本作的 iCloud 存档…") }
        else { backgroundStatus() }
        running=Task { [weak self] in
            guard let self else { return }
            var again=false
            defer {
                if generation == ticket { settle(repeating:again) }
            }
            do {
                // A setting switch may cancel a worker with a writer still
                // draining. Do not open a second ledger against that writer.
                if let previous { await previous.value }
                guard generation == ticket, !Task.isCancelled else { return }
                if session == nil {
                    let project=index.story.projectID
                    let opening=Task.detached(priority:.utility) {
                        try AppleSaveTransport.open(grant:grant,project:project)
                    }
                    let remote=try await withTaskCancellationHandler(operation:{ try await opening.value },
                                                                    onCancel:{ opening.cancel() })
                    guard generation == ticket, !Task.isCancelled else { return }
                    session=try CloudSaveWorker(paths:paths,index:index,account:account,writer:writer,remote:remote)
                    if automatic { watch(remote.directory) }
                }
                guard let session else { return }
                let report=try await session.run(work,progress:{ [weak self] sample in
                    guard let self, self.generation==ticket, !Task.isCancelled else { return }
                    if self.active { self.show(.checking,"正在检查本作的 iCloud 存档…",progress:sample) }
                    else {
                        self.show(.background,"正在后台同步本作存档。","バックグラウンドでセーブを同期しています。",progress:sample)
                    }
                },apply:{ [weak self] files,plan in
                    guard let self, self.generation==ticket, self.account==account, !Task.isCancelled else {
                        throw CloudSaveLedger.Fault.account
                    }
                    guard self.active else { throw CloudSaveLedger.Fault.pending }
                    guard !self.next.changed.contains(plan.key) else { throw CloudSaveLedger.Fault.changed }
                    try await self.apply(files,plan) { try grant.authorize() }
                })
                guard generation == ticket, !Task.isCancelled else { return }
                try grant.authorize()
                retry=report.retry
                again=report.needsRetry
                finish(report)
            } catch {
                guard generation==ticket, !Task.isCancelled else { return }
                switch error {
                case CloudSaveLedger.Fault.disabled:
                    disconnect()
                    if active { start() }
                case CloudSaveLedger.Fault.account: switchedAccount()
                default:
                    recordCheck(Date())
                    // Never retire a reused slot a second time after an
                    // interrupted transaction. Rebuild from the durable journal.
                    retry.localInventory=true
                    retry.remoteInventory=true
                    again=true
                    if offline {
                        if automatic { queued() } else { manualOffline() }
                    } else if !automatic { manualRetry() }
                    else if session == nil {
                        show(.unavailable,
                             "无法访问 iCloud 云盘，已保留本机存档，将自动重试。请核对云盘开关、签名权限和容器。",
                             "iCloud Driveにアクセスできません。セーブを端末に保持し自動で再試行します。設定、署名の権限、コンテナをご確認ください。")
                    } else { show(.retrying,"暂时无法同步，已保留本机进度，稍后自动重试。") }
                }
            }
        }
    }

    private func finish(_ report:CloudSaveWorker.Report) {
        let now=Date()
        recordCheck(now)
        if report.confirmed, !offline, let historyKey {
            lastSync=now
            UserDefaults.standard.set(now,forKey:historyKey)
        }
        if report.conflict {
            show(.conflict,"iCloud 版本冲突，已保留各份存档。请解决冲突后再次同步。",
                 "iCloudの競合が発生しました。各セーブは保持されています。競合を解決してから再度同期してください。")
        } else if report.uploadError {
            show(.uploadError,"iCloud 未能完成上传。本机存档已保留，请检查网络和云盘空间。",
                 "iCloudへの送信が完了しませんでした。端末にセーブを保持しています。接続と空き容量をご確認ください。")
        } else if offline {
            if automatic { queued() } else { manualOffline() }
        } else if report.pendingLink || report.failed>0 {
            let zh=automatic ? "稍后自动重试。":"请稍后手动重试。"
            let ja=automatic ? "後で自動的に再試行します。":"後で手動で再試行してください。"
            let cause=report.pendingLink ? "存档已写入，等待完成本机同步记录。":"有 \(report.failed) 项未能读取、写入或核对。"
            let reason=report.pendingLink ? "セーブ保存済み。端末の同期記録が未完了です。":"\(report.failed) 件を読み書きまたは照合できませんでした。"
            show(automatic ? .retrying:.manualFailed,cause+zh,reason+ja)
        } else if report.awaitingUpload>0 {
            let zh=automatic ? "将自动检查。":"请稍后手动检查。"
            let ja=automatic ? "自動で確認します。":"後で手動で確認してください。"
            show(.uploading,"已提交 iCloud \(report.submitted) 项，已确认 \(report.published) 项，另有 \(report.awaitingUpload) 项等待确认。"+zh,
                 "iCloudへの引き渡し \(report.submitted) 件、確認済み \(report.published) 件、確認待ち \(report.awaitingUpload) 件。"+ja)
        } else if report.waiting>0 {
            let zh=automatic ? "将自动重试。":"请手动重试。"
            let ja=automatic ? "自動で再試行します。":"手動で再試行してください。"
            show(.waiting,"还有 \(report.waiting) 项等待下载或本机写入。"+zh,
                 "\(report.waiting) 件が受信または端末への書き込み待ちです。"+ja)
        } else if !next.changed.isEmpty || next.localInventory {
            if automatic { queued() }
            else { manualChanges() }
        } else if !next.empty || report.needsRetry {
            show(.verifying,"还有存档变更待核对。","未確認のセーブの変更があります。")
        } else if report.confirmed {
            show(.complete,"同步完成。已确认上传 \(report.published) 项，已接收 \(report.applied) 项。",
                 "同期しました。送信確認 \(report.published) 件、受信 \(report.applied) 件。")
        } else {
            currentStatus()
        }
    }
}
#endif
