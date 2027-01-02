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

/// The game and the pre-launch resource screen must identify the installed app,
/// even before a work is selected. A signed bundle ID or a save file can change.
private struct InstalledAssetBuild {
    let version: String
    let build: String
    let product: String
    let incremental: Bool

    init(info: [String:Any], incremental: Bool) {
        func number(_ key: String) -> String {
            guard let text = info[key] as? String, (1...32).contains(text.utf8.count),
                  text.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                      !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
                  }) else { return "—" }
            return text
        }
        version = number("CFBundleShortVersionString")
        build = number("CFBundleVersion")
        product = info["FFAssetProduct"] as? String ?? ""
        self.incremental = incremental
    }

    func title(_ language: SubtitleLanguage) -> String {
        let names: (String,String)
        switch product {
        case "FairiesFalldown": names = ("首作独立版", "第1作 単体版")
        case "Empress": names = ("二代独立版", "第2作 単体版")
        case "Gale": names = ("外传独立版", "外伝 単体版")
        case "EasternTurmoil": names = ("三代独立版", "第3作 単体版")
        case "IronAndNakedCollection": names = ("四作合集", "4作品セット")
        default: names = ("未识别的应用", "不明なアプリ")
        }
        let kind = incremental ? ("增量包","差分版") : ("全量包","完全版")
        return language.ui("\(names.0) · \(kind.0)", "\(names.1) · \(kind.1)")
    }

    func engine(_ language: SubtitleLanguage) -> String {
        language.ui("引擎版本 \(version) · 构建 \(build)", "エンジン \(version) · ビルド \(build)")
    }

    func changes(_ language: SubtitleLanguage) -> [String] {
        // Keep each set of notes bound to its own installed release.
        if version == "1.3.29" {
            return [
                language.ui("修正最大化显示时画面上移的问题，首页主图和右侧按钮上下居中。",
                            "最大表示時の上ずれを修正し、タイトル画像と右側のボタンを上下中央に揃えました。"),
                language.ui("缺少所选语言的配音时，可在本机合成中文或日文。回看中的 [AI] 仅表示本机生成的声音。",
                            "選択した言語の音声がない場合は端末で日本語または中国語を合成します。履歴の [AI] は端末で生成した音声だけに付きます。"),
                language.ui("系统设置可选择自动载入 Core ML 模型。资源管理会显示能否安装更新包。",
                            "設定アプリで Core ML モデルの自動読み込みを選べます。差分版を利用できるかどうかはリソース管理に表示されます。")
            ]
        }
        if version == "1.3.28" {
            return [
                language.ui("全量版准备就绪后，可连续覆盖安装更新包。下次打开时自动处理差异。",
                            "完全版の準備が済めば、途中で起動せずに続けて上書き更新できます。次回起動時に差分を適用します。"),
                language.ui("更新中断后自动续做，必要时先恢复上次可用资源，再应用新版本。",
                            "中断した更新を再開します。必要に応じて元のリソースに戻してから新版を適用します。"),
                language.ui("自动清理过期的资源索引、临时文件和空目录。存档、设置和导入内容保留。",
                            "古いリソース索引、一時ファイル、空のフォルダを自動で整理します。セーブ、設定、読み込んだデータは保持します。")
            ]
        }
        guard version == "1.3.27" else { return [] }
        return [
            language.ui("补充日文台词和语音，改进旁白、角色自动配音和回看重播。", "日本語の台詞と音声を追加し、ナレーション、キャラクターの自動音声と履歴再生を改善しました。"),
            language.ui("字幕和配音可分别跟随系统设置中的游戏语言，或按作品固定。", "字幕と音声はそれぞれ設定のゲーム言語に従うか、作品ごとに固定できます。"),
            language.ui("存档与备份支持 iCloud 手动和自动同步，显示进度和时间。", "セーブとバックアップで、iCloudの手動・自動同期に対応し、進捗と時刻を表示します。"),
            language.ui("改进外设操作面板的按键编辑与退出。", "外部機器のキー編集と操作画面の閉じ方を改善しました。"),
            language.ui("调整横屏布局和图层显示。", "横画面のレイアウトとレイヤー表示を調整しました。"),
            language.ui("改进自动阅读、快进和设置记忆。", "オート再生、早送り、設定の保存を改善しました。"),
            language.ui("改进角色试听，优化本机语音合成的内存使用。", "キャラクターの試聴と端末内音声合成のメモリ使用を改善しました。"),
            language.ui("更新存储管理与覆盖安装提示。", "ストレージ管理と上書き更新の案内を見直しました。")
        ]
    }

    func note(_ language: SubtitleLanguage) -> String {
        if incremental {
            return language.ui("复用本机资源，只处理本次更新的差异。",
                               "端末にあるリソースを再利用し、変更分だけを適用します。")
        }
        return language.ui("全量包可直接游玩。使用更新包前，请先完成资源准备。",
                           "完全版はそのまま遊べます。差分版の利用前にリソースの準備を完了してください。")
    }
}

@MainActor
struct AssetBuildSummary: View {
    let language: SubtitleLanguage
    @State private var expanded = false
    private static let installed = InstalledAssetBuild(info: Bundle.main.infoDictionary ?? [:],
                                                       incremental: AssetDepot.incremental)

    var body: some View {
        let app = Self.installed
        let changes = app.changes(language)
        VStack(spacing: 4) {
            Text(verbatim: app.title(language))
                .font(Antique.type(16)).foregroundColor(Antique.gilt)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("asset-build-product")
            Text(verbatim: app.engine(language))
                .font(.subheadline.weight(.medium)).monospacedDigit()
                .accessibilityIdentifier("asset-build-version")
            Text(verbatim: app.note(language))
                .font(.footnote)
                .accessibilityIdentifier("asset-build-info")
            if !changes.isEmpty {
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(changes.indices, id: \.self) { index in
                            Text(verbatim: changes[index])
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                } label: {
                    Text(language.ui("本次更新", "今回の更新内容"))
                        .font(Antique.type(15)).foregroundColor(Steel.gold)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .tint(Steel.gold)
                .accessibilityIdentifier("asset-release-notes")
            }
        }
        .foregroundColor(Antique.ivory)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }
}

/// The service owns the switches and the per-work status. Reading Settings
/// defaults here could show the previous work while a collection switches.
@MainActor
private struct ReaderSaveBackupPanel: View {
    let skin: ClassicSkin
    let permitted: () -> Bool
    @EnvironmentObject private var shelf: Shelf
    @State private var visit = UUID()

    private func check(_ label: String, selected: Bool, id: String,
                       perform: @escaping () -> Void) -> some View {
        let language = shelf.prefs.subtitles
        return Button(label, action: perform)
            .buttonStyle(OriginalCheckStyle(skin: skin, name: ConfirmationKind.save.rawValue,
                                             checked: selected, showCaption: true))
            .accessibilityIdentifier(id)
            .accessibilityLabel(label)
            .accessibilityValue(selected ? language.ui("开") : language.ui("关"))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func report(_ state: CloudSaveStatus, language: SubtitleLanguage, busy: Bool) -> some View {
        let last = CloudSaveStatus.timestamp(state.lastSync)
        let checked = CloudSaveStatus.timestamp(state.checked)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if busy && state.progress == nil {
                    ProgressView().controlSize(.small).tint(Steel.gold).accessibilityHidden(true)
                }
                Text(verbatim: state.phase.title(language)).foregroundColor(Steel.gold)
            }
            Text(verbatim: language.cloudDetail(state)).accessibilityIdentifier("cloud-sync-status")
            if let progress = state.progress, progress.total > 0 {
                Text(verbatim: progress.summary(language)).accessibilityIdentifier("cloud-sync-progress")
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
                    .tint(Steel.gold).accessibilityHidden(true)
            }
            Text(verbatim: language.ui("上次成功同步　" + last, "前回の同期成功　" + last))
                .accessibilityIdentifier("cloud-sync-last-success")
            Text(verbatim: language.ui("最近检查　" + checked, "最終確認　" + checked))
                .accessibilityIdentifier("cloud-sync-last-check")
        }
        .font(Antique.type(15)).foregroundColor(Antique.ivory)
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        let language = shelf.prefs.subtitles
        let enabled = shelf.cloudSyncEnabled
        let automatic = shelf.cloudSyncAutomatic
        let busy = shelf.cloudSyncBusy
        let origin = visit
        let current = { visit == origin && permitted() }
        let columns = [GridItem(.adaptive(minimum: 155), spacing: 6)]
        VStack(alignment: .leading, spacing: 7) {
            Text(language.ui("存档与备份", "セーブとバックアップ"))
                .font(Antique.type(17)).foregroundColor(Antique.gilt).accessibilityAddTraits(.isHeader)
            if Bundle.main.infoDictionary?["FFAssetProduct"] as? String == "IronAndNakedCollection" {
                Text(language.ui("四作共用开关。这里只检查当前作品，并显示本作的同步状态。",
                                 "設定は4作品共通です。確認と同期状況の表示は現在の作品が対象です。"))
            }
            LazyVGrid(columns: columns, spacing: 6) {
                check(language.ui("iCloud 存档", "iCloud セーブ"),
                      selected: enabled, id: "cloud-sync-toggle") {
                    guard current(), shelf.cloudSyncEnabled == enabled else { return }
                    shelf.setCloudSyncEnabled(!enabled)
                }
                check(language.ui("自动同步", "自動同期"),
                      selected: enabled && automatic, id: "cloud-sync-auto") {
                    guard current(), enabled, shelf.cloudSyncEnabled,
                          shelf.cloudSyncAutomatic == automatic else { return }
                    shelf.setCloudSyncAutomatic(!automatic)
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.55)
                Button(language.ui("立即检查并同步", "今すぐ確認・同期")) {
                    guard current(), enabled, shelf.cloudSyncEnabled,
                          !busy, !shelf.cloudSyncBusy else { return }
                    shelf.syncCloudSaves()
                }
                .buttonStyle(FileButtonStyle(skin: skin, multiline: true))
                .accessibilityIdentifier("cloud-sync-now")
                .disabled(!enabled || busy)
                SystemSaveSettingsLink(permitted: current)
                    .buttonStyle(FileButtonStyle(skin: skin, multiline: true))
            }
            .disabled(!permitted())
            report(shelf.cloudSyncStatus, language: language, busy: busy)
            if enabled && automatic {
                Text(language.ui("存档变更后自动同步。后台可继续上传，处理时间由系统决定。",
                                 "セーブの変更を自動で同期します。バックグラウンドでのアップロードはシステムの許可時間内で行います。"))
            } else if enabled {
                Text(language.ui("自动同步已关闭。需要同步时，请点「立即检查并同步」。",
                                 "自動同期はオフです。同期するには「今すぐ確認・同期」を押してください。"))
            }
            Text(language.ui("上方的「导出存档」可单独备份本作，无需开启 iCloud。",
                             "上の「セーブデータを書き出す」で iCloud を使わずにこの作品をバックアップできます。"))
        }
        .font(.footnote).foregroundColor(Antique.ivory)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8).background(Color.black.opacity(0.26))
        .overlay(Rectangle().strokeBorder(Steel.gold.opacity(0.42), lineWidth: 1).allowsHitTesting(false))
        .onDisappear { visit = UUID() }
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
        if let book = shelf.index {
            let visit = shelf.sheetVisit
            ReaderSaveBackupPanel(skin: skin) {
                visible() && shelf.canReviewStorage && shelf.panel == .manage
                    && shelf.index === book && shelf.sheetVisit == visit
            }
        }
        if let openResource, let book=shelf.index {
            let visit=shelf.sheetVisit
            let launch: (ReaderStorageDestination) -> Void = { destination in
                guard visible() else { return }
                openResource(destination,book,visit)
            }
            let columns=[GridItem(.adaptive(minimum:124,maximum:240),spacing:5)]
            VStack(spacing:6) {
                VStack(spacing: 6) {
                    AssetBuildSummary(language: language)
                    AssetStatusView(language:language) {
                        visible() && shelf.canReviewStorage && shelf.index === book
                            && shelf.sheetVisit == visit
                    }
                    Divider().overlay(Steel.gold.opacity(0.5))
                    AssetIntegrityView(language:language) {
                        visible() && shelf.canReviewStorage && shelf.index === book
                            && shelf.sheetVisit == visit
                    }
                }
                .padding(8)
                .background(Color.black.opacity(0.26))
                .overlay(Rectangle().strokeBorder(Steel.gold.opacity(0.42),lineWidth:1)
                    .allowsHitTesting(false))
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
                VStack(spacing:3) {
                    Text(language.ui("在「文件」中打开本应用，找到以下目录","「ファイル」でこのアプリを開き、次のフォルダを選びます"))
                    Text(verbatim:"游戏数据 / \(book.story.projectID)")
                        .font(.system(.footnote,design:.monospaced)).foregroundColor(Steel.gold)
                    Text(language.ui("切到后台后可编辑「设置.json」。导出的备份放在「存档」里，游戏进度单独保存。",
                                     "アプリをバックグラウンドにすると「设置.json」を編集できます。書き出したバックアップは「存档」にあり、ゲームの進行状況は別に保存されます。"))
                    Text(language.ui("应用目录下的 Models 可放模型源包，Content 可放脚本包。选中的文件确认后才会导入。内置模型无需导入。",
                                     "アプリ直下の Models にモデルを、Content にスクリプトを置けます。選んだファイルは確認後に読み込まれます。内蔵モデルはそのまま使えます。"))
                }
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
        let directoryHint: URL?
        init(export:StorageExportCopy,directory:URL?) {
            id=export.id
            url=export.url
            folder=nil
            directoryHint=directory
        }
        init(folder:ReaderFolder,directory:URL) {
            id=UUID()
            url=directory
            self.folder=folder
            directoryHint=directory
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
    private var measurement: Task<Void, Never>?
    @Published private(set) var measuringImports = false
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

    var canCancel:Bool { phase == .measuring || phase == .reviewing || phase == .confirmingImport || phase == .complete }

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
        measurement = Task {
            defer { if ticket == token { measurement = nil } }
            do {
                try Task.checkCancellation()
                if case .files(let folder)=destination {
                    let directory=try await Task.detached(priority:.userInitiated) {
                        try folder.directory(in:inventory)
                    }.value
                    guard ticket==token else { return }
                    guard owned else { close(shelf); return }
                    present(Picker(folder:folder,directory:directory),shelf)
                    return
                }
                async let local = inventory.measure(requests.subtracting([.packages]))
                let status:SpeechStorageReport
                if requests.contains(.caches) || requests.contains(.models) {
                    status=await shelf.localSpeechStorage()
                } else { status=SpeechStorageReport() }
                let snapshot = try await local
                guard ticket==token, !Task.isCancelled else { return }
                guard owned else { close(shelf); return }
                info=snapshot
                speech=status
                // Only a pure export may ever start with a selected item.
                checked=requests == [.saves] && info.saveCount>0 ? [.saves] : []
                measuringImports = requests.contains(.packages)
                phase = .reviewing
                // Imported works can contain thousands of small files.
                // The other rows, including Close, are already usable.
                if measuringImports {
                    let complete = try await inventory.measure([.packages], startingWith:snapshot)
                    guard ticket == token, !Task.isCancelled, phase == .reviewing else { return }
                    guard owned else { close(shelf); return }
                    info = complete
                    measuringImports = false
                }
            } catch {
                guard ticket==token, !Task.isCancelled else { return }
                if measuringImports {
                    info.blocked += 1
                    measuringImports = false
                    return
                }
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

    private func stopMeasurement() {
        measurement?.cancel()
        measurement = nil
        measuringImports = false
    }

    private func close(_ shelf:Shelf) {
        guard active else { return }
        token=UUID()
        stopMeasurement()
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
        stopMeasurement()
        requested=[]
        if exporting {
            guard let inventory else { close(shelf); return }
            phase = .exporting
            let ticket=token
            Task {
                do {
                    guard token==ticket, phase == .exporting else { return }
                    guard owned else { close(shelf); return }
                    let copy=try await shelf.exportStorageSlots()
                    guard token==ticket, phase == .exporting else { return }
                    // Suggest the public backup folder, never the live save root.
                    // A removed or unsafe folder falls back to the system picker.
                    let directory=await Task.detached(priority:.userInitiated) {
                        try? ReaderFolder.saves.directory(in:inventory,createMissing:false)
                    }.value
                    guard token==ticket, phase == .exporting else { return }
                    guard owned else { close(shelf); return }
                    staged=copy
                    present(Picker(export:copy,directory:directory),shelf)
                } catch {
                    guard token==ticket, phase == .exporting else { return }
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
        count == 0 ? "0 B":ByteCountFormatter.string(fromByteCount:count,countStyle:.file)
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
            picker.allowsMultipleSelection=false
        } else {
            picker=UIDocumentPickerViewController(forExporting:[item.url],asCopy:true)
        }
        if let directory=item.directoryHint { picker.directoryURL=directory }
        picker.delegate=context.coordinator
        return picker
    }
    func updateUIViewController(_ controller:UIDocumentPickerViewController,context:Context) {}
}

@MainActor
private struct StorageActionStyle: ViewModifier {
    let skin:ClassicSkin?
    let dual:Bool
    @ViewBuilder func body(content:Content) -> some View {
        if let skin {
            content.buttonStyle(FileButtonStyle(skin:skin,multiline:true))
        } else {
            content.buttonStyle(SlateButtonStyle(height:dual ? 54:44))
        }
    }
}

/// Only active rows are controls. A lock or dash and an explicit reason
/// distinguish protected data, unavailable measurements and empty entries.
private struct StorageLine: View {
    let ink:VolumeInk
    let title:String
    let note:String?
    let capacity:String
    let mark:Mark
    enum Mark { case clear, checked, locked, empty }

    private var selectable:Bool { mark == .clear || mark == .checked }
    private var selected:Bool { mark == .checked }

    private var glyph:some View {
        ZStack {
            if selectable {
                Rectangle().fill(selected ? ink.tint:Steel.ink.opacity(0.8))
                    .modifier(Beveled(metallic:selected,inset:!selected))
                if selected {
                    Image(systemName:"checkmark").font(.system(size:15,weight:.black))
                        .foregroundColor(ink.plate)
                }
            } else {
                Image(systemName:mark == .locked ? "lock.fill":"minus")
                    .font(.system(size:15,weight:.semibold)).foregroundColor(Steel.silver)
            }
        }
        .frame(width:24,height:24)
        .accessibilityHidden(true)
    }

    private var names:some View {
        VStack(alignment:.leading,spacing:2) {
            Text(verbatim:title).font(Antique.type(16))
                .foregroundColor(selected ? ink.tint:Antique.ivory)
            if let note {
                Text(verbatim:note).font(.footnote)
                    .foregroundColor(selectable ? ink.tint:Steel.silver)
            }
        }
        .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
    }

    var body:some View {
        let amount=Text(verbatim:capacity).font(.callout).monospacedDigit()
            .foregroundColor(selectable ? ink.tint:Steel.silver)
        HStack(spacing:9) {
            glyph
            ViewThatFits(in:.horizontal) {
                HStack(spacing:5) {
                    names.fixedSize(horizontal:true,vertical:true)
                    Spacer(minLength:0)
                    amount.fixedSize()
                }
                VStack(alignment:.leading,spacing:3) {
                    names
                    amount.frame(maxWidth:.infinity,alignment:.trailing)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
        }
        .padding(.horizontal,9).padding(.vertical,6)
        .frame(maxWidth:.infinity,minHeight:48,alignment:.leading)
        .background {
            LinearGradient(colors:[ink.plate.opacity(selectable ? 0.95:0.45),Steel.ink.opacity(0.68)],
                           startPoint:.top,endPoint:.bottom)
            if selected { ink.tint.opacity(0.13) }
        }
        .overlay { Rectangle().strokeBorder(ink.tint.opacity(selected ? 0.88:0.22),lineWidth:selected ? 1.5:1) }
        .contentShape(Rectangle())
    }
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

    private var ink:VolumeInk { VolumeInk(shelf.index?.story.theme) }

    private var review:some View {
        let visit=flow.visit
        let approval=flow.approval
        let cancel = { flow.interact(visit) { flow.cancel(shelf) } }
        return GeometryReader { geometry in
            let small=geometry.size.width < 430 || geometry.size.height < 290
            let together=geometry.size.height < (uiLanguage == .both ? 272:226) ||
                         geometry.size.width < 330
            ZStack {
                Color.black.opacity(0.7).ignoresSafeArea().contentShape(Rectangle())
                VStack(spacing:small ? 5:9) {
                    if !together { heading }
                    // Keep controls pinned when there is room. A short window
                    // must still scroll all the way to Confirm and Cancel.
                    ScrollView {
                        VStack(spacing:8) {
                            if together { heading }
                            details
                            if together { actions(visit,approval,cancel,stacked:geometry.size.width < 284) }
                        }
                        .frame(maxWidth:.infinity)
                        .padding(.horizontal,2).padding(.vertical,3)
                    }
                    .id(visit.phase)
                    .accessibilityIdentifier(flow.phase == .reviewing ? "storage-options":"storage-detail")
                    if !together { actions(visit,approval,cancel,stacked:false) }
                }
                .font(.callout).foregroundColor(Steel.ivory)
                .padding(small ? 8:15).frame(maxWidth:680,maxHeight:480)
                .background {
                    if let skin=shelf.classic { StoneBackdrop(skin:skin) }
                    else { Steel.panel }
                }
                .modifier(Beveled(metallic:true))
                .environment(\.localArt,shelf.classic)
                .environment(\.interfaceLanguage,uiLanguage)
                .padding(.horizontal,small ? 8:24).padding(.vertical,small ? 4:12)
                .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { cancel() }
                .modifier(ReaderBackPrompt(enabled:flow.canCancel,
                                           modalReturn:true) { cancel() })
            }
        }
    }

    private var heading:some View {
        HStack(spacing:8) {
            Rectangle().fill(ink.tint.opacity(0.55)).frame(height:1)
            VStack(spacing:8) {
                Text(title).font(Antique.type(20)).foregroundColor(Steel.gold)
                    .multilineTextAlignment(.center).minimumScaleFactor(0.75).lineLimit(2)
                if let key=shelf.storageOwner {
                    Text(shelf.bundledWorks?.works.first(where:{ $0.id == key })?.title ?? shelf.index?.story.title ?? key)
                        .lineLimit(2).minimumScaleFactor(0.72).accessibilityIdentifier("storage-current-work")
                }
                if flow.phase == .reviewing {
                    Capsule().fill(ink.tint.opacity(0.75)).frame(width:48,height:2)
                        .accessibilityHidden(true)
                }
            }
            .fixedSize(horizontal:false,vertical:true)
            .layoutPriority(1).accessibilityAddTraits(.isHeader)
            Rectangle().fill(ink.tint.opacity(0.55)).frame(height:1)
        }
    }

    @ViewBuilder private var details:some View {
        if flow.phase == .reviewing {
            VStack(alignment:.leading,spacing:6) { rows }
        } else if flow.phase == .confirmingImport,let selection=flow.selection {
            VStack(spacing:10) {
                Text(verbatim:selection.url.lastPathComponent)
                    .font(.headline).lineLimit(3).truncationMode(.middle)
                Text(importDetail(selection.folder)).fixedSize(horizontal:false,vertical:true)
            }.multilineTextAlignment(.center).padding(8)
        } else if flow.phase == .complete {
            VStack(alignment:.leading,spacing:6) {
                Text(uiLanguage.noticeLines(flow.report))
                if flow.refreshedRenders { voiceUsage }
            }.frame(maxWidth:.infinity,alignment:.leading)
        } else {
            ProgressView().tint(ink.tint)
            Text(progressMessage).multilineTextAlignment(.center)
        }
    }

    @ViewBuilder private func actions(_ visit:StorageReview.Visit,_ approval:StorageReview.Approval,
                                      _ cancel:@escaping () -> Void,stacked:Bool) -> some View {
        if flow.canCancel {
            Group {
                if case .reviewing = flow.phase {
                    let exporting=flow.requested == [.saves]
                    if !exporting { selectionTotal }
                    let layout = stacked ? AnyLayout(VStackLayout(spacing:4)):AnyLayout(HStackLayout(spacing:8))
                    layout { reviewButtons(exporting,approval,cancel) }
                } else if flow.phase == .confirmingImport {
                    let layout = stacked ? AnyLayout(VStackLayout(spacing:4)):AnyLayout(HStackLayout(spacing:8))
                    layout {
                        Button(uiLanguage.ui("取消"),action:cancel).readerShortcut(.cancel)
                            .accessibilityIdentifier("storage-import-cancel")
                        Button(uiLanguage.ui("确认导入","読み込む")) { flow.confirmImport(shelf,at:visit) }
                            .accessibilityIdentifier("storage-import-confirm")
                    }
                } else {
                    Button(uiLanguage.ui("关闭"),action:cancel).readerShortcut(.cancel)
                        .accessibilityIdentifier("storage-close")
                }
            }.modifier(StorageActionStyle(skin:shelf.classic,dual:uiLanguage == .both))
        }
    }

    @ViewBuilder private func reviewButtons(_ exporting:Bool,_ approval:StorageReview.Approval,
                                            _ cancel:@escaping () -> Void) -> some View {
        Button(uiLanguage.ui("取消"),action:cancel).readerShortcut(.cancel)
            .accessibilityIdentifier("storage-cancel")
        Button(exporting ? uiLanguage.ui("选择保存位置"):uiLanguage.ui("确认清理","選択分を削除")) {
            flow.confirm(shelf,approved:approval)
        }
        .disabled(!flow.canApply)
        .accessibilityIdentifier("storage-confirm")
    }

    private var selectionTotal:some View {
        let count=flow.checked.count + flow.works.count + [flow.leftovers,flow.staging,flow.menuCache].filter { $0 }.count
        var bytes=flow.info.works.reduce(Int64(0)) { $0 + (flow.works.contains($1.id) ? $1.bytes:0) }
        if flow.checked.contains(.caches) { bytes += flow.cacheBytes }
        if flow.checked.contains(.models) { bytes += flow.modelBytes }
        if flow.staging { bytes += flow.stagingBytes }
        if flow.leftovers { bytes += flow.info.retiredBytes }
        if flow.menuCache { bytes += flow.info.cachedBytes }
        let total=StorageReview.size(bytes)
        let label=count == 0
            ? uiLanguage.ui("勾选要清理的项目","削除する項目を選んでください")
            : uiLanguage.ui("已选 \(count) 项 · \(total)","選択中 \(count) 件 · \(total)")
        return Text(label).font(.footnote).monospacedDigit()
            .foregroundColor(count == 0 ? Steel.silver:ink.tint)
            .fixedSize(horizontal:false,vertical:true).multilineTextAlignment(.center)
            .accessibilityIdentifier("storage-selected")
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

    private func section(_ label:String) -> some View {
        HStack(spacing:7) {
            Image(systemName:"diamond.fill").font(.system(size:8)).accessibilityHidden(true)
            Text(label).font(Antique.type(15)).fixedSize(horizontal:false,vertical:true)
                .layoutPriority(1).accessibilityAddTraits(.isHeader)
            Rectangle().fill(ink.tint.opacity(0.4)).frame(height:1)
        }.foregroundColor(ink.tint).padding(.top,4)
    }

    private func note(_ label:String) -> some View {
        Text(label).font(.footnote).foregroundColor(Steel.ivory)
            .fixedSize(horizontal:false,vertical:true).padding(.horizontal,4)
    }

    private func readOnly(_ label:String,_ bytes:Int64?,_ reason:String,_ id:String,
                          empty:Bool=false) -> some View {
        let size=bytes.map { StorageReview.size($0) }
        let value=[reason,size].compactMap { $0 }.joined(separator:" · ")
        return StorageLine(ink:ink,title:label,note:reason,capacity:size ?? "—",
                           mark:empty ? .empty:.locked)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(Text(verbatim:label)).accessibilityValue(Text(verbatim:value))
            .accessibilityIdentifier(id)
    }

    @ViewBuilder private func row(_ label:String,_ bytes:Int64,_ choice:StorageReview.Choice,
                                  _ id:String,kind:SpeechStorageKind?=nil,detail:String?=nil) -> some View {
        let origin=flow.visit
        if flow.available(choice) {
            let selected=flow.selected(choice)
            let state=selected ? uiLanguage.ui("已勾选","選択済み"):uiLanguage.ui("未勾选","未選択")
            let size=StorageReview.size(bytes)
            let value=[state,detail,size].compactMap { $0 }.joined(separator:" · ")
            Button {
                guard shelf.foreground else { return }
                flow.set(choice,to:!flow.selected(choice),at:origin)
            } label: {
                StorageLine(ink:ink,title:label,note:detail,capacity:size,mark:selected ? .checked:.clear)
            }
            .buttonStyle(OriginalPress())
            .accessibilityLabel(Text(verbatim:label)).accessibilityValue(Text(verbatim:value))
            .accessibilityAddTraits(selected ? .isSelected:[])
            .accessibilityIdentifier(id)
        } else if let kind, flow.speech.busy || flow.speech.failed.contains(kind) {
            let reason=flow.speech.busy ? uiLanguage.ui("使用中","使用中"):uiLanguage.ui("无法统计","計測できません")
            readOnly(label,nil,reason,id)
        } else if bytes == 0 {
            readOnly(label,0,uiLanguage.ui("暂无内容","データなし"),id,empty:true)
        } else {
            readOnly(label,bytes,uiLanguage.ui("已保护","保護中"),id)
        }
    }

    private var voiceUsage:some View {
        let count=flow.speech.renderFiles, cap=SpeechOptions.historyLimit
        let size=StorageReview.size(flow.cacheBytes)
        let mb=flow.speech.renderLimit / 1_000_000
        return Text(uiLanguage.ui("语音缓存 \(count) / \(cap) 个文件，\(size) · 上限 \(mb) MB",
                                  "音声キャッシュ \(count) / \(cap) 件、\(size) · 上限 \(mb) MB"))
            .fixedSize(horizontal:false,vertical:true)
    }

    @ViewBuilder private var rows:some View {
        if flow.requested.contains(.saves) {
            row(uiLanguage.ui("本作存档 · \(flow.info.saveCount) 份","この作品のセーブデータ · \(flow.info.saveCount)件"),
                flow.info.savedBytes,.request(.saves),"storage-saves")
            note(uiLanguage.ui("只导出存档和命名。上方为本机占用，导出文件大小可能不同。"))
        }
        if flow.requested.contains(.caches) {
            let count=flow.speech.renderFiles, cap=SpeechOptions.historyLimit
            section(uiLanguage.ui("本应用的缓存","このアプリのキャッシュ"))
            row(uiLanguage.ui("端侧生成语音","端末で生成した音声"),flow.cacheBytes,.request(.caches),
                "storage-caches",kind:.renders,detail:uiLanguage.ui("\(count) / \(cap) 条","\(count) / \(cap) 件"))
            let mb=flow.speech.renderLimit / 1_000_000
            note(uiLanguage.ui("文件上限 \(mb) MB。按可用空间与系统负载在 30–100 MB 间调整。达到任一上限时优先清理最久未使用的配音。",
                               "保存容量の上限は \(mb) MB です。空き容量と負荷に応じて 30～100 MB で変動します。件数か容量が上限に達すると、長く使っていない音声から削除します。"))
            row(uiLanguage.ui("模型安装暂存","モデルのインストール用一時データ"),flow.stagingBytes,
                .staging,"storage-staging",kind:.archives)
            row(uiLanguage.ui("本作目录缓存","この作品の目次キャッシュ"),flow.info.cachedBytes,
                .menuCache,"storage-menu-cache")
            note(uiLanguage.ui("缓存由应用管理，清理后按需重建。存档和内置资源会保留。",
                               "キャッシュはアプリで管理し、削除後は必要に応じて再作成します。セーブデータと内蔵データは残ります。"))
        }
        if flow.requested.contains(.models) {
            section(uiLanguage.ui("语音模型","音声モデル"))
            if EmbeddedSpeech.required {
                let bytes=Int64(DialogueModelInstaller.archiveSize - DialogueWeights.header.count)
                readOnly(uiLanguage.ui("内置模型","内蔵モデル"),bytes,uiLanguage.ui("只读","読み取り専用"),"storage-built-in")
            }
            if flow.speech.shared {
                readOnly(uiLanguage.ui("共享模型","共有モデル"),nil,uiLanguage.ui("已保护","保護中"),"storage-shared")
            }
            row(uiLanguage.ui("另装的语音模型","追加の音声モデル"),flow.modelBytes,.request(.models),
                "storage-models",kind:.models)
            if EmbeddedSpeech.required {
                note(uiLanguage.ui("只移除本应用另装的模型副本。内置模型、原包和共享模型均会保留。"))
            } else {
                note(uiLanguage.ui("移除后可重新安装。手动导入的模型原包和应用间共享的模型会保留。"))
            }
        }
        if flow.speech.busy || !flow.speech.failed.isEmpty {
            note(uiLanguage.ui("部分语音文件正在使用或无法统计，请稍后再检查。"))
        }
        if flow.requested.contains(.packages) {
            section(uiLanguage.ui("其他作品的导入副本"))
            if flow.measuringImports {
                HStack {
                    ProgressView().tint(ink.tint)
                    Text(uiLanguage.ui("正在检查占用"))
                }
            } else if flow.info.works.isEmpty && flow.info.retiredCount == 0 && flow.info.blocked == 0 {
                note(uiLanguage.ui("没有可移除的其他作品。"))
            }
            ForEach(flow.info.works) { item in
                row(item.title,item.bytes,.work(item.id),"storage-work-"+item.id)
            }
            if flow.info.retiredCount>0 {
                row(uiLanguage.ui("之前卸载后残留的副本"),flow.info.retiredBytes,.retired,"storage-leftovers")
            }
            note(uiLanguage.ui("勾选的作品需再次导入才能使用。保留当前作品、原包和所有存档。"))
        }
        if flow.info.blocked>0 {
            note(uiLanguage.ui("已保护 \(flow.info.blocked) 项无法确认归属的文件或作品。",
                               "帰属先を確認できないファイルや作品を\(flow.info.blocked)件保護しました。"))
        }
    }
}
#endif

// MARK: - Offline resource modules (generated v1)
// 5d1cf74d0f7184da498cd890a838f7548866b92df4de3ee4b96733c96782a92c
#if os(iOS)

// MARK: - AssetStatusView
#if os(iOS)
import SwiftUI

@MainActor
private struct AssetIntegrityView: View {
    let language: SubtitleLanguage
    let active: @MainActor () -> Bool
    @ObservedObject private var check = AssetIntegrity.shared

    private func volume(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle:.file)
    }

    var body: some View {
        VStack(spacing: 6) {
            switch check.phase {
            case .initial, .idle:
                start(repeatCheck:false)
            case .starting:
                Text(language.ui("正在读取完整资源目录…", "リソース一覧を読み込み中…"))
                stop
            case .running(let reading):
                let prefix = reading.step == .checking ? language.ui("核对目录", "一覧の確認")
                                                       : language.ui("校验文件内容", "ファイルの確認")
                HStack {
                    Text(prefix).fixedSize(horizontal:false, vertical:true)
                    Spacer(minLength:6)
                    Text(verbatim:"\(Int(reading.fraction * 100))%")
                        .monospacedDigit().foregroundColor(Antique.gilt)
                }
                ProgressView(value:reading.fraction).tint(Steel.gold)
                    .accessibilityIdentifier("asset-integrity-progress")
                Text(verbatim:"\(reading.done) / \(reading.files) · \(volume(reading.written)) / \(volume(reading.bytes))")
                    .monospacedDigit().fixedSize(horizontal:false, vertical:true)
                if check.mode == .limited {
                    Text(language.ui("后台时间受限，回到应用可继续。", "バックグラウンド時間に制限があります。アプリに戻ると再開します。"))
                }
                stop
            case .stopping:
                Text(language.ui("正在取消校验…", "チェックを中止中…"))
            case .interrupted:
                Text(language.ui("系统已中断校验，回到应用后将自动继续。", "中断されました。アプリに戻ると自動で再開します。"))
                Button(language.ui("继续校验", "チェックを再開")) { if active() { check.foreground() } }
                    .frame(maxWidth:244)
            case .passed(let count, let bytes):
                Label {
                    Text(verbatim:language.ui("校验通过", "整合性を確認済み") + " · \(count) · " + volume(bytes))
                        .fixedSize(horizontal:false, vertical:true)
                } icon: {
                    Image(systemName:"checkmark.seal.fill").foregroundColor(Steel.gold)
                }.accessibilityIdentifier("asset-integrity-passed")
                start(repeatCheck:true)
            case .cancelled:
                Text(language.ui("已取消校验", "チェックを中止しました"))
                start(repeatCheck:false)
            case .failed(let fault):
                let mismatch = fault == .damaged || fault == .invalid
                Text(mismatch
                    ? language.ui("校验未通过，资源缺失或与目录不符。请用全量包覆盖安装，保留存档。",
                                  "不足または一致しないリソースがあります。セーブを残して完全版を上書きしてください。")
                    : language.ui("无法完成校验，请确认文件可用后重试。", "チェックできません。ファイルを確認して再試行してください。"))
                    .fixedSize(horizontal:false, vertical:true).foregroundColor(Antique.gilt)
                    .accessibilityIdentifier("asset-integrity-error")
                start(repeatCheck:true)
            }
        }
        .font(.footnote).foregroundColor(Antique.ivory)
        .onAppear { check.foreground() }
    }

    private func start(repeatCheck: Bool) -> some View {
        Button(repeatCheck ? language.ui("重新校验", "再チェック") : language.ui("校验资源完整性", "リソースの整合性チェック")) {
            if active() { check.recheck() }
        }
        .frame(maxWidth:244)
        .accessibilityIdentifier(repeatCheck ? "asset-integrity-recheck" : "asset-integrity-start")
    }

    private var stop: some View {
        Button(language.ui("取消校验", "チェックを中止")) {
            if active() { check.cancel() }
        }
        .frame(maxWidth:244)
        .accessibilityIdentifier("asset-integrity-stop")
    }
}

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
        case .removing:  return language.ui("正在清除更新资源", "更新用データを削除中")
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
    @State private var confirmingClear = false

    init(language: SubtitleLanguage, launching: Bool = false,
         canRetry: @escaping @MainActor () -> Bool = { true }) {
        self.language = language
        self.launching = launching
        self.canRetry = canRetry
    }

    private var canRemove: Bool {
        guard !launching, !AssetDepot.incremental else { return false }
        switch progress.state {
        case .running, .ready, .problem: return true
        default: return false
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            status
            if canRemove {
                Button(language.ui("清除更新资源", "更新用データを削除")) {
                    if canRetry() { confirmingClear = true }
                }
                .frame(maxWidth: 244)
                .accessibilityIdentifier("asset-clear")
                .alert(language.ui("清除更新资源？", "更新用データを削除しますか？"), isPresented: $confirmingClear) {
                    Button(language.ui("取消", "キャンセル"), role: .cancel) {}
                    Button(language.ui("清除", "削除"), role: .destructive) {
                        if canRetry() { progress.clear() }
                    }
                } message: {
                    Text(language.ui("仅清除为覆盖更新准备的文件并停止自动准备。全量包仍可游玩，存档、设置和导入内容会保留。以后使用更新包前需重新准备。",
                                     "更新用データだけを削除し、自動準備を停止します。完全版とセーブ、設定、インポート内容は保持されます。差分版の利用前に再度準備してください。"))
                }
            }
            if progress.decisionFailed {
                Text(language.ui("无法保存本次选择。请检查可用空间并重试。", "設定を保存できませんでした。空き容量を確認して再試行してください。"))
                    .font(.footnote).foregroundColor(Antique.gilt)
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch progress.state {
        case .idle:
            if launching { waiting(language.ui("正在启动", "起動中")) }
        case .pausing:
            waiting(language.ui("正在保存进度", "進捗を保存中"))
        case .clearing(let done, let total):
            VStack(spacing: 6) {
                let scanning = total == 0
                meter(scanning ? language.ui("正在统计待清除文件", "削除対象を集計中")
                               : AssetStep.removing.title(language), done: done, total: total, scanning: scanning)
                HStack(spacing: 10) {
                    backgroundOption
                    Button(language.ui("暂停清除", "削除を一時停止")) {
                        if canRetry() { progress.pauseClear() }
                    }
                    .frame(maxWidth: 144)
                    .accessibilityIdentifier("asset-clear-pause")
                }
                Text(language.ui("显示文件大小，实际释放空间取决于共享数据。", "表示はファイルのサイズです。解放量は共有データにより異なります。"))
                    .font(.caption).foregroundColor(Antique.ivory)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .clearPaused:
            if let saved = progress.pausedAt, saved.count > 0 {
                meter(language.ui("清除已暂停", "削除を一時停止しました"), done: saved.done, total: saved.count)
            } else {
                Text(language.ui("清除已暂停", "削除を一時停止しました"))
                    .font(.footnote).foregroundColor(Antique.ivory)
            }
            continueRemoval
        case .clearFailed(let fault):
            let code = removalError(fault)
            Text(language.ui("清除中断，可从剩余文件继续。", "削除が中断されました。残りのファイルから再開できます。") + code)
                .font(.footnote).foregroundColor(Antique.gilt)
                .fixedSize(horizontal: false, vertical: true)
            continueRemoval
        case .disabled:
            Text(language.ui("已清除更新资源，自动准备已关闭。", "更新用データを削除し、自動準備を停止しました。"))
                .font(.footnote).foregroundColor(Antique.ivory)
            Button(language.ui("准备更新资源", "更新用データを準備")) {
                if canRetry() { progress.retry() }
            }
            .frame(maxWidth: 244)
            .accessibilityIdentifier("asset-prepare")
        case .running(let step, let done, let total):
            VStack(spacing: 6) {
                meter(step.title(language), done: done, total: total)
                HStack(spacing: 10) {
                    backgroundOption
                    if step != .finishing {
                        Button(language.ui("暂停", "一時停止")) {
                            if canRetry() { progress.pause() }
                        }
                        .frame(maxWidth: 122)
                        .overlay {
                            if launching && progress.backupFocused {
                                Rectangle().strokeBorder(Antique.gilt, lineWidth: 2).allowsHitTesting(false)
                            }
                        }
                        .readerShortcut(.confirm, active: launching && progress.backupFocused)
                        .accessibilityIdentifier("asset-pause")
                    }
                }
            }
        case .ready:
            Label {
                Text(launching ? language.ui("资源已就绪", "リソースの準備完了")
                     : language.ui("资源已就绪，可覆盖安装与本版本匹配的更新包", "このバージョンに対応した差分版を上書きできます"))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundColor(Steel.gold)
            }
            .font(.footnote).foregroundColor(Antique.ivory)
            .accessibilityIdentifier("asset-ready")
            if AssetDepot.incremental && !launching {
                Text(language.ui("本版正在使用更新资源。覆盖安装全量包后可清除。", "使用中のリソースは完全版を上書きしてから削除できます。"))
                    .font(.footnote).foregroundColor(Antique.ivory)
            }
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
                if paused, let saved = progress.pausedAt, saved.count > 0 {
                    meter(language.ui("已暂停", "一時停止中"), done: saved.done, total: saved.count)
                }
                HStack(spacing: 10) {
                    Button(paused ? language.ui("继续", "再開") : language.ui("重试", "再試行")) {
                        guard canRetry(), progress.state == .problem(fault) else { return }
                        progress.retry()
                    }
                    .frame(maxWidth: 164)
                    .readerShortcut(.confirm, active: launching && !progress.backupFocused)
                    .accessibilityIdentifier(paused ? "asset-resume" : "asset-retry")
                    if case .approval(let offer) = fault {
                        Button(language.ui("备用准备", "個別に保存")) {
                            guard canRetry() else { return }
                            progress.approve(offer)
                        }
                        .frame(maxWidth: 164)
                        .overlay {
                            if launching && progress.backupFocused {
                                Rectangle().strokeBorder(Antique.gilt, lineWidth: 2)
                                    .allowsHitTesting(false)
                            }
                        }
                        .readerShortcut(.confirm, active: launching && progress.backupFocused)
                        .accessibilityIdentifier("asset-prepare-separate")
                    }
                }
            }
        }
    }

    private var continueRemoval: some View {
        Button(language.ui("继续清除", "削除を続ける")) {
            if canRetry() { progress.resumeClear() }
        }
        .frame(maxWidth: 244)
        .accessibilityIdentifier("asset-clear-resume")
    }

    private func removalError(_ fault: AssetFault) -> String {
        switch fault {
        case .io(let code): return " (POSIX \(code))"
        case .noSpace: return language.ui(" 可用空间不足。", "空き容量が足りません。")
        case .incompatible: return language.ui(" 全量包与当前资源不符。", "完全版とリソースが一致しません。")
        default: return language.ui(" 无法确认资源目录。", "リソースの保存先を確認できません。")
        }
    }

    @ViewBuilder
    private var backgroundOption: some View {
        switch progress.mode {
        case .automatic:
            Button(language.ui("在后台继续", "バックグラウンドで続ける")) {
                // Keep this user gesture separate from automatic preparation.
                guard canRetry(), case .automatic = progress.mode else { return }
                progress.requestBackground()
            }
            .frame(maxWidth: 244)
            .readerShortcut(.confirm, active: launching && !progress.backupFocused)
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

    private func meter(_ title: String, done: Int, total: Int, scanning: Bool = false) -> some View {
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
                if scanning {
                    ProgressView().controlSize(.small).tint(Steel.gold).accessibilityHidden(true)
                } else {
                    Text(verbatim: progress.meterPercent).fontWeight(.semibold).foregroundColor(Antique.gilt)
                        .fixedSize()
                }
            }
            .font(.footnote)
            if !scanning {
                ProgressView(value: progress.meterFraction)
                    .progressViewStyle(.linear).tint(Steel.gold).accessibilityHidden(true)
            }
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
        case .approval(let offer):
            // Round the upper bound up, not down. File-system bookkeeping
            // varies by device and is separate from the payload size.
            let unit: Int64 = offer.remaining >= 1_000_000_000 ? 10_000_000 :
                              offer.remaining >= 1_000_000 ? 10_000 : 10
            let upper = size((offer.remaining + unit - 1) / unit * unit)
            let intro = AssetDepot.incremental
                ? language.ui("系统未能克隆更新资源。", "更新リソースを複製できませんでした。")
                : language.ui("全量包可继续游玩，尚不能安装更新包。", "完全版は遊べますが、差分版はまだ利用できません。")
            return intro + " (POSIX \(offer.code))\n" +
                language.ui("重试不会额外复制资源。选择「备用准备」只复制无法克隆的文件，剩余资源最多另占 \(upper)，另需少量文件系统空间。",
                            "再試行では追加のコピーを作りません。「個別に保存」では複製できないファイルだけを保存します。最大 \(upper) のほか、管理用の空き容量が必要です。")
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
        case .cloneUnavailable(let code):
            let message = AssetDepot.incremental
                ? language.ui("未能准备更新资源。请重试，或保留应用并用同一产品的全量包覆盖安装。",
                              "更新の準備ができませんでした。再試行するか、削除せずに同じ製品の完全版を上書きしてください。")
                : language.ui("全量包可正常游玩。系统未能为后续更新克隆资源。显示「资源已就绪」前，请勿安装更新包。",
                              "完全版は遊べます。更新用のリソースを複製できませんでした。準備完了と表示されるまで差分版はインストールしないでください。")
            return message + " (POSIX \(code))"
        case .io(let code):
            return language.ui("无法读写资源文件，请稍后重试。",
                               "リソースを読み書きできません。しばらくしてから再試行してください。") + " (POSIX \(code))"
        case .busy:
            return language.ui("资源正被使用，请稍后重试。", "リソースは使用中です。しばらくしてから再試行してください。")
        }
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
                    Text(language.ui("资源管理", "リソース管理"))
                        .font(Antique.type(20)).foregroundColor(Antique.gilt)
                        .accessibilityAddTraits(.isHeader)
                    AssetBuildSummary(language: language)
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
