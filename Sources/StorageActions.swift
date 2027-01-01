#if os(iOS)
import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

private enum SaveLocationKey: EnvironmentKey {
    static let defaultValue:(@MainActor @Sendable (StoryIndex,UInt64)->Void)? = nil
}
private enum ReaderResourceKey: EnvironmentKey {
    static let defaultValue:(@MainActor @Sendable (ReaderStorageDestination,StoryIndex,UInt64)->Void)? = nil
}
extension EnvironmentValues {
    fileprivate var openReaderResource:(@MainActor @Sendable (ReaderStorageDestination,StoryIndex,UInt64)->Void)? {
        get { self[ReaderResourceKey.self] }
        set { self[ReaderResourceKey.self]=newValue }
    }

    var chooseSaveLocation:(@MainActor @Sendable (StoryIndex,UInt64)->Void)? {
        get { self[SaveLocationKey.self] }
        set { self[SaveLocationKey.self]=newValue }
    }
}

/// These controls stay inside the work's scrollable management panel and
/// inherit its artwork. A held action also belongs to the original visit.
@MainActor
struct ReaderResourceControls: View {
    let skin: ClassicSkin
    let visible: () -> Bool
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.openReaderResource) private var openResource

    var body: some View {
        let language=shelf.prefs.subtitles
        if let openResource, let book=shelf.index {
            let visit=shelf.sheetVisit
            let launch: (ReaderStorageDestination) -> Void = { destination in
                guard visible() else { return }
                openResource(destination,book,visit)
            }
            let columns=[GridItem(.adaptive(minimum:124,maximum:240),spacing:5)]
            VStack(spacing:6) {
                AssetStatusView(language:language) {
                    visible() && shelf.canReviewStorage && shelf.index === book
                        && shelf.sheetVisit == visit
                }
                Button(language.ui("存储管理")) { launch(.manage) }
                    .accessibilityIdentifier("storage-review")
                    .accessibilityHint(Text(language.ui("查看占用并选择要清理的内容。","使用容量を確認し、削除する項目を選びます。")))
                HStack(spacing:6) {
                    Rectangle().fill(Steel.gold.opacity(0.42)).frame(height:1)
                    Text(language.ui("文件与缓存","ファイルとキャッシュ"))
                        .font(Antique.type(15)).foregroundColor(Steel.gold).fixedSize()
                    Rectangle().fill(Steel.gold.opacity(0.42)).frame(height:1)
                }
                LazyVGrid(columns:columns,spacing:5) {
                    Button(language.ui("模型目录","モデル")) { launch(.files(.models)) }
                        .accessibilityIdentifier("storage-folder-models")
                        .accessibilityHint(Text(language.ui("在「文件」中选择 .ffmodel 模型。","「ファイル」で .ffmodel モデルを選択します。")))
                    Button(language.ui("缓存管理","キャッシュ")) { launch(.cache) }
                        .accessibilityIdentifier("storage-folder-cache")
                        .accessibilityHint(Text(language.ui("在游戏内查看和清理缓存。","ゲーム内でキャッシュを確認、削除します。")))
                    Button(language.ui("导入脚本目录","スクリプト")) { launch(.files(.scripts)) }
                        .accessibilityIdentifier("storage-folder-scripts")
                        .accessibilityHint(Text(language.ui("在「文件」中选择 .ffpack 资源包。","「ファイル」で .ffpack パッケージを選択します。")))
                    Button(language.ui("存档目录","セーブデータ")) { launch(.files(.saves)) }
                        .accessibilityIdentifier("storage-folder-saves")
                        .accessibilityHint(Text(language.ui("在「文件」中选择本作的 .vnsave 存档。","「ファイル」でこの作品の .vnsave セーブデータを選択します。")))
                }
                Text(language.ui("从「文件」选取模型、脚本或存档，确认后才会导入。内置模型无需导入，缓存请在这里管理。",
                                 "「ファイル」で選んだモデルやスクリプト、セーブデータは確認後に読み込まれます。内蔵モデルはそのまま使えます。キャッシュはここで管理します。"))
                    .font(.footnote).foregroundColor(Antique.ivory)
                    .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
            }
            .buttonStyle(FileButtonStyle(skin:skin,multiline:language == .both))
            .disabled(!shelf.canReviewStorage)
        }
    }
}

/// A request can arrive before the book, during a file picker, or from a
/// second activation. The same root view retains this coordinator throughout.
@MainActor
private final class StorageReview: ObservableObject {
    enum Phase { case idle, measuring, reviewing, exporting, picking, confirmingImport, clearing, complete }
    struct Picker: Identifiable {
        let id: UUID
        let url: URL
        let folder: ReaderFolder?
        init(export:StorageExportCopy) {
            id=export.id
            url=export.url
            folder=nil
        }
        init(folder:ReaderFolder,directory:URL) {
            id=UUID()
            url=directory
            self.folder=folder
        }
    }
    struct Import {
        let folder: ReaderFolder
        let url: URL
    }
    @Published private(set) var phase=Phase.idle
    @Published private(set) var report=""
    @Published private(set) var picker: Picker?
    private(set) var selection: Import?
    private var presented: Picker?
    private var pickedURL: URL?
    @Published private(set) var checked=Set<StorageRequest>()
    @Published private(set) var works=Set<String>()
    @Published private(set) var leftovers=false
    @Published private(set) var staging=false
    @Published private(set) var menuCache=false
    private(set) var refreshedRenders=false

    private(set) var requested=Set<StorageRequest>()
    private(set) var info=StorageInventory.Snapshot()
    private(set) var speech=SpeechStorageReport()
    private var inventory: StorageInventory?
    private var delivered:Bool?
    private var staged: StorageExportCopy?
    private var token=UUID()
    // Approvals are restricted to the same work, panel, and review instance.
    private var owner:(@MainActor @Sendable () -> Bool)?
    private var owned:Bool { owner?() == true }

    var active:Bool { phase != .idle }
    var cacheBytes:Int64 { speech.bytes[.renders] ?? 0 }
    var stagingBytes:Int64 { speech.bytes[.archives] ?? 0 }
    var modelBytes:Int64 { speech.bytes[.models] ?? 0 }
    var removing:Bool { !checked.subtracting([.saves]).isEmpty || !works.isEmpty || leftovers || staging || menuCache }
    // Capture both the visit and the displayed phase. An old gesture must
    // never select, confirm, or dismiss a later review of the same request.
    struct Visit: Equatable {
        fileprivate let token: UUID
        fileprivate let phase: Phase
    }
    var visit: Visit { Visit(token:token, phase:phase) }

    // Only confirmation depends on the selected items. Adjacent row gestures
    // from the same render still share a valid visit.
    struct Approval: Equatable {
        fileprivate let visit: Visit
        fileprivate let revision: UInt64
    }
    private var revision:UInt64=0
    var approval:Approval { Approval(visit:visit,revision:revision) }

    func interact(_ origin: Visit, _ action: () -> Void) {
        guard origin == visit, canCancel else { return }
        action()
    }

    var canCancel:Bool { phase == .reviewing || phase == .confirmingImport || phase == .complete }

    enum Choice {
        case request(StorageRequest)
        case work(String)
        case retired
        case staging
        case menuCache
    }

    func selected(_ choice: Choice) -> Bool {
        switch choice {
        case .request(let key): return checked.contains(key)
        case .work(let key): return works.contains(key)
        case .retired: return leftovers
        case .staging: return staging
        case .menuCache: return menuCache
        }
    }

    func available(_ choice: Choice) -> Bool {
        guard phase == .reviewing, owned else { return false }
        switch choice {
        case .request(let key):
            guard requested.contains(key) else { return false }
            switch key {
            case .saves: return requested == [.saves] && info.saveCount > 0
            case .models: return modelBytes > 0 && !speech.busy && !speech.failed.contains(.models)
            case .caches: return speech.renderFiles > 0 && !speech.busy && !speech.failed.contains(.renders)
            case .packages: return false  // Only individual local copies.
            }
        case .staging:
            return requested.contains(.caches) && !speech.busy && !speech.failed.contains(.archives)
                && speech.bytes[.archives] != nil
        case .menuCache: return requested.contains(.caches) && info.hasMenuCache
        case .work(let id): return requested.contains(.packages) && info.works.contains { $0.id == id }
        case .retired: return requested.contains(.packages) && info.retiredCount > 0
        }
    }

    func set(_ choice: Choice, to enabled: Bool, at origin: Visit) {
        guard origin == visit, available(choice), selected(choice) != enabled else { return }
        revision &+= 1
        switch choice {
        case .request(let key):
            if enabled { checked.insert(key) } else { checked.remove(key) }
        case .work(let key):
            if enabled { works.insert(key) } else { works.remove(key) }
        case .retired: leftovers=enabled
        case .staging: staging=enabled
        case .menuCache: menuCache=enabled
        }
    }

    var canApply: Bool {
        guard phase == .reviewing, removing || checked.contains(.saves) else { return false }
        return checked.allSatisfy { available(.request($0)) }
            && works.allSatisfy { available(.work($0)) }
            && (!leftovers || available(.retired))
            && (!staging || available(.staging))
            && (!menuCache || available(.menuCache))
    }

    func offer(_ shelf:Shelf,_ destination:ReaderStorageDestination,at origin:Visit,
               owns:@escaping @MainActor @Sendable () -> Bool) {
        guard !active,origin==visit,owns(),let inventory=shelf.beginStorageReview() else { return }
        let project=shelf.storageOwner
        owner={ [weak shelf] in
            guard let shelf, shelf.storageOwner == project else { return false }
            return owns()
        }
        begin(shelf,inventory,destination)
    }

    func poll(_ shelf:Shelf) {
        guard let destination=ReaderStorageDestination.pending else { return }
        // A second shortcut must not reopen an operation after cancellation.
        if active { ReaderStorageDestination.consume(); return }
        if case .importModel(let url,let page,let sheet)=destination {
            guard shelf.page==page, shelf.sheetVisit==sheet,ReaderFolder.models.accepts(url) else {
                ReaderStorageDestination.consume()
                return
            }
            guard shelf.foreground else { return }
            ReaderStorageDestination.consume()
            let book=shelf.index
            // A first-run installation may not have a story yet. There is
            // no workspace to suspend or resume for that confirmation.
            if book != nil {
                guard let lock=shelf.beginStorageReview() else { return }
                inventory=lock
            } else if shelf.loading || shelf.progress != nil || shelf.isDemo || shelf.panel != nil { return }
            token=UUID()
            owner={ [weak shelf] in
                guard let shelf else { return false }
                return shelf.page==page && shelf.sheetVisit==sheet && shelf.index === book
            }
            selection=Import(folder:.models,url:url)
            phase = .confirmingImport
            return
        }
        guard !shelf.choosingEdition, !shelf.collectionUnavailable,
              shelf.canReviewStorage,let book=shelf.index else { return }
        let sheet=shelf.sheetVisit
        ReaderStorageDestination.consume()
        offer(shelf,destination,at:visit) { [weak shelf,weak book] in
            guard let shelf,let book else { return false }
            return shelf.index === book && shelf.sheetVisit == sheet
        }
    }

    private func begin(_ shelf:Shelf,_ inventory:StorageInventory,_ destination:ReaderStorageDestination) {
        self.inventory=inventory
        let requests=destination.categories
        requested=requests
        phase = .measuring
        let ticket=UUID()
        token=ticket
        Task {
            do {
                if case .files(let folder)=destination {
                    let directory=try await Task.detached(priority:.userInitiated) {
                        try folder.directory(in:inventory)
                    }.value
                    guard ticket==token else { return }
                    guard owned else { close(shelf); return }
                    present(Picker(folder:folder,directory:directory),shelf)
                    return
                }
                let snapshot=try await Task.detached(priority:.utility) {
                    try inventory.inspect(requests)
                }.value
                let status:SpeechStorageReport
                if requests.contains(.caches) || requests.contains(.models) {
                    status=await shelf.localSpeechStorage()
                } else { status=SpeechStorageReport() }
                guard ticket==token else { return }
                guard owned else { close(shelf); return }
                info=snapshot
                speech=status
                // Only a pure export may ever start with a selected item.
                checked=requests == [.saves] && info.saveCount>0 ? [.saves] : []
                phase = .reviewing
            } catch {
                guard ticket==token else { return }
                if case .files=destination {
                    report="无法打开此目录。请在「文件」中检查位置和访问权限。"
                } else { report=error.localizedDescription }
                phase = .complete
            }
        }
    }

    func cancel(_ shelf:Shelf) {
        guard canCancel else { return }
        close(shelf)
    }

    private func close(_ shelf:Shelf) {
        guard active else { return }
        token=UUID()
        owner=nil
        let suspended=inventory != nil
        inventory=nil
        requested=[]
        picker=nil
        presented=nil
        selection=nil
        pickedURL=nil
        staged=nil
        delivered=nil
        checked=[]
        works=[]
        leftovers=false
        staging=false
        menuCache=false
        report=""
        info=StorageInventory.Snapshot()
        speech=SpeechStorageReport()
        refreshedRenders=false
        phase = .idle
        if suspended { shelf.finishStorageReview() }
    }

    func confirm(_ shelf:Shelf, approved:Approval) {
        guard approved == approval, phase == .reviewing, shelf.foreground else { return }
        guard owned else { close(shelf); return }
        guard canApply else { return }
        let exporting=requested == [.saves]
        guard checked.isSubset(of:requested), !exporting || !removing else { return }
        requested=[]
        if exporting {
            phase = .exporting
            Task {
                do {
                    guard owned else { close(shelf); return }
                    let copy=try await shelf.exportStorageSlots()
                    guard owned else { close(shelf); return }
                    staged=copy
                    present(Picker(export:copy),shelf)
                } catch {
                    report=error.localizedDescription
                    phase = .complete
                }
            }
        } else { apply(shelf) }
    }

    private func present(_ item:Picker,_ shelf:Shelf) {
        guard shelf.foreground else {
            staged=nil
            report="应用已离开前台，未打开文件选择器。"
            phase = .complete
            return
        }
        delivered=nil
        presented=item
        phase = .picking
        picker=item
    }

    func picked(_ id:UUID,url:URL?) {
        // The sheet can write nil before the delegate calls back. Retain
        // both the session and any export copy until the sheet has gone.
        guard phase == .picking, presented?.id==id, delivered == nil else { return }
        pickedURL=url
        delivered=url != nil
        picker=nil
    }

    func dismissPicker(at origin:Visit) {
        guard origin == visit, phase == .picking, picker != nil else { return }
        picker=nil
    }

    func dismissed(_ shelf:Shelf, at origin:Visit) {
        guard origin == visit, phase == .picking, picker == nil,let item=presented else { return }
        staged=nil
        presented=nil
        guard owned,delivered == true,let url=pickedURL else { close(shelf); return }
        pickedURL=nil
        if let folder=item.folder {
            guard folder.accepts(url) else {
                let suffix="."+folder.rawValue
                report="请选择 \(suffix) 文件。未导入任何数据。"
                phase = .complete
                return
            }
            selection=Import(folder:folder,url:url)
            phase = .confirmingImport
        } else {
            report="存档已导出到所选位置。"
            phase = .complete
        }
    }

    func confirmImport(_ shelf:Shelf,at origin:Visit) {
        guard origin == visit, phase == .confirmingImport, shelf.foreground,let selection else { return }
        guard let owner,owner(),selection.folder.accepts(selection.url) else { close(shelf); return }
        // Release the maintenance lane before handing off to the existing
        // security-scoped importer. Never infer an action from the URL alone.
        close(shelf)
        guard owner(),shelf.canReviewStorage || (shelf.index == nil && shelf.panel == nil &&
            !shelf.isDemo && !shelf.loading && shelf.progress == nil && selection.folder == .models) else { return }
        switch selection.folder {
        case .models: shelf.importVoiceModel(selection.url)
        case .scripts: shelf.importPack(selection.url)
        case .saves: shelf.transferSaves(source:selection.url)
        }
    }

    private func apply(_ shelf:Shelf) {
        guard let inventory else { return }
        phase = .clearing
        let selected=works, retired=leftovers, choices=checked, snapshot=info
        let clearMenu=menuCache && snapshot.hasMenuCache
        let clearArchives=staging && speech.bytes[.archives] != nil
        Task {
            var messages=[String]()
            var freed:Int64=0
            if !owned { close(shelf); return }
            if !shelf.foreground && removing {
                messages.append("应用已离开前台，未开始清理。")
            } else {
                if !selected.isEmpty || retired {
                    do {
                        let result=try await Task.detached(priority:.utility) {
                            try inventory.remove(selected,leftovers:retired,using:snapshot)
                        }.value
                        shelf.updateInstalledStorage(result.paths)
                        freed += result.removedBytes
                        if result.pending>0 {
                            messages.append("还有 \(result.pending) 个副本未释放，请稍后再清理。")
                        }
                    } catch { messages.append(error.localizedDescription) }
                }
                if clearMenu && shelf.foreground && owned {
                    do {
                        freed += try await Task.detached(priority:.utility) {
                            try inventory.clearCache(snapshot)
                        }.value
                    } catch { messages.append(error.localizedDescription) }
                } else if clearMenu { messages.append("应用已离开前台，保留目录缓存。") }
                var kinds=Set<SpeechStorageKind>()
                if choices.contains(.caches) { kinds.insert(.renders) }
                if clearArchives { kinds.insert(.archives) }
                if choices.contains(.models) { kinds.insert(.models) }
                if !kinds.isEmpty && shelf.foreground && owned {
                    let status=await shelf.localSpeechStorage(clear:kinds)
                    freed += status.removed.values.reduce(0,+)
                    speech=status
                    refreshedRenders=kinds.contains(.renders) && !status.busy && !status.failed.contains(.renders)
                    if status.busy || !status.failed.isDisjoint(with:kinds) { messages.append("部分语音文件仍在使用或无法访问，已保留。") }
                } else if !kinds.isEmpty { messages.append("应用已离开前台，保留语音文件。") }
                if removing && (freed > 0 || messages.isEmpty) { messages.append("已清理 \(Self.size(freed))。") }
            }
            report=messages.joined(separator:"\n")
            phase = .complete
        }
    }

    static func size(_ count:Int64) -> String {
        ByteCountFormatter.string(fromByteCount:count,countStyle:.file)
    }
}

@MainActor
private struct StoragePicker: UIViewControllerRepresentable {
    let item:StorageReview.Picker
    let finish:(UUID,URL?)->Void
    @MainActor final class Coordinator:NSObject,UIDocumentPickerDelegate {
        let parent:StoragePicker
        init(_ parent:StoragePicker) { self.parent=parent }
        func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) {
            parent.finish(parent.item.id,nil)
        }
        func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
            parent.finish(parent.item.id,urls.first)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context:Context) -> UIDocumentPickerViewController {
        let picker:UIDocumentPickerViewController
        if item.folder != nil {
            // Directory hints are best-effort on external file providers.
            // Browse in place instead of copying a model to tmp on selection.
            picker=UIDocumentPickerViewController(forOpeningContentTypes:[.data],asCopy:false)
            picker.directoryURL=item.url
            picker.allowsMultipleSelection=false
        } else {
            picker=UIDocumentPickerViewController(forExporting:[item.url],asCopy:true)
        }
        picker.delegate=context.coordinator
        return picker
    }
    func updateUIViewController(_ controller:UIDocumentPickerViewController,context:Context) {}
}

@MainActor
struct StorageActions: ViewModifier {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf:Shelf
    @StateObject private var flow=StorageReview()

    func body(content:Content) -> some View {
        // The visit survives recomputation when the picker becomes nil.
        let origin=flow.visit
        let picker=Binding<StorageReview.Picker?>(
            get:{ flow.visit == origin ? flow.picker : nil },
            set:{ value in if value == nil { flow.dismissPicker(at:origin) } }
        )
        let open:@MainActor @Sendable (ReaderStorageDestination,StoryIndex,UInt64)->Void = { [weak shelf,weak flow] destination,book,sheet in
            guard let shelf,let flow else { return }
            flow.offer(shelf,destination,at:origin) { [weak shelf,weak book] in
                guard let shelf,let book else { return false }
                return shelf.index === book && shelf.sheetVisit==sheet && shelf.panel == .manage
            }
        }
        return content.disabled(flow.active).allowsHitTesting(!flow.active).accessibilityHidden(flow.active)
            .environment(\.openReaderResource,open)
            .environment(\.chooseSaveLocation,{ book,sheet in open(.export,book,sheet) })
            .overlay {
                if flow.active {
                    // Only the system file picker owns accessibility focus while
                    // it is up. The progress panel underneath has no actions.
                    review.accessibilityHidden(flow.phase == .picking)
                }
            }
            .onAppear { flow.poll(shelf) }
            .onChange(of:shelf.canReviewStorage) { ready in if ready { flow.poll(shelf) } }
            .onChange(of:shelf.foreground) { foreground in if foreground { flow.poll(shelf) } }
            .onReceive(NotificationCenter.default.publisher(for:ReaderStorageDestination.requested)
                .receive(on:RunLoop.main)) { _ in flow.poll(shelf) }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in
                flow.poll(shelf)
            }
            .sheet(item:picker,onDismiss:{ flow.dismissed(shelf,at:origin) }) { item in
                StoragePicker(item:item,finish:flow.picked).interactiveDismissDisabled()
            }
    }

    private var review:some View {
        let visit=flow.visit
        let approval=flow.approval
        let cancel = { flow.interact(visit) { flow.cancel(shelf) } }
        return ZStack {
            Color.black.opacity(0.7).ignoresSafeArea().contentShape(Rectangle())
            VStack(spacing:8) {
                Text(title).font(Antique.type(20)).foregroundColor(Steel.gold)
                    .multilineTextAlignment(.center).minimumScaleFactor(0.75).lineLimit(2)
                if let key=shelf.storageOwner {
                    Text(shelf.bundledWorks?.works.first(where:{ $0.id == key })?.title ?? shelf.index?.story.title ?? key)
                        .lineLimit(2).minimumScaleFactor(0.72).accessibilityIdentifier("storage-current-work")
                }
                if flow.phase == .reviewing {
                    ScrollView {
                        VStack(alignment:.leading,spacing:6) { rows }
                    }
                    .accessibilityIdentifier("storage-options")
                    HStack(spacing:10) {
                        Button(uiLanguage.ui("取消")) { cancel() }.readerShortcut(.cancel)
                            .accessibilityIdentifier("storage-cancel")
                        Button(flow.requested.contains(.saves) ? uiLanguage.ui("选择保存位置"):uiLanguage.ui("清理已选项")) { flow.confirm(shelf,approved:approval) }
                            .disabled(!flow.canApply)
                            .accessibilityIdentifier("storage-confirm")
                    }
                } else if flow.phase == .confirmingImport,let selection=flow.selection {
                    ScrollView {
                        VStack(spacing:10) {
                            Text(verbatim:selection.url.lastPathComponent)
                                .font(.headline).lineLimit(3).truncationMode(.middle)
                            Text(importDetail(selection.folder)).fixedSize(horizontal:false,vertical:true)
                        }.multilineTextAlignment(.center).padding(8)
                    }
                    HStack(spacing:10) {
                        Button(uiLanguage.ui("取消")) { cancel() }.readerShortcut(.cancel)
                            .accessibilityIdentifier("storage-import-cancel")
                        Button(uiLanguage.ui("确认导入","読み込む")) { flow.confirmImport(shelf,at:visit) }
                            .accessibilityIdentifier("storage-import-confirm")
                    }
                } else if flow.phase == .complete {
                    ScrollView {
                        VStack(alignment:.leading,spacing:6) {
                            Text(uiLanguage.noticeLines(flow.report))
                            if flow.refreshedRenders { voiceUsage }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    Button(uiLanguage.ui("关闭")) { cancel() }.readerShortcut(.cancel)
                        .accessibilityIdentifier("storage-close")
                } else {
                    ProgressView().tint(Steel.gold)
                    Text(progressMessage)
                }
            }
            .buttonStyle(SlateButtonStyle()).font(.callout).foregroundColor(Steel.ivory)
            .padding(16).frame(maxWidth:680,maxHeight:480)
            .background {
                if let skin=shelf.classic { StoneBackdrop(skin:skin) }
                else { Steel.panel }
            }
            .modifier(Beveled(metallic:true)).environment(\.localArt,shelf.classic)
            .padding(.horizontal,24).padding(.vertical,12)
            .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { cancel() }
            .modifier(ReaderBackPrompt(enabled:flow.canCancel,
                                       modalReturn:true) { cancel() })
        }
    }

    private var title:String {
        if flow.phase == .confirmingImport { return uiLanguage.ui("确认导入","読み込みの確認") }
        if flow.requested == [.saves] { return uiLanguage.ui("导出存档") }
        if flow.requested == [.caches] { return uiLanguage.ui("缓存管理","キャッシュ管理") }
        return uiLanguage.ui("存储管理")
    }

    private var progressMessage:String {
        switch flow.phase {
        case .clearing: return uiLanguage.ui("正在清理")
        case .exporting: return uiLanguage.ui("正在导出存档")
        case .picking: return uiLanguage.ui("正在打开「文件」","「ファイル」を開いています")
        default: return flow.requested.isEmpty
            ? uiLanguage.ui("正在打开目录","フォルダを開いています") : uiLanguage.ui("正在检查占用")
        }
    }

    private func importDetail(_ folder:ReaderFolder) -> String {
        switch folder {
        case .models:
            return uiLanguage.ui("核验 .ffmodel 后导入。已有完整内置模型时不重复安装。",
                                 ".ffmodel を検証します。正常な内蔵モデルがある場合は重複してインストールしません。")
        case .scripts:
            return uiLanguage.ui("导入 .ffpack 并载入对应作品。原始文件会保留。",
                                 ".ffpack を読み込み、対応する作品を開きます。元のファイルは保持されます。")
        case .saves:
            return uiLanguage.ui("将 .vnsave 追加到本作，不覆盖已有存档。",
                                 ".vnsave をこの作品に追加します。既存のセーブデータは上書きしません。")
        }
    }

    private func row(_ label:String,_ bytes:Int64,_ choice:StorageReview.Choice,_ id:String) -> some View {
        let origin=flow.visit
        let binding=Binding(get:{ flow.selected(choice) },set:{ flow.set(choice,to:$0,at:origin) })
        return Toggle(isOn:binding) {
            HStack {
                Text(label).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:4)
                Text(StorageReview.size(bytes)).monospacedDigit().foregroundColor(Steel.gold)
                    .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
            }
        }
        .frame(minHeight:46).toggleStyle(.switch).tint(Steel.gold).accessibilityIdentifier(id)
        .readerFocusToggle(binding)
        .disabled(!flow.available(choice))
    }

    private var voiceUsage:some View {
        let count=flow.speech.renderFiles, cap=SpeechOptions.historyLimit
        let size=StorageReview.size(flow.cacheBytes)
        return Text(uiLanguage.ui("语音缓存 \(count) / \(cap) 个文件，\(size)",
                                  "音声キャッシュ \(count) / \(cap) 件、\(size)"))
            .fixedSize(horizontal:false,vertical:true)
    }

    @ViewBuilder private var rows:some View {
        if flow.requested.contains(.saves) {
            row(uiLanguage.ui("本作存档 · \(flow.info.saveCount) 份", "この作品のセーブデータ · \(flow.info.saveCount)件"),flow.info.savedBytes,.request(.saves),"storage-saves")
            Text(uiLanguage.ui("只导出存档和命名。上方为本机占用，导出文件大小可能不同。"))
        }
        if flow.requested.contains(.caches) {
            Text(uiLanguage.ui("本应用的缓存","このアプリのキャッシュ")).foregroundColor(Steel.gold)
            row(uiLanguage.ui("端侧生成语音","端末で生成した音声"),flow.cacheBytes,.request(.caches),"storage-caches")
            if !flow.speech.busy && !flow.speech.failed.contains(.renders) { voiceUsage }
            row(uiLanguage.ui("模型安装暂存","モデルのインストール用一時データ"),flow.stagingBytes,.staging,"storage-staging")
            row(uiLanguage.ui("本作目录缓存","この作品の目次キャッシュ"),flow.info.cachedBytes,.menuCache,"storage-menu-cache")
        }
        if flow.requested.contains(.models) {
            if EmbeddedSpeech.required {
                let bytes=Int64(DialogueModelInstaller.archiveSize - DialogueWeights.header.count)
                HStack {
                    Text(uiLanguage.ui("内置模型 · 只读","内蔵モデル · 読み取り専用"))
                    Spacer()
                    Text(StorageReview.size(bytes)).foregroundColor(Steel.gold)
                }.frame(minHeight:44)
            }
            if flow.speech.shared {
                Text(uiLanguage.ui("共享模型 · 已保护","共有モデル · 保護中")).foregroundColor(Steel.gold)
            }
            row(uiLanguage.ui("另装的语音模型","追加の音声モデル"),flow.modelBytes,.request(.models),"storage-models")
            if EmbeddedSpeech.required {
                Text(uiLanguage.ui("只移除本应用另装的模型副本。内置模型、原包和共享模型均会保留。"))
            } else {
                Text(uiLanguage.ui("移除后可重新安装。手动导入的模型原包和应用间共享的模型会保留。"))
            }
        }
        if flow.speech.busy || !flow.speech.failed.isEmpty {
            Text(uiLanguage.ui("部分语音文件正在使用或无法统计，请稍后再检查。"))
        }
        if flow.requested.contains(.packages) {
            Text(uiLanguage.ui("其他作品的导入副本")).foregroundColor(Steel.gold)
            if flow.info.works.isEmpty { Text(uiLanguage.ui("没有可移除的其他作品。")) }
            ForEach(flow.info.works) { item in
                row(item.title,item.bytes,.work(item.id),"storage-work-"+item.id)
            }
            if flow.info.retiredCount>0 {
                row(uiLanguage.ui("之前卸载后残留的副本"),flow.info.retiredBytes,.retired,"storage-leftovers")
            }
            Text(uiLanguage.ui("勾选的作品需再次导入才能使用。保留当前作品、原包和所有存档。"))
        }
        if flow.info.blocked>0 { Text(uiLanguage.ui("已保护 \(flow.info.blocked) 项无法确认归属的文件或作品。", "帰属先を確認できないファイルや作品を\(flow.info.blocked)件保護しました。")) }
    }
}
#endif

// MARK: - Offline resource modules (generated v1)
// 7055024b920ab5db01ff33586871e5bffde7adbe827fd9311ee88c76b178e0be
#if os(iOS)

// MARK: - AssetStatusView
#if os(iOS)
import SwiftUI

private extension AssetProgress {
    var meterFraction: Double {
        fraction.isFinite ? min(1, max(0, fraction)) : 0
    }

    var meterPercent: String { "\(Int(meterFraction * 100))%" }
}

extension AssetStep {
    func title(_ language: SubtitleLanguage) -> String {
        switch self {
        case .checking:  return language.ui("正在核对资源", "リソースを確認中")
        case .preparing: return language.ui("正在准备更新资源", "更新用リソースを準備中")
        case .applying:  return language.ui("正在应用更新", "更新を適用中")
        case .finishing: return language.ui("正在完成更新", "更新を完了しています")
        }
    }
}

/// Only the status itself observes frequent asset updates. The management
/// panel and its current scroll position stay in place throughout the job.
@MainActor
struct AssetStatusView: View {
    private let language: SubtitleLanguage
    private let launching: Bool
    private let canRetry: @MainActor () -> Bool
    @ObservedObject private var progress = AssetProgress.shared

    init(language: SubtitleLanguage, launching: Bool = false,
         canRetry: @escaping @MainActor () -> Bool = { true }) {
        self.language = language
        self.launching = launching
        self.canRetry = canRetry
    }

    var body: some View {
        switch progress.state {
        case .idle:
            if launching { waiting(language.ui("正在启动", "起動中")) }
        case .running(let step, let done, let total):
            VStack(spacing: 6) {
                meter(step.title(language), done: done, total: total)
                backgroundOption
            }
        case .ready:
            Label {
                Text(launching ? language.ui("资源已就绪", "リソースの準備完了")
                     : language.ui("资源已就绪，可直接覆盖安装增量包", "差分版をそのまま上書きインストールできます"))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundColor(Steel.gold)
            }
            .font(.footnote).foregroundColor(Antique.ivory)
            .accessibilityIdentifier("asset-ready")
        case .problem(let fault):
            let paused = fault == .paused
            VStack(spacing: 6) {
                Label {
                    Text(reason(fault)).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: paused ? "pause.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(Steel.gold)
                }
                .font(.callout).foregroundColor(Antique.ivory)
                .accessibilityIdentifier("asset-problem")
                Button(paused ? language.ui("继续", "再開") : language.ui("重试", "再試行")) {
                    guard canRetry(), progress.state == .problem(fault) else { return }
                    progress.retry()
                }
                .frame(maxWidth: 164)
                .readerShortcut(.confirm, active: launching)
                .accessibilityIdentifier(paused ? "asset-resume" : "asset-retry")
            }
        }
    }

    @ViewBuilder
    private var backgroundOption: some View {
        switch progress.mode {
        case .automatic:
            Button(language.ui("在后台继续", "バックグラウンドで続ける")) {
                // Keep this user gesture separate from automatic preparation.
                guard canRetry(), case .running = progress.state,
                      case .automatic = progress.mode else { return }
                progress.requestBackground()
            }
            .frame(maxWidth: 244)
            .readerShortcut(.confirm, active: launching)
            .accessibilityIdentifier("asset-background")
            .accessibilityHint(Text(language.ui("后台处理时间由系统决定。", "実行時間はシステムが決定します。")))
        case .requesting:
            waiting(language.ui("正在申请后台处理", "バックグラウンド処理を申請中"))
        case .continued:
            Text(language.ui("正在后台处理", "バックグラウンドで処理中"))
                .font(.footnote).foregroundColor(Antique.ivory)
                .fixedSize(horizontal: false, vertical: true)
        case .limited:
            Text(language.ui("系统限制了后台处理，保持应用打开可继续。", "バックグラウンド処理が制限されています。アプリを開いたままにしてください。"))
                .font(.footnote).foregroundColor(Antique.ivory)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // Decimal units match the Files app. Keep the calculation local, with
    // no formatter allocation or storage lookup during progress callbacks.
    private func size(_ count: Int64) -> String {
        guard count >= 0 else { return "—" }
        let unit: (scale: Int64, symbol: String)
        switch count {
        case ..<1_000:         return "\(count) B"
        case ..<1_000_000:     unit = (1_000, "kB")
        case ..<1_000_000_000: unit = (1_000_000, "MB")
        default:               unit = (1_000_000_000, "GB")
        }
        let whole = count / unit.scale
        let hundredths = count % unit.scale / (unit.scale / 100)
        let tail = hundredths < 10 ? "0\(hundredths)" : "\(hundredths)"
        return "\(whole).\(tail) \(unit.symbol)"
    }

    private func meter(_ title: String, done: Int, total: Int) -> some View {
        // File counts restart at each step. Only the engine's weighted
        // fraction represents progress across the whole installation.
        let files = language.ui("文件", "ファイル").replacingOccurrences(of: "\n", with: "・")
        let count = total > 0 && done <= total ? "\(done) / \(total)" : "\(done)"
        let amount = size(progress.completedBytes)
        let bytes = progress.totalBytes > 0 ? "\(amount) / \(size(progress.totalBytes))" : amount
        let stepCount = Text(verbatim: "\(files)  \(done >= 0 ? count : "—")")
        let volume = Text(verbatim: bytes)
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(title).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(verbatim: progress.meterPercent).fontWeight(.semibold).foregroundColor(Antique.gilt)
                    .fixedSize()
            }
            .font(.footnote)
            ProgressView(value: progress.meterFraction)
                .progressViewStyle(.linear).tint(Steel.gold).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    stepCount.fixedSize()
                    Spacer(minLength: 0)
                    volume.fixedSize()
                }
                VStack(spacing: 2) { stepCount; volume }
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
        }
        .monospacedDigit().foregroundColor(Antique.ivory)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("asset-progress")
    }

    private func waiting(_ title: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(Steel.gold).accessibilityHidden(true)
            Text(title).font(.footnote).foregroundColor(Antique.ivory)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("asset-waiting")
    }

    private func reason(_ fault: AssetFault) -> String {
        switch fault {
        case .paused:
            return language.ui("资源更新已暂停，可以继续。", "更新を一時停止しました。続きから再開できます。")
        case .noBaseline:
            return language.ui("缺少可复用的资源。请用同一作品的全量包直接覆盖安装，切勿卸载。",
                               "引き継げるリソースがありません。アンインストールせず、同じ作品の完全版を上書きインストールしてください。")
        case .incompatible:
            return language.ui("当前资源与此更新不兼容。请勿卸载，改用同一作品的全量包覆盖安装。",
                               "現在のリソースはこの更新に対応していません。削除せず、同じ作品の完全版を上書きしてください。")
        case .invalid:
            return language.ui("更新包格式无效。请核对安装包，保留应用并覆盖安装正确的版本。",
                               "更新パッケージの形式が無効です。アプリを削除せず、正しい版を上書きしてください。")
        case .damaged:
            return language.ui("资源校验失败。请勿卸载，用同一作品的全量包覆盖安装。",
                               "リソースの検証に失敗しました。削除せず、同じ作品の完全版を上書きしてください。")
        case .noSpace:
            return language.ui("设备储存空间不足。请腾出空间后重试。",
                               "デバイスの空き容量が不足しています。空き容量を増やしてから再試行してください。")
        case .cloneUnavailable:
            return language.ui("系统无法共享资源文件。若重试无效，请继续使用全量包。",
                               "システムがリソースを複製できません。再試行しても失敗する場合は完全版をご利用ください。")
        case .io:
            return language.ui("无法读写资源文件，请稍后重试。",
                               "リソースを読み書きできません。しばらくしてから再試行してください。")
        case .busy:
            return language.ui("资源正被使用，请稍后重试。", "リソースは使用中です。しばらくしてから再試行してください。")
        }
    }
}

/// A full installation is playable throughout preparation. An overlay aligned
/// to the top owns only its own controls, never the surrounding game surface.
@MainActor
struct AssetNoticeView: View {
    @ObservedObject private var progress = AssetProgress.shared
    @AppStorage("ReaderDefaultLanguage") private var defaultLanguage: SubtitleLanguage = .zh
    private let language: SubtitleLanguage?

    init(language: SubtitleLanguage? = nil) { self.language = language }

    var body: some View {
        if case .running = progress.state {
            // Stable across file and step changes. Leaving .running tears down
            // the task and the dismissal state for this run.
            AssetNoticePanel(language: language ?? defaultLanguage, percent: progress.meterPercent)
        }
    }
}

@MainActor
private struct AssetNoticePanel: View {
    private enum Presentation { case waiting, compact, open, closed }
    let language: SubtitleLanguage
    let percent: String
    @State private var presentation: Presentation = .waiting

    private var open: Bool { presentation == .open }

    var body: some View {
        switch presentation {
        case .waiting:
            Color.clear.frame(width: 1, height: 1)
                .allowsHitTesting(false).accessibilityHidden(true)
                .task {
                    do { try await Task.sleep(nanoseconds: 1_500_000_000) }
                    catch { return }
                    guard !Task.isCancelled, presentation == .waiting else { return }
                    presentation = .compact
                }
        case .compact, .open:
            VStack(spacing: 0) {
                strip
                if open {
                    ViewThatFits(in: .vertical) {
                        detail.fixedSize(horizontal: false, vertical: true)
                        ScrollView { detail }
                    }
                    .frame(maxHeight: 220)
                    .layoutPriority(-1)
                }
            }
            .frame(maxWidth: open ? 412 : 162)
            .background {
                if open {
                    Steel.panel.opacity(0.97).modifier(Beveled(metallic: true))
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 6)
            .environment(\.interfaceLanguage, language)
        case .closed:
            EmptyView()
        }
    }

    private var strip: some View {
        HStack(spacing: 0) {
            Button {
                guard presentation == .compact || open else { return }
                presentation = open ? .compact : .open
            } label: {
                HStack(spacing: 5) {
                    Text(verbatim: "更新 \(percent)").monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(open ? language.ui("收起更新进度", "更新状況を折りたたむ")
                                          : language.ui("展开更新进度", "更新状況を表示")))
            .accessibilityValue(Text(verbatim: percent))
            .accessibilityIdentifier("asset-notice-toggle")
            Rectangle().fill(Steel.gold.opacity(0.55)).frame(width: 1, height: 15)
                .allowsHitTesting(false).accessibilityHidden(true)
            Button {
                presentation = .closed
            } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(Text(language.ui("关闭更新提示", "更新通知を閉じる")))
            .accessibilityHint(Text(language.ui("不影响资源处理，可在资源管理中查看。", "処理は続きます。リソース管理で確認できます。")))
            .accessibilityIdentifier("asset-notice-close")
        }
        .readerInteractiveStyle(.plain)
        .font(.footnote.weight(.semibold)).foregroundColor(Antique.gilt)
        .background {
            if !open {
                Capsule().fill(Steel.ink.opacity(0.94))
                    .overlay(Capsule().strokeBorder(Steel.gold.opacity(0.58)))
                    .frame(height: 30).allowsHitTesting(false)
            }
        }
    }

    private var detail: some View {
        AssetStatusView(language: language) { open }
            .buttonStyle(SlateButtonStyle(height: language == .both ? 54 : 44))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.bottom, 8)
    }
}

/// Mounted in place of the game only while an incremental installation is
/// blocked. No artwork, story, model, or per-title settings are needed here.
@MainActor
struct AssetLaunchView: View {
    @AppStorage("ReaderDefaultLanguage") private var language: SubtitleLanguage = .zh

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 12) {
                    Text(language.ui("游戏资源更新", "ゲームリソースの更新"))
                        .font(Antique.type(20)).foregroundColor(Antique.gilt)
                        .accessibilityAddTraits(.isHeader)
                    AssetStatusView(language: language, launching: true)
                        .buttonStyle(SlateButtonStyle(height: language == .both ? 54 : 44))
                }
                .multilineTextAlignment(.center)
                .padding(14)
                .frame(maxWidth: 480)
                .background(Steel.panel)
                .modifier(Beveled(metallic: true))
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height)
            }
        }
        .background(NightSky().ignoresSafeArea())
        .environment(\.interfaceLanguage, language)
    }
}
#endif
#endif
// End of offline resource modules.
