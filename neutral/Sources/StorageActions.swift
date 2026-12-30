#if os(iOS)
import SwiftUI
import UIKit
import Combine

/// A request can arrive before the book, during a file picker, or from a
/// second activation. The same root view retains this coordinator throughout.
@MainActor
private final class StorageReview: ObservableObject {
    enum Phase { case idle, measuring, reviewing, exporting, picking, clearing, complete }
    @Published private(set) var phase=Phase.idle
    @Published private(set) var report=""
    @Published private(set) var picker: StorageExportCopy?
    @Published private(set) var checked=Set<StorageRequest>()
    @Published private(set) var works=Set<String>()
    @Published private(set) var leftovers=false
    @Published private(set) var staging=false
    private(set) var refreshedRenders=false

    private(set) var requested=Set<StorageRequest>()
    private(set) var info=StorageInventory.Snapshot()
    private(set) var speech=SpeechStorageReport()
    private var inventory: StorageInventory?
    private var delivered:Bool?
    private var staged: StorageExportCopy?
    private var token=UUID()
    private var holdCleanup=false
    private(set) var doc137Presented=0
    private(set) var doc137Cancelled=0
    var doc137Reset:Bool { phase == .idle && picker == nil && staged == nil && delivered == nil &&
        requested.isEmpty && StorageRequest.current().isEmpty }

    var active:Bool { phase != .idle }
    var cacheBytes:Int64 { speech.bytes[.renders] ?? 0 }
    var stagingBytes:Int64 { info.cachedBytes + (speech.bytes[.archives] ?? 0) }
    var modelBytes:Int64 { speech.bytes[.models] ?? 0 }
    var removing:Bool { !checked.subtracting([.saves]).isEmpty || !works.isEmpty || leftovers || staging }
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
        guard origin == visit, phase == .reviewing || phase == .complete else { return }
        action()
    }

    enum Choice {
        case request(StorageRequest)
        case work(String)
        case retired
        case staging
    }

    func selected(_ choice: Choice) -> Bool {
        switch choice {
        case .request(let key): return checked.contains(key)
        case .work(let key): return works.contains(key)
        case .retired: return leftovers
        case .staging: return staging
        }
    }

    func available(_ choice: Choice) -> Bool {
        guard phase == .reviewing else { return false }
        switch choice {
        case .request(let key):
            guard requested.contains(key) else { return false }
            switch key {
            case .saves: return requested == [.saves] && info.saveCount > 0
            case .models: return modelBytes > 0 && !speech.busy
            case .caches: return speech.renderFiles > 0 && !speech.busy
            case .packages: return false  // Only individual local copies.
            }
        case .staging:
            return requested.contains(.caches) && !speech.busy && (info.hasMenuCache || speech.bytes[.archives] != nil)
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
        }
    }

    var canApply: Bool {
        guard phase == .reviewing, removing || checked.contains(.saves) else { return false }
        return checked.allSatisfy { available(.request($0)) }
            && works.allSatisfy { available(.work($0)) }
            && (!leftovers || available(.retired))
            && (!staging || available(.staging))
    }

    func poll(_ shelf:Shelf,activation:Bool=false) {
        guard shelf.foreground else { return }
        if activation { holdCleanup=false }
        let requests=StorageRequest.next()
        if active {
            if phase == .reviewing && requested != requests {
                close(shelf,acknowledge:false)
                poll(shelf)
            } else if phase == .exporting || phase == .picking {
                // A repeated Shortcuts invocation joins the current export.
                if requests == [.saves] { StorageRequest.acknowledge([.saves]) }
            }
            return
        }
        if holdCleanup && !requests.contains(.saves) { return }
        guard !requests.isEmpty, let inventory=shelf.beginStorageReview() else { return }
        self.inventory=inventory
        requested=requests
        phase = .measuring
        let ticket=UUID()
        token=ticket
        Task {
            do {
                info=try await Task.detached(priority:.utility) {
                    try inventory.inspect(requests)
                }.value
                if requests.contains(.caches) || requests.contains(.models) {
                    speech=await shelf.localSpeechStorage()
                } else { speech=SpeechStorageReport() }
                guard ticket==token else { return }
                guard requests == StorageRequest.next() else {
                    close(shelf,acknowledge:false)
                    poll(shelf)
                    return
                }
                // Uninstalling a work or removing a model always requires
                // picking that specific item. A Settings switch only opens it.
                checked=[]
                if requests.contains(.saves) && info.saveCount>0 { checked.insert(.saves) }
                works=[]
                leftovers=false
                staging=false
                phase = .reviewing
            } catch {
                guard ticket==token else { return }
                report=error.localizedDescription
                phase = .complete
            }
        }
    }

    func cancel(_ shelf:Shelf) {
        guard phase == .reviewing || phase == .complete else { return }
        close(shelf,acknowledge:true)
    }

    private func close(_ shelf:Shelf,acknowledge:Bool) {
        guard active else { return }
        token=UUID()
        if acknowledge {
            if requested == [.saves] { holdCleanup=true }
            StorageRequest.acknowledge(requested)
        }
        inventory=nil
        requested=[]
        picker=nil
        staged=nil
        delivered=nil
        works=[]
        report=""
        info=StorageInventory.Snapshot()
        speech=SpeechStorageReport()
        refreshedRenders=false
        phase = .idle
        shelf.finishStorageReview()
    }

    func confirm(_ shelf:Shelf, approved:Approval) {
        guard approved == approval, phase == .reviewing, shelf.foreground, canApply else { return }
        guard requested == StorageRequest.next() else {
            close(shelf,acknowledge:false)
            poll(shelf)
            return
        }
        let exporting=requested == [.saves]
        guard checked.isSubset(of:requested), !exporting || !removing else { return }
        StorageRequest.acknowledge(requested)
        requested=[]
        if exporting {
            holdCleanup=true
            phase = .exporting
            Task {
                do {
                    let copy=try await shelf.exportStorageSlots()
                    guard shelf.foreground else {
                        report="应用已离开前台。未导出或清理任何项目。"
                        phase = .complete
                        return
                    }
                    delivered=nil
                    staged=copy
                    phase = .picking
                    doc137Presented+=1
                    picker=copy
                } catch {
                    report=error.localizedDescription
                    phase = .complete
                }
            }
        } else { preconditionFailure("Unexpected removal") }
    }

    func picked(_ id:UUID,success:Bool) {
        // The sheet can write nil before the delegate calls back. Keep the
        // staged copy and accept the first result until the sheet has gone.
        guard phase == .picking, staged?.id==id, delivered == nil else { return }
        if !success { doc137Cancelled+=1 }
        delivered=success
        picker=nil
    }

    func dismissPicker(at origin:Visit) {
        guard origin == visit, phase == .picking, picker != nil else { return }
        picker=nil
    }

    func dismissed(_ shelf:Shelf, at origin:Visit) {
        guard origin == visit, phase == .picking, picker == nil else { return }
        staged=nil
        picker=nil
        guard delivered == true else {
            // Picker cancellation or a swipe dismisses the original request
            // without beginning an accompanying cleanup.
            close(shelf,acknowledge:false)
            return
        }
        report="存档已导出到所选位置。"
        phase = .complete
    }

    private func apply(_ shelf:Shelf) {
        guard let inventory else { return }
        phase = .clearing
        let selected=works, retired=leftovers, choices=checked, snapshot=info
        let clearMenu=staging && snapshot.hasMenuCache
        let clearArchives=staging && speech.bytes[.archives] != nil
        Task {
            var messages=[String]()
            var freed:Int64=0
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
                            messages.append("还有 \(result.pending) 个副本未释放，稍后可重新请求清理。")
                        }
                    } catch { messages.append(error.localizedDescription) }
                }
                if clearMenu {
                    do {
                        freed += try await Task.detached(priority:.utility) {
                            try inventory.clearCache(snapshot)
                        }.value
                    } catch { messages.append(error.localizedDescription) }
                }
                var kinds=Set<SpeechStorageKind>()
                if choices.contains(.caches) { kinds.insert(.renders) }
                if clearArchives { kinds.insert(.archives) }
                if choices.contains(.models) { kinds.insert(.models) }
                if !kinds.isEmpty && shelf.foreground {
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
    let copy:StorageExportCopy
    let finish:(UUID,Bool)->Void
    @MainActor final class Coordinator:NSObject,UIDocumentPickerDelegate {
        let parent:StoragePicker
        init(_ parent:StoragePicker) { self.parent=parent }
        func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) {
            parent.finish(parent.copy.id,false)
        }
        func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
            parent.finish(parent.copy.id,!urls.isEmpty)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context:Context) -> UIDocumentPickerViewController {
        let picker=UIDocumentPickerViewController(forExporting:[copy.url],asCopy:true)
        picker.delegate=context.coordinator
        // Simulator-only AX tag on the existing, already visible system view. Never present or replace it.
        Task { @MainActor [weak picker] in
            for _ in 0..<230 {
                guard let picker=picker, !Task.isCancelled else { return }
                if let view=picker.viewIfLoaded, let window=view.window,
                   window.windowScene?.activationState == .foregroundActive,
                   !picker.isBeingDismissed, !view.isHidden, !view.bounds.isEmpty {
                    if (view.accessibilityIdentifier ?? "").isEmpty { view.accessibilityIdentifier="ds16-picker" }
                    return
                }
                try? await Task.sleep(nanoseconds:200_000_000)
            }
        }

        return picker
    }
    func updateUIViewController(_ controller:UIDocumentPickerViewController,context:Context) {}
}

@MainActor
struct StorageActions: ViewModifier {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf:Shelf
    @StateObject private var flow=StorageReview()
    @State private var doc137Armed=false
    private var doc137Status:String {
        guard flow.doc137Reset, shelf.alert==nil, shelf.progress==nil, !shelf.transferring,
              !shelf.selectFile, !shelf.doc137Invalid, !shelf.slots.isEmpty,
              shelf.doc137Slots.map({ $0 == Set(shelf.slots.keys) }) ?? true else { return "busy" }
        return [shelf.doc137Opened,shelf.doc137Closed,flow.doc137Presented,flow.doc137Cancelled,
                shelf.doc137Archive].map { String($0) }.joined(separator:".")
    }

    func body(content:Content) -> some View {
        // The visit survives recomputation when the picker becomes nil.
        let origin=flow.visit
        let picker=Binding<StorageExportCopy?>(
            get:{ flow.visit == origin ? flow.picker : nil },
            set:{ value in if value == nil { flow.dismissPicker(at:origin) } }
        )
        return content.disabled(flow.active).allowsHitTesting(!flow.active).accessibilityHidden(flow.active)
            .overlay {
                if flow.active { review }
            }
            .overlay(alignment:.topTrailing) {
                if ProcessInfo.processInfo.arguments.contains("-SessionCheck") {
                Text(verbatim:doc137Status).font(.caption2).allowsHitTesting(false)
                  .accessibilityIdentifier("document-137-state")
                }
            }
            .onAppear { flow.poll(shelf) }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)) { _ in
                if ProcessInfo.processInfo.arguments.contains("-D137Settings") && !flow.active &&
                    !shelf.slots.isEmpty { doc137Armed=true }
            }
            .onChange(of:shelf.canReviewStorage) { ready in if ready { flow.poll(shelf) } }
            .onReceive(NotificationCenter.default.publisher(for:StorageRequest.requested)
                .receive(on:RunLoop.main)) { _ in flow.poll(shelf,activation:true) }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in
                if doc137Armed {
                    doc137Armed=false
                    precondition(!flow.active && StorageRequest.current().isEmpty)
                    StorageRequest.request([.saves])
                }
                flow.poll(shelf,activation:true)
            }
            .sheet(item:picker,onDismiss:{ flow.dismissed(shelf,at:origin) }) { copy in
                StoragePicker(copy:copy,finish:flow.picked).interactiveDismissDisabled()
            }
    }

    private var review:some View {
        let visit=flow.visit
        let approval=flow.approval
        let cancel = { flow.interact(visit) { flow.cancel(shelf) } }
        return ZStack {
            Color.black.opacity(0.7).ignoresSafeArea().contentShape(Rectangle())
            VStack(spacing:8) {
                Text(uiLanguage.ui("存储管理")).font(Antique.type(21)).foregroundColor(Steel.gold)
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
                    .accessibilityIdentifier(flow.phase == .picking ? "ds13-picking" : "ds13-exporting")
                    Text(flow.phase == .measuring ? uiLanguage.ui("正在检查占用") : flow.phase == .clearing ? uiLanguage.ui("正在清理") : uiLanguage.ui("正在导出存档"))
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
            .modifier(ReaderBackPrompt(enabled:flow.phase == .reviewing || flow.phase == .complete,
                                       modalReturn:true) { cancel() })
        }
    }

    private func row(_ label:String,_ bytes:Int64,_ choice:StorageReview.Choice,_ id:String) -> some View {
        let origin=flow.visit
        let binding=Binding(get:{ flow.selected(choice) },set:{ flow.set(choice,to:$0,at:origin) })
        return Toggle(isOn:binding) {
            HStack {
                Text(label).lineLimit(2)
                Spacer()
                Text(StorageReview.size(bytes)).foregroundColor(Steel.gold)
            }
        }
        .frame(minHeight:46).toggleStyle(.switch).tint(.teal).accessibilityIdentifier(id)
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
            row(uiLanguage.ui("端侧生成语音","端末で生成した音声"),flow.cacheBytes,.request(.caches),"storage-caches")
            if !flow.speech.busy && !flow.speech.failed.contains(.renders) { voiceUsage }
            row(uiLanguage.ui("安装暂存和目录缓存","インストール用の一時データと目次キャッシュ"),flow.stagingBytes,.staging,"storage-staging")
        }
        if flow.requested.contains(.models) {
            row(uiLanguage.ui("本应用的本机语音模型"),flow.modelBytes,.request(.models),"storage-models")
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
