import SwiftUI

@MainActor
struct OriginalPanels: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let panel: ReaderPanel
  let layout: StageLayout
  var body: some View {
    Group {
      switch panel {
      case .bookmarks: ClassicFiles(skin: skin)
      case .settings, .speakers:
        OriginalSettings(skin: skin, layout: layout, speakersOnly: panel == .speakers)
      case .menu: PlayMenu(skin: skin, layout: layout)
      case .history: OriginalHistory(skin: skin, layout: layout)
      case .library: OriginalLibrary(skin: skin, layout: layout)
      case .manage, .chronicle: Chronicle(skin: skin, layout: layout, management: panel == .manage)
      case .music: MusicRoom(skin: skin, layout: layout)
      case .gallery: GalleryRoom(skin: skin, layout: layout)
      case .credits: CreditsRoom(skin: skin)
      case .works: EmptyView()
      }
    }
    .frame(width: layout.width, height: layout.height)
    .background(Color.black.opacity(0.52).contentShape(Rectangle()).onTapGesture {})
    .accessibilityAction(.escape) { shelf.closePanel() }
  }
}

struct GameConfirm: View {
  let skin: ClassicSkin
  let title: String
  let detail: String
  let accept: String
  let confirm: () -> Void
  let cancel: () -> Void
  var body: some View {
    ZStack {
      Color.black.opacity(0.65).contentShape(Rectangle()).onTapGesture(perform: cancel)
      VStack(spacing: 0) {
        VStack(spacing: 7) {
          Text(title).font(Antique.type(21)).foregroundColor(Antique.ivory)
          Text(detail).font(Antique.type(15)).foregroundColor(.white)
            .lineLimit(2).multilineTextAlignment(.center)
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 84)
        .background {
          if let top = skin.crop("dlgConfirm", 3, 3, 78, 62) {
            Image(uiImage: top).resizable()
          } else {
            Antique.night
          }
        }
        HStack(spacing: 12) {
          Button(accept, action: confirm).accessibilityIdentifier("confirm")
          Button("取消", action: cancel).accessibilityIdentifier("cancel")
        }.buttonStyle(FileButtonStyle(skin: skin)).padding(.horizontal, 26)
          .frame(height: 62)
          .background {
            if let paper = skin.paper {
              Image(uiImage: paper).resizable(resizingMode: .tile)
            } else {
              Antique.ivory
            }
          }
      }.frame(maxWidth: 460)
        .modifier(Beveled(metallic: true))
    }
    .accessibilityAddTraits(.isModal)
  }
}

@MainActor
private struct PlayMenu: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var confirm: ConfirmationKind?
  private func apply(_ kind:ConfirmationKind) {
    switch kind {
    case .cut,.rewind,.jump,.warp: shelf.navigate(kind)
    case .title,.exit,.memory: shelf.endSession(kind)
    default: break
    }
  }
  private func request(_ kind:ConfirmationKind) {
    if shelf.prefs.confirm(kind) { confirm=kind } else { apply(kind) }
  }
  private func summary(_ kind:ConfirmationKind) -> String {
    switch kind {
    case .title,.memory,.exit: return "当前进度会自动归档。"
    case .rewind: return "回到当前章节的开头，保留进入章节时的分支状态。"
    default: return "遇到选项时停下，略过的台词保留未读状态。"
    }
  }
  var body: some View {
    let columns = Array(repeating: GridItem(.flexible(minimum: 44), spacing: 4), count: 4)
    return ZStack {
      Color.black.opacity(0.1).contentShape(Rectangle()).onTapGesture { shelf.closePanel() }
      VStack(spacing: 3) {
        HStack {
          GoldScript(text: shelf.index?.story.title ?? "游戏菜单", size: 21, spacing: 3)
          Spacer()
          Text(shelf.scene?.displayTitle ?? "").lineLimit(1)
            .font(Antique.type(16)).foregroundColor(.white)
        }.padding(.horizontal, 4).frame(height: 33)
        ScrollView(showsIndicators:true) {
        LazyVGrid(columns: columns, spacing: 2) {
          Button("存档") { shelf.showSlots(writing: true) }.accessibilityIdentifier("menu-saves")
          Button("读取存档") { shelf.showSlots(writing: false) }.accessibilityIdentifier("menu-load")
          Button("快速存档") {
            shelf.save(Shelf.quickSlot)
          }.accessibilityIdentifier("quick-save")
          Button("快速读取") { shelf.load(Shelf.quickSlot) }
            .disabled(shelf.slots[Shelf.quickSlot] == nil).accessibilityIdentifier("quick-load")
          Button("回看") { shelf.show(.history) }.accessibilityIdentifier("menu-history")
          Button("上页") { shelf.previousPage() }
            .disabled(!shelf.canGoBack)
          Button("自动") {
            shelf.closePanel()
            shelf.toggleAutomatic()
          }.disabled(shelf.stopped)
          Button("快进") {
            shelf.closePanel()
            shelf.beginSkip()
          }.disabled(shelf.stopped)
          Button("重播配音") {
            shelf.closePanel()
            shelf.replay()
          }.disabled(shelf.line?.voice?.clean == nil).accessibilityIdentifier("menu-replay")
          Button("角色调音") { shelf.show(.speakers) }.accessibilityIdentifier("menu-speakers")
          Button("游戏设定") { shelf.show(.settings) }.accessibilityIdentifier("game-settings")
          Button("章节目录") { shelf.show(.library) }.accessibilityIdentifier("menu-library")
          Button("年代记") { shelf.show(.chronicle) }.accessibilityIdentifier("menu-chronicle")
          Button(shelf.prefs.marginText ? "画面叠加" : "边栏台词") {
            shelf.toggleTextLayout()
            shelf.closePanel()
          }.accessibilityIdentifier("text-placement")
          Button("存图") {
            shelf.closePanel()
            shelf.exportOriginal()
          }.disabled(shelf.exporting)
          Button(shelf.dialogueHidden ? "显示台词" : "隐藏台词") {
            shelf.closePanel()
            shelf.toggleDialogue()
          }.disabled(shelf.stopped).accessibilityIdentifier("menu-dialogue")
          Button("隐藏全部") {
            shelf.closePanel()
            shelf.toggleHidden()
          }.disabled(shelf.stopped)
          Button("倍速 " + shelf.prefs.rateLabel) { shelf.cycleSpeed() }.accessibilityIdentifier("menu-rate")
          Button("返回标题") { request(.title) }.accessibilityIdentifier("return-home")
          Button("继续游戏") { shelf.dismissPanels() }.accessibilityIdentifier("panel-done")
          ForEach([ConfirmationKind.rewind,.cut,.jump,.warp]) { operation in
            Button(operation.title) { request(operation) }
              .disabled(shelf.stopped && operation != .rewind)
              .accessibilityIdentifier("nav-"+operation.rawValue)
          }
          if shelf.readingMemory {
            Button("退出回想") { request(.memory) }.accessibilityIdentifier("end-recall")
          }
          Button("结束本次游戏") { request(.exit) }.accessibilityIdentifier("finish-session")
        }
        .buttonStyle(
          SlateButtonStyle(height: layout.phone ? 44 : 52, pointSize: layout.phone ? 15 : 18))
        }.frame(maxHeight:min(layout.height-75,layout.phone ? 320:390))
      }
      .padding(12).background(StoneBackdrop(skin: skin))
      .modifier(Beveled(metallic: true))
      .frame(width: min(layout.width * 0.90, 795))
      .allowsHitTesting(confirm == nil).accessibilityHidden(confirm != nil)
      if let which = confirm {
        GameConfirm(
          skin:skin,title:which.title+"？",detail:summary(which),accept:"确定"
        ) {
          apply(which)
          confirm = nil
        } cancel: {
          confirm = nil
        }
      }
    }
  }
}

@MainActor
private struct OriginalHistory: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  var body: some View {
    let rows = shelf.engine?.trail ?? []
    let current = shelf.line
    return ZStack {
      VStack(spacing: 0) {
        HStack {
          GoldScript(text: "台词回看", size: 19, spacing: 2)
          Text(shelf.historyFeedback).lineLimit(1).minimumScaleFactor(0.66)
            .font(Antique.type(15)).foregroundColor(.white)
            .accessibilityIdentifier("history-feedback").accessibilityValue(Text(shelf.historyValue))
          Spacer()
          Button("返回") { shelf.closePanel() }.buttonStyle(SlateButtonStyle())
            .frame(width: 80).accessibilityIdentifier("panel-done")
        }
        .padding(.leading, 10).background(StoneBackdrop(skin: skin))
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              if rows.isEmpty && current == nil {
                Text("当前没有更早的台词。").foregroundColor(Antique.ivory).padding(23)
              }
              ForEach(rows.indices, id: \.self) { i in
                if let choices = rows[i].choiceLabels {
                  Button("回到选项 · " + choices.joined(separator: " / ")) { shelf.rewind(i) }
                    .buttonStyle(SlateButtonStyle()).id(i)
                    .accessibilityIdentifier("rewind-choice-\(i)")
                } else if let line = shelf.index?.line(rows[i].lineID) {
                  historyRow(line, i).id(i)
                }
              }
              if let current { historyRow(current, nil).id(rows.count) }
            }
          }
          .onAppear {
            if current != nil { proxy.scrollTo(rows.count, anchor: .bottom) }
            else if let i = rows.indices.last { proxy.scrollTo(i, anchor: .bottom) }
          }
          .background {
            if let image = skin.crop("history", 5, 34, 975, 511) {
              Image(uiImage: image).resizable()
            } else {
              StoneBackdrop(skin: skin)
            }
          }
        }
      }
      .modifier(Beveled())
      .frame(
        width: layout.width, height: layout.height)
    }
  }

  private func historyText(_ line: Dialogue) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      let name = line.speaker(in: shelf.prefs.subtitles)
      if !name.isEmpty { GoldScript(text: name, size: 16, spacing: 1.5) }
      Text(line.primary(in: shelf.prefs.subtitles))
        .font(Font(shelf.prefs.dialogueTypeface(CGFloat(shelf.prefs.textSize))))
        .foregroundColor(.white)
      if let second = line.secondary(in: shelf.prefs.subtitles) {
        Text(second).foregroundColor(Antique.ivory).font(.system(size: 15, design: .serif))
      }
    }.multilineTextAlignment(.leading)
      .fixedSize(horizontal:false,vertical:true)
      .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
      .contentShape(Rectangle())
  }

  private func historyRow(_ line: Dialogue, _ offset: Int?) -> some View {
    let suffix = offset.map { String($0) } ?? "current"
    let active = shelf.previewing && shelf.soundingID == line.id
    return HStack(spacing: 9) {
      if line.voice?.clean != nil {
        Button { shelf.replay(line) } label: { historyText(line) }
          .buttonStyle(.plain)
          .accessibilityIdentifier("history-line-" + suffix)
          .accessibilityHint("重播这句配音")
        Button { shelf.replay(line) } label: {
          HStack(spacing: 4) {
            Image(systemName: active ? "speaker.wave.2.fill" : "play.fill")
              .font(.system(size: 12))
            Text(active ? "重听" : "重播")
          }
        }
        .buttonStyle(BorderKeyStyle(skin:skin, key:"dock_back",
            size:CGSize(width:layout.phone ? 80 : 102,height:layout.phone ? 50 : 56),
            active:active,gold:active))
        .accessibilityIdentifier("history-replay-" + suffix)
        .accessibilityLabel(active ? "正在播放，点按从头重播" : "重播配音")
      } else {
        historyText(line).accessibilityIdentifier("history-silent-" + suffix)
      }
      if let offset {
        Button("回退") { shelf.rewind(offset) }.buttonStyle(SlateButtonStyle())
          .frame(width: 63).accessibilityIdentifier("rewind-\(offset)")
      } else {
        Text("当前").font(Antique.type(16)).foregroundColor(Antique.gilt)
          .frame(width:63).accessibilityIdentifier("current-transcript")
      }
    }
    .padding(.vertical, 6).padding(.horizontal, 10)
    .overlay(alignment: .bottom) { Color.white.opacity(0.27).frame(height: 0.65) }
  }
}

@MainActor
private struct OriginalLibrary: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var group = 0
  @State private var pending: SceneBook?
  private var supportsRecall: Bool { shelf.index?.recalls.isEmpty == false }
  private var inRecall: Bool { supportsRecall && shelf.recallGroup != nil }
  private var recalls: [RecallItem] {
    guard let index=shelf.index else { return [] }
    let query=search.trimmingCharacters(in:.whitespacesAndNewlines)
    return (index.story.theme?.recalls ?? []).filter { item in
      if let group=shelf.recallGroup?.clean, group != item.group { return false }
      if query.isEmpty || item.group.localizedCaseInsensitiveContains(query) ||
          String(item.number)==query { return true }
      return item.chapters.contains { chapter in
        guard let number=index.sceneNumbers[chapter] else { return false }
        return index.story.scenes[number].title(in:shelf.prefs.subtitles).localizedCaseInsensitiveContains(query)
      }
    }
  }
  @State private var search = ""
  private var groups: [String] {
    guard let index = shelf.index else { return ["全部"] }
    if !index.sections.isEmpty { return ["全部"] + index.sections + ["已读"] }
    return index.additionalPC == nil ? ["全部","已读"] : ["全部","主篇","追加篇","已读"]
  }
  private var scenes: [SceneBook] {
    guard let index = shelf.index else { return [] }
    let labels=groups
    return index.story.scenes.filter { scene in
      if !search.isEmpty && !scene.title.localizedCaseInsensitiveContains(search)
        && !scene.id.localizedCaseInsensitiveContains(search)
      {
        return false
      }
      if group == 0 || !labels.indices.contains(group) { return scene.included }
      if group == labels.count-1 { return scene.lines.contains { shelf.visited.contains($0.id) } }
      if !index.sections.isEmpty { return scene.section?.clean == labels[group] }
      let pc = index.entries[scene.id]
      let extra = pc.map { $0 >= (index.additionalPC ?? Int.max) } ?? false
      return group == 2 ? extra : !extra && scene.included
    }
  }
  var body: some View {
    ZStack {
      OriginalBackground(skin: skin, key: "library")
      VStack(spacing: 4) {
        HStack(spacing: 4) {
          if supportsRecall {
            Button(inRecall ? "章节目录" : "原版回想") {
              shelf.recallGroup=inRecall ? nil : ""
              group=0
              search=""
            }
            .buttonStyle(FileButtonStyle(skin:skin))
            .frame(width:103)
            .accessibilityIdentifier("recall-toggle")
          }
          if inRecall {
            Menu {
              Button("全部角色") { shelf.recallGroup="" }
              ForEach(shelf.index?.recallGroups ?? [], id: \.self) { name in
                Button(name) { shelf.recallGroup=name }
              }
            } label: {
              Label(shelf.recallGroup?.clean ?? "全部角色",systemImage:"person.2.fill")
                .font(Antique.type(16)).lineLimit(1).minimumScaleFactor(0.77)
                .foregroundColor(Antique.ivory)
                .frame(minWidth:108,minHeight:44).padding(.horizontal,6)
                .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
            }.accessibilityIdentifier("recall-groups")
          } else if groups.count <= (supportsRecall && layout.width < 760 ? 3 : 5) {
            ForEach(groups.indices, id: \.self) { i in groupButton(i) }
          } else {
            Menu {
              ForEach(groups.indices, id: \.self) { i in
                Button(groups[i]) { group = i }
              }
            } label: {
              Text(groups.indices.contains(group) ? groups[group] : "全部")
                .frame(minWidth:110,minHeight:44).background(StoneBackdrop(skin:skin))
            }
          }
          TextField("搜索章节", text: $search).accessibilityIdentifier("chapter-search")
            .textInputAutocapitalization(.never).disableAutocorrection(true)
            .padding(.horizontal, 8).frame(minWidth: 103, minHeight: 39)
            .background(StoneBackdrop(skin: skin)).modifier(Beveled(inset: true))
          Button("返回") { shelf.closePanel() }
            .buttonStyle(FileButtonStyle(skin: skin)).accessibilityIdentifier("panel-done")
        }
        ScrollViewReader { proxy in
          ScrollView {
            LazyVGrid(
              columns: [GridItem(.adaptive(minimum: layout.phone ? 235 : 292), spacing: 6)],
              spacing: 5
            ) {
              if inRecall {
                ForEach(recalls) { item in recallRow(item).id(item.id) }
              } else {
                ForEach(scenes) { chapter in
                  row(chapter).id(chapter.id)
                }
              }
            }
          }
          .onAppear {
            if inRecall, let key=shelf.recallFocus { proxy.scrollTo(key,anchor:.center) }
            else if let key = shelf.scene?.id { proxy.scrollTo(key, anchor: .center) }
          }
        }
      }.padding(.horizontal, layout.width * 0.036).padding(.vertical, 8)
        .accessibilityHidden(pending != nil)
      if let chapter = pending {
        GameConfirm(
          skin: skin, title: "进入「\(chapter.displayTitle)」？",
          detail: "将以新进度进入该章节。要接续已有分支，请读取存档。", accept: "进入"
        ) {
          shelf.beginChapter(chapter)
        } cancel: {
          pending = nil
        }
      }
    }
  }

  private func recallRow(_ item: RecallItem) -> some View {
    let titles=item.chapters.compactMap { key -> String? in
      guard let index=shelf.index, let n=index.sceneNumbers[key] else { return nil }
      return index.story.scenes[n].title(in:shelf.prefs.subtitles)
    }
    return Button { shelf.beginRecall(item) } label: {
      HStack(spacing:9) {
        VStack(alignment:.leading,spacing:3) {
          Text(item.group + "  " + String(format:"%02d",item.number))
            .font(Antique.type(14)).foregroundColor(Antique.gilt)
          Text(titles.joined(separator:"  ›  "))
            .font(Antique.type(layout.phone ? 16 : 18)).foregroundColor(.white)
            .lineLimit(2).minimumScaleFactor(0.8)
        }
        Spacer(minLength:2)
        Image(systemName:"play.fill").foregroundColor(Antique.ivory).font(.system(size:15))
      }
      .padding(.horizontal,12).padding(.vertical,7).frame(minHeight:62)
      .background(StoneBackdrop(skin:skin,opacity:0.96))
      .modifier(Beveled(metallic:shelf.recallFocus==item.id)).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityIdentifier("recall-item-"+item.id)
  }

  private func groupButton(_ i: Int) -> some View {
    Button(groups[i]) { group = i }
      .buttonStyle(FileButtonStyle(skin:skin,selected:group == i))
      .accessibilityIdentifier("chapter-group-\(i)")
  }

  private func row(_ chapter: SceneBook) -> some View {
    let canRead = chapter.included && shelf.index?.entries[chapter.id] != nil
    let visited = chapter.lines.reduce(0) { $0 + (shelf.visited.contains($1.id) ? 1 : 0) }
    return Button {
      if shelf.slots[0] == nil || !shelf.prefs.confirm(.general) { shelf.beginChapter(chapter) } else { pending = chapter }
    } label: {
      HStack(spacing: 8) {
        Text(chapter.title(in: shelf.prefs.subtitles)).font(Antique.type(layout.phone ? 16 : 18))
          .foregroundColor(canRead ? .white : Antique.highlight.opacity(0.6))
          .lineLimit(2).minimumScaleFactor(0.74)
        Spacer(minLength: 2)
        Text(canRead ? "\(visited)/\(chapter.lines.count)" : "—")
          .font(.caption.monospacedDigit()).foregroundColor(Antique.gilt)
      }
      .padding(.horizontal, 10).frame(minHeight: 50)
      .background(StoneBackdrop(skin: skin, opacity: 0.96))
      .modifier(Beveled(metallic: shelf.scene?.id == chapter.id))
      .contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(!canRead)
  }
}
