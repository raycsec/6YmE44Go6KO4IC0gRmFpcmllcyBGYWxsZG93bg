import SwiftUI

/// Keep the stage in a landscape coordinate space even when the OS supplies a narrow window.
@MainActor
struct OriginalStage: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  @State private var splash: Int?
  @State private var hasEntered = false

  @State private var cameraRight = false

  var body: some View {
    GeometryReader { area in
      let insets = area.safeAreaInsets
      let screen = CGSize(width: area.size.width + insets.leading + insets.trailing,
                          height: area.size.height + insets.top + insets.bottom)
      let playing = shelf.engine != nil
      let field = Playfield(screen, canvas: playing ? shelf.canvas : .standard,
                            edge: max(insets.leading, insets.trailing), bottom: insets.bottom)
      let layout = ReaderMargins(field, marginText: playing && shelf.prefs.marginText,
                                 cameraRight: cameraRight)
      ZStack {
        OriginalTrim(skin: skin, margins: layout)
        if playing {
          ClassicReader(skin: skin, margins: layout)
            .frame(width: layout.scene.width, height: layout.scene.height)
            .clipped()
            .position(x: layout.scene.midX, y: layout.scene.midY)
            .allowsHitTesting(shelf.panel == nil && splash == nil)
            .accessibilityHidden(shelf.panel != nil || splash != nil)
          if layout.separate && !shelf.stopped && shelf.panel == nil && splash == nil {
            OutsideControls(skin: skin, margins: layout)
          }
        } else {
          inPanel(layout.scene) { art in ClassicCover(skin: skin, layout: art) }
            .allowsHitTesting(shelf.panel == nil && splash == nil && !shelf.resumePrompt)
            .accessibilityHidden(shelf.panel != nil || splash != nil || shelf.resumePrompt)
        }
        // Keep the menu mounted underneath its subpanels. Returning restores
        // the same scroll offset on a compact landscape display.
        if shelf.menuInPath {
          let box = Playfield(screen, edge:max(insets.leading,insets.trailing), bottom:insets.bottom)
          ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture { shelf.dismissPanels() }
            inPanel(box.scene) { art in OriginalPanels(skin: skin, panel: .menu, layout: art) }
          }
          .frame(width:screen.width,height:screen.height)
          .allowsHitTesting(shelf.panel == .menu)
          .accessibilityHidden(shelf.panel != .menu)
          .opacity(shelf.panel == .menu ? 1 : 0)
        }
        if let panel = shelf.panel, panel != .works && panel != .menu {
          let box = Playfield(screen, edge:max(insets.leading,insets.trailing), bottom:insets.bottom)
          inPanel(box.scene) { art in OriginalPanels(skin: skin, panel: panel, layout: art) }
        } else if shelf.resumePrompt, let prior = shelf.slots[0] {
          resumeQuestion(prior)
        } else if let page = splash {
          inPanel(layout.scene) { _ in
            if page == 4, let intro = skin.intro, let url = skin.introURL {
              FilmPlayer(film:intro,url:url) { splash = nil }
            } else { splashPage(page) }
          }
        }
      }
      .frame(width:screen.width, height:screen.height)
      .position(x:screen.width/2 - insets.leading, y:screen.height/2 - insets.top)
    }
    .environment(\.localArt, skin)
    .statusBarHidden(true)
    .onAppear {
      updateRotation()
      if !hasEntered && !shelf.resumePrompt && skin.original && shelf.engine == nil && skin.image("splash1") != nil {
        splash = 1
      }
      hasEntered = true
    }
    .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
      updateRotation()
      DispatchQueue.main.asyncAfter(deadline:.now() + 0.48) { updateRotation() }
    }
    .onChange(of: shelf.engine != nil) { entered in
      if entered { splash = nil }
    }
  }

  private func updateRotation() {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first {
      $0.activationState == .foregroundActive
    } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    if let direction = scene?.interfaceOrientation, direction.isLandscape {
      cameraRight = direction == .landscapeLeft
    }
  }

  private func inPanel<V: View>(_ bounds: CGRect,
                                @ViewBuilder content: (StageLayout) -> V) -> some View {
    let fitting = CanvasSpec.standard.fit(in: bounds.size)
    let width = max(568, fitting.width)
    let art = StageLayout(CGSize(width: width, height: width * 9 / 16))
    return content(art)
      .frame(width:art.width,height:art.height).clipped()
      .scaleEffect(min(1, fitting.width / width))
      .frame(width:fitting.width, height:fitting.height)
      .position(x:bounds.midX,y:bounds.midY)
  }

  private func resumeQuestion(_ save: Bookmark) -> some View {
    ZStack {
      Color.black.opacity(0.65)
      VStack(spacing:12) {
        GoldScript(text:"上次读到这里",size:23,spacing:3)
        Text(save.place?.clean ?? save.title)
          .font(Antique.type(17)).foregroundColor(Antique.ivory)
        Text(save.clockText)
          .font(.system(size:15).monospacedDigit()).foregroundColor(.white)
        Text(save.preview).font(Antique.type(15)).foregroundColor(.white)
          .multilineTextAlignment(.center).lineLimit(2)
        HStack(spacing:5) {
          if !save.cursor.ended && save.cursor.unavailable != true {
            Button("继续上次") { shelf.chooseResume(true) }.accessibilityIdentifier("resume-auto")
          }
          Button("重新开始") { shelf.chooseResume(false) }.accessibilityIdentifier("restart-new")
          Button("存档管理") { shelf.showSlots(writing:false) }.accessibilityIdentifier("archive-list")
          Button("标题") { if shelf.preserveSession() { shelf.resumePrompt = false } }
        }.buttonStyle(SlateButtonStyle())
      }
      .padding(15).background(StoneBackdrop(skin:skin))
      .modifier(Beveled(metallic:true)).frame(maxWidth:540)
    }.accessibilityAddTraits(.isModal)
  }

  private func splashPage(_ page: Int) -> some View {
    Button {
      splash = nil
    } label: {
      ZStack(alignment: .bottom) {
        OriginalBackground(skin: skin, key: "splash\(page)")
        HStack(spacing: 10) {
          Text(page == 1 ? "本作纯属虚构，与现实中的团体、地名和设施无关。" : (page == 2 ? "现实中模仿本作的行为可能触犯法律，请勿模仿。" : ""))
            .font(Antique.type(16)).foregroundColor(.white)
          Spacer(minLength: 3)
          Text("跳过  〉").font(Antique.type(16)).foregroundColor(Antique.ivory)
        }
        .padding(.horizontal, 15).frame(minHeight: 44).background(Color.black.opacity(0.82))
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityIdentifier("skip-intro")
    .task(id: page) {
      do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
      guard !Task.isCancelled, splash == page else { return }
      splash = page < 3 ? page + 1 : (skin.introURL != nil ? 4 : nil)
    }
  }
}

private struct CoverEntry: Identifiable {
  let id: String
  let label: String
  let english: String
  let image: String
  init(_ id: String, _ label: String, _ english: String, _ image: String) {
    self.id = id
    self.label = label
    self.english = english
    self.image = image
  }
}

@MainActor
struct ClassicCover: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var askRestart = false
  @State private var guidance = false

  private var mayContinue: Bool {
    guard let cursor = shelf.slots[0]?.cursor else { return false }
    return !cursor.ended && cursor.unavailable != true
  }

  private var entries: [CoverEntry] {
    var items: [CoverEntry] = []
    if mayContinue { items.append(CoverEntry("resume", "继续游戏", "Continue", "new")) }
    items.append(CoverEntry("new", "开始游戏", "New Game", "new"))
    items.append(CoverEntry("load", "读取存档", "Load Game", "load"))
    items.append(CoverEntry("settings", "游戏设定", "Configuration", "config"))
    items.append(CoverEntry("chapters", "年代记", "Chronicle", "chronicle"))
    if shelf.index?.additionalPC != nil {
      items.append(CoverEntry("extra", "追加篇", "Addition", "additional"))
    }
    if !mayContinue { items.append(CoverEntry("manage", "资源管理", "Library", "exit")) }
    return items
  }

  var body: some View {
    let grid = CoverGrid(layout,profile:skin.cover,entries:entries.count)
    let columns = Array(
      repeating: GridItem(.fixed(grid.buttonWidth), spacing: 4), count: grid.columns)
    return ZStack(alignment: .topLeading) {
      if let title = skin.title {
        Image(uiImage: title).resizable().scaledToFit()
          .frame(width: layout.width, height: layout.height)
          .accessibilityLabel(shelf.index?.story.title ?? "标题画面")
      } else {
        // The public simulator fixture has no user art.
        Color.black
        GoldScript(
          text: shelf.index?.story.title ?? "Fairies", size: layout.height * 0.12, spacing: 4
        )
        .position(x: layout.width * 0.29, y: layout.height * 0.23)
      }
      if skin.title != nil {
        HStack(spacing: 10) {
          GoldScript(
            text: shelf.index?.story.title ?? "", size: max(15, layout.height * 0.037), spacing: 4)
          GoldScript(
            text: shelf.index?.story.subtitle ?? "", size: max(10, layout.height * 0.019),
            spacing: 1, roman: true)
        }
        .position(x: skin.cover == nil ? layout.width * 0.294 : grid.x + grid.width / 2, y: grid.captionY)
      }
      LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
        ForEach(entries) { item in
          Button {
            activate(item.id)
          } label: {
            VStack(spacing: 0) {
              GoldScript(
                text: skin.name(item.id, item.label), size: min(36, grid.row * (item.id == "load" ? 0.49 : 0.465)),
                spacing: layout.phone ? 3 : 9)
              GoldScript(
                text: item.english, size: max(10, grid.row * 0.215), spacing: 0.7,
                roman: true)
            }
            .frame(maxWidth: .infinity)
          }
          .buttonStyle(StripStyle(skin: skin, key: item.image, height: grid.row))
          .accessibilityIdentifier(item.id == "new" ? "start" : item.id)
          .accessibilityLabel(skin.name(item.id, item.label))
        }
      }
      .frame(width: grid.width)
      .offset(x: grid.x, y: grid.y)
      if !skin.guide.isEmpty {
        Button {
          guidance = true
        } label: {
          GoldScript(text:"操作说明",size:max(16,min(24,grid.row*0.40)),spacing:3)
            .frame(maxWidth:.infinity,minHeight:44)
        }
        .buttonStyle(StripStyle(skin:skin,key:"manual",height:max(44,grid.row*0.85)))
        .frame(width:layout.width*0.263)
        .position(x:layout.width*0.826, y:layout.height-max(31,grid.row*0.58))
        .accessibilityIdentifier("show-guide")
      }
      if guidance {
        ReadingGuide(skin:skin,layout:layout) { guidance = false }
      }
    }
    .frame(width: layout.width, height: layout.height)
    .alert("从头开始？", isPresented: $askRestart) {
      Button("取消", role: .cancel) {}
      Button("开始游戏") { shelf.start() }
    } message: {
      Text("当前进度会先单独归档，已有存档都会保留。")
    }
  }

  private func activate(_ id: String) {
    shelf.haptic()
    switch id {
    case "resume": shelf.load(0)
    case "new": if mayContinue && shelf.prefs.confirm(.general) { askRestart = true } else { shelf.start() }
    case "extra": if let pc = shelf.index?.additionalPC { shelf.start(pc) }
    case "load": shelf.showSlots(writing: false)
    case "chapters": shelf.show(.chronicle)
    case "settings": shelf.show(.settings)
    case "manage": shelf.show(.manage)
    default: break
    }
  }
}

/// Use each source row's own edges and pressed state. Only the lettered centre is replaced.
struct StripStyle: ButtonStyle {
  let skin: ClassicSkin
  let key: String
  let height: CGFloat
  func makeBody(configuration: Configuration) -> some View {
    let manual = key == "manual"
    let x = configuration.isPressed ? (manual ? 992 : 1392) : 0
    return configuration.label
      .frame(height: height * 0.89)
      .background {
        if manual, let a = skin.crop(key,x,0,52,56), let b = skin.crop(key,x+452,0,44,56) {
          GeometryReader { box in
            HStack(spacing:0) {
              Image(uiImage:a).resizable().frame(width:box.size.width*0.17)
              StoneBackdrop(skin:skin)
              Image(uiImage:b).resizable().frame(width:box.size.width*0.17)
            }
          }
        } else if let left = skin.crop(key, x, 0, 202, 56),
          let centre = skin.crop(key, x + 202, 0, 14, 56),
          let right = skin.crop(key, x + 426, 0, 270, 56)
        {
          GeometryReader { geo in
            HStack(spacing: 0) {
              Image(uiImage: left).resizable().frame(width: geo.size.width * 0.287)
              Image(uiImage: centre).resizable().frame(width: geo.size.width * 0.332)
              Image(uiImage: right).resizable().frame(width: geo.size.width * 0.381)
            }
          }
        } else {
          StoneBackdrop(skin: skin)
        }
      }
      .overlay(alignment: .top) { Color.white.opacity(0.36).frame(height: 0.7) }
      .overlay(alignment: .bottom) { Color.black.opacity(0.73).frame(height: 1) }
      .frame(height: max(44, height))
      .contentShape(Rectangle())
  }
}
