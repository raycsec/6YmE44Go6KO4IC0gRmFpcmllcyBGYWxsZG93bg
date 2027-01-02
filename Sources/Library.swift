import SwiftUI

extension ReaderPanel {
    func title(in skin: ClassicSkin?) -> String {
        guard let skin, skin.third else { return title }
        switch self {
        case .chronicle: return skin.chronicleTitle
        case .settings: return skin.settingsTitle
        default: return title
        }
    }
    var title: String {
        switch self {
        case .library: return "章节目录"
        case .bookmarks: return "存档与读取"
        case .settings: return "设置"
        case .appearance: return "界面调节"
        case .readerHelp: return "操作帮助"
        case .deskHelp: return "原版按键"
        case .about: return "版本信息"
        case .history: return "历史记录"
        case .speakers: return "角色配音"
        case .menu: return "阅读菜单"
        case .sceneReturn: return "退出回想"
        case .works: return "本机作品"
        case .chronicle: return "年代记"
        case .manage: return "资源管理"
        case .gallery: return "图鉴"
        case .music: return "音乐鉴赏"
        case .credits: return "制作人员"
        }
    }
}

private enum MountedSheet: EnvironmentKey {
    static let defaultValue:UInt64? = nil
}
// The navigation pop starts before HistoryPanel.onDisappear. Resolve
// ownership on activation, not only when SwiftUI creates the buttons.
private enum ReaderPageEvent: Sendable { case button, confirmation, page, request }
private enum ReaderPagePermission: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (ReaderPageEvent) -> Bool = { _ in false }
}
private extension EnvironmentValues {
    var readerPageAllowsActions: @MainActor @Sendable (ReaderPageEvent) -> Bool {
        get { self[ReaderPagePermission.self] }
        set { self[ReaderPagePermission.self]=newValue }
    }
    var mountedSheet:UInt64? {
        get { self[MountedSheet.self] }
        set { self[MountedSheet.self]=newValue }
    }
}

@MainActor
struct ReaderSheet: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    let panel: ReaderPanel
    let mountedVisit: UInt64

    private func exit() {
        guard shelf.panel == panel, shelf.sheetVisit == mountedVisit, shelf.editorPath.isEmpty else { return }
        shelf.closePanel()
    }

    var body: some View {
        let editorVisit = shelf.editorVisit
        let path = Binding(get: { shelf.sheetVisit == mountedVisit ? shelf.editorPath : [] }, set: {
            guard shelf.editorVisit == editorVisit else { return }
            shelf.navigateEditors(to:$0, root:panel, visit:mountedVisit)
        })
        NavigationStack(path:path) {
            destination
                .modifier(ReaderSheetPage(title:uiLanguage.compactUI(panel.title(in:shelf.classic)),rootExit:exit))
                .navigationDestination(for:ReaderPanels.Editor.self) { page in
                    editor(page)
                }
        }
        .environment(\.mountedSheet,mountedVisit)
        .readerFocusPanel(panel)
        .modifier(MediaVolumeFeedback(presented:true))
        .tint(Steel.scarlet)
        .ignoresSafeArea(.keyboard, edges: .all)
    }

    @ViewBuilder
    private func editor(_ page:ReaderPanels.Editor) -> some View {
        switch page {
        case .settings: PreferencesPanel().modifier(ReaderSheetPage(title:uiLanguage.compactUI("设置")))
        case .speakers: SpeakerPanel().modifier(ReaderSheetPage(title:uiLanguage.compactUI("角色配音")))
        case .voice(let speaker):
            VoiceInspector(speaker:speaker).modifier(ReaderSheetPage(title:shelf.voiceLabel(speaker)))
        }
    }

    @ViewBuilder
    private var destination: some View {
        switch panel {
        case .menu: MenuPanel()
        case .sceneReturn:
            if let skin = shelf.classic { SceneReturnPrompt(skin:skin) }
        case .readerHelp, .deskHelp, .about: ReadingHelp()
        case .bookmarks: BookmarkPanel()
        case .library: ChapterPanel()
        case .history: HistoryPanel()
        case .settings, .appearance: PreferencesPanel()
        case .speakers: SpeakerPanel()
        case .works: WorkPicker().readerInteractiveStyle(.automatic)
        case .chronicle, .manage, .gallery, .music, .credits: EmptyView()
        }
    }
}

// Detail pages with their own controls hide the sheet header as one unit.
// Each destination consumes its own preference before it can affect a parent.
private struct ReaderDetailActive: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

/// Mount the Back owner on each visible NavigationStack destination. Only
/// the root can close the sheet. In a pushed view dismiss() pops one page.
@MainActor
struct ReaderSheetPage: ViewModifier {
    @EnvironmentObject private var pads: ReaderGamepads
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.mountedSheet) private var mountedVisit
    @Environment(\.dismiss) private var dismiss
    @State private var ticket=UUID()
    @State private var confirmationVisit:UInt64?
    @State private var answered=false
    @State private var detailActive=false
    @State private var headerVisit:UInt64=0
    let title:String
    var rootExit:(() -> Void)? = nil

    private var current:Bool {
        !answered && shelf.sheetVisit == mountedVisit && pads.ownsSheetPage(ticket)
    }
    private func permits(_ event:ReaderPageEvent) -> Bool {
        guard !answered, shelf.sheetVisit == mountedVisit else { return false }
        // The system confirmation dialog itself can be above the marker.
        // Its exact request and originating panel are checked by the owner.
        switch event {
        case .button: return pads.ownsSheet(ticket)
        case .page: return pads.ownsSheetPage(ticket)
        case .request:
            confirmationVisit=pads.sheetRegistration(ticket)
            return confirmationVisit != nil
        case .confirmation:
            guard let claimed=confirmationVisit else { return false }
            confirmationVisit=nil
            return claimed == pads.sheetRegistration(ticket)
        }
    }

    private func leave() {
        guard current else { return }
        answered=true
        if let rootExit { rootExit() }
        else { dismiss() }
    }

    private func back() {
        // The active editor or search field gets the same cancellation as
        // a gamepad press. Never dismiss through a system alert or picker.
        guard current else { return }
        guard pads.hasPrompt else { leave(); return }
        guard pads.ownsPresentedSheet else { return }
        _ = pads.cancelTopPrompt()
    }

    // Keep the actual activation area at least 44 pt in compact landscape
    // bars too. One visible button owns touch, keyboard and VoiceOver.
    private func header(visit:UInt64) -> some View {
        let generation=headerVisit
        let goesBack = rootExit == nil || shelf.panelHasParent
        let language = shelf.prefs.subtitles
        let action = goesBack ? language.ui("返回","戻る") : language.ui("完成","完了")
        return HStack(spacing:8) {
            if let notice=shelf.presentedNotice(sheet:visit) {
                OutputStopBar(message:notice,sheet:visit)
                    .environmentObject(shelf)
            } else {
                Text(verbatim:title).font(.headline).foregroundColor(Steel.ivory)
                    .lineLimit(1).minimumScaleFactor(0.72)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength:0)
            Button {
                guard !detailActive, generation == headerVisit else { return }
                back()
            } label: {
                Text(verbatim:action.replacingOccurrences(of:"\n",with:" / "))
                    .font(.system(size:16,weight:.semibold)).foregroundColor(Steel.gold)
                    .lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal,8)
                    .frame(minWidth:68,minHeight:44).contentShape(Rectangle())
            }
            .readerInteractiveStyle(.plain).layoutPriority(1)
            .accessibilityIdentifier(goesBack ? "sheet-back":"panel-done")
            .readerShortcut(.cancel)
        }
        .padding(.leading,16).padding(.trailing,8)
        .background(Steel.ink)
        .overlay(alignment:.bottom) { Divider().allowsHitTesting(false) }
    }

    func body(content:Content) -> some View {
        content
            .environment(\.readerPageAllowsActions, { permits($0) })
            .navigationTitle(title)
            .toolbar(.hidden,for:.navigationBar)
            .onPreferenceChange(ReaderDetailActive.self) { active in
                if active { headerVisit &+= 1 }
                detailActive=active
            }
            .transformPreference(ReaderDetailActive.self) { $0=false }
            .safeAreaInset(edge:.top,spacing:0) {
                if !detailActive, !answered, let mountedVisit, mountedVisit == shelf.sheetVisit {
                    header(visit:mountedVisit)
                }
            }
            .accessibilityAction(.escape,back)
            .onAppear { answered=false }
            .onDisappear { answered=true; headerVisit &+= 1 }
            .modifier(ReaderBackPrompt(enabled:mountedVisit==shelf.sheetVisit,pageTicket:ticket,
                                       sheetRoot:rootExit != nil,presentedSheet:true,sheetPage:true,
                                       allowsBack:{ !detailActive },cancel:leave))
            .modifier(KeepSheetWhenPushed(pushed:rootExit == nil))
    }
}

private struct KeepSheetWhenPushed: ViewModifier {
    let pushed:Bool
    @ViewBuilder func body(content:Content) -> some View {
        if pushed { content.interactiveDismissDisabled() }
        else { content }
    }
}

@MainActor
private struct WorkPicker: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.readerPageAllowsActions) private var canAct

    private func choose(_ id:String?) -> () -> Void {
        let owner=MenuSheet.Visit(shelf), boundary=shelf.inputChangedAt, allowed=canAct
        return {
            guard allowed(.button), owner.active(shelf,panel:.works),
                  shelf.inputChangedAt == boundary, shelf.editorPath.isEmpty,
                  shelf.acceptsGamepadInput else { return }
            shelf.selectWork(id)
        }
    }

    private func entries(_ list:BundledWorks, paths:MediaPaths) -> [BundledWorks.Item] {
        var items = list.works
        var seen = Set(items.map(\.id))
        for item in paths.catalog.works where Story.validID(item.id) && seen.insert(item.id).inserted {
            items.append(.init(id:item.id,title:item.title,chapterCount:item.chapterCount))
        }
        if paths.hasLooseStory {
            // The empty ID cannot be a valid Story ID. It stays inside this sheet.
            items.append(.init(id:"",title:uiLanguage.ui("打开本机 Content 文件夹","端末の Content フォルダを開く"),chapterCount:0))
        }
        return items
    }

    @ViewBuilder var body: some View {
        if let list=shelf.bundledWorks, let paths=shelf.paths {
            BundledBookPicker(works:entries(list,paths:paths),content:paths.packaged,
                              selectedID:paths.bundledID ?? paths.catalog.selected ?? "") { id in
                shelf.selectWork(id.isEmpty ? nil:id)
            }
        } else { installed }
    }

    private var installed: some View {
        List {
            if let paths = shelf.paths {
                Section {
                    ForEach(paths.catalog.works) { item in
                        Button(action:choose(item.id)) {
                            HStack(spacing: 14) {
                                Crest().frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.title).font(.headline)
                                        .foregroundColor(item.id == paths.catalog.selected ? Steel.gold : Steel.ivory)
                                    Text(uiLanguage.ui("\(item.chapterCount) 章  ·  \(item.id)", "全\(item.chapterCount)章 · \(item.id)"))
                                        .font(.caption).foregroundColor(Steel.silver)
                                        .lineLimit(2)
                                }
                                Spacer()
                                if item.id == paths.catalog.selected {
                                    Image(systemName: "checkmark").foregroundColor(Steel.gold)
                                }
                            }.padding(.vertical, 5).contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(item.id == paths.catalog.selected ? .isSelected : [])
                    }
                    if paths.hasLooseStory {
                        Button(action:choose(nil)) {
                            Label(uiLanguage.ui("打开本机 Content 文件夹"), systemImage: "folder")
                                .frame(minHeight: 44)
                        }
                    }
                } footer: {
                    Text(uiLanguage.ui("每部作品单独保存进度、阅读设置和人声音调。完整资源包只替换相同作品 ID 的内容。"))
                }
                .listRowBackground(Steel.panel)
            }
        }.scrollContentBackground(.hidden).background(Steel.ink)
    }
}

/// Exit is available even if the current work has no classic title artwork.
/// Bind a confirmation to the exact title visit that presented it.
@MainActor
struct ReaderTitleExit: View {
    let allowed: () -> Bool
    @EnvironmentObject private var shelf: Shelf
    private struct Request {
        let id: UUID
        let ownsTitle: () -> Bool
    }
    @State private var request: Request?
    @State private var generation = UUID()

    var body: some View {
        let language = shelf.prefs.subtitles
        let id = generation
        let active = allowed
        return ValueButton(title:language.ui("退出游戏","終了"), icon:"power") {
            guard id == generation, request == nil, active() else { return }
            generation = UUID()
            if shelf.prefs.confirm(.exit) { request = Request(id:generation, ownsTitle:active) }
            else { shelf.endSession(.exit) }
        }
        .accessibilityIdentifier("exit")
        .alert(language.ui("结束本次游戏？"), isPresented:Binding(get:{
            request?.id == id
        },set:{ visible in
            // UIKit may dismiss the alert before delivering the choice.
            if !visible { DispatchQueue.main.async { self.invalidate(id) } }
        })) {
            Button(language.ui("结束"),role:.destructive) {
                guard let request, request.id == id, id == generation, request.ownsTitle() else { return }
                invalidate(id)
                shelf.endSession(.exit)
            }
            Button(language.ui("取消"),role:.cancel) { invalidate(id) }
        } message: {
            Text(language.ui("保存进度后退出应用，已有存档会保留。"))
        }
        .onChange(of:shelf.inputChangedAt) { _ in invalidate(id) }
        .onChange(of:shelf.foreground) { active in if !active { invalidate(id) } }
        .onDisappear { invalidate(generation) }
    }

    private func invalidate(_ id:UUID) {
        guard id == generation else { return }
        generation = UUID()
        request = nil
    }
}

@MainActor
private struct MenuPanel: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.readerPageAllowsActions) private var canAct
    @State private var menuVisit:UInt64=0
    private struct TitleRequest {
        let owner:MenuSheet.Visit
        let visit:UInt64
    }
    @State private var titleRequest:TitleRequest?
    @State private var titleDismissal:UInt64?

    private func startReturn(_ owner:MenuSheet.Visit, visit:UInt64) {
        guard visit == menuVisit, titleRequest == nil, canAct(.button),
              shelf.editorPath.isEmpty, owner.active(shelf,panel:.menu) else { return }
        if !shelf.prefs.confirm(.title) {
            menuVisit &+= 1
            shelf.endSession(.title)
            return
        }
        guard canAct(.request) else { return }
        menuVisit &+= 1
        titleRequest=TitleRequest(owner:owner,visit:menuVisit)
    }

    private func retireReturn() {
        titleRequest=nil
        titleDismissal=nil
        menuVisit &+= 1
    }

    private func resolveReturn(_ request:TitleRequest, approved:Bool) {
        guard request.visit == menuVisit, titleRequest?.visit == request.visit else { return }
        retireReturn()
        guard approved, canAct(.confirmation), shelf.editorPath.isEmpty,
              request.owner.active(shelf,panel:.menu) else { return }
        shelf.endSession(.title)
    }

    private func dismissReturn(_ request:TitleRequest?) {
        guard let request, titleRequest?.visit == request.visit, titleDismissal == nil else { return }
        // SwiftUI can clear the binding before delivering the selected button.
        titleDismissal=request.visit
        DispatchQueue.main.async {
            guard self.titleDismissal == request.visit else { return }
            self.resolveReturn(request,approved:false)
        }
    }

    var body: some View {
        let owner=MenuSheet.Visit(shelf), generation=menuVisit, request=titleRequest
        return List {
            Section {
                Button {
                    startReturn(owner,visit:generation)
                } label: {
                    Label(uiLanguage.ui("回到首页"), systemImage: "house")
                }
                .accessibilityHint(uiLanguage.ui("保存进度并返回标题"))
                .readerInteractiveStyle(.automatic).accessibilityIdentifier("return-title")
            }
            .listRowBackground(Steel.panel)
            if let scene = shelf.scene {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(text: scene.id.uppercased())
                        Text(scene.title(in: shelf.prefs.subtitles)).font(.title3.weight(.semibold))
                        if let current=shelf.line {
                            let secondary=current.secondary(in:shelf.prefs.subtitles)
                            Text(current.primary(in:shelf.prefs.subtitles))
                                .font(.callout).foregroundColor(Steel.silver)
                                .lineLimit(secondary == nil ? 2:1)
                            if let secondary {
                                Text(secondary).font(.callout).foregroundColor(Steel.silver).lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
                .listRowBackground(Steel.panel)
            }
            Section {
                NavigationLink {
                    ChapterPanel().modifier(ReaderSheetPage(title:uiLanguage.compactUI("章节目录")))
                } label: { Label(uiLanguage.ui("章节目录"), systemImage: "list.bullet") }
                .accessibilityIdentifier("menu-chapters")
                .readerFocusDestination(.library, shelf: shelf)
                NavigationLink {
                    if let skin = shelf.classic {
                        ClassicFiles(skin: skin).modifier(ReaderSheetPage(title:uiLanguage.compactUI("存档与读取")))
                    } else {
                        BookmarkPanel().modifier(ReaderSheetPage(title:uiLanguage.compactUI("存档与读取")))
                    }
                } label: { Label(uiLanguage.ui("存档与读取"), systemImage: "bookmark") }
                .accessibilityIdentifier("menu-saves")
                .readerFocusDestination(.bookmarks, shelf: shelf)
                NavigationLink {
                    HistoryPanel().modifier(ReaderSheetPage(title:uiLanguage.compactUI("历史记录")))
                } label: { Label(uiLanguage.ui("历史记录"), systemImage: "clock.arrow.circlepath") }
                .accessibilityIdentifier("menu-history")
                .readerFocusDestination(.history, shelf: shelf)
                NavigationLink {
                    ReadingHelp().background(Steel.ink).modifier(ReaderSheetPage(title:uiLanguage.compactUI("操作帮助")))
                } label: { Label(uiLanguage.ui("操作帮助"), systemImage:"questionmark.circle") }
                .accessibilityIdentifier("menu-help")
                .readerFocusDestination(.readerHelp, shelf: shelf)
                if shelf.index?.speakers.isEmpty == false {
                    NavigationLink(value: ReaderPanels.Editor.speakers) {
                        Label(uiLanguage.ui("角色配音"), systemImage: "waveform")
                    }
                    .accessibilityIdentifier("menu-voices")
                .readerFocusEditor(.speakers, shelf: shelf)
                }
                NavigationLink(value: ReaderPanels.Editor.settings) {
                    Label(uiLanguage.ui("设置"), systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("menu-settings")
                .readerFocusEditor(.settings, shelf: shelf)
            }
            .listRowBackground(Steel.panel)
        }
        .scrollContentBackground(.hidden).background(Steel.ink)
        .accessibilityIdentifier("generic-menu-list")
        .onDisappear { retireReturn() }
        .alert(uiLanguage.ui("回到本作首页？","この作品のタイトルへ戻りますか？"), isPresented:Binding(get:{
            request != nil && titleRequest?.visit == request?.visit && titleDismissal == nil
        },set:{
            if !$0 { dismissReturn(request) }
        }), presenting:request) { choice in
            Button(uiLanguage.ui("回到首页")) { resolveReturn(choice,approved:true) }
                .accessibilityIdentifier("return-title-confirm")
            Button(uiLanguage.ui("取消"),role:.cancel) { resolveReturn(choice,approved:false) }
                .accessibilityIdentifier("return-title-cancel")
        } message: { _ in
            Text(uiLanguage.ui("当前进度会自动归档。"))
        }
    }
}

enum ChapterFilter: String, Codable {
    case all, branches, originals

    var title: String {
        switch self {
        case .all: return "全部"
        case .branches: return "分支"
        case .originals: return "保留页"
        }
    }
}

extension SceneBook {
    var hasRouteList: Bool { routes?.isEmpty == false }
    var hasOriginalPages: Bool { originalPages?.isEmpty == false }
    var hasSceneDirectory: Bool { hasRouteList || hasOriginalPages }
    var hasBranchRoutes: Bool {
        (routes?.count ?? 0) > 1 || choices?.isEmpty == false
            || routes?.contains(where: { !$0.choices.isEmpty }) == true
    }

    func canStart(in index: StoryIndex?) -> Bool {
        included && !lines.isEmpty && index?.entries[id] != nil
    }

    func listed(in index: StoryIndex, filter: ChapterFilter, query: String) -> Bool {
        guard canStart(in: index) || hasSceneDirectory else { return false }
        switch filter {
        case .all: break
        case .branches: guard hasBranchRoutes else { return false }
        case .originals: guard hasOriginalPages else { return false }
        }
        guard !query.isEmpty else { return true }
        return title.localizedCaseInsensitiveContains(query) || id.localizedCaseInsensitiveContains(query)
            || titleJa?.localizedCaseInsensitiveContains(query) == true
            || choices?.contains { $0.matchesDirectory(query) } == true
            || routes?.contains { $0.matchesDirectory(query) } == true
    }
}

/// The chapter list and details are mutually exclusive. Keep the filters
/// and the selected route across the independent replay in this window.
@MainActor
struct ChapterDirectory: DynamicProperty {
    @State var search = ""
    @State var routeSearch = ""
    @State var filter = ChapterFilter.all
    @State var group = 0
    @State var unreadOnly = false
    @State private(set) var selected: SceneBook?
    @State private(set) var focus: String?
    @State private var returnChapter: String?
    @State private(set) var visit = UUID()
    func invalidateCallbacks() { visit = UUID() }
    func back(from token:UUID) {
        guard token == visit, selected != nil else { return }
        close()
    }
    @SceneStorage("chapterDirectory.return") private var resume = ""

    private struct ReturnPoint: Codable {
        let project: String
        let chapter: String
        let route: String
        let search: String
        let routeSearch: String
        let group: Int
        let filter: ChapterFilter
        let unreadOnly: Bool
    }

    var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    func toggle(_ scope: ChapterFilter) {
        filter = filter == scope ? .all : scope
    }

    func open(_ chapter: SceneBook) {
        visit = UUID()
        returnChapter = nil
        let term = query
        focus = term.isEmpty || filter == .originals ? nil : chapter.routes?.first { $0.matchesDirectory(term) }?.id
        routeSearch = ""
        selected = chapter
    }

    func close() {
        guard let selectedID = selected?.id else { return }
        visit = UUID()
        returnChapter = selectedID
        selected = nil
        focus = nil
        routeSearch = ""
    }

    func play(_ route: ChapterRoute, shelf: Shelf, from token:UUID, projectID:String?, owner:ReaderPanel? = .library) {
        guard token == visit, shelf.panel == owner, owner == .library || owner == .menu,
              let selected, let project = shelf.index?.story.projectID, project == projectID,
              selected.routes?.contains(where: { $0.id == route.id }) == true else { return }
        visit = UUID()
        let point = ReturnPoint(project: project, chapter: selected.id, route: route.id, search: search,
                                routeSearch: routeSearch,
                                group: group, filter: filter, unreadOnly: unreadOnly)
        let encoded = (try? ProfileStore.encode(point))?.base64EncodedString()
        shelf.directoryReturn = encoded
        resume = encoded ?? ""
        shelf.beginRoute(route)
        if shelf.panel == owner {
            shelf.directoryReturn = nil
            resume = ""
        }
    }

    func restore(shelf: Shelf) -> String? {
        if let chapter = returnChapter {
            returnChapter = nil
            return chapter
        }
        let pending = shelf.directoryReturn ?? resume
        guard !pending.isEmpty, let index = shelf.index, shelf.recallGroup == nil,
              let saved = try? ProfileStore.decode(ReturnPoint.self, from: Data(base64Encoded: pending) ?? Data(pending.utf8)),
              saved.project == index.story.projectID, shelf.recallFocus == saved.route,
              shelf.engine?.cursor.recall?.id != saved.route,
              let scene = index.story.scenes.first(where: { $0.id == saved.chapter }),
              scene.routes?.contains(where: { $0.id == saved.route }) == true else { return nil }
        shelf.directoryReturn = nil
        resume = ""
        search = saved.search
        routeSearch = saved.routeSearch
        filter = saved.filter
        group = saved.group
        unreadOnly = saved.unreadOnly
        visit = UUID()
        selected = scene
        focus = saved.route
        return scene.id
    }
}

/// One scroll surface for route triggers and authored text outside normal play.
/// Only route rows invoke the engine. Reading an original page cannot move it.
@MainActor
struct ChapterScenes: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    let chapter: SceneBook
    let skin: ClassicSkin?
    let compact: Bool
    let focus: String?
    let startWithPages: Bool
    @Binding var routeSearch: String
    @FocusState private var typing: Bool
    let back: () -> Void
    let play: (ChapterRoute) -> Void
    var artSelection:Binding<RoomEdition>? = nil
    @Environment(\.readerPageAllowsActions) private var canAct
    @State private var routeVisit:UInt64=0

    private func selectRoute(_ route:ChapterRoute) -> ()->Void {
        let visit=routeVisit, text=routeSearch, frame=artSelection?.wrappedValue.revision
        let stamp=MenuSheet.Visit(shelf), owner=shelf.panel, allowed=canAct
        return {
            guard owner == .library || owner == .menu, stamp.active(shelf,panel:owner),
                  skin != nil || allowed(.page), shelf.editorPath.isEmpty,
                  routeVisit == visit, routeSearch == text,
                  artSelection?.wrappedValue.revision == frame, artSelection?.wrappedValue.opened != true,
                  visibleRoutes.contains(where:{ $0.id == route.id }) else { return }
            typing=false
            play(route)
        }
    }

    private var gold: Color { skin == nil ? Steel.gold : Antique.gilt }
    private var titleFont: Font {
        skin == nil ? .headline : Antique.type(compact ? 17 : 20)
    }
    private var textFont: Font {
        skin == nil ? .body : Antique.type(compact ? 16 : 18)
    }
    private var longList: Bool { (chapter.routes?.count ?? 0) > 6 }
    private var visibleRoutes: [ChapterRoute] {
        let all = chapter.routes ?? []
        guard let term = routeSearch.clean else { return all }
        return all.filter { $0.matchesDirectory(term) }
    }

    private func routeField(width:CGFloat) -> some View {
        let visit=routeVisit, frame=artSelection?.wrappedValue.revision
        let stamp=MenuSheet.Visit(shelf), owner=shelf.panel, allowed=canAct
        let focusField: () -> Void = {
            guard owner == .library || owner == .menu,
                  stamp.active(shelf,panel:owner), skin != nil || allowed(.page),
                  routeVisit==visit, artSelection?.wrappedValue.revision==frame,
                  artSelection?.wrappedValue.opened != true else { return }
            typing=true
        }
        return HStack(spacing: 0) {
            TextField(uiLanguage.ui("搜索选项"), text: $routeSearch)
                .font(textFont).textInputAutocapitalization(.never).disableAutocorrection(true)
                .focused($typing).submitLabel(.search).onSubmit { typing = false }
                .readerFocusAction(focusField)
                .padding(.leading, 8)
                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                .accessibilityIdentifier("route-search")
                .background {
                    // Expand only the unused padding. The field owns its native
                    // cursor and selection gestures, and clear is a separate cell.
                    Color.clear.contentShape(Rectangle())
                        .accessibilityHidden(true)
                        .onTapGesture(perform: focusField)
                }
            if typing || !routeSearch.isEmpty {
                let draft=routeSearch
                Button {
                    guard routeVisit==visit, !draft.isEmpty, draft==routeSearch, stamp.active(shelf,panel:owner),
                          skin != nil || allowed(.page), artSelection?.wrappedValue.revision==frame,
                          artSelection?.wrappedValue.opened != true else { return }
                    routeSearch = ""
                    typing = false
                } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.disabled(draft.isEmpty).opacity(draft.isEmpty ? 0:1).accessibilityHidden(draft.isEmpty)
                 .readerInteractiveStyle(.automatic).accessibilityIdentifier("route-clear").accessibilityLabel(uiLanguage.ui("清除选项搜索"))
            }
        }
        .frame(width:width,height:44).background(panel)
    }

    // A single header tree keeps the active TextField and its focus when
    // the viewport changes. The route buttons move below the title as a group.
    private struct ChapterBar {
        let stacked:Bool
        let field:CGFloat
        let button:CGFloat
        init(available:CGFloat,compact:Bool,art:Bool,search:Bool,jumps:Int) {
            let title:CGFloat = 80 + (art ? 50:0) + 6 + 72
            button = available < 296 ? 68:76
            let gaps = CGFloat(max(0,jumps+(search ? 1:0)-1))*6
            let fixed = CGFloat(jumps)*button + gaps
            let desired:CGFloat = search ? (compact ? 154:245):0
            stacked = fixed+desired > 0 && title+6+fixed+desired > available
            field = search ? min(desired,max(124,available-fixed)):0
        }
    }

    var body: some View {
        let matches = visibleRoutes
        return ScrollViewReader { proxy in
            GeometryReader { bounds in
                let originals=chapter.hasRouteList && chapter.hasOriginalPages
                let route=chapter.hasRouteList && (originals || longList)
                let plan=ChapterBar(available:bounds.size.width,compact:compact,
                                    art:skin != nil && artSelection != nil,search:longList,
                                    jumps:(originals ? 1:0)+(route ? 1:0))
                let arrange=plan.stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:6))
                                         : AnyLayout(HStackLayout(alignment:.center,spacing:6))
                VStack(spacing:6) {
                    arrange {
                        HStack(spacing:6) {
                            Button { if typing { typing=false } else { back() } } label: {
                                Label(shelf.prefs.subtitles.ui("返回","戻る"), systemImage:"chevron.backward")
                                    .font(textFont).lineLimit(2).minimumScaleFactor(0.7)
                                    .multilineTextAlignment(.center).frame(width:80,height:44)
                                    .background(panel).contentShape(Rectangle())
                            }
                            .readerInteractiveStyle(.automatic).accessibilityIdentifier("chapter-scenes-back")
                            if let skin,let artSelection {
                                RoomArtButton(skin:skin,key:"library",selection:artSelection,compact:true) { typing=false }
                            }
                            Text(chapter.title(in: shelf.prefs.subtitles))
                                .font(titleFont).foregroundColor(gold)
                                .lineLimit(2).minimumScaleFactor(0.76)
                        }
                        .frame(maxWidth:.infinity,alignment:.leading)
                        if route || originals || longList {
                            HStack(spacing:6) {
                                if longList { routeField(width:plan.field) }
                                if route { jump(uiLanguage.ui("场景"),anchor:"route-start",proxy:proxy,width:plan.button) }
                                if originals { jump(uiLanguage.ui("保留页"),anchor:"original-start",proxy:proxy,width:plan.button) }
                            }
                            .fixedSize(horizontal:true,vertical:false)
                        }
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 7) {
                            if chapter.hasRouteList {
                                Text(uiLanguage.ui("场景与触发条件")).font(titleFont).foregroundColor(gold)
                                    .padding(.vertical, 3).id("route-start")
                                if matches.isEmpty {
                                    Text(uiLanguage.ui("没有匹配的场景")).font(textFont).padding(.vertical, 8)
                                        .accessibilityIdentifier("route-search-empty")
                                }
                                ForEach(matches) { route in
                                    routeRow(route).id("route-" + route.id)
                                }
                            }
                            if let pages = chapter.originalPages, !pages.isEmpty {
                                Text(uiLanguage.ui("原作保留 · 正常流程跳过")).font(titleFont).foregroundColor(gold)
                                    .padding(.vertical, 4).accessibilityIdentifier("chapter-originals-title")
                                    .id("original-start")
                                ForEach(pages) { page in originalRow(page) }
                            }
                        }
                    }
                    .accessibilityIdentifier("chapter-scene-list")
                    .scrollDismissesKeyboard(.immediately)
                    .onChange(of: routeSearch) { _ in routeVisit &+= 1; proxy.scrollTo("route-start", anchor: .top) }
                    .task {
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        if let focus { proxy.scrollTo("route-" + focus, anchor: .center) }
                        else if startWithPages { proxy.scrollTo("original-start", anchor: .top) }
                    }
                }
            }
            .readerInteractiveStyle(.plain)
            .foregroundColor(.white)
            .padding(.horizontal, compact ? 12 : 24).padding(.vertical, 8)
            .background(skin == nil ? Steel.ink : Antique.night.opacity(0.96))
        }
        .accessibilityElement(children:.contain)
        .accessibilityAddTraits(.isModal)
        .onDisappear { routeVisit &+= 1 }
        .accessibilityAction(.escape) { if typing { typing=false } else { back() } }
        .background {
            if skin == nil {
                Color.clear.modifier(ReaderBackPrompt(presentedSheet:true) {
                    if typing { typing=false } else { back() }
                }).id(typing)
            } else if typing {
                Color.clear.modifier(ReaderBackPrompt(modalReturn:true) { typing=false })
            }
        }
    }

    @ViewBuilder private var panel: some View {
        if let skin {
            StoneBackdrop(skin: skin).modifier(Beveled(metallic: true))
        } else {
            RoundedRectangle(cornerRadius: 9).fill(Steel.panel)
        }
    }

    private func jump(_ title:String,anchor:String,proxy:ScrollViewProxy,width:CGFloat) -> some View {
        Button { typing = false; proxy.scrollTo(anchor, anchor: .top) } label: {
            Text(title).font(textFont).lineLimit(2).minimumScaleFactor(0.7).frame(width:width,height:44)
                .background(panel).contentShape(Rectangle())
        }
        .readerInteractiveStyle(.automatic).accessibilityIdentifier("chapter-jump-" + anchor)
    }

    private func routeRow(_ route: ChapterRoute) -> some View {
        Button(action:selectRoute(route)) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(route.title(in:shelf.prefs.subtitles)).font(titleFont).foregroundColor(gold)
                    if let detail = route.detail(in:shelf.prefs.subtitles).clean {
                        Text(detail).font(textFont).lineSpacing(3)
                    }
                }.fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                VStack(spacing: 3) {
                    Label(uiLanguage.ui("回放"), systemImage: "play.fill").font(textFont)
                    if route.count > 0 {
                        Text(uiLanguage.ui("\(route.count) 框", "\(route.count)コマ")).font(.caption.monospacedDigit()).foregroundColor(gold)
                    }
                }.fixedSize()
            }
            .padding(.horizontal, 13).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background(panel)
            .overlay(Rectangle().strokeBorder(gold.opacity(focus == route.id ? 0.85 : 0.12))
                .allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .readerInteractiveStyle(.automatic).accessibilityIdentifier("chapter-route-" + route.id)
        .accessibilityLabel([route.title(in:shelf.prefs.subtitles),
                             route.detail(in:shelf.prefs.subtitles), uiLanguage.ui("回放")].joined(separator: "，"))
    }

    private func originalRow(_ page: OriginalPage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let name = page.name?.clean { Text(name).font(titleFont) }
                Spacer(minLength: 4)
                Text(uiLanguage.ui("原稿第 \(page.position) 框", "原稿の\(page.position)コマ目")).font(.caption.monospacedDigit())
            }
            .foregroundColor(gold)
            Text(page.zh).font(textFont).lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("chapter-original-" + page.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13).background(panel)
    }
}

/// One non-observable memo per directory. The index owns the scenes and the
/// shelf owns read progress. Nothing here publishes changes or persists data.
@MainActor
final class ChapterMatches {
    enum Scope: Equatable {
        case all, read, unread, section(String), additional(Bool)

        static func original(group: Int, labels: [String], index: StoryIndex) -> Scope {
            guard group != 0, labels.indices.contains(group) else { return .all }
            if group == labels.count - 1 { return .read }
            if !index.sections.isEmpty { return .section(labels[group]) }
            return .additional(group == 2)
        }
    }

    private weak var owner: StoryIndex?
    private var term = ""
    private var language = ""
    private var system = ""
    private var filter = ChapterFilter.all
    private var candidates: [Int] = []
    private var scope: Scope?
    private var seen: Set<String>?
    private var selected: [Int] = []

    func clear() {
        owner = nil
        term = ""
        candidates = []
        scope = nil
        seen = nil
        selected = []
    }

    func scenes(in index: StoryIndex, filter: ChapterFilter, query: String, scope: Scope,
                visited: Set<String>, locale: Locale) -> [SceneBook] {
        let all = index.story.scenes
        // The existing Foundation predicates use the system locale. SwiftUI
        // can independently replace its environment locale on a live panel.
        let current = Locale.current.identifier
        if owner !== index || self.filter != filter || !term.utf8.elementsEqual(query.utf8)
            || language != locale.identifier || system != current {
            candidates = all.indices.filter { all[$0].listed(in:index, filter:filter, query:query) }
            owner = index
            self.filter = filter
            term = query
            language = locale.identifier
            system = current
            self.scope = nil
        }
        // Equal counts are insufficient after a profile replace. Hold one
        // immutable snapshot only while a read-dependent filter is visible.
        let relevant = (scope == .read || scope == .unread) ? visited : nil
        if self.scope != scope || seen != relevant {
            switch scope {
            case .all: selected = candidates
            case .read:
                selected = candidates.filter { i in all[i].lines.contains { visited.contains($0.id) } }
            case .unread:
                selected = candidates.filter { i in all[i].lines.contains { !visited.contains($0.id) } }
            case .section(let label):
                selected = candidates.filter { all[$0].section?.clean == label }
            case .additional(let wantExtra):
                selected = candidates.filter { i in
                    let pc = index.entries[all[i].id]
                    let extra = pc.map { $0 >= (index.additionalPC ?? Int.max) } ?? false
                    return extra == wantExtra
                }
            }
            self.scope = scope
            seen = relevant
        }
        return selected.map { all[$0] }
    }
}

@MainActor
private struct ChapterPanel: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    private var directory = ChapterDirectory()
    @Environment(\.locale) private var directoryLocale
    @State private var matches = ChapterMatches()
    @FocusState private var searching: Bool
    @Environment(\.readerPageAllowsActions) private var canAct
    private struct ChapterContext:Equatable {
        let visit:UUID
        let query:String
        let filter:ChapterFilter
        let unread:Bool
    }
    private var context:ChapterContext {
        ChapterContext(visit:directory.visit,query:directory.query,
                       filter:directory.filter,unread:directory.unreadOnly)
    }
    private struct ChapterRequest {
        let selection:ChapterContext
        let stamp:MenuSheet.Visit
        let owner:ReaderPanel?
        let scene:SceneBook
    }
    @State private var pending:ChapterRequest?
    @State private var dismissing:UUID?

    private func chapterAction(_ scene:SceneBook, inspect:Bool=false) -> ()->Void {
        let selection=context, owner=shelf.panel, stamp=MenuSheet.Visit(shelf)
        let readable=scene.canStart(in:shelf.index), allowed=canAct
        return {
            guard selection == context, allowed(.page), shelf.editorPath.isEmpty,
                  directory.selected == nil, pending == nil,
                  owner == .menu || owner == .library, stamp.active(shelf,panel:owner),
                  readable == scene.canStart(in:shelf.index), chapters.contains(where:{ $0.id == scene.id }) else { return }
            searching=false
            if inspect || !readable { directory.open(scene) }
            else if shelf.engine != nil || shelf.slots[0] != nil {
                guard allowed(.request) else { return }
                directory.invalidateCallbacks()
                pending=ChapterRequest(selection:context,stamp:stamp,owner:owner,scene:scene)
            } else { shelf.beginChapter(scene) }
        }
    }

    private func resolveChapter(_ request:ChapterRequest, start:Bool) {
        guard pending?.selection.visit == request.selection.visit else { return }
        let sameList=context == request.selection
        pending=nil
        dismissing=nil
        directory.invalidateCallbacks()
        guard start, sameList, canAct(.confirmation), shelf.editorPath.isEmpty, directory.selected == nil,
              request.stamp.active(shelf,panel:request.owner), request.scene.canStart(in:shelf.index),
              chapters.contains(where:{ $0.id == request.scene.id }) else { return }
        shelf.beginChapter(request.scene)
    }

    private func dismissedChapter(_ request:ChapterRequest?) {
        guard let request, pending?.selection.visit == request.selection.visit, dismissing == nil else { return }
        dismissing=request.selection.visit
        DispatchQueue.main.async {
            guard dismissing == request.selection.visit else { return }
            resolveChapter(request,start:false)
        }
    }

    private var chapters: [SceneBook] {
        guard let index = shelf.index else { return [] }
        return matches.scenes(in:index, filter:directory.filter, query:directory.query,
                              scope:directory.unreadOnly ? .unread : .all,
                              visited:shelf.visited, locale:directoryLocale)
    }

    var body: some View {
        ZStack {
            if let chapter = directory.selected {
                let token = directory.visit
                let project = shelf.index?.story.projectID
                let owner = shelf.panel
                ChapterScenes(chapter: chapter, skin: nil, compact: true, focus: directory.focus,
                              startWithPages: directory.filter == .originals, routeSearch: directory.$routeSearch,
                              back: { directory.back(from:token) },
                              play: { directory.play($0, shelf:shelf, from:token, projectID:project, owner:owner) })
            } else {
                listing
            }
        }
        .onChange(of:directory.query) { _ in directory.invalidateCallbacks() }
        .onChange(of:directory.filter) { _ in directory.invalidateCallbacks() }
        .onChange(of:directory.unreadOnly) { _ in directory.invalidateCallbacks() }
        .onDisappear { directory.invalidateCallbacks(); pending=nil; dismissing=nil }
        .onDisappear { matches.clear() }
        .interactiveDismissDisabled(directory.selected != nil)
        .background {
            if searching && directory.selected == nil {
                Color.clear.modifier(ReaderBackPrompt(presentedSheet:true) { searching=false })
            }
        }
        .preference(key: ReaderDetailActive.self, value:directory.selected != nil)
    }

    private var listing: some View {
        let all = shelf.index?.story.scenes ?? []
        let visible = chapters
        let request=pending
        let visit=directory.visit, owner=shelf.panel, stamp=MenuSheet.Visit(shelf)
        let focusField: () -> Void = {
            guard owner == .library || owner == .menu, stamp.active(shelf,panel:owner),
                  directory.visit==visit, directory.selected==nil,
                  pending==nil, dismissing==nil else { return }
            searching=true
        }
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    Text(uiLanguage.ui("从目录进入将从本章起点开始，分支条件恢复初始值。要延续原选择，请读取存档。"))
                        .font(.footnote).foregroundColor(Steel.silver)
                        .fixedSize(horizontal: false, vertical: true)
                    TextField(uiLanguage.ui("搜索章节、编号或选项"), text: directory.$search)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                        .textFieldStyle(.plain).focused($searching)
                        .submitLabel(.search).onSubmit {
                            guard owner == .library || owner == .menu, stamp.active(shelf,panel:owner),
                                  directory.visit==visit, directory.selected==nil,
                                  pending==nil, dismissing==nil else { return }
                            searching = false
                            // Reveal the actual result card, including its scene button.
                            // The keyboard may still be reducing the viewport on this turn.
                            if !directory.query.isEmpty, let first = chapters.first {
                                proxy.scrollTo(first.id, anchor:.center)
                            }
                        }
                        // Apply the accessibility and controller actions to the entire
                        // field, including its padding, as on the save form.
                        .padding(.horizontal,9)
                        .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                        .background {
                            RoundedRectangle(cornerRadius:8,style:.continuous)
                                .fill(Color(uiColor:.secondarySystemBackground))
                                .overlay(RoundedRectangle(cornerRadius:8,style:.continuous)
                                    .strokeBorder(Color(uiColor:.separator)))
                                .contentShape(Rectangle()).accessibilityHidden(true)
                                .onTapGesture(perform:focusField)
                        }
                        .readerFocusAction(focusField)
                        .accessibilityIdentifier("chapter-search")
                    if all.contains(where: { $0.hasBranchRoutes || $0.hasOriginalPages }) {
                        Picker(uiLanguage.ui("显示范围"), selection: directory.$filter) {
                            Text(uiLanguage.ui("全部")).tag(ChapterFilter.all)
                            if all.contains(where: \.hasBranchRoutes) { Text(uiLanguage.ui("分支")).tag(ChapterFilter.branches) }
                            if all.contains(where: \.hasOriginalPages) { Text(uiLanguage.ui("保留页")).tag(ChapterFilter.originals) }
                        }.pickerStyle(.segmented)
                        .readerFocusValues(directory.$filter, values: [ChapterFilter.all] +
                            (all.contains(where: \.hasBranchRoutes) ? [.branches] : []) +
                            (all.contains(where: \.hasOriginalPages) ? [.originals] : []))
                    }
                    ReaderFocusSwitch(uiLanguage.ui("仅显示未读完的章节"), isOn: directory.$unreadOnly)
                        .font(.callout)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 172, maximum: 290), spacing: 10)],
                              alignment: .leading, spacing: 10) {
                        ForEach(visible) { scene in
                            chapterCard(scene).id(scene.id)
                        }
                    }
                    if visible.isEmpty {
                        Text(uiLanguage.ui("没有匹配的章节")).font(.callout).foregroundColor(Steel.silver)
                            .accessibilityIdentifier("chapter-search-empty")
                    }
                }.padding(16)
            }
            .scrollDismissesKeyboard(.immediately)
            .accessibilityIdentifier("chapter-list")
            .onAppear {
                if let chapter = directory.restore(shelf: shelf), directory.selected == nil {
                    proxy.scrollTo(chapter, anchor: .center)
                }
            }
        }
        .background(Steel.ink)
        .confirmationDialog(uiLanguage.ui("从本章重新开始？"), isPresented: Binding(get: {
            request != nil && pending?.selection.visit == request?.selection.visit && dismissing == nil
        }, set: {
            if !$0 { dismissedChapter(request) }
        }), titleVisibility: .visible, presenting: request) { selected in
            Button(uiLanguage.ui("进入本章")) { resolveChapter(selected,start:true) }
            Button(uiLanguage.ui("取消"), role: .cancel) { resolveChapter(selected,start:false) }
        } message: { _ in
            Text(uiLanguage.ui("自动存档将更新到新的位置，手动存档保留。"))
        }
    }

    private func chapterCard(_ scene: SceneBook) -> some View {
        let read = scene.lines.reduce(0) { $0 + (shelf.visited.contains($1.id) ? 1 : 0) }
        let total = scene.lines.count
        let here = scene.id == shelf.scene?.id
        let canStart = scene.canStart(in: shelf.index)
        return VStack(spacing: 5) {
            Button(action:chapterAction(scene)) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Eyebrow(text: scene.id.uppercased())
                        Spacer()
                        if here {
                            Image(systemName: "book.fill").foregroundColor(Steel.scarlet)
                        } else if read == total && total > 0 {
                            Image(systemName: "checkmark").foregroundColor(Steel.gold)
                        }
                    }
                    Text(scene.title(in: shelf.prefs.subtitles)).font(.system(size: 15, weight: .medium))
                        .foregroundColor(here ? Steel.gold : Steel.ivory)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                    if canStart {
                        ProgressView(value: Double(read), total: Double(total))
                            .tint(here ? Steel.scarlet : Steel.gold)
                        Text(uiLanguage.ui("已读 \(read) / \(total)", "既読 \(read) / \(total)")).font(.caption2.monospacedDigit()).foregroundColor(Steel.silver)
                    }
                }
                .padding(13).contentShape(Rectangle())
            }.accessibilityIdentifier("chapter-start-" + scene.id)
            .accessibilityAddTraits(here ? .isSelected : [])
            if scene.hasSceneDirectory {
                Button(action:chapterAction(scene,inspect:true)) {
                    Label(scene.hasRouteList ? uiLanguage.ui("场景") : uiLanguage.ui("保留页"), systemImage: "list.bullet")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundColor(Steel.gold).background(Steel.raised)
                        .contentShape(Rectangle())
                }.accessibilityIdentifier("chapter-scenes-" + scene.id)
            }
        }
        .modifier(PanelSurface(active: here))
        .readerInteractiveStyle(.plain)
    }
}

// Keep page navigation within the save panel. Only visible rows need
// views, even after restoring many non-contiguous pages from another device.
@MainActor
private struct BookmarkPages: View {
    enum Action { case number, select(Int), cancel }

    @EnvironmentObject private var pads: ReaderGamepads
    @Environment(\.interfaceLanguage) private var language
    @State private var cursor: Int?
    @State private var answered = false
    let ticket: UUID
    let current: Int
    let pages: [Int]
    let notes: [Int:String]
    let perform: (Action) -> Bool

    private func choose(_ action: Action) {
        guard !answered else { return }
        if perform(action) { answered=true }
    }

    private func step(_ direction: Int) {
        guard !answered else { return }
        let position=cursor.flatMap { pages.firstIndex(of:$0) } ?? -1
        let next=max(-1,min(pages.count-1,position+direction))
        cursor=next < 0 ? nil : pages[next]
    }

    private func title(_ page: Int) -> String {
        language.ui("第 \(page+1) 页","\(page+1)ページ目")
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Button { choose(.number) } label: {
                        Label(language.ui("输入页码…"),systemImage:"number")
                            .frame(maxWidth:.infinity,minHeight:44)
                            .foregroundColor(cursor == nil ? Steel.gold:Steel.ivory)
                            .background(Steel.raised)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("type-page")
                    .readerShortcut(.confirm,active:cursor == nil)
                    Button { choose(.cancel) } label: {
                        Label(language.ui("取消"),systemImage:"xmark")
                            .labelStyle(.iconOnly)
                            .frame(width:48,height:44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("file-pages-cancel")
                    .readerShortcut(.cancel)
                }
                ScrollView {
                    LazyVStack(spacing:4) {
                        ForEach(pages,id:\.self) { page in
                            Button { choose(.select(page)) } label: {
                                HStack(spacing:10) {
                                    Image(systemName:"checkmark").opacity(current == page ? 1:0)
                                        .accessibilityHidden(true)
                                    Text(title(page)).monospacedDigit().layoutPriority(1)
                                    if let note=notes[page], !note.isEmpty {
                                        Text(note).lineLimit(2).foregroundColor(Steel.silver)
                                    }
                                    Spacer(minLength:0)
                                }
                                .padding(.horizontal,10).padding(.vertical,5)
                                .frame(maxWidth:.infinity,minHeight:44)
                                .foregroundColor(current == page ? Steel.gold:Steel.ivory)
                                .background(cursor == page ? Steel.ruby:Steel.panel)
                                .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("file-page-" + String(page+1))
                            .accessibilityAddTraits(current == page ? .isSelected:[])
                            .id(page)
                        }
                    }
                }
            }
            .padding(.horizontal,12).padding(.vertical,6)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Steel.ink).foregroundColor(Steel.ivory).readerInteractiveStyle(.plain)
            .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { choose(.cancel) }
            .background {
                ReaderSheetMarker(pads:pads,ticket:ticket)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .onAppear {
                pads.showPrompt(ticket)
                if pages.contains(current) { proxy.scrollTo(current,anchor:.center) }
            }
            .onDisappear { pads.hidePrompt(ticket) }
            .onChange(of:pages) { values in
                if let cursor,!values.contains(cursor) { self.cursor=nil }
            }
            .onChange(of:cursor) { next in
                if let next { proxy.scrollTo(next,anchor:.center) }
            }
            .onReceive(pads.presses) { event in
                guard event.0 == ticket, pads.ownsSheet(ticket), !answered else { return }
                switch event.1 {
                case .up, .left: step(-1)
                case .down, .right: step(1)
                case .back: choose(.cancel)
                case .accept: choose(cursor.map(Action.select) ?? .number)
                case .history: break
                }
            }
        }
    }
}

@MainActor
private struct BookmarkPanel: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.mountedSheet) private var mountedVisit
    @Environment(\.readerPageAllowsActions) private var canAct
    @State private var dismissing: UUID?
    @State private var choosingPage: UUID?
    @EnvironmentObject private var pads: ReaderGamepads
    @State private var slotMenu: SlotMenu?
    @State private var option=0

    private struct SlotMenu {
        let number:Int
        let owner:Owner
        var manual:Bool { number > 0 }
        var ticket:UUID { owner.token }
    }
    @State private var editedEntry: Bookmark?
    @State private var pending: Operation?
    @State private var editor: FileTextTarget = .jump
    @State private var editing = false
    @State private var editorVisit = UUID()
    @State private var input = ""

    // Keep the rendered card, not a closure retaining a SwiftUI State box.
    private struct Owner {
        let visit: MenuSheet.Visit
        let panel: ReaderPanel?
        let page: Int
        let token: UUID
        let entry: Bookmark?
        let playing: Bool
    }

    private struct Operation {
        let id = UUID()
        let owner: Owner
        let slot: Int
        let kind: ConfirmationKind

        var verb: String {
            switch kind {
            case .delete: return "删除"
            case .load: return "读取"
            case .overwrite: return "覆盖"
            default: return "写入"
            }
        }

        var title: String { verb + SaveBank.slotName(slot) + "？" }
    }

    var body: some View {
        let dialog=pending
        let covered=editing || choosingPage != nil || slotMenu != nil
        VStack(spacing: 0) {
            // Remove the old page buttons from the tree, including VoiceOver.
            if covered { Color.clear.frame(height:44).accessibilityHidden(true) }
            else { pageControls.padding(.horizontal, 14) }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], spacing: 10) {
                    if let live = shelf.slots[0] { card(0, entry: live) }
                    if shelf.engine != nil || shelf.latestQuickSlot != nil { quickActions }
                    if let legacy = shelf.slots[Shelf.quickSlot] {
                        card(Shelf.quickSlot, entry:legacy)
                    }
                    ForEach(0..<StageLayout.perPage, id: \.self) { cell in
                        if let slot = StageLayout.slot(shelf.filePage, cell) {
                            card(slot, entry: shelf.slots[slot])
                        }
                    }
                }
                .padding(14)
            }.id(shelf.filePage)
            .accessibilityIdentifier("bookmark-cards")
            .accessibilityHidden(covered)
        }
        .background(Steel.ink)
        .alert(dialog.map { uiLanguage.slotAction($0.verb, target:SaveBank.slotName($0.slot)) } ?? "", isPresented: Binding(
            get: { dialog != nil && pending?.id == dialog?.id && dismissing == nil },
            set: { if !$0 { systemDismissed(dialog) } }
        ), presenting: dialog) { action in
            Button(uiLanguage.ui(action.verb), role: action.kind == .delete || action.kind == .overwrite ? .destructive : nil) {
                resolve(action,confirmed:true)
            }
            Button(uiLanguage.ui("取消"), role: .cancel) { resolve(action,confirmed:false) }
        } message: { action in
            Text(action.owner.entry?.clockText ?? "")
        }
        .allowsHitTesting(!covered)
        .accessibilityHidden(covered)
        .overlay {
            if let menu=slotMenu {
                slotOptions(menu).id(menu.ticket)
            } else if let ticket=choosingPage {
                let owner=capture()
                BookmarkPages(ticket:ticket,current:owner.page,pages:shelf.pageNumbers,
                              notes:shelf.fileMemos) { action in
                    guard choosingPage == ticket, editorVisit == owner.token,
                          !editing, pending == nil, current(owner), canAct(.page) else { return false }
                    if case .select(let page)=action, !shelf.pageNumbers.contains(page) { return false }
                    retireInput()
                    switch action {
                    case .number: edit(.jump)
                    case .select(let page):
                        if page != owner.page { shelf.filePageChanged(page) }
                    case .cancel: break
                    }
                    return true
                }
                .id(ticket)
            } else if editing {
                let token = editorVisit
                let owner=capture()
                FileEditPrompt(skin:nil,target:editor,initial:input,prepareName:shelf.prepareName,allowsAnswer:{
                    editing && token == editorVisit && current(owner) && canAct(.page)
                }) { draft in
                    guard editing, token == editorVisit, editor.accepts(draft) else { return }
                    let finish:@MainActor (Bool)->Void = { accepted in
                        guard editing, token == editorVisit else { return }
                        editing = !accepted
                        editorVisit=UUID()
                        if accepted { editedEntry=nil } else { input=draft }
                    }
                    switch editor {
                    case .name(let slot):
                        guard verifyRecord(editedEntry,at:slot) else { retireInput(); return }
                        shelf.submitRename(slot,to:draft,finished:finish)
                    case .note(let page):
                        shelf.submitMemo(draft,page:page,finished:finish)
                    case .jump:
                        guard let page=StageLayout.displayIndex(draft,last:StageLayout.maxPage) else {
                            finish(false); return
                        }
                        finish(true)
                        shelf.filePageChanged(page)
                    }
                } cancel: { if token == editorVisit { retireInput() } }
                .id(token)
            }
        }
        .onDisappear { retireInput() }
        .onChange(of:shelf.filePage) { _ in retireInput() }
        .onChange(of:shelf.foreground) { active in
            if !active && (choosingPage != nil || slotMenu != nil) { retireInput() }
        }
        .interactiveDismissDisabled(covered)
        .preference(key: ReaderDetailActive.self, value:covered)
    }

    // Keep the native button through ordinary redraws. A different page,
    // editor or input owner must not inherit a finger still held down.
    private struct PageStepVisit: Hashable {
        let target: Int
        let sheet: UInt64
        let editor: UUID
        let boundary: UInt64
        let enabled: Bool
    }

    // One native target owns both touch and VoiceOver after the numeric
    // editor closes. The chevron remains decorative and cannot cover it.
    private func pageStep(_ delta:Int) -> some View {
        let previous = delta < 0
        let identifier = previous ? "previous-page" : "next-page"
        let label = previous ? uiLanguage.ui("上一页") : uiLanguage.ui("下一页")
        let origin = shelf.filePage
        let owner = shelf.panel
        let sheet = shelf.sheetVisit
        let editorToken = editorVisit
        let target = origin + delta
        let boundary = shelf.inputChangedAt
        let pageOwner = capture()
        let available = (owner == .bookmarks || owner == .menu) &&
            shelf.foreground && shelf.alert == nil &&
            (0...StageLayout.maxPage).contains(target) && !editing && choosingPage == nil && pending == nil
        return ZStack {
            Image(systemName:previous ? "chevron.left":"chevron.right")
                .font(.system(size:17,weight:.medium))
                .foregroundColor(Steel.ivory).opacity(available ? 1:0.38)
                .allowsHitTesting(false).accessibilityHidden(true)
            let turn: () -> Void = {
                guard available, permits(pageOwner), shelf.inputChangedAt == boundary,
                      shelf.panel == owner, shelf.sheetVisit == sheet, shelf.filePage == origin else { return }
                shelf.filePageChanged(target)
            }
            PromptHitTarget(identifier,label:label,selected:false,submit:turn)
            .readerFocusAction(turn)
            .frame(width:44,height:44)
            .id(PageStepVisit(target:target,sheet:sheet,editor:editorToken,
                              boundary:boundary,enabled:available))
        }
        .frame(width:44,height:44)
        .disabled(!available)
    }

    private var pageControls: some View {
        let owner=capture()
        return HStack(spacing: 6) {
            pageStep(-1)
            Button {
                guard permits(owner) else { return }
                editorVisit=UUID()
                choosingPage=UUID()
            } label: {
                Label(uiLanguage.ui("第 \(shelf.filePage+1) 页", "\(shelf.filePage+1)ページ目"), systemImage: "chevron.down")
                    .lineLimit(uiLanguage == .both ? 2:1).minimumScaleFactor(0.7).frame(minHeight: 44)
            }.readerInteractiveStyle(.automatic).accessibilityIdentifier("pick-page")
            pageStep(1)
            Spacer(minLength: 0)
            Button { if permits(owner) { edit(.note(owner.page), value:shelf.pageMemo) } } label: {
                Label(shelf.pageMemo.clean ?? uiLanguage.ui("备注"), systemImage:"square.and.pencil")
                    .lineLimit(shelf.pageMemo.clean == nil && uiLanguage == .both ? 2:1).frame(minHeight: 44)
            }.accessibilityLabel(uiLanguage.ui("本页备注")).accessibilityValue(shelf.pageMemo)
                .readerInteractiveStyle(.automatic).accessibilityIdentifier("page-note")
        }
        .foregroundColor(Steel.ivory)
    }

    private func retireInput() {
        slotMenu=nil
        choosingPage=nil
        editorVisit=UUID()
        editing=false
        editedEntry=nil
        pending=nil
        dismissing=nil
    }

    private func edit(_ field: FileTextTarget, value: String = "") {
        editorVisit = UUID()
        editor = field
        if case .name(let slot)=field { editedEntry=shelf.slots[slot] }
        else { editedEntry=nil }
        input = value
        editing = true
    }

    private func capture(_ entry: Bookmark? = nil) -> Owner {
        Owner(visit:MenuSheet.Visit(shelf), panel:shelf.panel, page:shelf.filePage,
              token:editorVisit, entry:entry, playing:shelf.engine != nil)
    }

    private func current(_ owner: Owner) -> Bool {
        guard let panel=owner.panel, panel == .bookmarks || panel == .menu,
              owner.visit.active(shelf,panel:panel), mountedVisit == shelf.sheetVisit,
              shelf.editorPath.isEmpty, shelf.acceptsGamepadInput,
              owner.playing == (shelf.engine != nil), owner.page == shelf.filePage else { return false }
        return true
    }

    private func sameRecord(_ original: Bookmark?, at slot: Int) -> Bool {
        let current=shelf.slots[slot]
        guard let current, let original else { return current == nil && original == nil }
        return SaveBank.sameCard(current,original)
    }

    private func verifyRecord(_ original: Bookmark?, at slot: Int) -> Bool {
        guard sameRecord(original,at:slot) else {
            shelf.alert=uiLanguage.ui("存档已更新，请核对后再操作。","セーブデータが更新されました。内容を確認してから再度操作してください。")
            return false
        }
        return true
    }

    private func permits(_ owner: Owner, slot: Int? = nil) -> Bool {
        !editing && choosingPage == nil && slotMenu == nil && pending == nil && editorVisit == owner.token && current(owner) && canAct(.button) &&
            (slot.map { sameRecord(owner.entry,at:$0) } ?? true)
    }

    private func request(_ slot: Int, _ kind: ConfirmationKind, from owner: Owner) {
        guard permits(owner,slot:slot) else { return }
        issue(slot,kind,from:owner)
    }

    private func issue(_ slot:Int,_ kind:ConfirmationKind,from owner:Owner, quick:Bool=false) {
        let action=Operation(owner:owner, slot:slot, kind:kind)
        if shelf.prefs.confirm(kind, quick:quick || slot == Shelf.quickSlot) {
            guard canAct(.request) else { return }
            editorVisit=action.id
            pending=action
        } else {
            editorVisit=UUID()
            perform(action)
        }
    }

    private func resolve(_ action: Operation, confirmed: Bool) {
        guard pending?.id == action.id, editorVisit == action.id else { return }
        pending=nil
        dismissing=nil
        editorVisit=UUID()
        guard confirmed, canAct(.confirmation), current(action.owner),
              verifyRecord(action.owner.entry,at:action.slot) else { return }
        perform(action)
    }

    private func systemDismissed(_ action: Operation?) {
        guard let action, pending?.id == action.id, dismissing == nil else { return }
        // SwiftUI may clear the binding before calling the selected alert button.
        dismissing=action.id
        DispatchQueue.main.async {
            guard dismissing == action.id else { return }
            resolve(action,confirmed:false)
        }
    }

    private func perform(_ action: Operation) {
        switch action.kind {
        case .load:
            let owner=capture()
            shelf.loadFromDirectory(action.slot) {
                owner.token == self.editorVisit && !self.editing && self.choosingPage == nil &&
                    self.pending == nil && self.current(owner)
            }
        case .save, .overwrite: shelf.submitSave(action.slot)
        case .delete: shelf.erase(action.slot)
        default: break
        }
    }

    // A short tap uses full-sized controls; long press retains the native Menu.
    private func showSlotOptions(_ number:Int, _ owner:Owner) {
        guard permits(owner,slot:number) else { return }
        editorVisit=UUID()
        option=0
        slotMenu=SlotMenu(number:number,owner:capture(owner.entry))
    }

    private func selectOption(_ index:Int, in menu:SlotMenu) {
        guard slotMenu?.ticket == menu.ticket, editorVisit == menu.ticket, !editing,
              choosingPage == nil, pending == nil, current(menu.owner), canAct(.page),
              index == 0 || index == 2 || (index == 1 && menu.manual) else { return }
        retireInput()
        guard index != 0, verifyRecord(menu.owner.entry,at:menu.number) else { return }
        if index == 1 { edit(.name(menu.number),value:menu.owner.entry?.label ?? "") }
        else { issue(menu.number,.delete,from:capture(menu.owner.entry)) }
    }

    private func slotOptions(_ menu:SlotMenu) -> some View {
        let first=menu.manual ? 1:2
        let dismiss={ selectOption(0,in:menu) }
        return ZStack {
            Color.black.opacity(0.55).contentShape(Rectangle()).onTapGesture(perform:dismiss)
                .accessibilityHidden(true)
            HStack(spacing:6) {
                ForEach([0,1,2],id:\.self) { item in
                    if item != 1 || menu.manual {
                        let label=item == 0 ? uiLanguage.ui("取消") : (item == 1 ? uiLanguage.ui("改名") : uiLanguage.ui("删除"))
                        let id=item == 0 ? "slot-actions-cancel" : (item == 1 ? "rename-\(menu.number)" :
                              (menu.number == Shelf.quickSlot ? "delete-quick":"delete-\(menu.number)"))
                        Button(role:item == 2 ? .destructive:nil) {
                            selectOption(item,in:menu)
                        } label: {
                            Text(verbatim:label).lineLimit(2).minimumScaleFactor(0.75)
                                .frame(minWidth:44,maxWidth:.infinity,minHeight:48)
                                .foregroundColor(item == 2 && option != item ? Steel.scarlet:Steel.ivory)
                                .background(option == item ? Steel.ruby:Steel.raised)
                                .contentShape(Rectangle())
                        }
                        .readerInteractiveStyle(.plain).accessibilityIdentifier(id)
                        .readerShortcut(.cancel,active:item == 0)
                        .readerShortcut(.confirm,active:item != 0 && item == option)
                    }
                }
            }
            .padding(6).frame(maxWidth:420).background(Steel.panel)
        }
        .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape,dismiss)
        .modifier(ReaderBackPrompt(pageTicket:menu.ticket,presentedSheet:true,cancel:dismiss))
        .onReceive(pads.presses) { event in
            guard event.0 == menu.ticket, slotMenu?.ticket == menu.ticket, pads.ownsSheet(menu.ticket) else { return }
            switch event.1 {
            case .up,.left: option=option > first ? first:0
            case .down,.right: option=option == 0 ? first:2
            case .accept: selectOption(option,in:menu)
            case .back,.history: break
            }
        }
    }

    private var quickActions: some View {
        let creator=capture(shelf.slots[Shelf.quickSlot])
        return HStack(spacing:6) {
            if shelf.engine != nil {
                ValueButton(title:uiLanguage.ui("快速存档"), icon:"plus") {
                    request(Shelf.quickSlot,.save,from:creator)
                }.accessibilityIdentifier("quick-save")
            }
            if let ticket=shelf.pendingQuickID {
                ValueButton(title:uiLanguage.ui("快速读档"), icon:"play.fill") {
                    guard shelf.pendingQuickID==ticket, shelf.quickReadEnabled, permits(creator,slot:Shelf.quickSlot) else { return }
                    shelf.loadLatestQuick()
                }.disabled(!shelf.quickReadEnabled).accessibilityIdentifier("quick-load")
            } else if let slot=shelf.latestQuickSlot, let record=shelf.slots[slot] {
                let owner=capture(record)
                ValueButton(title:uiLanguage.ui("快速读档"), icon:"play.fill") {
                    guard !shelf.quickWritePending, shelf.latestQuickSlot == slot, permits(owner,slot:slot) else { return }
                    issue(slot,.load,from:owner,quick:true)
                }.accessibilityIdentifier("quick-load")
            }
        }
    }

    private func card(_ number: Int, entry: Bookmark?) -> some View {
        let owner=capture(entry)
        let quick = number == Shelf.quickSlot
        let archived = number > 0 && entry?.automatic == true
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                let heading = uiLanguage.paired { language in
                    (entry?.isQuickSave == true ? language.ui("快速存档") + " · " : "") +
                        language.slotName(SaveBank.slotName(number), automatic:archived)
                }
                Eyebrow(text: heading)
                Spacer(minLength: 0)
                if let entry {
                    Text(entry.clockText)
                        .font(.caption2.monospacedDigit()).foregroundColor(Steel.silver)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            Text(entry?.label?.clean ?? entry?.title ?? uiLanguage.ui("空白存档"))
                .lineLimit(entry == nil && uiLanguage == .both ? 2:1).font(.headline)
                .foregroundColor(entry == nil ? Steel.silver : Steel.ivory)
            if let entry {
                Text(entry.place?.clean ?? entry.title)
                    .lineLimit(1).font(.caption).foregroundColor(Steel.gold)
                Text(entry.preview(in:shelf.prefs.subtitles,index:shelf.index))
                    .font(.footnote).foregroundColor(Steel.silver)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            HStack(spacing: 6) {
                if entry != nil {
                    ValueButton(title: uiLanguage.ui("读取"), icon: "play.fill", primary: number == 0) {
                        request(number,.load,from:owner)
                    }.accessibilityIdentifier(quick ? "load-legacy-quick" : "load-\(number)")
                }
                if number > 0 && shelf.engine != nil {
                    ValueButton(title: "保存", icon: "square.and.arrow.down") {
                        request(number,entry == nil ? .save:.overwrite,from:owner)
                    }.accessibilityIdentifier("save-\(number)")
                }
                if let entry {
                    Menu {
                        if number > 0 {
                            Button(uiLanguage.ui("改名")) { if permits(owner,slot:number) { edit(.name(number), value:entry.label ?? "") } }
                                .accessibilityIdentifier("rename-\(number)")
                        }
                        Button(uiLanguage.ui("删除"), role:.destructive) { request(number,.delete,from:owner) }
                            .accessibilityIdentifier(quick ? "delete-quick" : "delete-\(number)")
                    } label: {
                        Image(systemName:"ellipsis.circle").frame(width:44,height:44)
                            .contentShape(Rectangle())
                    } primaryAction: {
                        showSlotOptions(number,owner)
                    }.accessibilityLabel(uiLanguage.ui(SaveBank.slotName(number) + "操作", SubtitleLanguage.ja.notice(SaveBank.slotName(number)) + "の操作"))
                        .accessibilityIdentifier("slot-actions-\(number)")
                        .readerFocusAction { showSlotOptions(number,owner) }
                }
            }
        }
        .padding(13).modifier(PanelSurface(active: number == 0))
    }
}

@MainActor
private struct HistoryPanel: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    private struct HistoryJump {
        let visit:UInt64
        let stamp:MenuSheet.Visit
        let panel:ReaderPanel
        let position:Int
        let cursor:Cursor
    }
    @State private var jumping:HistoryJump?
    @State private var dismissing:UInt64?
    @Environment(\.mountedSheet) private var mountedVisit
    @Environment(\.readerPageAllowsActions) private var canAct
    @State private var historyVisit:UInt64=0
    @State private var showingHistory=false

    // A history sheet may be the root or a NavigationLink inside Menu.
    // Popping the latter leaves the very same sheet mounted underneath.
    private func cursor(at position:Int?) -> Cursor? {
        guard let engine=shelf.engine else { return nil }
        guard let position else { return engine.cursor }
        return engine.trail.indices.contains(position) ? engine.trail[position] : nil
    }

    private func historyAction(at position:Int?,
                               _ perform:@escaping (MenuSheet.Visit,ReaderPanel,Cursor) -> Void) -> () -> Void {
        let stamp=MenuSheet.Visit(shelf), target=cursor(at:position)
        let panel=shelf.panel, generation=historyVisit, allowed=canAct
        return {
            guard showingHistory, generation == historyVisit, jumping == nil, allowed(.button),
                  mountedVisit == shelf.sheetVisit, let panel, panel == .history || panel == .menu,
                  shelf.editorPath.isEmpty, stamp.active(shelf,panel:panel),
                  let target, target == cursor(at:position) else { return }
            perform(stamp,panel,target)
        }
    }

    private func replayAction(_ line:Dialogue, at position:Int?) -> () -> Void {
        historyAction(at:position) { _,_,_ in
            guard shelf.canReplay(line) else { return }
            shelf.replay(line)
        }
    }

    private func jumpAction(_ position:Int) -> () -> Void {
        historyAction(at:position) { stamp,panel,target in
            guard canAct(.request) else { return }
            historyVisit &+= 1
            jumping=HistoryJump(visit:historyVisit,stamp:stamp,panel:panel,position:position,cursor:target)
        }
    }

    private func resolve(_ request:HistoryJump, rewind:Bool) {
        guard jumping?.visit == request.visit, historyVisit == request.visit else { return }
        jumping=nil
        dismissing=nil
        historyVisit &+= 1
        guard rewind, showingHistory, canAct(.confirmation), mountedVisit == shelf.sheetVisit,
              shelf.editorPath.isEmpty, request.stamp.active(shelf,panel:request.panel),
              request.cursor == cursor(at:request.position) else { return }
        shelf.rewind(request.position)
    }

    private func systemDismissed(_ request:HistoryJump?) {
        guard let request, jumping?.visit == request.visit, dismissing == nil else { return }
        // SwiftUI can clear isPresented before invoking the selected action.
        // Hold only this request for the remainder of this main queue turn.
        dismissing=request.visit
        DispatchQueue.main.async {
            guard dismissing == request.visit else { return }
            resolve(request,rewind:false)
        }
    }

    var body: some View {
        let request=jumping
        let history = shelf.engine?.trail ?? []
        let current=shelf.transcriptLine
        let events=shelf.engine?.transcriptPositions(includeCurrent:current != nil) ?? []
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if events.isEmpty {
                        Text(uiLanguage.ui("还没有上一句。"))
                            .font(.callout).foregroundColor(Steel.silver)
                            .frame(maxWidth: .infinity).padding(24)
                    }
                    ForEach(events.indices, id: \.self) { position in
                        let entry=events[position]
                        if let pos=entry.anchor {
                            if history[pos].choiceLabels != nil {
                                let jump=jumpAction(pos)
                                if let options = history[pos].translatedMenu(shelf.index) {
                                    let text = options.map { $0.label(in:shelf.prefs.subtitles) }.joined(separator:" / ")
                                    Button(uiLanguage.ui("回到选项 · ") + text) { jump() }.readerInteractiveStyle(.automatic)
                                        .multilineTextAlignment(.leading)
                                        .frame(minHeight:44)
                                } else {
                                    Button(uiLanguage.ui("回到选项")) { jump() }.readerInteractiveStyle(.automatic)
                                        .frame(minHeight:44)
                                }
                            } else if let line = shelf.index?.line(history[pos].lineID) {
                                item(line,at:pos,suffix:entry.suffix)
                            }
                        } else if let current {
                            item(current,at:nil,suffix:entry.suffix,current:entry.copy==0)
                        }
                    }
                    Color.clear.frame(height: 1).id("last")
                }
                .padding(16)
            }
            .background(Steel.ink)
            .onAppear { proxy.scrollTo("last", anchor: .bottom) }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let notice = shelf.historyReplayNotice {
                Text(uiLanguage.notice(notice)).font(.callout).foregroundColor(Steel.ivory)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 6).padding(.horizontal, 12)
                    .frame(maxWidth: .infinity).background(Steel.panel)
                    .accessibilityIdentifier("history-replay-notice")
            }
        }
        .onAppear { showingHistory=true }
        .onDisappear { showingHistory=false; historyVisit &+= 1; jumping=nil; dismissing=nil }
        .confirmationDialog(uiLanguage.ui("回到这句对话？"), isPresented: Binding(get: {
            request != nil && jumping?.visit == request?.visit && dismissing == nil
        }, set: {
            if !$0 { systemDismissed(request) }
        }), titleVisibility: .visible, presenting: request) { selected in
            Button(uiLanguage.ui("确认回到这里")) { resolve(selected,rewind:true) }
            Button(uiLanguage.ui("取消"), role: .cancel) { resolve(selected,rewind:false) }
        } message: { _ in
            Text(uiLanguage.ui("将恢复到当时的分支状态，之后的阅读历史会从此处重写。"))
        }
    }

    private func item(_ line: Dialogue, at pos: Int?, suffix:String, current:Bool=true) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(line.speaker(in: shelf.prefs.subtitles).clean ?? uiLanguage.ui("旁白"))
                    .font(.headline).foregroundColor(Steel.gold)
                Spacer()
                if shelf.canReplay(line) {
                    let play=replayAction(line,at:pos)
                    let replay=HistoryReplayLabel(line,in:shelf,phone:true)
                    Button(action:play) {
                        replay.foregroundColor(replay.active ? Steel.gold : Steel.ivory)
                            .frame(width:80,height:44).contentShape(Rectangle())
                    }
                    .readerInteractiveStyle(.plain)
                    .accessibilityIdentifier("history-replay-"+suffix)
                    .accessibilityLabel(replay.actionLabel)
                } else if let request=HistoryVoiceRecovery(line,in:shelf) {
                    let recover=historyAction(at:pos) { _,_,cursor in
                        let id=pos == nil ? shelf.transcriptLine?.id : cursor.lineID
                        guard id == line.id else { return }
                        request.perform(line,in:shelf)
                    }
                    HistoryVoiceControl(request:request,language:uiLanguage,suffix:suffix,phone:true,act:recover)
                }
                if let pos {
                    let jump=jumpAction(pos)
                    ToolButton(icon: "arrow.uturn.backward", label: uiLanguage.ui("回到此处")) { jump() }
                } else if current { Text(uiLanguage.ui("当前")).foregroundColor(Steel.gold) }
            }
            let point = CGFloat(shelf.prefs.textSize)
            let face = shelf.prefs.dialogueTypeface(point)
            Text(line.primary(in: shelf.prefs.subtitles))
                .font(Font(face)).lineSpacing(4)
                .foregroundColor(Steel.ivory)
                .readingGuide(line,language:shelf.prefs.subtitles,font:face,tint:Steel.ivory,spacing:4)
                .fixedSize(horizontal:false,vertical:true)
            if let secondary = line.secondary(in: shelf.prefs.subtitles) {
                let small = shelf.prefs.dialogueTypeface(max(14,point * 0.80))
                Text(secondary).font(Font(small)).foregroundColor(Steel.silver)
                    .readingGuide(line,language:shelf.prefs.subtitles,secondary:true,
                                  font:small,tint:Steel.silver)
                    .fixedSize(horizontal:false,vertical:true)
            }
            if line.id == shelf.spokenID && shelf.previewing {
                Text(uiLanguage.notice(shelf.historyFeedback)).font(.caption).foregroundColor(Steel.silver)
                    .accessibilityIdentifier("history-active-status")
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 10)
        .modifier(PanelSurface(active: line.id == shelf.soundingID && shelf.previewing))
    }
}

// Append to Library.swift to share its private ReaderSheetPage action gate.
// The catalog owns the names and identifiers. The host opens the chosen work.
@MainActor
struct BundledBookPicker: View {
    private let works: [BundledWorks.Item]
    private let content: URL
    private let selectedID: String?
    private let onSelect: @MainActor (String) -> Void

    @EnvironmentObject private var shelf: Shelf
    @EnvironmentObject private var pads: ReaderGamepads
    @Environment(\.readerPageAllowsActions) private var allows
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @State private var cursor: String?
    @State private var mounted = false
    @State private var ticket = UUID()
    @State private var exitFocused = false
    @State private var exitRequest: ExitRequest?
    private enum Target: Hashable { case exit }
    private struct ExitRequest {
        let token: UUID
        let cold: Bool
        let current: @MainActor () -> Bool
    }
    private static let neutralSkin = ClassicSkin(theme:nil, media:nil)

    init(works: [BundledWorks.Item], content: URL, selectedID: String? = nil,
         onSelect: @escaping @MainActor (String) -> Void) {
        self.works = works
        self.content = content
        self.selectedID = selectedID
        self.onSelect = onSelect
        _cursor = State(initialValue: works.first { $0.id == selectedID }?.id ?? works.first?.id)
    }

    private var language: SubtitleLanguage { shelf.prefs.subtitles }

    private struct Tiles {
        let columns: Int
        let edge, gap, width, imageSide, inner, breathing, vertical: CGFloat
        let titlePoint, metaPoint, headingPoint: CGFloat
        let horizontal, showTitle, showMeta: Bool

        init(_ size: CGSize, body: CGFloat, accessible: Bool) {
            // Use the proposed safe viewport, including square windows. Cap
            // the span on superwide displays to keep the cards in one group.
            let w = max(1, min(size.width, 1120))
            let h = max(1, size.height)
            let short = h < 220
            let tiny = h < 168 && !accessible
            edge = min(w * 0.035, short ? 10 : 24)
            gap = min(20, max(5, min(w,h) * 0.031))
            let usable = max(1, w - 2 * edge)
            let minimum = max(100, body * 6.1)
            if accessible { columns = 1 }
            else if size.width >= h * 1.42 && usable >= 4 * minimum + 3 * gap { columns = 4 }
            else if usable >= 2 * max(65, body * 4.1) + gap { columns = 2 }
            else { columns = 1 }
            let group = min(usable, columns == 2 ? 720 : columns == 1 ? 760 : 1120)
            width = (group - CGFloat(columns - 1) * gap) / CGFloat(columns)
            inner = short || width < 130 ? 6 : min(15, width * 0.06)
            let span = max(1, width - inner * 2)
            vertical = tiny ? 4 : min(24, max(4, h * 0.034))
            let cardSpace = columns == 4 ? h - 2 * vertical : (h - 2 * vertical - gap) / 2
            let strip = columns == 2 && cardSpace < 161 && width >= 174
            horizontal = (columns == 1 || strip || cardSpace < 112) && span >= max(118, body * 7.2)
            let textSpace = horizontal ? span - 48 : span
            let ideal = tiny ? body * 0.75 : (width >= 200 && !short ? body * 1.18 : body)
            titlePoint = accessible ? body : max(12, min(ideal, (textSpace - 2) / 5.15))
            metaPoint = accessible ? body * 0.84 : max(11, min(16, titlePoint * 0.78))
            headingPoint = min(34, body * 1.46)
            showTitle = !accessible && h >= (columns == 4 ? 230 : 300) && w >= 300
            let heading = max(46, showTitle ? headingPoint * 1.5 : 0) + gap
            let rows: CGFloat = columns == 4 ? 1 : 2
            let row = cardSpace - heading / rows
            showMeta = accessible || (span >= 86 && (horizontal ? row >= 65 : row >= 102))
            let labels = titlePoint * 1.45 + (showMeta ? metaPoint * 1.55 + 5 : 0)
            breathing = tiny ? 4 : short ? 6 : min(13, max(7, width * 0.047))
            if horizontal {
                imageSide = min(88, max(38, row - 2 * inner), max(38, span - breathing - titlePoint * 5.15))
            } else {
                imageSide = min(180, span, max(tiny ? 28 : 34, row - 2 * inner - labels - breathing))
            }
        }

        func move(_ button: ReadingPadButton, from index: Int, count: Int) -> Int? {
            guard (0..<count).contains(index) else { return nil }
            // A single strip accepts both axes. A grid must never cross
            // diagonally from one edge of a row to the opposite edge.
            let strip = columns == 1 || count <= columns
            let step = strip ? 1 : columns
            switch button {
            case .left: return strip || index % columns > 0 ? max(0, index - 1) : index
            case .right: return strip || index % columns + 1 < columns ? min(count - 1, index + 1) : index
            case .up: return index < step ? index : index - step
            case .down:
                guard index - index % step + step < count else { return index }
                return min(count - 1, index + step)
            default: return nil
            }
        }
    }

    // Use the same owner for touch, VoiceOver activation, keyboard and controller.
    // The cold root has no presented sheet. A popped sheet loses its own ticket.
    private func gate() -> @MainActor () -> Bool {
        let cold = shelf.choosingEdition
        let visit = MenuSheet.Visit(shelf)
        let boundary = shelf.inputChangedAt
        let token = ticket
        let allowed = allows
        return { [self] in
            guard mounted, exitRequest == nil, ticket == token, shelf.choosingEdition == cold,
                  shelf.inputChangedAt == boundary, shelf.acceptsGamepadInput,
                  shelf.editorPath.isEmpty, visit.active(shelf, panel: cold ? nil : .works)
            else { return false }
            return cold ? !pads.hasPrompt : allowed(.button)
        }
    }

    private func activate(_ id: String, ifCurrent valid: @MainActor () -> Bool) {
        guard valid(), works.contains(where: { $0.id == id }) else { return }
        // Retire this activation before invoking any external code.
        // A retained tap and a queued pad confirmation cannot launch twice.
        ticket = UUID()
        pads.revokePending()
        exitFocused = false
        cursor = id
        onSelect(id)
    }

    private func restore(_ proxy: ScrollViewProxy, reset: Bool) {
        guard mounted else { return }
        ticket = UUID()
        pads.revokePending()
        exitRequest = nil
        exitFocused = false
        let previous = cursor
        let preferred = reset ? selectedID : previous
        let id = works.first { $0.id == preferred }?.id ?? works.first?.id
        cursor = id
        if let id, !reset || id != previous || id != works.first?.id {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    private func requestExit(_ valid: @MainActor () -> Bool) {
        guard valid(), !shelf.exitCommitted else { return }
        let cold = shelf.choosingEdition
        let ask = shelf.prefs.confirm(.exit)
        guard !ask || cold || allows(.request) else { return }
        ticket = UUID()
        pads.revokePending()
        guard ask else {
            shelf.endSession(.exit)
            return
        }
        let visit = MenuSheet.Visit(shelf)
        let boundary = shelf.inputChangedAt
        exitRequest = ExitRequest(token:ticket, cold:cold) { [weak shelf] in
            guard let shelf else { return false }
            return !shelf.exitCommitted && shelf.choosingEdition == cold &&
                shelf.inputChangedAt == boundary && shelf.acceptsGamepadInput &&
                shelf.editorPath.isEmpty && visit.active(shelf, panel:cold ? nil : .works)
        }
    }

    private func resolveExit(_ request: ExitRequest, approved: Bool) {
        guard mounted, request.token == ticket, exitRequest?.token == ticket else { return }
        exitRequest = nil
        ticket = UUID()
        pads.revokePending()
        guard approved, request.current(), request.cold || allows(.confirmation) else { return }
        shelf.endSession(.exit)
    }

    private func handle(_ event: (visit: UInt64, button: ReadingPadButton),
                        layout: Tiles, proxy: ScrollViewProxy, valid: @MainActor () -> Bool) {
        guard event.visit == shelf.sheetVisit, valid(),
              let index = works.firstIndex(where: { $0.id == cursor }) else { return }
        var direction = event.button
        if layoutDirection == .rightToLeft && layout.columns > 1 {
            if direction == .left { direction = .right }
            else if direction == .right { direction = .left }
        }
        if exitFocused {
            if direction == .accept { requestExit(valid) }
            else if direction == .down || direction == .left || direction == .right {
                exitFocused = false
                proxy.scrollTo(works[index].id, anchor:.center)
            }
        } else if direction == .up && index < layout.columns {
            exitFocused = true
            proxy.scrollTo(Target.exit, anchor:.top)
        } else if direction == .accept {
            activate(works[index].id, ifCurrent: valid)
        } else if let next = layout.move(direction, from: index, count: works.count) {
            let id = works[next].id
            cursor = id
            proxy.scrollTo(id, anchor: .center)
        }
    }

    var body: some View {
        GeometryReader { container in
            let safe = container.safeAreaInsets
            let available = CGSize(width:max(1, container.size.width - safe.leading - safe.trailing),
                                   height:max(1, container.size.height - safe.top - safe.bottom))
            let layout = Tiles(available, body:bodySize, accessible:typeSize.isAccessibilitySize)
            let valid = gate()
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: layout.gap) {
                        ZStack(alignment:.trailing) {
                            if layout.showTitle {
                                HStack(spacing:12) {
                                    Rectangle().fill(LinearGradient(colors:[.clear,Antique.gilt],
                                                                   startPoint:.leading, endPoint:.trailing))
                                        .frame(maxWidth:76, maxHeight:1).accessibilityHidden(true)
                                    Text(language.ui("选择作品", "作品を選択"))
                                        .font(.system(size:layout.headingPoint, weight:.semibold, design:.serif))
                                        .foregroundColor(Antique.ivory)
                                        .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                                        .layoutPriority(1).accessibilityAddTraits(.isHeader)
                                    Rectangle().fill(LinearGradient(colors:[Antique.gilt,.clear],
                                                                   startPoint:.leading, endPoint:.trailing))
                                        .frame(maxWidth:76, maxHeight:1).accessibilityHidden(true)
                                }
                                .frame(maxWidth:.infinity)
                                .padding(.trailing,126)
                                .padding(.leading,available.width >= 540 ? 126 : 0)
                            }
                            ValueButton(title:language.ui("退出游戏","終了"), icon:"power") {
                                requestExit(valid)
                            }
                            .frame(width:min(118, max(44, available.width - 2 * layout.edge)))
                            .overlay {
                                if exitFocused {
                                    RoundedRectangle(cornerRadius:10).stroke(Antique.gilt, lineWidth:2)
                                        .allowsHitTesting(false).accessibilityHidden(true)
                                }
                            }
                            .accessibilityIdentifier("work-exit")
                            .id(Target.exit)
                        }
                        .frame(maxWidth:.infinity,alignment:.trailing)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(layout.width),
                                              spacing: layout.gap, alignment: .top),
                                              count: layout.columns), spacing: layout.gap) {
                            ForEach(works) { work in
                                card(work, layout: layout, valid: valid).id(work.id)
                            }
                        }
                    }
                    .padding(.horizontal, layout.edge)
                    .padding(.vertical, layout.vertical)
                    .frame(maxWidth: 1120)
                    .frame(maxWidth: .infinity, minHeight: available.height)
                }
                .padding(safe)
                .onAppear {
                    mounted = true
                    restore(proxy, reset: true)
                }
                .onDisappear { mounted = false; ticket = UUID(); exitRequest = nil }
                .onChange(of: shelf.inputChangedAt) { _ in
                    if let request = exitRequest { resolveExit(request, approved:false) }
                }
                .onChange(of: shelf.foreground) { active in
                    if !active, let request = exitRequest { resolveExit(request, approved:false) }
                }
                .onChange(of: selectedID) { _ in restore(proxy, reset: true) }
                .onChange(of: works.map(\.id)) { _ in
                    restore(proxy, reset: true)
                }
                .onChange(of: available) { _ in restore(proxy, reset: false) }
                .onChange(of: typeSize) { _ in restore(proxy, reset: false) }
                .onChange(of: layoutDirection) { _ in restore(proxy, reset: false) }
                .onReceive(pads.workInputs) { event in
                    handle(event, layout: layout, proxy: proxy, valid: valid)
                }
                .disabled(exitRequest != nil)
                .accessibilityHidden(exitRequest != nil)
                .overlay {
                    if let request = exitRequest {
                        GameConfirm(skin: shelf.classic ?? Self.neutralSkin, operation:.exit,
                                    title: language.ui("结束本次游戏？"),
                                    detail: request.cold
                                        ? language.ui("已有存档会保留。","セーブデータは保持されます。")
                                        : language.ui("保存进度后退出应用，已有存档会保留。"),
                                    accept: language.ui("结束")) {
                            resolveExit(request, approved:true)
                        } cancel: {
                            resolveExit(request, approved:false)
                        }
                        .id(request.token)
                    }
                }
            }
        }
        .background {
            NightSky().overlay(Steel.ink.opacity(0.38)).ignoresSafeArea()
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func card(_ item: BundledWorks.Item, layout: Tiles,
                      valid: @escaping @MainActor () -> Bool) -> some View {
        let focused = !exitFocused && cursor == item.id
        let current = selectedID == item.id
        let count = item.id.isEmpty ? language.ui("本机目录","端末のフォルダ") :
            language.ui("共 \(item.chapterCount) 章", "全\(item.chapterCount)章")
        let tag = shelf.choosingEdition ? language.ui("上次游玩", "前回プレイ") : language.ui("当前作品", "現在の作品")
        let cover = BookResume.coverURL(item.id, content:content)
        let flow = layout.horizontal
            ? AnyLayout(HStackLayout(alignment:.center, spacing:layout.breathing))
            : AnyLayout(VStackLayout(alignment:.center, spacing:layout.breathing))
        return Button {
            activate(item.id, ifCurrent: valid)
        } label: {
            flow {
                Group {
                    if let image = shelf.bookCovers[cover] {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else { Crest() }
                }
                .frame(width: layout.imageSide, height: layout.imageSide)
                .accessibilityHidden(true)
                VStack(alignment:layout.horizontal ? .leading : .center, spacing:4) {
                    Text(verbatim: item.title)
                        .font(.system(size:layout.titlePoint, weight:.semibold, design:.serif))
                        .foregroundColor(Steel.ivory)
                    if layout.showMeta {
                        Text(verbatim: current ? tag : count)
                            .font(.system(size:layout.metaPoint, weight:current ? .bold : .regular))
                            .foregroundColor(current ? Antique.gilt : Steel.silver)
                    }
                }
                .multilineTextAlignment(layout.horizontal ? .leading : .center)
                .lineLimit(nil).fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity, alignment:layout.horizontal ? .leading : .center)
            }
            .padding(layout.inner)
            .frame(maxWidth:.infinity, minHeight:48)
            .contentShape(Rectangle())
        }
        .buttonStyle(TileStyle(slot:works.firstIndex { $0.id == item.id }, focused:focused, recent:current))
        .hoverEffect(.highlight)
        .accessibilityIdentifier("bundled-book-" + item.id)
        .accessibilityLabel(Text(verbatim: item.title))
        .accessibilityValue(Text(verbatim: current ? tag + "，" + count : count))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityHint(Text(language.ui("打开这部作品", "この作品を開きます")))
    }

    private struct TileStyle: ButtonStyle {
        let slot: Int?
        let focused, recent: Bool

        // Match the four icon grounds. Never tint or clip their original pixels.
        private var ink: Color {
            switch slot {
            case .some(0): return Color(red:0.035, green:0.082, blue:0.165)
            case .some(1): return Color(red:0.094, green:0.059, blue:0.169)
            case .some(2): return Color(red:0.149, green:0.051, blue:0.133)
            case .some(3): return Color(red:0.067, green:0.102, blue:0.169)
            default: return Steel.panel
            }
        }

        private var satin: Color {
            switch slot {
            case .some(0): return Color(red:0.15, green:0.29, blue:0.45)
            case .some(1): return Color(red:0.31, green:0.20, blue:0.43)
            case .some(2): return Color(red:0.40, green:0.16, blue:0.27)
            case .some(3): return Color(red:0.13, green:0.31, blue:0.34)
            default: return Steel.raised
            }
        }

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius:7, style:.continuous)
            let trim = recent ? Antique.gilt : (focused ? Antique.highlight : Steel.silver.opacity(0.46))
            let top = configuration.isPressed ? Antique.bronze : satin
            return configuration.label
                .background(shape.fill(LinearGradient(colors:[top,ink,ink,satin.opacity(0.70)],
                                                       startPoint:.topLeading,endPoint:.bottomTrailing)))
                .overlay {
                    shape.strokeBorder(trim, lineWidth:recent ? 3 : (focused ? 2 : 1))
                        .allowsHitTesting(false)
                    if focused {
                        shape.inset(by:4).stroke(Antique.highlight,lineWidth:1)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}
