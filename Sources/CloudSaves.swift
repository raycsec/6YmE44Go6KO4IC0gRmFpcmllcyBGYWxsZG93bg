import Foundation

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
    func publish(_ packet: CloudSaveLedger.Packet) throws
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
        var retry = Request()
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
                // Fence a delayed upload against a reopened session's first ledger read.
                try writer.sync {
                    try Task.checkCancellation()
                    try ledger.acknowledge(packet.head)
                }
                report.published += 1
            } catch Ledger.Fault.account { throw Ledger.Fault.account }
            catch Ledger.Fault.disabled { throw Ledger.Fault.disabled }
            catch is CancellationError { throw CancellationError() }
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
        let bytes=try packet.encode()
        try coordinate(packet.head.filename,writing:true) { file in
            if let old=try existing(file) {
                if old.head == packet.head { return }
                guard packet.head.covers(old.head), !old.head.covers(packet.head) else { throw Ledger.Fault.conflict }
            }
            try checkAccess()
            try bytes.write(to:file,options:.atomic)
        }
    }
}

@MainActor
final class CloudSaves: NSObject {
    typealias Key = CloudSaveLedger.Key
    typealias Update = @MainActor (_ available: Bool, _ enabled: Bool, _ message: String) -> Void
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
    private var running: Task<Void,Never>?
    private var next = CloudSaveWorker.Request()
    private var retry = CloudSaveWorker.Request()
    private var backoff = 12
    private var active = true
    private var retired = false
    private var query: NSMetadataQuery?
    private var folder: URL?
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

    /// Settings.app is the only opt-in surface. Never infer consent from
    /// an existing iCloud folder or a previous user's credentials.
    func start() {
        guard !retired else { return }
        let settings=UserDefaults.standard
        let enabled=settings.bool(forKey:Self.setting)
        guard available else {
            if enabled { settings.set(false,forKey:Self.setting) }
            update(false,false,"本作的 iCloud 容器与应用标识不匹配，存档仅保存在本机。")
            return
        }
        guard enabled else {
            if account != nil { disconnect() }
            settings.removeObject(forKey:approvedAccount)
            update(true,false,"同步已关闭。可在系统设置开启，届时会检查本作的 iCloud 访问权限。")
            return
        }
        guard let current=try? AppleSaveTransport.currentAccount() else {
            switchedAccount()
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
        running?.cancel()
        running=nil
        NotificationCenter.default.removeObserver(self)
        query?.stop()
        query=nil
        folder=nil
        session=nil
        account=nil
        next = .init()
        retry = .init()
        backoff=12
    }
    private func begin(_ current: String) {
        account=current
        NotificationCenter.default.addObserver(self,selector:#selector(identityChanged),
                                              name:.NSUbiquityIdentityDidChange,object:nil)
        update(true,true,"正在检查本作的 iCloud 存档…")
        request()
    }

    private func switchedAccount() {
        disconnect()
        UserDefaults.standard.set(false,forKey:Self.setting)
        UserDefaults.standard.removeObject(forKey:approvedAccount)
        update(available,false,"iCloud 账户已变化或不可用。请确认登录账户及 iCloud 云盘后，在系统设置重新开启。")
    }
    @objc nonisolated private func identityChanged() {
        Task { @MainActor [weak self] in
            guard let self, let expected=self.account else { return }
            if (try? AppleSaveTransport.currentAccount()) != expected { self.switchedAccount() }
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
        next.changed.insert(key)
        if erased { next.erased.insert(key) }
        // Continuous reading never postpones a flush indefinitely.
        schedule(after:8)
    }
    func request() {
        guard account != nil else { return }
        next.localInventory=true
        next.remoteInventory=true
        schedule(after:0)
    }
    func foreground(_ value: Bool) {
        active=value
        if value { start() }
        guard account != nil else { return }
        if value {
            next.remoteInventory=true
            schedule(after:0)
        } else {
            timer?.cancel()
            timer=nil
            // The local journal is authoritative if iOS suspends this task.
            if !next.empty { launch() }
        }
    }
    private func schedule(after seconds:Int) {
        guard active, account != nil, running == nil else { return }
        if seconds == 0 { timer?.cancel(); timer=nil; launch(); return }
        guard timer == nil else { return }
        timer=Task { [weak self] in
            do { try await Task.sleep(nanoseconds:UInt64(seconds)*1_000_000_000) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.timer=nil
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
                guard generation == ticket else { return }
                retry=report.retry
                again=report.failed+report.waiting>0
                if report.pendingLink {
                    update(true,true,"暂时无法同步，已保留本机进度，稍后自动重试。")
                } else if report.failed > 0 {
                    update(true,true,"有 \(report.failed) 项暂时无法校验或写入，原档已保留，将自动重试。")
                } else if report.waiting > 0 {
                    update(true,true,"还有 \(report.waiting) 项等待下载或本机写入，将自动重试。")
                } else if report.published+report.applied > 0 {
                    update(true,true,"已交给 iCloud \(report.published) 项，本机已接收 \(report.applied) 项。")
                } else {
                    update(true,true,"当前未发现新变更，传输进度由 iCloud 管理。")
                }
            } catch {
                guard generation==ticket, !Task.isCancelled else { return }
                switch error {
                case CloudSaveLedger.Fault.disabled:
                    disconnect()
                    start()
                case CloudSaveLedger.Fault.account: switchedAccount()
                case CloudSaveLedger.Fault.unavailable where session == nil:
                    disconnect()
                    UserDefaults.standard.set(false,forKey:Self.setting)
                    UserDefaults.standard.removeObject(forKey:approvedAccount)
                    update(false,false,"无法访问本作 iCloud 容器，请核对签名中的 iCloud 云盘权限和容器。")
                default:
                    retry.merge(work)
                    again=true
                    update(true,true,"暂时无法同步，已保留本机进度，稍后自动重试。")
                }
            }
        }
    }
}
#endif
