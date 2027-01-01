import SwiftUI
import UIKit

// MARK: - Chronicle navigation and layout

private enum StaffDestination: Equatable {
  case chronicle, list, page(Int)

  mutating func enter(_ menu: StaffMenuSpec?) {
    if self == .chronicle && menu != nil { self = .list }
  }

  mutating func select(_ index: Int, in menu: StaffMenuSpec) {
    if self == .list && menu.items.indices.contains(index) { self = .page(index) }
  }

  mutating func back() {
    switch self {
    case .page: self = .list
    case .list, .chronicle: self = .chronicle
    }
  }
}

private struct ChronicleMetrics {
  let header: CGFloat
  let gap: CGFloat
  let row: CGFloat
  let scroll: Bool

  init(height: CGFloat, hasMessages: Bool, hasTips: Bool = false, hasMaintenance: Bool = false) {
    let count: CGFloat = 5 + (hasMessages ? 1 : 0) + (hasTips ? 1 : 0) + (hasMaintenance ? 1 : 0)
    header = max(45, height * 0.105)
    let spare = (height - header - 5 - count * 44) / (count - 1)
    gap = max(1, min(height * 0.009, spare))
    let available = (height - header - 5 - gap * (count - 1)) / count
    row = max(44, min(90, height * 0.135, available))
    scroll = available < 44 - 0.001
  }
}

/// The two original states share a full 1280 x 720 surface. The interactive
/// rectangle is expressed in source pixels, including its last column and row.
private struct ChronicleTipsBoard {
  let sheet: CGSize
  let back: CGRect

  static func available(_ region: [Int]?, normal: Bool, active: Bool) -> Bool {
    guard normal, active, let region, region.count == 4 else { return false }
    // Match ControlAtlas.valid. Some sources end the region exactly on the canvas boundary.
    return region[0] >= 0 && region[0] < region[2] && region[2] <= 1280 &&
      region[1] >= 0 && region[1] < region[3] && region[3] <= 720
  }

  init?(in size: CGSize, region: [Int]) {
    guard Self.available(region, normal:true, active:true), size.width.isFinite, size.height.isFinite,
          size.width > 0, size.height > 0 else { return nil }
    let scale = min(size.width / 1280, size.height / 720)
    let board = CGSize(width:1280 * scale, height:720 * scale)
    func interval(_ a:Int, _ b:Int, within pixels:Int) -> (CGFloat,CGFloat) {
      let limit=CGFloat(pixels)*scale
      let end=min(pixels,b+1)
      let middle = CGFloat(a + end) * scale * 0.5
      let extent = min(limit, max(44, CGFloat(end - a) * scale))
      return (min(max(0, middle - extent / 2), limit - extent), extent)
    }
    let (x,w) = interval(region[0],region[2],within:1280)
    let (y,h) = interval(region[1],region[3],within:720)
    sheet = board
    back = CGRect(x:x, y:y, width:w, height:h)
  }
}

private enum RegistrationAction: Equatable {
  case unlock, earned, reset, confirmReset

  func label(_ language:SubtitleLanguage) -> String {
    self == .earned ? language.ui("按进度","収集分のみ") : language.ui("全部开放")
  }

  func prompt(includesRecall:Bool, language:SubtitleLanguage) -> (title:String, detail:String, accept:String) {
    let scope = includesRecall ? "图鉴和回想" : "图鉴"
    switch self {
    case .unlock:
      return (language.notice("开放全部\(scope)？"),
              language.ui("只改变显示范围。继续游玩仍会记录收集进度，可随时切回「按进度」。",
                          "表示だけを切り替えます。収集状況は引き続き記録され、「収集分のみ」に戻せます。"),label(language))
    case .earned:
      return (language.ui("按实际收集进度显示？","収集した分だけ表示しますか？"),
              language.ui("保留全部开放期间获得的内容。存档和阅读进度不变。","全開放中に収集した分も残ります。セーブデータと読書の進行状況は変わりません。"),label(language))
    case .reset:
      return (language.notice("重置\(scope)？"),language.notice("重置后需要重新收集本作的\(scope)。"),language.ui("继续"))
    case .confirmReset:
      return (language.notice("确定重置\(scope)？"),language.notice("将清除本作\(scope)的全部登记。存档和阅读进度会保留。"),language.ui("确定重置"))
    }
  }

  @MainActor func apply(to shelf:Shelf) {
    switch self {
    case .unlock: shelf.setGalleryUnlocked(true)
    case .earned: shelf.setGalleryUnlocked(false)
    case .confirmReset: shelf.resetGalleryRegistrations()
    case .reset: break
    }
  }
}

/// A second confirmation, or a new request for the same action, must
/// never accept a release or dismissal from an earlier prompt.
private struct RegistrationRequest {
  let id=UUID()
  let action:RegistrationAction
  let project:String?

  func confirm(_ pending:inout RegistrationRequest?) -> RegistrationAction? {
    guard pending?.id == id else { return nil }
    if action == .reset {
      pending=RegistrationRequest(action:.confirmReset,project:project)
      return nil
    }
    pending=nil
    return action
  }
}

/// Keep the original board intact. In a narrow window move Back out of the
/// plate before it would overlap a tile. Only scroll below the 44-pt limit.
private struct StaffBoard {
  let scale: CGFloat
  let detachedBack: Bool
  var width: CGFloat { 1280 * scale }
  var height: CGFloat { 720 * scale }
  var back: CGRect { Self.backRect(scale) }

  init(size: CGSize, menu: StaffMenuSpec) {
    let fit = min(size.width / 1280, size.height / 720)
    let target = Self.backRect(fit)
    detachedBack = fit < 44.0 / 240 || menu.items.contains {
      Self.tileRect($0, fit).intersects(target)
    }
    scale = detachedBack ? max(44.0 / 240, min(fit, (size.height - 44) / 720)) : fit
  }

  func tile(_ item: StaffMenuSpec.Item) -> CGRect { Self.tileRect(item, scale) }

  private static func tileRect(_ item: StaffMenuSpec.Item, _ factor: CGFloat) -> CGRect {
    CGRect(x: CGFloat(item.x) * factor, y: CGFloat(item.y) * factor,
           width: 256 * factor, height: 240 * factor)
  }

  private static func backRect(_ factor: CGFloat) -> CGRect {
    let width = max(76, 152 * factor), height = max(44, 56 * factor)
    return CGRect(x: min(1280 * factor - width, 1188 * factor - width / 2),
                  y: max(0, 44 * factor - height / 2), width: width, height: height)
  }
}

// MARK: - Chronicle views

@MainActor
struct Chronicle: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @Environment(\.chooseSaveLocation) private var chooseSaveLocation
  let management: Bool
  @State private var showFilm = false
  @State private var collecting = false
  @State private var edition=RoomEdition()
  @State private var standing = false
  @State private var showingTips = false
  @State private var registrationAction: RegistrationRequest?
  @State private var destination = StaffDestination.chronicle
  private var menu: StaffMenuSpec? { management ? nil : skin.staffMenu }
  private var hasTips: Bool {
    !management && ChronicleTipsBoard.available(skin.controls?.tipsReturn,
      normal:skin.contains("chronicleTips"), active:skin.contains("chronicleTipsActive"))
  }
  private var hasMaintenance: Bool {
    !management && shelf.hasGalleryMaintenance
  }
  private var metrics: ChronicleMetrics {
    ChronicleMetrics(height:layout.height, hasMessages:menu != nil, hasTips:hasTips, hasMaintenance:hasMaintenance)
  }
  private var space:CollectionSpace { CollectionSpace(layout.size) }
  private var barWidth:CGFloat {
    space.compact ? space.commandWidth:min(113,max(44,(layout.width-68)/3))
  }

  @ViewBuilder private var headerItems: some View {
    if management {
      GoldScript(text: uiLanguage.ui("资源管理"), size: 20).padding(7).background(StoneBackdrop(skin: skin))
        .fixedSize(horizontal:space.compact,vertical:false)
    }
    if !management && skin.introURL != nil {
      Button(uiLanguage.ui("片头回放")) { showFilm = true }
        .buttonStyle(FileButtonStyle(skin:skin)).frame(width:barWidth)
        .accessibilityIdentifier("replay-intro")
    }
    if !management && (!skin.cast.isEmpty || skin.portraitAtlas != nil) {
      Button(uiLanguage.ui("立绘鉴赏")) { standing = true }
        .buttonStyle(FileButtonStyle(skin:skin)).frame(width:barWidth)
        .accessibilityIdentifier("show-cast")
    }
    if !space.compact { Spacer(minLength: 0) }
    RoomArtButton(skin:skin,key:"extras",selection:$edition,compact:layout.width < 660)
  }

  private var header:some View {
    HStack(spacing:4) {
      if space.compact {
        ScrollView(.horizontal) {
          HStack(spacing:4) { headerItems }
        }.frame(height:44)
      } else { headerItems }
      Button(shelf.prefs.subtitles.ui("返回","戻る")) { shelf.closePanel() }
        .buttonStyle(FileButtonStyle(skin:skin))
        .frame(width:space.compact ? space.returnWidth:(management ? 93:min(93,barWidth)))
        .accessibilityIdentifier("panel-done")
    }
    .padding(.trailing,space.compact ? 4:7)
    .padding(.leading,management ? 0:min(layout.width*0.33,max(0,layout.width-460)))
    .frame(height:space.tight ? 44:metrics.header)
  }

  @ViewBuilder private var rows:some View {
    if management { manager.frame(maxWidth:.infinity) }
    else { entries.frame(maxWidth:.infinity) }
  }

  var body: some View {
    if management, collecting, !skin.pictureText.isEmpty {
      ArtCollection(skin: skin) { collecting = false }.id(ObjectIdentifier(skin))
    } else if showingTips, hasTips, let region=skin.controls?.tipsReturn {
      ChronicleTips(skin:skin,region:region) { showingTips = false }
        .modifier(LocalMenuKeys(panel:.chronicle,enabled:true) { _ in showingTips=false })
    } else if destination != .chronicle, let menu {
      StaffMessages(skin: skin, layout: layout, menu: menu, destination: $destination)
        .modifier(LocalMenuKeys(panel:.chronicle,enabled:true) { _ in destination.back() })
        .onAppear { shelf.setStaffMenuMusic(active: true) }
        .onDisappear { shelf.setStaffMenuMusic(active: false) }
    } else {
      chronicle
    }
  }

  private var chronicle: some View {
    let covered = showFilm || standing || registrationAction != nil || edition.opened
    return ZStack {
      OriginalBackground(skin: skin, key: "extras")
      Group {
        if space.scrollTogether {
          ScrollView { VStack(spacing:4) { header; rows } }
        } else if space.tight {
          VStack(spacing:0) {
            header
            ScrollView { rows }
          }
        } else {
          VStack(spacing:0) {
            header
            Spacer(minLength:1)
            if management {
              ScrollView(.vertical) { rows }.frame(maxHeight:min(316,layout.height-54))
            } else if metrics.scroll || (space.compact && hasMaintenance) {
              ScrollView(.vertical) { rows }
            } else { entries }
            Spacer(minLength:4)
          }
        }
      }
      .disabled(covered)
      .allowsHitTesting(!covered)
      .accessibilityElement(children:covered ? .ignore:.contain)
      .accessibilityHidden(covered)
      .accessibilityAction(.escape) {
        if registrationAction != nil { registrationAction = nil }
        else if !showFilm && !standing { shelf.closePanel() }
      }
      .modifier(LocalMenuKeys(panel:management ? .manage:.chronicle,
                              enabled:!edition.opened && !standing && !showFilm && registrationAction == nil) { _ in
        if !edition.opened, shelf.panel == (management ? .manage:.chronicle),
           !standing && !showFilm && registrationAction == nil { shelf.closePanel() }
      })
      if let action = registrationAction, hasMaintenance {
        RegistrationPrompt(skin:skin,request:action,includesRecall:shelf.hasRecallLedger,selection:$registrationAction) {
          $0.apply(to:shelf)
        }
      }
      if showFilm, let intro = skin.intro, let url = skin.introURL {
        FilmPlayer(film:intro,url:url) { showFilm = false }.readerFocusLayer()
      }
      if standing {
        if let atlas = skin.portraitAtlas {
          IndexedPortraitRoom(skin:skin,layout:layout,atlas:atlas) { standing = false }
        } else {
          PortraitRoom(skin:skin,layout:layout) { standing = false }
        }
      }
    }
    .roomArtwork(skin,$edition)
    .onChange(of:showFilm || standing || registrationAction != nil) { _ in edition.invalidate() }
  }

  private var entries: some View {
    VStack(spacing: metrics.gap) {
      entry(uiLanguage.ui("图鉴"), "Gallery", "extrasArt", "album") { shelf.show(.gallery) }
      entry(uiLanguage.ui("音乐鉴赏"), "Music", "extrasMusic", "music") { shelf.show(.music) }
      entry(skin.third ? uiLanguage.ui("原版回想") : uiLanguage.ui("章节回想"), "Memory", "extrasRead", "chapters-index") { shelf.show(.library) }
      if hasTips {
        entry(uiLanguage.ui("攻略提示"), "Tips", "extrasTips", "chronicle-tips") { showingTips = true }
      }
      if hasMaintenance {
        let controls=space.compact ? AnyLayout(VStackLayout(spacing:6)):AnyLayout(HStackLayout(spacing:6))
        controls {
          let action:RegistrationAction=shelf.galleryFullyOpen ? .earned:.unlock
          entry(action.label(uiLanguage), action == .earned ? "Collected":"Full Open", "extrasOpen", "chronicle-unlock-all") {
            registrationAction=RegistrationRequest(action:action,project:shelf.index?.story.projectID)
          }
          entry(uiLanguage.ui("重置登记"), "Reset", "extrasReset", "chronicle-reset") {
            registrationAction=RegistrationRequest(action:.reset,project:shelf.index?.story.projectID)
          }
        }
      }
      entry(uiLanguage.ui("制作人员"), "Staff", "extrasStage", "staff") { shelf.show(.credits) }
      if let menu {
        entry(uiLanguage.ui("制作组留言"), "Messages", menu.entry, "staff-messages") { destination.enter(menu) }
      }
      entry(uiLanguage.ui("资源管理"), "Library", "extrasMusic", "manage-works") { shelf.show(.manage) }
    }.frame(width:space.compact ? max(44,layout.width-8):layout.width*0.8)
  }

  private var manager: some View {
    let actions=space.compact ? AnyLayout(VStackLayout(spacing:4)):AnyLayout(HStackLayout(spacing:4))
    return VStack(spacing: 5) {
      Text(shelf.index?.story.title ?? "").font(Antique.type(22)).foregroundColor(Antique.ivory)
      if let index = shelf.index {
        Text(uiLanguage.ui("已收录 \(index.availableCount) 章　·　\(index.positions.count) 句", "収録済み \(index.availableCount) 章　·　\(index.positions.count) 行"))
          .font(.system(size: 16, design: .serif)).foregroundColor(.white)
        Text(uiLanguage.ui("日语原声 \(index.speechKeys.count) 条　·　中文录音 \(index.chineseRecordingCount) 条", "日本語の原音 \(index.speechKeys.count) 件　·　中国語音声 \(index.chineseRecordingCount) 件"))
          .font(.system(size: 15, design: .serif)).foregroundColor(.white)
          .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
        if index.designedJapaneseCount > 0 || index.recordedJapaneseNarrationCount > 0 {
          Text(uiLanguage.ui("日语独立声线 \(index.designedJapaneseCount) 条　·　日语旁白 \(index.recordedJapaneseNarrationCount) 条", "日本語の独自ボイス \(index.designedJapaneseCount) 件　·　日本語ナレーション \(index.recordedJapaneseNarrationCount) 件"))
            .font(.system(size: 15, design: .serif)).foregroundColor(.white)
            .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
        }
      }
      actions {
        Button(uiLanguage.ui("导入资源包")) {
          shelf.requestImport()
        }.accessibilityIdentifier("update-pack")
        Button(uiLanguage.ui("重新载入")) {
          Task { await shelf.reload() }
        }
        if shelf.offersWorks {
          Button(uiLanguage.ui("切换作品")) { shelf.show(.works) }
        }
      }.buttonStyle(FileButtonStyle(skin: skin)).disabled(shelf.isDemo)
      actions {
        Button(uiLanguage.ui("导出存档")) { shelf.transferSaves() }.accessibilityIdentifier("export-saves")
        Button(uiLanguage.ui("导入存档")) { shelf.requestSaveImport() }.accessibilityIdentifier("import-saves")
        Button(uiLanguage.ui("读取设置")) { shelf.readSettings() }.accessibilityIdentifier("read-settings")
      }.buttonStyle(FileButtonStyle(skin: skin)).disabled(shelf.isDemo)
      if let chooseSaveLocation, let book=shelf.index, !shelf.isDemo {
        let visit=shelf.sheetVisit
        Button(uiLanguage.ui("另存到…（仅存档与命名）","保存先を選択…（セーブと名前のみ）")) {
          guard !collecting, !edition.opened, !standing, !showFilm, registrationAction == nil else { return }
          chooseSaveLocation(book,visit)
        }
        .buttonStyle(FileButtonStyle(skin:skin,multiline:uiLanguage == .both))
        .disabled(!shelf.canReviewStorage)
        .accessibilityIdentifier("export-saves-location")
      }
      if !shelf.isDemo {
        ReaderResourceControls(skin: skin) {
          !collecting && !edition.opened && !standing && !showFilm && registrationAction == nil
        }
      }
      if !skin.pictureText.isEmpty {
        Button(shelf.prefs.subtitles.ui("原图与底图", "原画と背景")) {
          collecting = true
        }
        .buttonStyle(FileButtonStyle(skin: skin, multiline: shelf.prefs.subtitles == .both))
        .accessibilityIdentifier("art-collection")
      }
      Text(shelf.fileReport.map { uiLanguage.notice($0) } ?? uiLanguage.ui("在「文件」的「游戏数据」中编辑设置.json、备份存档。导入 .vnsave 只会新增存档。"))
        .accessibilityIdentifier("files-report")
        .font(.footnote).foregroundColor(Antique.ivory)
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      if !shelf.isDemo && shelf.bundledWorks == nil {
        Text(uiLanguage.noticeLines(shelf.modelImportHint))
          .accessibilityIdentifier("voice-model-import-hint")
          .font(.footnote).foregroundColor(Antique.ivory)
          .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
      }
    }
    .padding(space.cardInset).background(StoneBackdrop(skin: skin)).modifier(Beveled(metallic: true))
    .frame(width:space.cardWidth)
  }

  private func entry(
    _ label: String, _ latin: String, _ key: String, _ id: String,
    _ action: @escaping () -> Void
  ) -> some View {
    let h = metrics.row
    return Button(action: action) {
      VStack(spacing: 0) {
        GoldScript(text:label,size:space.compact ? 16:min(30,h*0.46),spacing:space.compact ? 1:6)
        GoldScript(text: latin, size: max(10, h * 0.22), spacing: 1.4, roman: true)
      }
      .frame(maxWidth: .infinity).frame(height: h)
      .background {
        if let left = skin.crop(key, 0, 0, 210, 94), let right = skin.crop(key, 835, 0, 189, 94) {
          GeometryReader { geo in
            HStack(spacing: 0) {
              Image(uiImage: left).resizable().frame(width: geo.size.width * 0.226)
              StoneBackdrop(skin: skin, opacity: 0.95).frame(width: geo.size.width * 0.548)
              Image(uiImage: right).resizable().frame(width: geo.size.width * 0.226)
            }
          }
        } else {
          StoneBackdrop(skin: skin)
        }
      }
      .contentShape(Rectangle())
    }.readerInteractiveStyle(.plain).accessibilityIdentifier(id).accessibilityLabel(label)
  }
}

@MainActor
private struct RegistrationPrompt: View {
  @Environment(\.interfaceLanguage) private var uiLanguage
  let skin: ClassicSkin
  @EnvironmentObject private var shelf:Shelf
  let request: RegistrationRequest
  let includesRecall: Bool
  @Binding var selection: RegistrationRequest?
  let apply: (RegistrationAction) -> Void

  var body: some View {
    let visit=MenuSheet.Visit(shelf), panel=shelf.panel
    let current:()->Bool = {
      selection?.id == request.id && request.project == shelf.index?.story.projectID &&
        !shelf.loading && visit.active(shelf,panel:panel)
    }
    let cancel:()->Void = {
      if current() { selection=nil }
    }
    let text=request.action.prompt(includesRecall:includesRecall,language:uiLanguage)
    return GameConfirm(skin:skin,title:text.title,detail:text.detail,accept:text.accept,
      confirm:{
        guard current(), let action=request.confirm(&selection) else { return }
        apply(action)
      }, cancel:cancel)
      .whileCurrent(current)
      .id(request.id)
      .accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape,cancel)
  }
}

@MainActor
private struct ChronicleTips: View {
  @EnvironmentObject private var shelf:Shelf
  let skin:ClassicSkin
  let region:[Int]
  let back:() -> Void

  var body:some View {
    IllustratedPage(skin:skin,key:"chronicleTips",identifier:"chronicle-tips",
                    label:shelf.prefs.subtitles.ui("攻略提示","攻略ヒント"),manual:true,controlCount:1) {
      EmptyView()
    } controls: { _,_ in
      Button(shelf.prefs.subtitles.ui("返回","戻る"),action:back)
        .readerShortcut(.cancel)
        .accessibilityIdentifier("chronicle-tips-back")
    }
    .accessibilityAction(.escape) { back() }
  }
}

@MainActor
private struct StaffMessages: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf:Shelf
  @EnvironmentObject private var pads:ReaderGamepads
  @State private var choice=ArtworkSelection()
  let skin: ClassicSkin
  let layout: StageLayout
  let menu: StaffMenuSpec
  @Binding var destination: StaffDestination
  @State private var ready = false

  var body: some View {
    ZStack {
      Color.black
      if case .page(let index) = destination, menu.items.indices.contains(index) {
        IllustratedPage(skin:skin,key:menu.items[index].page,identifier:"staff",
                        label:label(index),manual:true,controlCount:2) {
          EmptyView()
        } controls: { vertical,showingText in
          if showingText {
            Text(label(index)).font(Antique.type(16)).foregroundColor(Antique.ivory)
              .multilineTextAlignment(.center).frame(maxWidth:vertical ? 92:200)
          }
          back(key:menu.back,detail:true)
        }.id(index)
      } else if skin.pictureText[menu.background] != nil {
        illustratedList
      } else if ready {
        list(StaffBoard(size: layout.size, menu: menu))
      } else {
        ProgressView().tint(Antique.gilt).accessibilityLabel(uiLanguage.ui("正在读取制作组留言"))
        VStack {
          HStack {
            Spacer(minLength: 0)
            Button(language.ui("返回","戻る")) { leaveStaff() }
              .buttonStyle(FileButtonStyle(skin: skin)).frame(width: 108)
              .readerShortcut(.cancel)
              .accessibilityIdentifier("staff-loading-back")
          }.padding(.horizontal, 7)
          Spacer(minLength: 0)
        }
      }
    }
    .frame(width: layout.width, height: layout.height)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { leaveStaff() }
    .task {
      guard !ready,skin.pictureText[menu.background] == nil else { return }
      // Load only the small selector sheets here. Each actual message is
      // decoded off the UI thread when opened, then released on Back.
      let warmup = Task.detached(priority: .userInitiated) { [skin, menu] in
        for key in [menu.background, menu.exit, menu.back] + menu.items.map(\.button) {
          if Task.isCancelled { return }
          _ = skin.image(key)
        }
      }
      await withTaskCancellationHandler(operation: { await warmup.value }, onCancel: { warmup.cancel() })
      if !Task.isCancelled { ready = true }
    }
  }

  private var language:SubtitleLanguage { shelf.prefs.subtitles }
  private func leaveStaff() {
    guard shelf.panel == .chronicle,!pads.cancelTopPrompt() else { return }
    if destination == .list {
      if choice.hidden { choice.change { $0.hidden=false }; return }
      if choice.original { choice.change { $0.original=false }; return }
    }
    choice.change { $0.hidden=false }
    destination.back()
  }

  private var illustratedList:some View {
    let visit=MenuSheet.Visit(shelf), revision=choice.revision
    return IllustratedMenu(skin:skin,panel:.chronicle,key:menu.background,prefix:"staff-menu",
                    label:language.ui("制作组留言","スタッフの部屋"),counts:(menu.items.count,1),choice:$choice) { cell in
      ForEach(menu.items.indices,id:\.self) { index in
        Button(label(index)) {
          guard destination == .list, !choice.hidden, choice.revision==revision,
                visit.active(shelf,panel:.chronicle), menu.items.indices.contains(index) else { return }
          choice.change { $0.hidden=false }
          destination.select(index,in:menu)
        }
        .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
        .frame(width:cell.width,height:cell.height)
        .accessibilityIdentifier("staff-item-\(index)")
      }
    } trailing: { cell in
      Button(language.ui("返回","戻る")) {
        guard destination == .list, !choice.hidden, choice.revision==revision,
              visit.active(shelf,panel:.chronicle) else { return }
        leaveStaff()
      }
      .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
      .frame(width:cell.width,height:cell.height)
      .accessibilityIdentifier("staff-list-back")
    }
  }

  private func label(_ index: Int) -> String {
    let n=index+1
    return menu.items[index].kind == .hint ? language.ui("操作提示","操作説明") :
      language.ui("留言 \(n)","挨拶 \(n)")
  }

  private func bar(_ title: String, backKey: String, detail: Bool) -> some View {
    HStack(spacing: 4) {
      if layout.width >= 292 {
        GoldScript(text: title, size: layout.phone ? 16 : 20)
      }
      Spacer(minLength: 0)
      if detail && layout.width >= 480 {
        Text(uiLanguage.ui("双指或双击缩放")).font(.footnote).foregroundColor(Antique.ivory)
          .multilineTextAlignment(.center).lineLimit(uiLanguage == .both ? 2:1).minimumScaleFactor(0.72)
      }
      back(key: backKey, detail: detail)
        .frame(width: layout.phone ? 108 : 128, height: layout.phone ? 44 : 48)
    }.padding(.horizontal, 7).background(StoneBackdrop(skin: skin))
  }

  private func back(key: String, detail: Bool) -> some View {
    let entry=destination, revision=choice.revision, visit=MenuSheet.Visit(shelf)
    return Button(language.ui("返回","戻る")) {
      guard destination == entry, choice.revision==revision, visit.active(shelf,panel:.chronicle) else { return }
      leaveStaff()
    }
    .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
    .readerShortcut(.cancel)
    .accessibilityLabel(detail ? language.ui("返回留言列表","一覧へ戻る") :
                        language.ui(skin.returnToChronicle,"おまけへ戻る"))
    .accessibilityIdentifier(detail ? "staff-page-back" : "staff-list-back")
  }

  @ViewBuilder
  private func list(_ board: StaffBoard) -> some View {
    if board.detachedBack {
      VStack(spacing: 0) {
        bar(uiLanguage.ui("制作组留言"), backKey: menu.exit, detail: false)
        if board.height > layout.height - 44 + 0.001 || board.width > layout.width + 0.001 {
          ScrollView([.vertical, .horizontal]) { plate(board) }
        } else {
          plate(board).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    } else { plate(board) }
  }

  private func plate(_ board: StaffBoard) -> some View {
    ZStack(alignment: .topLeading) {
      OriginalBackground(skin: skin, key: menu.background)
      ForEach(menu.items.indices, id: \.self) { index in
        let item = menu.items[index]
        let rect = board.tile(item)
        Button(action: { destination.select(index, in: menu) }) { Text(label(index)) }
          .buttonStyle(StaffButtonStyle(skin: skin, key: item.button))
          .frame(width: rect.width, height: rect.height)
          .accessibilityLabel(label(index))
          .accessibilityIdentifier("staff-item-\(index)")
          .position(x: rect.midX, y: rect.midY)
      }
      if !board.detachedBack {
        back(key: menu.exit, detail: false)
          .frame(width: board.back.width, height: board.back.height)
          .position(x: board.back.midX, y: board.back.midY)
      }
    }.frame(width: board.width, height: board.height)
  }
}

@MainActor
private struct StaffButtonStyle: ReaderControlArt {
  let skin: ClassicSkin
  let key: String
  @State private var hover = false

  @ViewBuilder
  func paint(configuration: ButtonStyleConfiguration) -> some View {
    let cell = ControlFrame.column(columns: 3, enabled: true, selected: false,
                                   pressed: configuration.isPressed, hover: hover)
    if let image = skin.sprite(key, columns: 3, state: cell) {
      Image(uiImage: image).resizable().scaledToFit()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle()).onHover { hover = $0 }
    } else {
      FileButtonStyle(skin: skin).paint(configuration: configuration)
    }
  }
}

@MainActor
struct MusicRoom: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  @State private var library = false
  @State private var volumeOpen=false
  @State private var levelVisit:UInt64=0
  private func levelOwner() -> ()->Bool {
    let current=owner(), expanded=volumeOpen, revision=levelVisit
    return { current() && expanded==volumeOpen && revision==levelVisit }
  }

  private var musicLevelValue:Binding<Double> {
    let current=levelOwner(), level=shelf.bind(\.musicVolume)
    return Binding(get:{ level.wrappedValue },set:{ if current() { level.wrappedValue=$0 } })
  }

  private var collapseLevel:()->Void {
    let current=levelOwner()
    return { if current() { volumeOpen=false } }
  }

  @State private var choice=ArtworkSelection()
  let skin: ClassicSkin
  let layout: StageLayout
  // The music selector and the audio library share the same panel.
  // A callback also belongs to a particular visit within that panel.
  @State private var libraryVisit:UInt64=0
  private func owner(inLibrary:Bool=false) -> ()->Bool {
    let visit=MenuSheet.Visit(shelf), edition=choice, session=libraryVisit
    return {
      library==inLibrary && session==libraryVisit && !choice.hidden && edition==choice &&
        visit.active(shelf,panel:.music)
    }
  }

  private func musicAction(_ action:@escaping ()->Void) -> ()->Void {
    let current=owner()
    return { if current() { action() } }
  }

  private func openListening() {
    guard hasLibrary else { return }
    shelf.stopTrack()
    volumeOpen=false
    // Retire the picture and its tools before the library replaces the menu.
    choice.change { $0.hidden=false }
    libraryVisit &+= 1
    library=true
  }

  private func leaveListening() {
    guard library, shelf.panel == .music else { return }
    shelf.stopAudition()
    library=false
  }
  var body: some View {
    ZStack {
      if library {
        let current=owner(inLibrary:true)
        StoneBackdrop(skin:skin)
        ListeningRoom(skin:skin,layout:layout,back:leaveListening,current:current)
          .modifier(LocalMenuKeys(panel:.music,enabled:true) { button in
            if button == .back, current() { leaveListening() }
          })
      } else if skin.pictureText["tracks"] != nil {
        illustratedRoom
      } else {
      OriginalBackground(skin: skin, key: "tracks")
      VStack(spacing: 0) {
        musicBar
        if skin.tracks.isEmpty {
          Spacer()
          Text(uiLanguage.ui("尚未导入音乐。")).font(Antique.type(19)).padding(10)
            .background(StoneBackdrop(skin: skin))
          Spacer()
        } else if layout.phone {
          Spacer()
          ScrollView {
          LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 4) {
            ForEach(skin.tracks.indices, id: \.self) { number in
              track(number)
            }
          }.padding(.horizontal, 10)
          }.frame(maxHeight:CGFloat((skin.tracks.count+1)/2)*50)
          Spacer()
        } else {
          HStack(alignment: .top) {
            ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(skin.tracks.indices, id: \.self) { number in
                track(number)
              }
            }
            }.frame(width: layout.width * 0.4625)
            Spacer()
          }.padding(.leading, layout.width * 0.0422)
          Spacer(minLength: 0)
        }
      }
      .padding(.top, layout.phone ? 0 : layout.height * 0.094)
      }
    }
  }

  private var language:SubtitleLanguage { shelf.prefs.subtitles }
  private var hasLibrary:Bool { shelf.index?.story.theme?.listening?.isEmpty == false }
  private var illustratedRoom:some View {
    VStack(spacing:0) {
      trackMenu
      if volumeOpen && !choice.hidden { levelBar }
    }
    .onChange(of:choice.hidden) { if $0 { volumeOpen=false } }
    .onChange(of:choice.original) { _ in volumeOpen=false }
    .modifier(ReaderBackPrompt(enabled:volumeOpen && !choice.hidden,modalReturn:true,allowsBack:levelOwner()) {
      volumeOpen=false
    })
  }

  private var percentage:String { "\(Int((shelf.prefs.musicVolume*100).rounded()))%" }
  // The endpoint buttons need 44 pt each and the track needs at least 62.
  // Allocate a real band first, so the artwork and both rails reflow together.
  private var levelBar:some View {
    GeometryReader { size in
      let full=size.size.width>=300
      let row=HStack(spacing:4) {
        if full {
          Text(percentage).lineLimit(1).font(.system(size:14,weight:.medium,design:.monospaced))
            .foregroundColor(Antique.ivory).frame(width:46)
            .accessibilityIdentifier("music-level-reading")
        }
        SettingSlider(label:language.ui("背景音乐音量","音楽音量"),identifier:"music-volume",
                      value:musicLevelValue,endpoints:.volume,commit:shelf.finishAdjustment,skin:skin)
          .tint(Antique.gilt).frame(minWidth:154,maxWidth:.infinity)
        Button(language.ui("收起","閉じる"),action:collapseLevel)
          .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
          .frame(width:full ? 76:50,height:44)
          .accessibilityIdentifier("music-volume-done")
      }
      .padding(.horizontal,4)
      .frame(width:max(216,size.size.width),height:52)
      if size.size.width<216 {
        ScrollView(.horizontal,showsIndicators:true) { row }
      } else { row }
    }
    .frame(height:52)
    .background(StoneBackdrop(skin:skin))
    .accessibilityAction(.escape, collapseLevel)
  }

  private func backInRoom() {
    guard shelf.panel == .music,!library else { return }
    if volumeOpen { volumeOpen=false }
    else if choice.hidden { choice.change { $0.hidden=false } }
    else if choice.original { choice.change { $0.original=false } }
    else { shelf.closePanel() }
  }

  private var trackMenu:some View {
    IllustratedMenu(skin:skin,panel:.music,key:"tracks",prefix:"music",
                    label:language.ui("音乐鉴赏","音楽鑑賞"),
                    counts:(max(skin.tracks.count,1),hasLibrary ? 8:7),choice:$choice) { cell in
      if skin.tracks.isEmpty {
        Text(language.ui("暂无音乐","曲なし")).foregroundColor(Antique.ivory)
          .frame(width:cell.width,height:cell.height)
      }
      ForEach(skin.tracks.indices,id:\.self) { number in
        track(number,cell:cell)
      }
    } trailing: { cell in
      roomControl(language.ui("返回","戻る"),"panel-done",cell) { backInRoom() }
      if hasLibrary {
        roomControl(language.ui("原声库","音声一覧"),"sound-library",cell,openListening)
      }
      Group {
        roomControl(language.ui("上一首","前の曲"),"trackPrev",cell) { shelf.stepTrack(-1) }
        roomControl(language.ui("播放","再生"),"trackPlay",cell) { shelf.playSelectedTrack() }
        roomControl(language.ui("暂停","一時停止"),"trackPause",cell) { shelf.pauseTrack() }
          .disabled(shelf.musicIndex == nil)
        roomControl(language.ui("停止","停止"),"trackStop",cell) { shelf.stopTrack() }
          .disabled(!shelf.canStopTrack)
        roomControl(language.ui("下一首","次の曲"),"trackNext",cell) { shelf.stepTrack(1) }
      }.disabled(skin.tracks.isEmpty)
      roomControl(language.ui("音量","音量") + "\n" + percentage,"music-volume-value",cell,selected:volumeOpen) {
        levelVisit &+= 1
        volumeOpen.toggle()
      }
      .accessibilityValue(percentage)
      .accessibilityHint(Text(volumeOpen ? language.ui("收起音量条","音量バーを閉じる") :
                                     language.ui("音量调节","音量を調整")))
      .accessibilityAddTraits(volumeOpen ? .isSelected:[])
    }
  }

  private func roomControl(_ title:String,_ id:String,_ cell:CGSize,selected:Bool=false,
                           _ action:@escaping ()->Void)->some View {
    Button(title,action:musicAction(action))
    .buttonStyle(FileButtonStyle(skin:skin,selected:selected,multiline:true))
    .frame(width:cell.width,height:cell.height)
    .accessibilityIdentifier(id)
  }

  private var musicBar: some View {
    let plan=barPlan
    let controls=VStack(spacing: 0) {
      HStack(spacing: 4) {
        if !plan.volumeBelow { musicLevel }
        Group {
          transport(uiLanguage.ui("上一首"), "trackPrev") { shelf.stepTrack(-1) }
          transport(uiLanguage.ui("播放"), "trackPlay") { shelf.playSelectedTrack() }
          transport(uiLanguage.ui("暂停"), "trackPause") { shelf.pauseTrack() }
            .disabled(shelf.musicIndex == nil)
          transport(uiLanguage.ui("停止"), "trackStop") { shelf.stopTrack() }
            .disabled(!shelf.canStopTrack)
          transport(uiLanguage.ui("下一首"), "trackNext") { shelf.stepTrack(1) }
        }
        .disabled(skin.tracks.isEmpty)
        Spacer(minLength: 2)
        if hasLibrary && !plan.libraryBelow { libraryButton }
        Button(uiLanguage.ui("返回"),action:musicAction(backInRoom)).buttonStyle(FileButtonStyle(skin: skin))
          .frame(width:plan.back).accessibilityIdentifier("panel-done")
      }
      .frame(minHeight:layout.phone ? 45:layout.height * 0.098)
      if plan.volumeBelow {
        HStack(spacing:4) {
          musicLevel
          if plan.libraryBelow { libraryButton }
        }
      }
    }
    .padding(.horizontal,6)
    .frame(width:plan.width)
    .background(StoneBackdrop(skin:skin,opacity:0.93))
    return Group {
      if layout.width < plan.width {
        ScrollView(.horizontal) { controls }
          .frame(height:(layout.phone ? 45:layout.height*0.098)+44)
      } else { controls }
    }
  }

  private struct MusicBarPlan {
    let width:CGFloat
    let transport:CGFloat
    let back:CGFloat
    let library:CGFloat
    let libraryBelow:Bool
    let volumeBelow:Bool
    init(width:CGFloat,phone:Bool,hasLibrary:Bool) {
      self.width=max(320,width)
      let small=phone || width < 376
      back=small ? 62:118
      library=small ? 76:120
      // Insets 12, six 4 pt gaps and a 2 pt spacer stay on the first row.
      let fixed=12+6*4+2+back
      transport=max(44,min(small ? 49:70,floor((self.width-fixed)/5)))
      let used=fixed+5*transport
      libraryBelow=hasLibrary && used+4+library>self.width
      // The volume row contains 42 pt of text, a gap, two 44 pt
      // endpoints, a 62 pt track, and two 2 pt inner gaps.
      let combined=used+(hasLibrary ? 4+library:0)+4+200
      volumeBelow=libraryBelow || width < max(phone ? 648:875,combined)
    }
  }

  private var barPlan:MusicBarPlan {
    MusicBarPlan(width:layout.width,phone:layout.phone,hasLibrary:hasLibrary)
  }

  private var libraryButton:some View {
    Button(uiLanguage.ui("原声库"),action:musicAction(openListening))
      .buttonStyle(FileButtonStyle(skin:skin)).frame(width:barPlan.library)
      .accessibilityIdentifier("sound-library")
  }

  private var musicLevel: some View {
    HStack(spacing: 4) {
      Text("\(Int((shelf.prefs.musicVolume * 100).rounded()))%")
        .font(.system(size: 14, weight: .medium, design: .monospaced))
        .foregroundColor(Antique.ivory)
        .frame(width: 42)
        .accessibilityIdentifier("music-volume-value")
      SettingSlider(label: uiLanguage.ui("背景音乐音量"), identifier: "music-volume",
                    value: musicLevelValue, endpoints: .volume, commit:shelf.finishAdjustment, skin:skin)
        .tint(Antique.gilt)
    }
  }

  private func transport(_ name: String, _ key: String, _ action: @escaping () -> Void) -> some View
  {
    Button(action:musicAction(action)) {
      Group {
        if let tile = skin.sprite(key, columns: 4) {
          Image(uiImage: tile).resizable().scaledToFit()
        } else {
          Text(name).font(Antique.type(14))
        }
      }
      .frame(width:barPlan.transport,height:44)
      .contentShape(Rectangle())
    }.readerInteractiveStyle(.plain).accessibilityLabel(name).accessibilityIdentifier(key)
  }
  private func track(_ number: Int,cell:CGSize?=nil) -> some View {
    let selected = shelf.selectedTrack == number
    let status = shelf.musicIndex == number ? shelf.trackState : .stopped
    let id = "track\(number)"
    return Button(action:musicAction {
      guard skin.tracks.indices.contains(number) else { return }
      shelf.listen(number)
    }) {
      ZStack {
        if let cell {
          StoneBackdrop(skin:skin)
          GoldScript(text:uiLanguage.archiveLabel(skin.name(id,language.ui("曲目 \(number+1)","曲 \(number+1)"))),
                     size:min(18,cell.width/5.6))
            .padding(.horizontal,selected ? 15:3)
        } else if let image = skin.sprite(id, columns: 4, state: selected ? 3 : 0) {
          Image(uiImage: image).resizable()
        } else {
          StoneBackdrop(skin: skin)
          GoldScript(text: uiLanguage.archiveLabel(skin.name(id,skin.tracks[number])), size: 18)
        }
      }
      .frame(width:cell?.width,height:cell?.height ?? (layout.phone ? 39 : layout.height * 0.0888))
      .modifier(Beveled(metallic:selected,inset:selected))
      .overlay {
        if selected, cell != nil {
          Rectangle().strokeBorder(Antique.gilt,lineWidth:1.5)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .overlay(alignment: .trailing) {
        Group {
          switch status {
          case .stopped: EmptyView()
          case .preparing: Image(systemName: "hourglass")
          case .paused: Image(systemName: "pause.fill")
          case .muted: Image(systemName: "speaker.slash.fill")
          case .systemMuted: Image(systemName: "speaker.slash.fill")
          case .playing: Image(systemName: "speaker.wave.2.fill")
          }
        }.foregroundColor(.white).shadow(radius: 2).padding(6).allowsHitTesting(false)
      }
      .frame(height:cell?.height ?? (layout.phone ? 46 : max(44,layout.height * 0.1)))
      .contentShape(Rectangle())
    }.readerInteractiveStyle(.plain)
      .accessibilityIdentifier(id).accessibilityLabel(uiLanguage.archiveLabel(skin.name(id,language.ui("曲目 \(number+1)","曲 \(number+1)"))))
      .accessibilityAddTraits(selected ? .isSelected : [])
      .accessibilityValue(selected ? uiLanguage.ui(status.rawValue) : "")
  }
}

@MainActor
private struct ListeningRoom: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let back: () -> Void
  @State private var category: ListeningClip.Kind?
  @State private var categoryVisit:UInt64=0
  let current:()->Bool
  private func libraryAction(_ action:@escaping ()->Void) -> ()->Void {
    let visit=categoryVisit
    return { if visit==categoryVisit && current() { action() } }
  }
  var body: some View {
    let index = shelf.index
    let rows = index?.listeningRows ?? [:]
    let categories = ListeningClip.Kind.allCases.filter { rows[$0] != nil }
    let chosen = category.flatMap { rows[$0] == nil ? nil : $0 } ?? categories.first
    let records = chosen.flatMap { rows[$0] } ?? []
    return VStack(spacing:6) {
      HStack(spacing:3) {
        ForEach(categories,id: \.self) { group in
          Button(uiLanguage.ui(group.label),action:libraryAction {
            shelf.stopAudition()
            categoryVisit &+= 1
            category = group
          })
          .buttonStyle(FileButtonStyle(skin:skin,selected:chosen == group))
          .accessibilityIdentifier("sound-section-" + group.rawValue)
          .accessibilityAddTraits(chosen == group ? .isSelected : [])
        }
        Button(uiLanguage.ui("返回"),action:libraryAction(back)).buttonStyle(FileButtonStyle(skin:skin))
          .accessibilityIdentifier("sound-back")
      }.frame(height:48)
      HStack {
        Text(uiLanguage.ui("\(chosen?.label ?? "原声库")  ·  \(records.count) 段", "\(SubtitleLanguage.ja.ui(chosen?.label ?? "原声库"))  ·  \(records.count) 件"))
          .font(Antique.type(17)).foregroundColor(Antique.gilt)
          .accessibilityIdentifier("sound-count").accessibilityValue(Text(shelf.historyValue))
        Spacer()
        Button(uiLanguage.ui("停止试听"),action:libraryAction { shelf.stopAudition() })
          .buttonStyle(SlateButtonStyle(height:44,pointSize:16)).frame(width:108)
          .disabled(!shelf.canStopLibraryAudition).accessibilityIdentifier("sound-stop")
      }.padding(.horizontal,12)
      libraryGrid(index?.story.theme?.listening ?? [], rows:records, chosen:chosen)
    }.foregroundColor(.white).background(StoneBackdrop(skin:skin))
  }

  // Keep one scroll view across categories. Each index remains the public
  // identifier, while the catalog's unique clip key owns the actual button.
  private func libraryGrid(_ library:[ListeningClip],rows:[Int],chosen:ListeningClip.Kind?) -> some View {
    let minimum: CGFloat = min(layout.phone ? 246 : 310, max(1,layout.width - 16))
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:minimum),spacing:7)],spacing:6) {
          ForEach(rows.indices,id: \.self) { i in
            let clip = library[rows[i]]
            let active = shelf.soundingID == "!" + clip.key
            let title = (clip.sampleChannel ?? 0) > 0 ? shelf.voiceLabel(clip.title) : uiLanguage.ui(clip.title)
            let duration = String(format:"%.1f 秒",Double(clip.ms)/1000)
            Button(action:libraryAction { shelf.audition(clip) }) {
              HStack(spacing:10) {
                Image(systemName:active ? "speaker.wave.2.fill" : "play.fill")
                  .foregroundColor(Antique.gilt).frame(width:20)
                Text(title)
                  .foregroundColor(active ? Antique.gilt : .white)
                  .lineLimit(2).minimumScaleFactor(0.78)
                  .multilineTextAlignment(.leading).font(Antique.type(16))
                Spacer(minLength:2)
                Text(duration).font(.caption.monospacedDigit())
              }
              .padding(.horizontal,10).frame(maxWidth:.infinity,minHeight:56)
              .background(active ? Antique.bronze.opacity(0.66) : Antique.night.opacity(0.78))
              .modifier(Beveled(metallic:active)).contentShape(Rectangle())
            }
            .readerInteractiveStyle(.plain).accessibilityIdentifier("sound-item-\(i)")
            .accessibilityLabel(Text(title)).accessibilityValue(Text(duration))
            .accessibilityAddTraits(active ? .isSelected : [])
            .id(clip.id)
          }
        }.padding(.horizontal,8).id("sound-grid-top")
      }
      .onChange(of:chosen) { _ in proxy.scrollTo("sound-grid-top",anchor:.top) }
    }
  }
}

/// The 5-by-4 menu uses fixed positions. Some originals leave a hole
/// between two cards, so an array offset is not a display coordinate.
@MainActor
private struct CollectedGalleryGrid: View {
  @Environment(\.interfaceLanguage) private var uiLanguage
  let skin: ClassicSkin
  let page: GalleryPage
  let open: (Int)->Void

  private func thumbnail(_ position: Int, _ cell: GalleryPage.Cell?) -> some View {
    ZStack {
      Color.clear
      if let cell, let first=cell.first {
        GalleryImage(specification:page.frames[first], thumbnail:true,
                     preview:cell.thumbnail.flatMap { skin.pictureIndex[$0] })
      } else if page.registerDriven, cell != nil {
        StoneBackdrop(skin:skin)
        Image(systemName:"lock.fill").font(.headline).foregroundColor(Antique.gilt)
      } else if let image=skin.image("galleryClosed_\(position)") {
        Image(uiImage:image).resizable().scaledToFit()
      }
    }.aspectRatio(199.0/112,contentMode:.fit)
  }

  private func counter(_ position: Int, _ cell: GalleryPage.Cell?) -> some View {
    Color.clear.aspectRatio(199.0/28,contentMode:.fit).overlay {
      if let cell {
        ZStack {
          if let plate=skin.image("galleryCounter_\(position)") {
            Image(uiImage:plate).resizable()
          } else if page.registerDriven {
            Antique.deep.opacity(0.88)
          }
          Text("\(cell.collected) / \(cell.pages.count)")
            .font(Antique.type(17).monospacedDigit())
            .foregroundColor(Antique.ivory).shadow(color:.black,radius:1,y:1)
            .lineLimit(1).minimumScaleFactor(0.6)
        }
      }
    }
  }

  var body: some View {
    LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:44),spacing:5),count:5),spacing:6) {
      ForEach(0..<20, id: \.self) { position in
        let cell=page.cells.first { $0.position == position }
        let first=cell?.first
        Button { if let first { open(first) } } label: {
          VStack(spacing:2) {
            thumbnail(position,cell)
            counter(position,cell)
          }.frame(minHeight:44).contentShape(Rectangle())
          .overlay {
            if page.registerDriven, cell != nil {
              Rectangle().strokeBorder(Antique.gilt.opacity(first == nil ? 0.34 : 0.72),lineWidth:1)
                .allowsHitTesting(false)
            }
          }
        }
        .readerInteractiveStyle(.plain)
        .disabled(first == nil)
        .accessibilityHidden(cell == nil)
        .accessibilityLabel(uiLanguage.ui("第 \(position+1) 组", "グループ \(position+1)"))
        .accessibilityValue(Text(cell.map { "\($0.collected) / \($0.pages.count)" } ?? ""))
        .accessibilityIdentifier(first.map { "gallery-item-\($0)" } ?? "gallery-locked-\(position)")
      }
    }.frame(maxWidth:1020)
  }
}

/// The original panel has four image apertures and a printed slash. Keep
/// those proportions while making every active touch target at least 44 pt.
/// Measure inside MediaStage's actual rail. A horizontal 48-point rail
/// cannot hold the desktop strip and still expose its complete tap targets.
@MainActor
private struct GalleryStripReader<Buttons:View>:View {
  @Environment(\.mediaRailSpace) private var space
  @ViewBuilder let buttons:(CGSize)->Buttons
  var body:some View { buttons(space) }
}

private struct GalleryNavLayout {
  enum Move: String, CaseIterable {
    case previousGroup = "prev-set", previous = "prev", next = "next", nextGroup = "next-set"

    var step: Int { self == .previous || self == .previousGroup ? -1 : 1 }
    var grouped: Bool { self == .previousGroup || self == .nextGroup }
    var slot: String {
      switch self {
      case .previousGroup: return "galleryNavPrevGroup"
      case .previous: return "galleryNavPrev"
      case .next: return "galleryNavNext"
      case .nextGroup: return "galleryNavNextGroup"
      }
    }
    var start: Int {
      switch self {
      case .previousGroup: return 5
      case .previous: return 123
      case .next: return 323
      case .nextGroup: return 389
      }
    }
    var width: Int { grouped ? 112 : 60 }
    func title(_ language: SubtitleLanguage) -> String {
      let pair: (String,String)
      switch self {
      case .previousGroup: pair = ("上一组","前の組")
      case .previous: pair = ("上一幅","前の絵")
      case .next: pair = ("下一幅","次の絵")
      case .nextGroup: pair = ("下一组","次の組")
      }
      return GalleryNavLayout.label(pair.0,pair.1,in:language)
    }
  }
  let scale: CGFloat
  var size: CGSize { CGSize(width:506*scale,height:66*scale) }
  var entry: CGRect { CGRect(x:192*scale,y:5*scale,width:122*scale,height:56*scale) }

  init?(width: CGFloat, phone: Bool, height:CGFloat = .greatestFiniteMagnitude,
        dimensions: (String) -> CGSize?) {
    guard width.isFinite, height.isFinite else { return nil }
    let ratio = min(phone ? 0.87 : 1, (width - 12)/506, height/66)
    guard ratio*56 >= 44,
          dimensions("galleryNavPlate") == CGSize(width:1518,height:66),
          Move.allCases.allSatisfy({ move in
            dimensions(move.slot) == CGSize(width:CGFloat(move.width*3),height:56)
          }) else { return nil }
    scale = ratio
  }

  func frame(_ move: Move) -> CGRect {
    CGRect(x:CGFloat(move.start)*scale,y:5*scale,width:CGFloat(move.width)*scale,height:56*scale)
  }

  static func numberLabel(_ current: String, _ total: String, detail: Bool) -> String {
    current + (detail ? "/" : " / ") + total
  }

  static func label(_ zh: String, _ ja: String, in language: SubtitleLanguage) -> String {
    switch language {
    case .zh: return zh
    case .ja: return ja
    case .both: return zh + "\n" + ja
    }
  }
}

@MainActor
private struct GalleryNavStyle: ReaderControlArt {
  let skin: ClassicSkin
  let move: GalleryNavLayout.Move
  let box: CGRect
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled

  func paint(configuration: ButtonStyleConfiguration) -> some View {
    let state = ControlFrame.column(columns:3,enabled:enabled,selected:false,
                                    pressed:configuration.isPressed,hover:hovering)
    return configuration.label
      .lineLimit(2).minimumScaleFactor(0.70).multilineTextAlignment(.center)
      .font(Antique.type(move.grouped ? 17 : 14))
      .foregroundColor(state == 1 ? .black : (state == 2 ? Antique.gilt : .white))
      .padding(.horizontal,2)
      .frame(width:box.width,height:box.height)
      .background {
        // Full-height colour from the text-free part of the selected state.
        // Native captions describe actions, independent of desktop filenames.
        if let tint = skin.crop(move.slot,move.width*state+2,0,2,56) {
          Image(uiImage:tint).resizable().accessibilityHidden(true)
        }
      }
      .overlay {
        if state == 2 { Rectangle().strokeBorder(Antique.gilt,lineWidth:1).allowsHitTesting(false) }
      }
      .opacity(enabled ? 1 : 0.50).contentShape(Rectangle())
      .onHover { hovering = $0 }
  }
}

/// Fit the complete localized controls to the actual safe width. A tab and
/// its active frame always move together, including when the count changes.
private struct GalleryFilterRows: Layout {
  static let height:CGFloat=44
  static let gap:CGFloat=4

  static func frames(_ ideal:[CGFloat], width:CGFloat) -> [CGRect] {
    guard !ideal.isEmpty else { return [] }
    let limit=max(44,width)
    let widths=ideal.map { min(limit,max(44,$0)) }
    var rows:[[CGRect]]=[[]]
    var x:CGFloat=0
    for w in widths {
      if x>0 && x+w>limit {
        rows.append([])
        x=0
      }
      let row=rows.count-1
      rows[row].append(CGRect(x:x,y:CGFloat(row)*(height+gap),width:w,height:height))
      x+=w+gap
    }
    // Avoid a single trailing button on the second line where room permits.
    if rows.count==2 {
      while rows[0].count>rows[1].count+1, let last=rows[0].last,
            let end=rows[1].last, end.maxX+gap+last.width<=limit {
        rows[0].removeLast()
        rows[1]=[CGRect(x:0,y:height+gap,width:last.width,height:height)] +
          rows[1].map { $0.offsetBy(dx:last.width+gap,dy:0) }
      }
    }
    return rows.flatMap { $0 }
  }

  private func plan(_ subviews:Subviews, width:CGFloat?) -> (CGSize,[CGRect]) {
    let widths=subviews.map { control -> CGFloat in
      let ideal=control.sizeThatFits(.unspecified).width
      return ideal.isFinite ? max(44,ceil(ideal)) : 128
    }
    let natural=widths.reduce(0,+)+CGFloat(max(0,widths.count-1))*Self.gap
    let available=max(44,width.flatMap { $0.isFinite ? $0:nil } ?? natural)
    let boxes=Self.frames(widths,width:available)
    return (CGSize(width:available,height:boxes.last?.maxY ?? Self.height),boxes)
  }

  func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize {
    plan(subviews,width:proposal.width).0
  }

  func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
    let boxes=plan(subviews,width:bounds.width).1
    for (control,box) in zip(subviews,boxes) {
      control.place(at:CGPoint(x:bounds.minX+box.midX,y:bounds.minY+box.midY),
                    anchor:.center,proposal:ProposedViewSize(box.size))
    }
  }
}

/// A number is local to the group that was visible when editing began.
/// A reloaded filter cannot reinterpret the draft in another gallery.
private struct GalleryNumberTarget: ReaderTextTarget, Identifiable {
  let id = UUID()
  let page: Int?
  let count: Int
  let group: GalleryPage?
  let revision: String
  let language: SubtitleLanguage
  let limit = 20
  let isJump = true
  let cancelID = "gallery-jump-cancel"

  private func label(_ zh: String, _ ja: String) -> String {
    GalleryNavLayout.label(zh, ja, in:language)
  }
  var fields: (label: String, id: String, action: String, button: String) {
    (label("编号","番号").replacingOccurrences(of:"\n",with:" / "),"gallery-jump-field",
     label("前往","移動"),"gallery-jump-go")
  }
  var title: String { label("前往原画","原画に移動") }
  var cancelLabel: String { label("取消","キャンセル") }
  var message: String { label("可输入 1 至 \(count) 之间的编号。","1〜\(count)の番号を入力してください。") }

  func destination(_ text: String) -> Int? {
    // The legacy unregistered group API clamps out-of-range values. Typed
    // navigation must reject them instead of jumping to the first/last page.
    guard count > 0, let relative=StageLayout.displayIndex(text,last:count-1) else { return nil }
    guard let group else { return relative }
    guard let page else { return group.available.contains(relative) ? relative : nil }
    return group.jump(String(relative+1),from:page)
  }
  func accepts(_ input: String) -> Bool { destination(input) != nil }
}

@MainActor
struct GalleryRoom: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var mode = 0
  @State private var index: Int?
  @State private var pages: [FrameSpec] = []
  @State private var sequences: [FrameSpec:[FrameSpec]] = [:]
  @State private var edition=RoomEdition()
  @State private var detail = 0
  @State private var shortcuts: [Int] = []
  @State private var grouped = false
  @State private var collection: GalleryPage?
  @State private var sourceGroup: String?
  // Bind every tab to its last completed list, including character art.
  // A new filter may be drawn before its replacement task begins.
  @State private var archiveListOwner:String?
  @State private var galleryLoadVisit:UInt64=0
  @State private var pictureSlot: String?
  @State private var showMaster = false
  @State private var inspection:ManualViewer.Canvas.Bookmark?
  @State private var openedOnMaster=false
  @State private var viewerRevision:UInt64=0
  private struct MasterRequest:Equatable {
    let owner:ObjectIdentifier
    let path:String
    let page:Int
    let attempt:UInt64
    let artworkVisit:UInt64
  }
  @State private var masterAttempt:UInt64=0
  @State private var masterHeader:(request:MasterRequest,size:CanvasSpec?)?
  @State private var delivered:GalleryImage.Load?
  @State private var registrationAction: RegistrationRequest?
  @State private var registrationRevision = 0
  private var registered: Bool { skin.controls?.pictureRegister != nil }
  private var showingIndex: Bool { mode == 2 && grouped && (section?.progress != nil || !shortcuts.isEmpty) }

  private func thumbnail(_ frame: FrameSpec) -> String? {
    guard let bg = frame.bg else { return nil }
    if showingIndex { return skin.pictureIndex[bg] }
    if mode == 3 { return frame.layers.isEmpty ? skin.sourceLayerIndex[bg] : nil }
    return mode == 0 ? skin.backdropIndex[bg] : nil
  }
  private func card(_ frame: FrameSpec) -> ArchiveCard? {
    guard mode == 3, sourceGroup != nil, let path = frame.bg else { return nil }
    if !frame.layers.isEmpty { return skin.archiveCompositions[frame] }
    return skin.archiveCards[path]
  }
  /// Backgrounds and loose source layers are files, not scenes. Some are
  /// smaller than the game canvas, or have an entirely different aspect.
  /// Keep assembled frames and registered cards on their authored grids.
  private func standalonePath(_ frame:FrameSpec) -> String? {
    guard mode == 0 || (mode == 3 && sourceGroup == nil),
          let path=frame.bg, frame == FrameSpec(background:path) else { return nil }
    return path
  }
  // Only explicitly registered, single, unmodified archive cards can have
  // a clean alternative. Colour masters keep their own existing route.
  private func archiveKey(_ page:Int) -> String? {
    guard mode == 3, skin.third, pages.indices.contains(page),
          let path=pages[page].bg, skin.sourceLayerOriginals[path] == nil else { return nil }
    return skin.archivePictureKey(for:pages[page],group:sourceGroup)
  }
  private func verifiedAlternative(_ size:CanvasSpec?,page:Int,key:String?) -> CanvasSpec? {
    guard let key else { return size }
    guard let size, size.valid, archiveKey(page)==key, let info=skin.pictureText[key],
          size.width >= info.width, size.height >= info.height,
          PlateAlignment.matches(size.size,CGSize(width:CGFloat(info.width),height:CGFloat(info.height)))
    else { return nil }
    return size
  }
  private func master(_ page: Int) -> String? {
    guard mode == 3,pages.indices.contains(page),pages[page].layers.isEmpty,
          let path=pages[page].bg else { return nil }
    if let key=archiveKey(page) { return skin.archiveCleanPath(key) }
    return skin.sourceLayerOriginals[path]
  }
  private func toggleMaster(_ page:Int,from previous:Bool,attempt:UInt64) {
    guard controls,!loading,index==page,choosing==nil,registrationAction==nil,
          showMaster==previous,masterAttempt==attempt,master(page) != nil else { return }
    delivered=nil
    masterHeader=nil
    masterAttempt &+= 1
    if archiveKey(page) != nil { photoSurface.retire() }
    showMaster.toggle()
    if !showMaster { openedOnMaster=false }
    viewerRevision &+= 1
  }
  private func endInspection() {
    inspection=nil
    openedOnMaster=false
    viewerRevision &+= 1
  }
  private func toggleInspection(_ page:Int,revision:UInt64) {
    guard revision==viewerRevision,controls,!loading,index==page,
          choosing==nil,registrationAction==nil else { return }
    if inspection != nil { endInspection(); return }
    guard delivered != nil,collection?.available.contains(page) != false else { return }
    inspection=ManualViewer.Canvas.Bookmark()
    openedOnMaster=showMaster
    viewerRevision &+= 1
  }
  private func toggleViewerTools(_ page:Int,revision:UInt64) {
    guard revision==viewerRevision,index==page,choosing==nil,registrationAction==nil else { return }
    viewerRevision &+= 1
    shelf.changePictureTools { controls.toggle() }
  }
  @State private var loading = true
  @State private var choosing: GalleryNumberTarget?
  @State private var photoSurface=PhotoSurface()
  @State private var controls = true
  private var hasPictures: Bool { !skin.catalogue.isEmpty }
  private var displayOptions:[ScriptSetting] { shelf.index?.story.catalogueSwitches ?? [] }
  private var sections: [ControlAtlas.PictureGroup] { skin.controls?.pictures ?? [] }
  private var section: ControlAtlas.PictureGroup? {
    guard mode == 2 else { return nil }
    if let pictureSlot, let item=sections.first(where: { $0.slot == pictureSlot }) { return item }
    return registered ? sections.first : nil
  }
  private var hasLayers:Bool { shelf.index?.story.theme?.sourceLayers?.isEmpty == false || !skin.archiveGroups.isEmpty }
  private var refresh:String {
    let flags=shelf.prefs.initialFlags(displayOptions)
    let album = mode == 3 ? (sourceGroup ?? "") : (section?.slot ?? "")
    return "\(mode)/\(album)/\(grouped && section?.progress != nil)/\(registrationRevision)/" + flags.keys.sorted().map { "\($0)-\(flags[$0] ?? 0)" }.joined(separator:",")
  }
  private var artworkOptions:some View {
    GallerySwitches(skin:skin,options:displayOptions,slotFlags:shelf.controlFlags,compact:layout.width<900)
  }
  @State private var filterHeight:CGFloat=GalleryFilterRows.height
  private var galleryFilters: some View {
    // On short screens scroll complete rows inside the toolbar. The back
    // action remains outside it, even with all optional maintenance controls.
    let row=GalleryFilterRows.height
    let cap=layout.height>=224 ? 2*row+GalleryFilterRows.gap : row
    return ScrollView(.vertical,showsIndicators:true) {
      GalleryFilterRows {
        if hasPictures {
          Button(uiLanguage.ui("人物原画","キャラ原画")) { mode = 2 }.buttonStyle(FileButtonStyle(skin:skin,selected:mode == 2))
            .accessibilityIdentifier("catalogue-tab")
        }
        if !registered || !skin.backdrops.isEmpty {
          Button(uiLanguage.ui("场景背景")) { mode = 0 }.buttonStyle(FileButtonStyle(skin: skin, selected: mode == 0))
            .accessibilityIdentifier("gallery-background-tab")
        }
        Button(uiLanguage.ui("已读画面")) { mode = 1 }.buttonStyle(FileButtonStyle(skin: skin, selected: mode == 1))
          .accessibilityIdentifier("gallery-read-tab")
        Button(action:gridNumberAction()) {
          Text(archiveListOwner == refresh && !loading ? (collection.map { "\($0.available.count)/\($0.frames.count)" } ?? uiLanguage.ui("\(pages.count) 幅", "\(pages.count) 枚")) : "…")
            .font(Antique.type(uiLanguage == .both ? 14:16))
            .multilineTextAlignment(.center).lineLimit(uiLanguage == .both ? 2:1).minimumScaleFactor(0.75)
            .frame(minWidth:44,minHeight:44)
            .foregroundColor(.white).padding(.horizontal,9).frame(height:44)
            .contentShape(Rectangle())
        }
        .disabled(pages.isEmpty || collection?.available.isEmpty == true || loading || archiveListOwner != refresh)
        .accessibilityIdentifier("gallery-count")
        .background(StoneBackdrop(skin:skin))
        if mode == 2 && !registered && !skin.pictureIndex.isEmpty {
          Button {
            grouped.toggle()
          } label: {
            Image(systemName:showingIndex ? "rectangle.grid.3x2.fill":"square.stack.3d.up")
              .font(.system(size:17, weight:.medium))
              .foregroundColor(Antique.ivory)
              .frame(width:44,height:44).background(StoneBackdrop(skin:skin))
          }.accessibilityLabel(showingIndex ? uiLanguage.ui("展开所有原画") : uiLanguage.ui("原版缩略目录"))
            .accessibilityIdentifier("gallery-groups")
        }
        if mode == 2 && !displayOptions.isEmpty { artworkOptions }
        if mode == 2, !registered, skin.pictureText["galleryPending"] != nil, skin.contains("galleryPending") {
          let visit=edition.revision
          let origin=viewerVisit
          Button(navText("未收录提示","未回収表示")) {
            guard shelf.panel == .gallery, shelf.foreground, shelf.alert==nil, !shelf.exitCommitted,
                  !shelf.resumePrompt, viewerVisit==origin, mode==2, index==nil, choosing==nil,
                  registrationAction==nil, !loading else { return }
            edition.open("galleryPending",at:visit)
          }
          .disabled(loading)
          .buttonStyle(FileButtonStyle(skin:skin))
          .accessibilityIdentifier("room-art-open-galleryPending")
        }
        if mode == 2 && shelf.hasGalleryMaintenance {
          let action:RegistrationAction=shelf.galleryFullyOpen ? .earned:.unlock
          Button(action.label(uiLanguage)) {
            registrationAction=RegistrationRequest(action:action,project:shelf.index?.story.projectID)
          }
            .buttonStyle(FileButtonStyle(skin:skin)).accessibilityIdentifier("gallery-unlock-all")
          Button(shelf.hasRecallLedger ? uiLanguage.ui("重置登记") : uiLanguage.ui("重置图鉴")) {
            registrationAction=RegistrationRequest(action:.reset,project:shelf.index?.story.projectID)
          }
            .buttonStyle(FileButtonStyle(skin:skin,portraitPoint:uiLanguage == .zh ? 16:14))
            .accessibilityIdentifier("gallery-reset")
            .accessibilityLabel(shelf.hasRecallLedger ? uiLanguage.ui("重置图鉴和回想") : uiLanguage.ui("重置图鉴"))
        }
        if hasLayers {
          Button(uiLanguage.ui("原始图层")) {
            if mode != 3 && shelf.index?.story.theme?.sourceLayers?.isEmpty != false {
              sourceGroup = skin.archiveGroups.first
            }
            mode = 3
          }
            .buttonStyle(FileButtonStyle(skin:skin,selected:mode == 3))
            .accessibilityIdentifier("source-layer-tab")
        }
        if layout.width<360 {
          RoomArtButton(skin:skin,key:"album",selection:$edition,compact:true)
        }
      }
      .padding(.trailing,4)
      .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { height in
        if height.isFinite && height>=row { filterHeight=height }
      }
    }
    .frame(maxWidth:.infinity)
    .frame(height:min(cap,filterHeight))
    .accessibilityIdentifier("gallery-filters")
  }
  private var pictureFilters: some View {
    ScrollView(.horizontal,showsIndicators:false) {
      HStack(spacing:5) {
        if !registered {
          ArtFilter(skin:skin,slot:nil,label:uiLanguage.ui("全部"),selected:pictureSlot == nil) { pictureSlot=nil }
            .accessibilityIdentifier("picture-group-all")
        }
        ForEach(sections, id: \.slot) { item in
          let slot=skin.controls?.key(item.slot,with:shelf.controlFlags)
          ArtFilter(skin:skin,slot:slot,label:uiLanguage.ui(item.title),selected:pictureSlot==item.slot) {
            pictureSlot=item.slot
            grouped=true
          }.accessibilityIdentifier("picture-group-"+item.slot)
        }
      }
    }.frame(maxWidth:.infinity,minHeight:44,maxHeight:48)
  }
  private var numberLimit: Int {
    if let i=index, let cell=collection?.cell(i) { return cell.pages.count }
    return pages.count
  }
  private func open(_ page: Int) {
    guard !loading, pages.indices.contains(page) else { return }
    if mode == 2 && registered && collection?.available.contains(page) != true { return }
    endInspection()
    controls=true
    showMaster=false
    detail=0
    index=page
  }
  private func inputNumber() {
    guard !loading, archiveListOwner == refresh, choosing == nil, numberLimit > 0,
          index.map({ pages.indices.contains($0) }) ?? true else { return }
    // Retire both the grid opener and any viewer retry, even after cancellation.
    viewerRevision &+= 1
    choosing=GalleryNumberTarget(page:index,count:numberLimit,group:collection,
                                 revision:refresh,language:shelf.prefs.subtitles)
  }
  private func back() {
    guard shelf.panel == .gallery else { return }
    if choosing != nil { choosing=nil }
    else if registrationAction != nil { registrationAction=nil }
    else if let index,!controls { toggleViewerTools(index,revision:viewerRevision) }
    else if index != nil,inspection != nil,(!showMaster || openedOnMaster) { endInspection() }
    else if index != nil && showMaster {
      if let index, archiveKey(index) != nil { photoSurface.retire() }
      showMaster=false
      delivered=nil
      masterAttempt &+= 1
      masterHeader=nil
      viewerRevision &+= 1
    }
    else if index != nil { endInspection(); delivered=nil; detail=0; index=nil }
    else { shelf.closePanel() }
  }
  private func numberEditor(_ target: GalleryNumberTarget) -> some View {
    let origin=viewerVisit, revision=viewerRevision
    return FileEditPrompt(skin:skin,target:target,initial:"",allowsAnswer:{
      choosing?.id == target.id && revision==viewerRevision && viewerVisit==origin &&
      shelf.panel == .gallery && shelf.foreground && !shelf.exitCommitted && !shelf.resumePrompt &&
      shelf.alert == nil && !edition.opened && registrationAction == nil
    }) { input in
      guard choosing?.id == target.id else { return }
      choosing=nil
      guard shelf.panel == .gallery, !loading, index == target.page,
            refresh == target.revision, let page=target.destination(input) else { return }
      open(page)
    } cancel: {
      if choosing?.id == target.id { choosing=nil }
    }
    .id(target.id)
  }
  private func confirmation(_ request: RegistrationRequest) -> some View {
    RegistrationPrompt(skin:skin,request:request,includesRecall:shelf.hasRecallLedger,
                       selection:$registrationAction) { action in
      index=nil
      pages=[]
      collection=nil
      loading=true
      action.apply(to:shelf)
      registrationRevision+=1
    }
  }
  private func target(_ current:Int,_ step:Int,skip:Bool) -> PlateNavigation.Cursor? {
    if let collection {
      return collection.next(.init(page:current,detail:detail),step:step,skip:skip)
    }
    return PlateNavigation.advance(in:pages,details:sequences,from:.init(page:current,detail:detail),step:step,
                            skip:skip,cardStarts:section == nil ? [] : shortcuts)
  }
  private func turn(_ current:Int,_ step:Int,skip:Bool=false) {
    guard !loading, index==current, pages.indices.contains(current),
          let result=target(current,step,skip:skip) else { return }
    endInspection()
    showMaster=false
    detail=result.detail
    index=result.page
  }
  private func showing(_ page:Int) -> FrameSpec {
    let base=pages[page]
    if showMaster, let path = master(page) { return FrameSpec(background:path) }
    guard let alternatives=collection?.sequences[page] ?? sequences[base], alternatives.indices.contains(detail-1) else { return base }
    return alternatives[detail-1]
  }
  private func navText(_ zh:String,_ ja:String) -> String {
    GalleryNavLayout.label(zh,ja,in:shelf.prefs.subtitles)
  }
  private func counter(_ page:Int,_ count:Int) -> (current:String,total:String) {
    if detail > 0, let frames = collection?.sequences[page] ?? sequences[pages[page]] {
      return (navText("特写","詳細") + " \(detail)", String(frames.count))
    }
    if let cell = collection?.cell(page) {
      return (String(page-cell.pages.lowerBound+1),String(cell.pages.count))
    }
    return (String(page+1),String(count))
  }
  private func position(_ page: Int, _ count: Int) -> String {
    let values = counter(page,count)
    return GalleryNavLayout.numberLabel(values.current,values.total,detail:detail > 0)
  }
  @ViewBuilder private func pageButton(_ current:Int,_ move:GalleryNavLayout.Move,
                                       strip:GalleryNavLayout? = nil) -> some View {
    let title = move.title(shelf.prefs.subtitles)
    let revision=viewerRevision
    let origin=viewerVisit
    let button = Button(title) {
      guard viewerActive(current,revision,origin),controls else { return }
      turn(current,move.step,skip:move.grouped)
    }
    Group {
      if let strip {
        button.buttonStyle(GalleryNavStyle(skin:skin,move:move,box:strip.frame(move)))
      } else {
        button.buttonStyle(FileButtonStyle(skin:skin))
      }
    }
    .disabled(loading || target(current,move.step,skip:move.grouped) == nil)
    .accessibilityLabel(Text(title))
    .accessibilityIdentifier("gallery-"+move.rawValue)
  }
  @ViewBuilder private func toolbar(_ i:Int,_ count:Int) -> some View {
    GalleryStripReader { space in navigationStrip(i,count,space:space) }
  }
  @ViewBuilder private func navigationStrip(_ i:Int,_ count:Int,space:CGSize) -> some View {
    let revision=viewerRevision
    let origin=viewerVisit
    if mode == 2, !skin.third,
       let strip = GalleryNavLayout(width:space.width,phone:layout.phone,height:space.height,
                                    dimensions:{ skin.image($0)?.size }),
       let plate = skin.sprite("galleryNavPlate",columns:3,state:2) {
      let digits = counter(i,count)
      ZStack(alignment:.topLeading) {
        Image(uiImage:plate).resizable()
          .frame(width:strip.size.width,height:strip.size.height)
          .accessibilityHidden(true).allowsHitTesting(false)
        ForEach(GalleryNavLayout.Move.allCases,id:\.self) { move in
          let box = strip.frame(move)
          pageButton(i,move,strip:strip).position(x:box.midX,y:box.midY)
        }
        Button { if viewerActive(i,revision,origin) { inputNumber() } } label: {
          HStack(spacing:16*strip.scale) {
            Text(digits.current).lineLimit(2).frame(width:54*strip.scale)
            Text(digits.total).lineLimit(1).frame(width:52*strip.scale)
          }
          .font(.body.monospacedDigit()).minimumScaleFactor(0.56)
          .multilineTextAlignment(.center).foregroundColor(.white)
          .frame(width:strip.entry.width,height:strip.entry.height)
          .contentShape(Rectangle())
        }
        .readerInteractiveStyle(.plain)
        .accessibilityIdentifier("gallery-index")
        .accessibilityLabel(Text(position(i,count)))
        .accessibilityHint(Text(navText("输入编号","番号を入力")))
        .position(x:strip.entry.midX,y:strip.entry.midY)
      }
      .frame(width:strip.size.width,height:strip.size.height)
      .background(Color.black.opacity(0.66))
    } else {
      HStack(spacing:3) {
        if mode != 0 { pageButton(i,.previousGroup) }
        pageButton(i,.previous)
        Button(position(i,count)) { if viewerActive(i,revision,origin) { inputNumber() } }
          .font(.callout.monospacedDigit()).foregroundColor(.white)
          .frame(minWidth:102,minHeight:44)
          .accessibilityIdentifier("gallery-index")
          .accessibilityLabel(Text(position(i,count)))
          .accessibilityHint(Text(navText("输入编号","番号を入力")))
        pageButton(i,.next)
        if mode != 0 { pageButton(i,.nextGroup) }
      }.padding(.horizontal,6).frame(maxWidth:430)
       .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
    }
  }
  private typealias ViewerVisit=(photo:Shelf.PhotoOrigin,input:UInt64,alert:UInt64,language:SubtitleLanguage)
  private var viewerVisit:ViewerVisit {
    (shelf.photoOrigin(nil),shelf.choicePresentation.generation,shelf.alertVisit,shelf.prefs.subtitles)
  }
  private func gridNumberAction() -> () -> Void {
    let origin=viewerVisit, revision=viewerRevision, filter=refresh
    return {
      guard viewerActive(nil,revision,origin), refresh==filter,
            archiveListOwner == filter,
            collection?.available.isEmpty != true else { return }
      inputNumber()
    }
  }
  private func viewerActive(_ page:Int?,_ revision:UInt64,_ origin:ViewerVisit)->Bool {
    shelf.panel == .gallery && shelf.foreground && !shelf.exitCommitted && !shelf.resumePrompt &&
    shelf.alert == nil && !edition.opened && registrationAction == nil && choosing == nil &&
    index == page && viewerRevision == revision && viewerVisit == origin
  }
  // Only the authored placeholder may be shown here. The registered catalogue
  // must never substitute a page for a locked entry.
  private func isPending(_ i:Int) -> Bool {
    guard mode==2, !registered, let collection, !collection.registerDriven,
          collection.frames.indices.contains(i), !collection.available.contains(i),
          skin.pictureText["galleryPending"] != nil else { return false }
    return true
  }
  @ViewBuilder private func pendingViewer(_ i:Int,count:Int) -> some View {
    let revision=viewerRevision
    let origin=viewerVisit
    let active={ viewerActive(i,revision,origin) && isPending(i) && !loading }
    IllustratedPage(skin:skin,key:"galleryPending",identifier:"gallery-pending",
                    label:navText("未收录提示","未回収のお知らせ"),manual:true,
                    viewerIdentifier:"gallery-viewer",swipe:{ step in
                      if active() { turn(i,step) }
                    },controlCount:displayOptions.isEmpty ? 6:7) {
      EmptyView()
    } controls: { vertical,_ in
      pageButton(i,.previousGroup)
      pageButton(i,.previous)
      Button(position(i,count)) { if active() { inputNumber() } }
        .monospacedDigit().accessibilityIdentifier("gallery-index")
        .accessibilityHint(Text(navText("输入编号","番号を入力")))
      pageButton(i,.next)
      pageButton(i,.nextGroup)
      if !displayOptions.isEmpty {
        GallerySwitches(skin:skin,options:displayOptions,slotFlags:shelf.controlFlags,compact:vertical)
      }
      Button(navText("关闭","閉じる")) { if viewerActive(i,revision,origin) { back() } }
        .accessibilityIdentifier("gallery-close")
    }
    .disabled(choosing != nil || registrationAction != nil)
    .background(Color.black)
    .id(i)
  }
  @ViewBuilder private func viewer(_ i:Int, count:Int) -> some View {
    let selected = showing(i)
    let revision=viewerRevision
    let visit=shelf.sheetVisit
    let origin=viewerVisit
    let zoomed=inspection != nil
    let toggleTools:()->Void = {
      guard viewerActive(i,revision,origin) else { return }
      toggleViewerTools(i,revision:revision)
    }
    let lens=inspection.map { focus in
      GalleryImage.Inspection(identifier:"gallery-focus",label:navText("原画","原画"),
                              tap:toggleTools,bookmark:focus,magnification:2.4)
    }
    // showMaster selects the alternate file. A matched card starts on
    // the original, so its alternate is the clean backing, not a master.
    let original=showMaster
    let archive=archiveKey(i)
    let savingOriginal=archive == nil ? original : !original
    let attempt=masterAttempt
    let path=master(i)
    let rawPath=original ? path : standalonePath(selected)
    let lookup=rawPath.map { MasterRequest(owner:ObjectIdentifier(skin),path:$0,page:i,attempt:attempt,artworkVisit:shelf.artworkVisit) }
    let dimensions=masterHeader?.request==lookup ? masterHeader?.size : nil
    let nativeCanvas = original ? dimensions : card(selected)?.canvas ?? dimensions
    let target=GalleryImage.Load(selected,canvas:nativeCanvas,shelf:shelf)
    let withOptions = mode == 2 && !displayOptions.isEmpty
    let alternate = path != nil
    MediaStage(skin:skin,source:(nativeCanvas ?? shelf.canvas).size,visible:controls,
               firstCount:4 + (alternate || archive != nil ? 1:0) + (withOptions ? 1:0),secondCount:mode == 0 ? 3:5,
               recovery:MediaRecovery { if !controls { toggleTools() } },obscured:choosing != nil || registrationAction != nil) {
      if let lookup,dimensions == nil {
        if !controls {
          MediaRecovery { if !controls { toggleTools() } }
        } else if masterHeader?.request==lookup {
          Button(archive == nil ? navText("原图读取失败，点此重试","原図の読込失敗、再試行") :
                                 navText("无字图读取失败，点此重试","文字なし画像の読込失敗、再試行")) {
            guard viewerActive(i,revision,origin), shelf.sheetVisit==visit, shelf.foreground, shelf.alert==nil,
                  controls, !loading, choosing==nil, registrationAction==nil, revision==viewerRevision,
                  index==i, pages.indices.contains(i), showMaster==original, masterAttempt==attempt,
                  showing(i)==selected, (original ? master(i) : standalonePath(selected))==lookup.path,
                  lookup.artworkVisit==shelf.artworkVisit, target.permitsAction(shelf),
                  masterHeader?.request==lookup, masterHeader?.size==nil else { return }
            masterHeader=nil
            delivered=nil
            masterAttempt &+= 1
            viewerRevision &+= 1
          }.frame(minWidth:44,minHeight:44).accessibilityIdentifier("gallery-source-retry")
        } else {
          ProgressView().tint(Antique.gilt)
        }
      } else {
        GalleryImage(specification:selected,thumbnail:false,sourceCanvas:nativeCanvas,
                   crossfade:!zoomed && collection?.available.contains(i) == true,delivered:$delivered,
                   inspection:lens,
                   input:.init(identifier:"gallery-viewer",label:navText("原画","原画"),
                               activate:toggleTools,threshold:35,drag:{ move in
                     guard inspection==nil,revision==viewerRevision,viewerActive(i,revision,origin) else { return }
                     if abs(move.width)>40 && abs(move.width)>abs(move.height) {
                       turn(i,move.width < 0 ? 1:-1)
                     }
                   }),revealControls:controls ? nil:toggleTools,ownsAction:{ key in
                     viewerActive(i,revision,origin) && pages.indices.contains(i) && showing(i)==key.specification
                   })
      }
    } leading: { vertical in
      Button(savingOriginal ? navText("存原图","原図保存") :
             (archive == nil ? navText("存图","保存") : navText("存底图","背景保存"))) {
        guard viewerActive(i,revision,origin) else { return }
        guard controls, !shelf.exporting, choosing == nil, registrationAction == nil,revision==viewerRevision else { return }
        guard !loading, index==i, pages.indices.contains(i), showing(i)==selected,
              showMaster==original,masterAttempt==attempt,(!original || dimensions != nil),
              archiveKey(i)==archive, master(i)==path,
              collection?.available.contains(i) != false, delivered==target, target.permitsAction(shelf),
              target==GalleryImage.Load(selected,canvas:nativeCanvas,shelf:shelf) else { return }
        if let lookup {
          guard masterHeader?.request==lookup, masterHeader?.size==dimensions, dimensions != nil,
                lookup.artworkVisit==shelf.artworkVisit else { return }
          shelf.saveOriginalPicture(lookup.path,from:skin,surface:photoSurface)
        } else if let archive {
          shelf.savePicture(archive,from:skin,surface:photoSurface)
        } else {
          shelf.exportOriginal(selected,sourceCanvas:nativeCanvas,surface:photoSurface)
        }
      }
        .disabled(shelf.exporting || loading || (lookup != nil && dimensions==nil) ||
                  delivered != target || !target.permitsAction(shelf) || collection?.available.contains(i) == false)
        .readerShortcut(.letter("p"))
        .accessibilityLabel(Text(savingOriginal ? navText("保存原图到相册","原図を写真に保存") :
                                          navText("保存当前整图到相册","表示中の絵を写真に保存")))
        .accessibilityIdentifier("gallery-export")
      Button(archive == nil ? navText("隐字","文字を隠す") : navText("收起工具","操作を隠す")) {
        if controls { toggleTools() }
      }
        .accessibilityHint(Text(navText("轻点画面恢复","画面をタップして戻す")))
        .accessibilityIdentifier("gallery-hide-text")
      Button(zoomed ? navText("原比例","全体へ") : navText("放大","拡大")) {
        guard viewerActive(i,revision,origin),zoomed || (delivered==target && target.permitsAction(shelf)) else { return }
        toggleInspection(i,revision:revision)
      }
        .disabled(loading || (!zoomed && (delivered != target || !target.permitsAction(shelf) || collection?.available.contains(i) == false)))
        .accessibilityHint(Text(navText("双击或双指缩放，拖动画面查看","ダブルタップ、ピンチ、ドラッグで確認")))
        .accessibilityIdentifier("gallery-inspect")
      if let archive {
        Button(!alternate ? navText("无底图","背景なし") :
               (original ? navText("原图","原図") : navText("无字","文字なし"))) {
          guard viewerActive(i,revision,origin), archiveKey(i)==archive, master(i)==path else { return }
          guard target.permitsAction(shelf) else { return }
          toggleMaster(i,from:original,attempt:attempt)
        }
          .disabled(!alternate || loading)
          .readerShortcut(.letter("o"))
          .accessibilityValue(Text(original ? navText("无字","文字なし") : navText("原图","原図")))
          .accessibilityIdentifier("gallery-card-source")
      } else if alternate {
        Button(original ? navText("返回适配","表示を戻す") : navText("原图","原図")) {
          guard viewerActive(i,revision,origin) else { return }
          toggleMaster(i,from:original,attempt:attempt)
        }
          .readerShortcut(.letter("o"))
          .accessibilityValue(Text(original ? navText("原图","原図") : navText("适配","調整版")))
          .accessibilityIdentifier("source-colour-master")
      }
      if withOptions {
        GallerySwitches(skin:skin,options:displayOptions,slotFlags:shelf.controlFlags,compact:vertical)
      }
      Button(zoomed || original ? navText("返回","戻る") : navText("关闭","閉じる")) {
        if viewerActive(i,revision,origin) { back() }
      }
        .accessibilityIdentifier("gallery-close")
    } trailing: { vertical in
      if vertical {
        if mode != 0 { pageButton(i,.previousGroup) }
        pageButton(i,.previous)
        Button(position(i,count)) { if viewerActive(i,revision,origin) { inputNumber() } }
          .monospacedDigit()
          .accessibilityIdentifier("gallery-index")
          .accessibilityHint(Text(navText("输入编号","番号を入力")))
        pageButton(i,.next)
        if mode != 0 { pageButton(i,.nextGroup) }
      } else {
        toolbar(i,count)
      }
    }
    .onChange(of:target) { _ in photoSurface.retire() }
    .modifier(ArtworkCompareKey(enabled:controls && alternate && !loading && choosing == nil && registrationAction == nil,
                                page:String(i),source:original,zoomed:zoomed) {
      guard viewerActive(i,revision,origin), archiveKey(i)==archive,master(i)==path else { return }
      if archive != nil && !target.permitsAction(shelf) { return }
      toggleMaster(i,from:original,attempt:attempt)
    })
    .task(id:lookup) {
      guard let lookup else { return }
      let size=await skin.originalCanvas(lookup.path)
      guard !Task.isCancelled,showMaster==original,masterAttempt==attempt,index==i,
            pages.indices.contains(i),showing(i)==selected,
            (original ? master(i) : standalonePath(selected))==lookup.path,
            lookup.artworkVisit==shelf.artworkVisit else { return }
      masterHeader=(lookup,verifiedAlternative(size,page:i,key:archive))
    }
  }
  var body: some View {
    let values = pages
    let request=refresh
    let gridReady = archiveListOwner == request && !loading
    let covered = index != nil || registrationAction != nil || choosing != nil || edition.opened
    let gridVisit=viewerVisit, gridRevision=viewerRevision, gridArtwork=shelf.artworkVisit
    let openRow:(Int)->Void = { page in
      guard gridReady, request == refresh, archiveListOwner == request,
            viewerActive(nil,gridRevision,gridVisit),
            gridArtwork == shelf.artworkVisit, !shelf.pendingArtworkRead else { return }
      open(page)
    }
    return ZStack {
      OriginalBackground(skin: skin, key: "album")
      VStack(spacing: 4) {
        HStack(alignment:.top,spacing:4) {
          galleryFilters
          if layout.width>=360 {
            RoomArtButton(skin:skin,key:"album",selection:$edition,compact:layout.width<700)
          }
          Button(shelf.prefs.subtitles.ui("返回","戻る")) { shelf.closePanel() }
            .buttonStyle(FileButtonStyle(skin:skin))
            .frame(width:layout.width<460 ? 48:68,height:44)
            .accessibilityIdentifier("panel-done")
        }.frame(maxWidth:.infinity)
        if mode == 2 && !sections.isEmpty { pictureFilters }
        if mode == 3 && !skin.archiveGroups.isEmpty {
          ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:5) {
              if shelf.index?.story.theme?.sourceLayers?.isEmpty == false {
                Button(uiLanguage.ui("分层原图")) { sourceGroup = nil }
                  .buttonStyle(FileButtonStyle(skin:skin,selected:sourceGroup == nil))
                  .accessibilityIdentifier("source-group-layers")
              }
              ForEach(skin.archiveGroups, id: \.self) { group in
                Button(uiLanguage.ui(group)) { sourceGroup = group }
                  .buttonStyle(FileButtonStyle(skin:skin,selected:sourceGroup == group))
              }
            }.fixedSize(horizontal:true,vertical:false)
          }.frame(maxWidth:.infinity, minHeight:44, maxHeight:48)
        }
        ScrollView {
          if let collection, gridReady {
            CollectedGalleryGrid(skin:skin,page:collection,open:openRow).id(refresh)
          } else if gridReady {
            LazyVGrid(
              columns: Array(
                repeating: GridItem(.flexible(), spacing: 5), count: layout.phone ? 3 : 4), spacing: 5
            ) {
              ForEach(showingIndex ? shortcuts : Array(values.indices), id: \.self) { n in
                Button {
                  openRow(n)
                } label: {
                  let item = card(values[n])
                  VStack(spacing:2) {
                    GalleryImage(specification:values[n], thumbnail:true, preview:thumbnail(values[n]), sourceCanvas:item?.canvas)
                      .aspectRatio(shelf.canvas.aspect,contentMode:.fit)
                      .modifier(Beveled(metallic:true))
                    if let item {
                      Text(uiLanguage.archiveLabel(item.title)).font(Antique.type(15)).foregroundColor(Antique.ivory)
                        .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                    }
                  }
                }.readerInteractiveStyle(.plain).accessibilityLabel(Text(card(values[n]).map { uiLanguage.archiveLabel($0.title) } ?? uiLanguage.ui("第 \(n+1) 幅", "\(n+1) 枚目")))
                  .accessibilityIdentifier("gallery-item-\(n)")
              }
            }.id(refresh + (showingIndex ? "-index":"-all"))
          }
          if !gridReady {
            ProgressView().tint(.white).padding()
          } else if values.isEmpty {
            Text(uiLanguage.ui("阅读后可在这里查看已解锁的画面。")).font(Antique.type(17))
              .padding(16).background(StoneBackdrop(skin: skin))
          }
        }
      }.padding(.horizontal,layout.width<360 ? 4:12).padding(.bottom,7)
       // Retain the scroll position, but expose only the foreground layer.
       .disabled(covered)
       .allowsHitTesting(!covered)
       .accessibilityElement(children:covered ? .ignore:.contain)
       .accessibilityHidden(covered)
       .opacity(index == nil ? 1:0)
      if let i = index, values.indices.contains(i) {
        if isPending(i) { pendingViewer(i,count:values.count) }
        else { viewer(i,count:values.count) }
      }
      if let pending=registrationAction { confirmation(pending) }
    }
    .disabled(choosing != nil)
    .allowsHitTesting(choosing == nil)
    .accessibilityElement(children:choosing == nil ? .contain:.ignore)
    .accessibilityHidden(choosing != nil)
    .overlay { if let choosing { numberEditor(choosing) } }
    .accessibilityAction(.escape) { back() }
    .modifier(LocalMenuKeys(panel:.gallery,enabled:!edition.opened && choosing == nil && registrationAction == nil,
                            pages:index != nil && !loading) { button in
      guard !edition.opened, shelf.panel == .gallery, choosing == nil, registrationAction == nil else { return }
      if button == .back { back() }
      else if let index, pages.indices.contains(index), button == .left || button == .right {
        turn(index,button == .left ? -1 : 1)
      }
    })
    .roomArtwork(skin,$edition)
    .onChange(of:index != nil || choosing != nil || registrationAction != nil) { _ in edition.invalidate() }
    .onChange(of:refresh) { _ in choosing=nil; photoSurface.retire() }
    .onChange(of:shelf.sheetVisit) { _ in choosing=nil }
    .onChange(of:index) { _ in photoSurface.retire() }
    .onDisappear { photoSurface.retire() }
    .onAppear {
      if hasPictures {
        mode=2
        if pictureSlot == nil, let first=sections.first, first.progress != nil {
          pictureSlot=first.slot
          grouped=true
        }
      }
    }
    .task(id:request) {
      guard !Task.isCancelled, request == refresh else { return }
      guard let index = shelf.index else { return }
      galleryLoadVisit &+= 1
      let loadVisit=galleryLoadVisit
      let selected = mode
      let group = sourceGroup
      let chosen = section
      let settings = shelf.prefs.initialFlags(displayOptions)
      let catalogue = skin.catalogue
      let read = shelf.visited, history = shelf.seenVariants, badges = shelf.choiceHistory
      let needsRegister = registered && selected == 2
      let pending = needsRegister ? nil : index.story.theme?.sprites?["galleryPending"]
      let wantsProgress = (grouped || needsRegister) && chosen?.progress != nil
      if selected == 3 && self.index == nil { choosing=nil }
      loading = true
      if self.index == nil { pages = []; shortcuts = []; sequences = [:]; collection=nil }
      let previews = skin.pictureIndex
      let job = Task.detached(priority:.userInitiated) {
        let grid: GalleryPage?
        if wantsProgress, let chosen, pending != nil || needsRegister {
          grid = GalleryPage(chosen,catalogue:catalogue,flags:settings,collected:badges,unavailable:pending)
        } else { grid = nil }
        // A cancelled or malformed registered page must never fall through
        // to the unrestricted gallery used by older books.
        if needsRegister && grid == nil {
          return ([FrameSpec](),[Int](),[FrameSpec:[FrameSpec]](),grid)
        }
        let grouped = grid == nil ? chosen.map { PlateNavigation.sourceAlbum($0,in:catalogue,flags:settings) } : nil
        let frames = grid?.frames ?? grouped?.frames ?? index.album(selected,read:read,history:history,settings:settings,catalogue:catalogue,sourceGroup:group)
        let links = grid?.starts ?? grouped?.starts ?? (selected == 2 ? PlateNavigation.shortcuts(frames, thumbnails:previews) : [])
        let selectedPlates = chosen.map { $0.indices.map { catalogue[$0] } } ?? catalogue
        let animations: [FrameSpec:[FrameSpec]] = selected == 2 && grid == nil ? PlateNavigation.sequences(selectedPlates,flags:settings) : [:]
        return (frames,links,animations,grid)
      }
      let (frames,links,animations,grid) = await withTaskCancellationHandler(operation:{ await job.value }, onCancel:{ job.cancel() })
      guard !Task.isCancelled, galleryLoadVisit == loadVisit, mode == selected, request == refresh else { return }
      endInspection()
      showMaster=false
      if selected == 3 {
        masterAttempt &+= 1
        masterHeader=nil
      }
      if let old = self.index {
        if needsRegister {
          self.index = grid?.available.contains(old) == true ? old : nil
        } else if selected == 3 {
          self.index = archiveListOwner == request && pages.indices.contains(old)
            ? frames.firstIndex(of:pages[old]) : nil
        } else {
          self.index = frames.isEmpty ? nil : min(old,frames.count-1)
        }
      }
      archiveListOwner=request
      detail=0
      sequences=animations
      collection=grid
      shortcuts=links
      pages=frames
      loading=false
    }
  }
}

/// Standalone authored previews do not participate in the scene or export pipeline.
@MainActor
struct PickerImage: View {
  @EnvironmentObject private var shelf: Shelf
  let path: String
  private struct Request:Equatable { let path:String; let visit:UInt64 }
  @State private var sourcePath:String?
  @State private var bitmap: UIImage?
  @State private var generation:UInt64=0
  var body: some View {
    ZStack {
      if let bitmap,sourcePath==path { Image(uiImage:bitmap).resizable().scaledToFit() }
    }.task(id:Request(path:path,visit:shelf.artworkVisit)) {
      guard !Task.isCancelled else { return }
      generation &+= 1
      let ticket=generation
      if sourcePath != path { bitmap=nil }
      guard let paths = shelf.classic?.resources ?? shelf.paths else { bitmap=nil; return }
      let result = await Compositor.picker.pickerArt(path, media: paths)
      if !Task.isCancelled, generation==ticket { sourcePath=path; bitmap=result }
    }
    .onDisappear { generation &+= 1; bitmap=nil; sourcePath=nil }
  }
}

@MainActor
struct GalleryImage: View {
  @EnvironmentObject private var shelf:Shelf
  let specification:FrameSpec
  let thumbnail:Bool
  var preview:String?
  var sourceCanvas:CanvasSpec?
  var clear=false
  var crossfade=false
  // An optional Binding stored as plain data can retain the snapshot from
  // before decoding. Subscribe here even if only a sibling draws the save key.
  @propertyWrapper
  struct Delivery: DynamicProperty {
    @Binding private var receipt: Load?
    private let tracked: Bool

    init(wrappedValue source: Binding<Load?>?) {
      tracked = source != nil
      _receipt = source ?? .constant(nil)
    }

    var wrappedValue: Binding<Load?>? { tracked ? $receipt : nil }
  }
  @Delivery var delivered: Binding<Load?>? = nil
  struct Inspection {
    let identifier:String
    let label:String
    let tap:() -> Void
    var bookmark:ManualViewer.Canvas.Bookmark?
    var magnification:CGFloat=1
  }
  var inspection:Inspection?=nil
  /// Only a completed image owns its surface. In particular a retry is
  /// never a child of the button or gesture that opens or advances a page.
  struct Input {
    let identifier:String
    let label:String
    let activate:() -> Void
    var threshold:CGFloat=36
    var drag:((CGSize) -> Void)?=nil
  }
  var input:Input?=nil
  var revealControls:(() -> Void)?=nil
  var ownsAction:((Load) -> Bool)?=nil

  /// An export is valid only for the exact rendering that finished on screen.
  /// Preview files and thumbnails are never export candidates.
  struct Load:Hashable {
    let specification:FrameSpec
    let preview:String?
    let canvas:CanvasSpec
    let roots:[URL]
    let thumbnail:Bool
    let native:Bool
    // A folder can deliver different pixels at the same path and dimensions
    // after foregrounding. Bind loading, gestures and export to one visit.
    let folderVisit:UInt64?

    @MainActor
    init(_ frame:FrameSpec,canvas:CanvasSpec?,shelf:Shelf,thumbnail:Bool=false,preview:String?=nil) {
      specification=frame
      self.preview=preview
      self.canvas=canvas ?? shelf.canvas
      let media=shelf.classic?.resources ?? shelf.paths
      roots=media?.contentRoots ?? []
      folderVisit=media?.usesFolder == true ? shelf.artworkVisit : nil
      self.thumbnail=thumbnail
      native=thumbnail && shelf.renderer.nativeThumbnails
    }

    @MainActor func permitsAction(_ shelf:Shelf) -> Bool {
      let media=shelf.classic?.resources ?? shelf.paths
      guard !thumbnail, roots == (media?.contentRoots ?? []) else { return false }
      guard let folderVisit else { return media?.usesFolder != true }
      return media?.usesFolder == true && folderVisit == shelf.artworkVisit &&
             !shelf.preparingArtwork(at:roots)
    }
  }

  private struct Attempt:Hashable {
    let load:Load
    let retry:Int
  }
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var bitmap:UIImage?
  @State private var completed:Load?
  @State private var generation:UInt64=0
  @State private var retry=0
  @State private var inputVisit:UInt64=0

  var body:some View {
    let key=Load(specification,canvas:sourceCanvas,shelf:shelf,thumbnail:thumbnail,preview:preview)
    let ticket=InputTicket(generation:generation,inputVisit:inputVisit,artworkVisit:shelf.artworkVisit,
                           visit:MenuSheet.Visit(shelf),panel:shelf.panel)
    return ZStack {
      if !clear { Color.black }
      if let bitmap, completed == key ||
          (crossfade && !thumbnail && completed?.thumbnail == false && completed?.roots == key.roots) {
        if let inspection, !thumbnail, completed==key {
          let inspect: () -> Void = {
            guard current(key,ticket:ticket,loaded:true) else { return }
            inspection.tap()
          }
          ManualViewer(image:bitmap,identifier:inspection.identifier,caption:inspection.label,
                       initialMagnification:inspection.magnification,singleTap:inspect,
                       bookmark:inspection.bookmark,restoreControls:revealControls)
            .readerFocusSurface(inspect)
            .id(key)
        } else {
          let image = Image(uiImage:bitmap).resizable().scaledToFit()
            .id(ObjectIdentifier(bitmap)).transition(.opacity)
          if let input, input.drag == nil, completed==key, !thumbnail, !waiting(key) {
            // The image itself is the button label. A second clear view above
            // the artwork can disappear from the native accessibility tree.
            let activate: () -> Void = {
              guard current(key,ticket:ticket,loaded:true) else { return }
              input.activate()
            }
            if input.identifier == "portrait-stage" || input.identifier == "portrait-result" {
              // The decoded image draws the original pixels. Give the complete
              // preview one native button, independent of Image AX inference.
              ZStack {
                image.frame(maxWidth:.infinity,maxHeight:.infinity)
                  .allowsHitTesting(false).accessibilityHidden(true)
                GeometryReader { area in
                  PromptHitTarget(input.identifier,label:input.label,selected:false,
                                  highlight:{ _ in },submit:activate)
                    .readerFocusSurface(activate)
                    .frame(width:area.size.width,height:area.size.height)
                    .id(PreviewVisit(menu:ticket.visit,panel:ticket.panel,generation:ticket.generation,
                                     input:ticket.inputVisit,artwork:ticket.artworkVisit,hidden:revealControls != nil))
                }
              }
              .accessibilityRepresentation {
                Button(action:activate) {
                  Text(verbatim:input.label).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
                .accessibilityIdentifier(input.identifier)
              }
            } else {
              Button(action:activate) {
                image.frame(maxWidth:.infinity,maxHeight:.infinity)
                  .contentShape(Rectangle())
              }
              .readerInteractiveStyle(.plain)
              .accessibilityElement(children:.ignore)
              .accessibilityIdentifier(input.identifier)
              .accessibilityLabel(Text(verbatim:input.label))
              .accessibilityAddTraits(.isButton)
              .accessibilityAction { activate() }
            }
          } else {
            image.accessibilityHidden(input != nil)
            if let input, let drag=input.drag, completed==key, !thumbnail, !waiting(key) {
              gestureSurface(input,drag:drag,key:key,ticket:ticket)
            }
          }
        }
      } else if completed == key {
        if thumbnail {
          Image(systemName:"photo").foregroundColor(Antique.ivory)
        } else {
          failure(key,ticket:ticket)
        }
      } else {
        ProgressView().tint(.white)
      }
      // During a slow decode, the old image or the dark canvas can fill the
      // entire viewport. The surrounding recovery target then has no exposed
      // area. Restore the tools without passing taps to the old image.
      if !thumbnail, waiting(key), let revealControls {
        Button(action:{
          guard waiting(key), owns(key,ticket:ticket,restoring:true) else { return }
          shelf.changePictureTools(revealControls)
        }) { Color.clear.contentShape(Rectangle()) }
        .readerInteractiveStyle(.plain)
        .accessibilityIdentifier("picture-pending-restore")
        .accessibilityLabel(Text(shelf.prefs.subtitles.ui("显示操作","操作を表示")))
      }
    }
    .task(id:Attempt(load:key,retry:retry)) { await decode(key) }
    // A parent overlay can disappear while the same image task remains
    // suspended. Retire its old controls without restarting that task.
    .onChange(of:thumbnail ? nil : InputScope(load:key,hidden:revealControls != nil,
               covered:ownsAction?(key)==false || !key.permitsAction(shelf))) { _ in
      inputVisit &+= 1
    }
    .onDisappear {
      generation &+= 1
      if delivered?.wrappedValue == completed { delivered?.wrappedValue=nil }
      // A lazy grid can keep this state after its cell leaves the viewport.
      bitmap=nil
      completed=nil
    }
  }

  private func current(_ key:Load,ticket:InputTicket,loaded:Bool,restoring:Bool=false) -> Bool {
    completed==key && (bitmap != nil)==loaded && !waiting(key) &&
      owns(key,ticket:ticket,restoring:restoring)
  }

  private struct InputScope:Hashable {
    let load:Load
    let hidden:Bool
    let covered:Bool
  }

  // A touch begun on an earlier preview must not be delivered to the
  // replacement button, even if it draws the same frame in the same slot.
  private struct PreviewVisit:Hashable {
    let menu:MenuSheet.Visit
    let panel:ReaderPanel?
    let generation:UInt64
    let input:UInt64
    let artwork:UInt64
    let hidden:Bool

    // Full equality includes the complete menu visit, including its origin.
    func hash(into hasher:inout Hasher) {
      hasher.combine(menu.sheet)
      hasher.combine(generation)
      hasher.combine(input)
      hasher.combine(artwork)
      hasher.combine(hidden)
    }
  }

  private struct InputTicket {
    let generation:UInt64
    let inputVisit:UInt64
    let artworkVisit:UInt64
    let visit:MenuSheet.Visit
    let panel:ReaderPanel?
  }

  // A crossfade displays the destination before it grants input or export.
  private func waiting(_ key:Load) -> Bool {
    completed != key || (bitmap != nil &&
      ((delivered != nil && delivered?.wrappedValue != key) || !key.permitsAction(shelf)))
  }

  private func owns(_ key:Load,ticket:InputTicket,restoring:Bool) -> Bool {
    guard !thumbnail, generation==ticket.generation, inputVisit==ticket.inputVisit,
          shelf.artworkVisit==ticket.artworkVisit,
          ticket.visit.active(shelf,panel:ticket.panel), ownsAction?(key) != false else { return false }
    // An in-progress folder refresh must not trap a hidden toolbar.
    if restoring { return key==Load(specification,canvas:sourceCanvas,shelf:shelf,preview:preview) }
    return key.permitsAction(shelf)
  }

  private func gestureSurface(_ input:Input,drag:@escaping (CGSize)->Void,
                              key:Load,ticket:InputTicket) -> some View {
    let perform:() -> Void = {
      guard current(key,ticket:ticket,loaded:true) else { return }
      input.activate()
    }
    return Color.clear.contentShape(Rectangle())
      .onTapGesture(perform:perform)
      .readerFocusSurface(perform)
      .gesture(DragGesture(minimumDistance:input.threshold).onEnded { event in
        guard current(key,ticket:ticket,loaded:true) else { return }
        drag(event.translation)
      })
      .accessibilityElement(children:.ignore)
      .accessibilityIdentifier(input.identifier)
      .accessibilityLabel(Text(input.label))
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { perform() }
  }

  private func failure(_ key:Load,ticket:InputTicket) -> some View {
    let language=shelf.prefs.subtitles
    return HStack(spacing:8) {
      Button {
        guard current(key,ticket:ticket,loaded:false) else { return }
        // Retire the action synchronously. Two events delivered before the
        // next body update must still result in just one decoder request.
        completed=nil
        retry &+= 1
      } label: {
        Text(language.ui("读取失败，点此重试","再読み込み"))
          .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
      }
      .accessibilityIdentifier("picture-retry")
      if let revealControls {
        Button {
          guard current(key,ticket:ticket,loaded:false,restoring:true) else { return }
          shelf.changePictureTools(revealControls)
        } label: {
          Text(language.ui("显示操作","操作を表示"))
            .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("picture-restore-controls")
      }
    }
    .readerInteractiveStyle(.plain).foregroundColor(Antique.ivory)
    .lineLimit(2).minimumScaleFactor(0.72)
  }

  private func decode(_ key:Load) async {
    guard !Task.isCancelled else { return }
    generation &+= 1
    let active=generation
    delivered?.wrappedValue=nil
    if completed != key && (!crossfade || thumbnail || completed?.roots != key.roots || bitmap == nil) {
      completed=nil
      bitmap=nil
    }
    guard let paths=shelf.classic?.resources ?? shelf.paths, paths.contentRoots == key.roots else {
      bitmap=nil
      completed=key
      return
    }
    if thumbnail, let preview, let image=await Compositor.picker.pickerArt(preview,media:paths) {
      guard !Task.isCancelled, generation==active else { return }
      completed=key
      bitmap=image
      return
    }
    guard !Task.isCancelled, generation==active else { return }
    let result=await (thumbnail ? Compositor.thumbnails : Compositor.gallery).frame(specification,
                     media:paths,canvas:key.canvas,thumbnail:thumbnail,nativeThumbnails:key.native)
    guard !Task.isCancelled, generation==active else { return }
    let fade=crossfade && completed != key && !thumbnail && bitmap != nil && result != nil &&
             !reduceMotion && !shelf.prefs.reducedMotion
    let duration=0.30
    let show = { completed=key; bitmap=result }
    guard result != nil, !thumbnail, let delivered else {
      withAnimation(fade ? .linear(duration:duration) : nil,show)
      return
    }
    if fade {
      if #available(iOS 17.0, *) {
        withAnimation(.linear(duration:duration),completionCriteria:.removed,show) {
          guard generation==active, completed==key, bitmap != nil else { return }
          delivered.wrappedValue=key
        }
        return
      }
      withAnimation(.linear(duration:duration),show)
      do { try await Task.sleep(nanoseconds:UInt64((duration+0.05)*1_000_000_000)) }
      catch { return }
    } else { show() }
    guard !Task.isCancelled, generation==active, completed==key else { return }
    delivered.wrappedValue=key
  }
}

@MainActor
struct CreditsRoom: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  @State private var sheet = 0
  @State private var playing = true
  @State private var visiblePage:String?
  @State private var pageTime = CreditFade(milliseconds:4_000)
  private var canRun:Bool {
    playing && !shelf.cardPlaybackSuspended &&
      skin.creditPages.indices.contains(sheet) && visiblePage==skin.creditPages[sheet] &&
      sheet+1 < skin.creditPages.count
  }
  private func registration(_ key:String,_ state:PictureReadiness) {
    guard skin.creditPages.indices.contains(sheet), skin.creditPages[sheet]==key else { return }
    visiblePage=state == .displayed ? key:nil
  }
  private var language:SubtitleLanguage { shelf.prefs.subtitles }
  private func step(_ delta:Int) {
    let next=max(0,min(skin.creditPages.count-1,sheet+delta))
    guard next != sheet else { return }
    pageTime = CreditFade(milliseconds:4_000)
    sheet=next
  }

  private var close:some View {
    Button(language.ui("返回","戻る")) { shelf.closePanel() }
      .accessibilityIdentifier("panel-done")
  }

  var body:some View {
    Group {
      if skin.creditPages.indices.contains(sheet) {
        IllustratedPage(skin:skin,key:skin.creditPages[sheet],identifier:"credit",
                        label:language.ui("制作人员","スタッフ"),swipe:step,readiness:registration,
                        controlCount:skin.creditPages.count>1 ? 5:1) {
          EmptyView()
        } controls: { _,showingText in
          if skin.creditPages.count>1 {
            Button(language.ui("上页","前へ")) { step(-1) }.disabled(sheet==0)
              .accessibilityIdentifier("credit-prev")
            if showingText {
              Text("\(sheet+1) / \(skin.creditPages.count)")
                .font(Antique.type(15)).monospacedDigit().foregroundColor(Antique.ivory)
                .lineLimit(1).minimumScaleFactor(0.6).frame(minWidth:44,minHeight:44)
                .accessibilityIdentifier("credit-page")
            }
            Button(playing && !shelf.cardNeedsRecovery && sheet+1<skin.creditPages.count ? language.ui("暂停","一時停止"):language.ui("播放","再生")) {
              if sheet+1 == skin.creditPages.count {
                step(-sheet)
                playing=true
              } else if shelf.cardNeedsRecovery {
                playing=true
              } else {
                playing.toggle()
              }
              if shelf.cardNeedsRecovery { shelf.retryCardPlayback() }
            }.accessibilityIdentifier("credit-play")
            Button(language.ui("下页","次へ")) { step(1) }.disabled(sheet+1==skin.creditPages.count)
              .accessibilityIdentifier("credit-next")
          }
          close
        }
      } else {
        VStack {
          Text(language.ui("暂无制作人员页","スタッフ画像がありません")).foregroundColor(Antique.ivory)
          close.buttonStyle(FileButtonStyle(skin:skin)).frame(width:120)
        }
      }
    }
    .playbackDisplayActive(canRun)
    .onChange(of:canRun) { active in
      if !active { pageTime.pause(at:ProcessInfo.processInfo.systemUptime) }
    }
    .task(id:canRun ? sheet : -1) {
      guard canRun, !Task.isCancelled else { return }
      let current=sheet
      let delay=pageTime.resume(at:ProcessInfo.processInfo.systemUptime)
      do { try await Task.sleep(nanoseconds:UInt64(delay*1_000_000_000)) } catch { return }
      if canRun && current == sheet && !Task.isCancelled {
        withAnimation(shelf.prefs.reducedMotion ? nil : .easeInOut(duration:0.36)) { step(1) }
      }
    }
  }
}
