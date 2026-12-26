import SwiftUI

/// Keep a movable iPad window's title and rotated home edge outside both
/// side rails. A full-screen phone can still use the space around its sensor.
private struct ReaderSurface {
  let size:CGSize
  let safeAreaInsets:EdgeInsets

  init(_ size:CGSize, insets:EdgeInsets, pad:Bool, canvas:CanvasSpec) {
    self.size=size
    guard pad, size.width>0, size.height>0,
          insets.top>0 || insets.leading>0 || insets.trailing>0 else {
      safeAreaInsets=insets
      return
    }
    let whole=CGSize(width:size.width+insets.leading+insets.trailing,
                     height:size.height+insets.top+insets.bottom)
    let original=Playfield(whole,canvas:canvas,edge:max(insets.leading,insets.trailing),
                           bottom:insets.bottom,top:insets.top)
    safeAreaInsets=original.dock == .sides ? EdgeInsets() : insets
  }
}

/// Keep the stage in a landscape coordinate space even when the OS supplies a narrow window.
@MainActor
struct OriginalStage: View {
  @EnvironmentObject private var shelf: Shelf
  @EnvironmentObject private var pads: ReaderGamepads
  let skin: ClassicSkin
  @State private var splash: Int?
  @State private var launchKey: String?
  @State private var hasEntered = false
  @State private var guideVisible = false

  @State private var cameraRight = false

  var body: some View {
    GeometryReader { proxy in
      let area=ReaderSurface(proxy.size,insets:proxy.safeAreaInsets,
                             pad:UIDevice.current.userInterfaceIdiom == .pad,
                             canvas:shelf.engine == nil ? .standard : shelf.canvas)
      let insets = area.safeAreaInsets
      let screen = CGSize(width: area.size.width + insets.leading + insets.trailing,
                          height: area.size.height + insets.top + insets.bottom)
      let playing = shelf.engine != nil
      let field = readerField(screen,edge:max(insets.leading,insets.trailing),bottom:insets.bottom,top:insets.top)
      let layout = ReaderMargins(field, marginText: playing && shelf.prefs.marginText,
                                 cameraRight: cameraRight, reading:playing,
                                 deciding:shelf.stopped, hidden:shelf.hidden)
      ZStack {
        OriginalTrim(skin: skin, margins: layout)
        if playing {
          ClassicReader(skin: skin, margins: layout)
            .frame(width: layout.scene.width, height: layout.scene.height)
            .clipped()
            .position(x: layout.scene.midX + (screen.width - field.screen.width)/2,
                      y: layout.scene.midY + (screen.height - field.screen.height)/2)
            .allowsHitTesting(shelf.panel == nil && splash == nil)
            .accessibilityHidden(shelf.panel != nil || splash != nil)
          if let panel=layout.decision {
            ClassicDecisions(skin:skin)
              .frame(width:panel.width,height:panel.height).clipped()
              .position(x:panel.midX+(screen.width-field.screen.width)/2,
                        y:panel.midY+(screen.height-field.screen.height)/2)
              .allowsHitTesting(shelf.panel==nil && splash==nil)
              .accessibilityHidden(shelf.panel != nil || splash != nil)
          }
          if layout.separate && !shelf.stopped && (shelf.panel == nil || shelf.panel == .appearance) && splash == nil {
            OutsideControls(skin: skin, margins: layout)
              .allowsHitTesting(shelf.panel == nil)
              .accessibilityHidden(shelf.panel != nil)
          }
        } else {
          Group {
            if let picker=shelf.launchSelector {
              LaunchSelectorView(skin:skin,spec:picker)
            } else {
              ClassicCover(skin:skin) { guideVisible=true }
                #if DEBUG && targetEnvironment(simulator)
                .frame(width: ProcessInfo.processInfo.arguments.contains("-ShortNavigation") ? 196:nil,
                       height: ProcessInfo.processInfo.arguments.contains("-ShortNavigation") ? 104:nil)
                #endif
            }
          }
          .frame(width:area.size.width,height:area.size.height)
          .position(x:insets.leading+area.size.width/2,y:insets.top+area.size.height/2)
          .allowsHitTesting(shelf.panel == nil && splash == nil && !shelf.resumePrompt && !guideVisible)
          .accessibilityHidden(shelf.panel != nil || splash != nil || shelf.resumePrompt || guideVisible)
          if guideVisible {
            // The manual always occupies the safe window, independent of the title.
            let safe = StageLayout(area.size,aspect:max(1,area.size.width)/max(1,area.size.height))
            ReadingGuide(skin:skin,layout:safe) { guideVisible = false }
              .frame(width:area.size.width,height:area.size.height)
              .position(x:insets.leading+area.size.width/2,y:insets.top+area.size.height/2)
          }
        }
        // Keep the menu mounted underneath its subpanels. Returning restores
        // the same scroll offset on a compact landscape display.
        if shelf.menuInPath {
          let box = Playfield(screen, edge:max(insets.leading,insets.trailing), bottom:insets.bottom, top:insets.top)
          ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture {
              guard shelf.panel == .menu, !pads.cancelTopPrompt() else { return }
              shelf.closePanel()
            }
            inPanel(box.scene) { art in OriginalPanels(skin: skin, panel: .menu, layout: art) }
          }
          .frame(width:screen.width,height:screen.height)
          .allowsHitTesting(shelf.panel == .menu)
          .accessibilityHidden(shelf.panel != .menu)
          .opacity(shelf.panel == .menu ? 1 : 0)
        }
        if let panel = shelf.panel, panel != .works && panel != .menu {
          if panel == .gallery || panel == .credits || panel == .chronicle || panel == .about || panel == .deskHelp {
            // Give media pages the complete safe viewport. The picture and
            // edge controls are fitted together once by their own layout.
            let aspect=max(1,area.size.width)/max(1,area.size.height)
            OriginalPanels(skin:skin,panel:panel,layout:StageLayout(area.size,aspect:aspect))
              .frame(width:area.size.width,height:area.size.height).clipped()
              .position(x:insets.leading+area.size.width/2,y:insets.top+area.size.height/2)
          } else {
            let box = Playfield(screen, edge:max(insets.leading,insets.trailing), bottom:insets.bottom, top:insets.top)
            inPanel(box.scene, editsText:panel == .bookmarks || panel == .library) { art in
              OriginalPanels(skin: skin, panel: panel, layout: art)
            }
          }
        } else if shelf.resumePrompt, let prior = shelf.slots[0] {
          resumeQuestion(prior)
        } else if let page = splash {
          Group {
            if page == 4, let intro = skin.intro, let url = skin.introURL {
              FilmPlayer(film:intro,url:url) { splash = nil; shelf.endOpening() }
            } else { splashPage() }
          }
          .frame(width:area.size.width,height:area.size.height)
          .position(x:insets.leading+area.size.width/2,y:insets.top+area.size.height/2)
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
      } else if splash == nil {
        shelf.endOpening()
      }
      hasEntered = true
    }
    .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
      updateRotation()
      DispatchQueue.main.asyncAfter(deadline:.now() + 0.48) { updateRotation() }
    }
    .onChange(of: shelf.engine != nil) { entered in
      if entered {
        stopLaunchVoice()
        guideVisible = false
        splash = nil
      }
    }
    .onDisappear { stopLaunchVoice() }
  }

  private func readerField(_ screen:CGSize, edge:CGFloat, bottom:CGFloat, top:CGFloat) -> Playfield {
    #if targetEnvironment(simulator)
    if shelf.isDemo && shelf.engine != nil &&
        ProcessInfo.processInfo.arguments.contains("-CompactDockProof") {
      // Keep the test scene inside the real safe area, including the notch.
      return Playfield(CGSize(width:320,height:180),canvas:shelf.canvas)
    }
    #endif
    return Playfield(screen,canvas:shelf.engine == nil ? .standard : shelf.canvas,edge:edge,bottom:bottom,top:top)
  }

  private func updateRotation() {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first {
      $0.activationState == .foregroundActive
    } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    if let direction = scene?.interfaceOrientation, direction.isLandscape {
      cameraRight = direction == .landscapeLeft
    }
  }

  private func inPanel<V: View>(_ bounds: CGRect, interactive: Bool = true, title: Bool = false,
                                editsText: Bool = false,
                                @ViewBuilder content: (StageLayout) -> V) -> some View {
    let viewport = PanelViewport(bounds, interactive:interactive, title:title)
    let art = viewport.layout
    let panel = content(art).frame(width:art.width,height:art.height).clipped()
    return Group {
      // Keep the same parent across software-keyboard height changes.
      // Switching branches would recreate the panel and its text field.
      if viewport.scrolls || editsText {
        ScrollView([.horizontal,.vertical]) { panel }
      } else {
        panel
      }
    }
      .frame(width:viewport.visible.width, height:viewport.visible.height)
      .panelVolumeViewport()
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
        Text(save.preview(in:shelf.prefs.subtitles,index:shelf.index))
          .font(Antique.type(15)).foregroundColor(.white)
          .multilineTextAlignment(.center).lineLimit(2)
        HStack(spacing:5) {
          if save.cursor.canContinue {
            Button("继续上次") { shelf.chooseResume(true) }.accessibilityIdentifier("resume-auto")
          }
          Button("重新开始") { shelf.chooseResume(false) }.accessibilityIdentifier("restart-new")
          Button("存档管理") { shelf.showSlots(writing:false) }.accessibilityIdentifier("archive-list")
          Button("标题",action:resumeToTitle).accessibilityIdentifier("resume-title")
        }.buttonStyle(SlateButtonStyle())
      }
      .padding(15).background(StoneBackdrop(skin:skin))
      .modifier(Beveled(metallic:true)).frame(maxWidth:540)
    }.accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { resumeToTitle() }
      .modifier(ReaderBackPrompt(enabled:shelf.alert == nil,modalReturn:true,cancel:resumeToTitle))
  }

  private func resumeToTitle() {
    guard shelf.resumePrompt, shelf.panel == nil, shelf.alert == nil else { return }
    if shelf.preserveSession() { shelf.resumePrompt=false }
  }

  private func playLaunchVoice(on page: Int) {
    // A weighted choice is made only when the logo cue is actually reached.
    guard let theme = shelf.index?.story.theme,
          page == (theme.launchTiming?.card ?? 3), launchKey == nil,
          let key = theme.launchVoices?.randomElement() else { return }
    launchKey = key
    shelf.playSystemVoice(key)
  }

  private func stopLaunchVoice() {
    guard let key = launchKey else { return }
    launchKey = nil
    if shelf.panel == nil, shelf.spokenID == "!" + key { shelf.stopAudition() }
  }

  private func splashPage() -> some View {
    let theme = shelf.index?.story.theme
    let count = theme?.launchTiming?.holdsMS.count ?? theme?.presentation?.openingMS.count ?? 3
    let keys = (0..<count).map { "splash\($0+1)" }
    return OriginalSlideshow(skin:skin,keys:keys,opening:true,onCard:{ page in
      playLaunchVoice(on:page)
    }) {
      stopLaunchVoice()
      if skin.introURL != nil && skin.intro != nil { splash = 4 }
      else { splash=nil; shelf.endOpening() }
    }
  }
}

/// The image atlas is a visual reference. Activation belongs to the two
/// rails so a tap to restore the picture cannot change a saved choice.
private struct LaunchSelectorView: View {
  @EnvironmentObject private var shelf:Shelf
  let skin:ClassicSkin
  let spec:ControlAtlas.LaunchChoice
  @State private var selected=0
  @State private var preview:Int?
  @State private var hidden=false
  @State private var textHidden=false
  @State private var sheet:Sheet?
  @State private var highlight:UIImage?
  private struct Sheet {
    let selection:Int
    let original:UIImage
    let clean:UIImage
  }

  private var language:SubtitleLanguage { shelf.prefs.subtitles }
  private var source:CGSize { CGSize(width:CGFloat(spec.width),height:CGFloat(spec.height)) }
  private var key:String { spec.items[selected].plate }
  private var background:String { skin.pictureText[key]?.background ?? key }
  private var ready:Bool { sheet?.selection == selected }

  var body:some View {
    ArtworkMenu(skin:skin,source:source,counts:(spec.items.count,5),hidden:hidden) {
      ZStack {
        Antique.night
        if let sheet, ready {
          Image(uiImage:(hidden || textHidden) ? sheet.clean : sheet.original)
            .resizable().scaledToFit()
          if !hidden, !textHidden, let hover=preview, hover != selected,
             spec.items.indices.contains(hover), let highlight {
            let area=spec.items[hover].area
            Image(uiImage:highlight).resizable().scaledToFit().mask {
              GeometryReader { bounds in
                let x=bounds.size.width/source.width, y=bounds.size.height/source.height
                Rectangle()
                  .frame(width:CGFloat(area[2])*x,height:CGFloat(area[3])*y)
                  .offset(x:CGFloat(area[0])*x,y:CGFloat(area[1])*y)
              }
            }
            .allowsHitTesting(false)
          }
        } else { ProgressView().tint(.white) }
      }
      .contentShape(Rectangle()).onTapGesture { if ready { hidden.toggle() } }
      .accessibilityElement(children:.ignore)
      .accessibilityLabel(label(selected))
      .accessibilityIdentifier("launch-picture")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { if ready { hidden.toggle() } }
    } leading: { cell in
      ForEach(spec.items.indices,id:\.self) { index in
        Button(label(index)) {
          guard index != selected else { return }
          shelf.haptic()
          preview=nil
          selected=index
        }
        .buttonStyle(LaunchStyle(skin:skin,index:index,active:selected==index,
                                 height:cell.height,preview:$preview))
        .frame(width:cell.width,height:cell.height).contentShape(Rectangle())
        .accessibilityIdentifier("launch-option-\(index)")
        .accessibilityAddTraits(index == selected ? .isSelected : [])
      }
    } trailing: { cell in
      Button(language.ui("开始游戏","開始")) {
        guard ready else { return }
        shelf.start(launchValue:selected)
      }
      .buttonStyle(ThirdButtonStyle(skin:skin,key:"new",height:cell.height))
      .frame(width:cell.width,height:cell.height)
      .disabled(!ready).accessibilityIdentifier("launch-confirm")
      Button(language.ui("返回标题","タイトルへ")) { shelf.cancelLaunchSelection() }
        .buttonStyle(ThirdButtonStyle(skin:skin,key:"dock_title",height:cell.height))
        .frame(width:cell.width,height:cell.height)
        .accessibilityIdentifier("launch-cancel")
      ArtworkTools(skin:skin,key:background,prefix:"launch",size:cell,ready:ready,
                   textHidden:$textHidden,hidden:$hidden)
    }
    .accessibilityAddTraits(.isModal)
    .modifier(ReaderBackPrompt(enabled:!hidden) { shelf.cancelLaunchSelection() })
    .modifier(ReaderBackPrompt(enabled:hidden) { hidden=false })
    .task(id:selected) { await load(selected) }
  }

  private func label(_ index:Int) -> String {
    let name=spec.items[index].label
    let japanese=["默认服装":"通常衣装","比基尼":"ビキニ","内衣":"下着","舞娘装":"踊り子衣装"]
    return language.ui(name,japanese[name] ?? name)
  }

  private func load(_ request:Int) async {
    let option=spec.items[request]
    let cleanKey=skin.pictureText[option.plate]?.background ?? option.plate
    highlight=nil
    let original=await skin.instructionImage(option.plate)
    guard !Task.isCancelled, selected==request else { return }
    let clean:UIImage?
    if cleanKey==option.plate { clean=original }
    else { clean=await skin.instructionImage(cleanKey) }
    guard !Task.isCancelled, selected==request else { return }
    guard let original, let clean else {
      shelf.cancelLaunchSelection()
      shelf.showNote("服装选择画面读取失败")
      return
    }
    sheet=Sheet(selection:request,original:original,clean:clean)
    let other=await skin.instructionImage(option.active)
    if !Task.isCancelled && selected==request { highlight=other }
  }
}

private struct LaunchStyle:ButtonStyle {
  let skin:ClassicSkin
  let index:Int
  let active:Bool
  let height:CGFloat
  @Binding var preview:Int?
  @State private var hover=false

  func makeBody(configuration:Configuration) -> some View {
    let emphasized=configuration.isPressed || hover
    return ThirdControlLabel(skin:skin,key:"config",pressed:configuration.isPressed,active:active,
                             height:height,point:16,label:configuration.label)
      .onHover { hover=$0 }
      .onChange(of:emphasized) { on in
        if on { preview=index }
        else if preview==index { preview=nil }
      }
      .onDisappear { if preview==index { preview=nil } }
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
  let openGuide: () -> Void
  @State private var askRestart = false
  @State private var confirmRestart = false
  @State private var confirmEnd = false
  @State private var finishedSession = false

  private var mayContinue: Bool {
    shelf.slots[0]?.cursor.canContinue == true
  }

  @State private var hidden=false
  @State private var textHidden=false
  private struct TitleLoad:Hashable {
    let skin:ObjectIdentifier
    let key:String
    let attempt:Int
  }
  @State private var titleRetry=0
  @State private var loadedTitle:TitleLoad?
  @State private var failedTitle:TitleLoad?
  @State private var clean:UIImage?

  private var titleLoad:TitleLoad { TitleLoad(skin:ObjectIdentifier(skin),key:titleKey,attempt:titleRetry) }
  private var titleReady:Bool { titleKey=="title" || (loadedTitle==titleLoad && clean != nil) }
  private func toggleTitle() {
    if hidden || titleReady { hidden.toggle() }
    else if failedTitle==titleLoad { titleRetry &+= 1 }
  }
  private var titleKey:String { skin.pictureText["title"]?.background ?? "title" }
  private var language:SubtitleLanguage { shelf.prefs.subtitles }
  private var modal:Bool { confirmRestart || confirmEnd || finishedSession || askRestart }

  private var primary:[CoverEntry] {
    if skin.third {
      return ThirdInterface.primaryTitle.map { role in
        CoverEntry(ThirdInterface.titleAction(role),ThirdInterface.titleFallback(role),"",role)
      }
    }
    var items=[CoverEntry]()
    if mayContinue { items.append(CoverEntry("resume","继续游戏","Continue","new")) }
    items.append(CoverEntry("new","开始游戏","New Game","new"))
    items.append(CoverEntry("load","读取存档","Load Game","load"))
    items.append(CoverEntry("settings","游戏设定","Configuration","config"))
    items.append(CoverEntry("chapters","年代记","Chronicle","chronicle"))
    if shelf.index?.additionalPC != nil { items.append(CoverEntry("extra","追加篇","Addition","additional")) }
    return items
  }

  private var secondary:[CoverEntry] {
    if skin.third {
      return ThirdInterface.titleExtras(canResume:mayContinue,extra:shelf.index?.additionalPC != nil)
        .map { CoverEntry($0,ThirdInterface.titleFallback($0),"",$0) }
    }
    var items=[CoverEntry("manage","资源管理","Library","exit")]
    if !skin.guide.isEmpty { items.append(CoverEntry("manual","操作说明","Manual","manual")) }
    return items
  }

  var body:some View {
    let main=primary, auxiliary=secondary
    let title=skin.title
    let asset=title != nil && skin.contains("title")
    return ZStack {
      ArtworkMenu(skin:skin,source:title?.size ?? CanvasSpec.standard.size,
                  counts:(main.count+1,auxiliary.count+(asset ? 3:0)),hidden:hidden) {
        if let title {
          Image(uiImage:titleReady && (hidden || textHidden) ? (clean ?? title) : title)
            .resizable().scaledToFit()
            .contentShape(Rectangle())
            .onTapGesture { toggleTitle() }
            .accessibilityLabel(shelf.index?.story.title ?? "标题画面")
            .accessibilityIdentifier("title-picture")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { toggleTitle() }
        } else {
          Antique.night.overlay {
            GoldScript(text:shelf.index?.story.title ?? "Fairies",size:26,spacing:2)
          }
        }
      } leading: { cell in
        VStack(spacing:1) {
          if !textHidden {
            GoldScript(text:shelf.index?.story.title ?? "Fairies",size:min(23,cell.width/4.8))
            if let subtitle=shelf.index?.story.subtitle, !subtitle.isEmpty {
              GoldScript(text:subtitle,size:min(12,cell.width/8),spacing:0.4,roman:true)
            }
          }
        }
        .frame(width:cell.width,height:cell.height)
        .accessibilityHidden(textHidden)
        ForEach(main) { entry in titleButton(entry,cell:cell) }
      } trailing: { cell in
        ForEach(auxiliary) { entry in titleButton(entry,cell:cell) }
        if asset {
          ArtworkTools(skin:skin,key:titleKey,prefix:"title",size:cell,ready:titleReady,
                       textHidden:$textHidden,hidden:$hidden,
                       retry:failedTitle==titleLoad ? { titleRetry &+= 1 } : nil)
        }
      }
      .allowsHitTesting(!modal)
      .accessibilityHidden(modal)
      .modifier(ReaderBackPrompt(enabled:hidden && !modal && shelf.panel == nil) { hidden=false })
      .task(id:titleLoad) {
        let target=titleLoad
        guard !Task.isCancelled, loadedTitle != target else { return }
        clean=nil
        loadedTitle=nil
        failedTitle=nil
        guard target.key != "title" else { return }
        let result=await skin.instructionImage(target.key)
        guard !Task.isCancelled, titleLoad==target else { return }
        if let result {
          clean=result
          loadedTitle=target
        } else {
          failedTitle=target
          hidden=false
          textHidden=false
        }
      }
      if confirmRestart {
        GameConfirm(skin:skin,operation:.general,title:"从头开始？",
                    detail:"当前进度会先单独归档，已有存档都会保留。",accept:"开始游戏") {
          confirmRestart=false
          shelf.start()
        } cancel: { confirmRestart=false }
      } else if confirmEnd {
        GameConfirm(skin:skin,operation:.exit,title:"结束本次游戏？",
                    detail:"进度和已有存档都会保留。",accept:"结束") {
          confirmEnd=false
          endTitleSession()
        } cancel: { confirmEnd=false }
      } else if finishedSession {
        ZStack {
          Antique.night
          Button("返回标题") {
            finishedSession=false
            shelf.returnHome()
          }.buttonStyle(ThirdButtonStyle(skin:skin,key:"dock_title"))
            .frame(width:190).accessibilityIdentifier("wake-title")
        }
        .accessibilityAddTraits(.isModal)
      }
    }
    .alert("从头开始", isPresented: $askRestart) {
      Button("取消", role: .cancel) {}
      Button("开始游戏") { shelf.start() }
    } message: {
      Text("当前进度会先单独归档，已有存档都会保留。")
    }
  }

  private func titleButton(_ item:CoverEntry,cell:CGSize) -> some View {
    let labels=["new":"はじめから","load":"ロード","settings":"設定",
                "chapters":skin.third ? "おまけ" : "年代記","extra":"追加編",
                "manage":"データ管理","manual":"操作説明","resume":"続きから","exit":"終了"]
    let label=skin.name(skin.third ? item.image:item.id,item.label)
    let japanese=labels[item.id] ?? label
    let full=language.ui(label,japanese)
    let point=min(23,max(14,cell.width/5.8),cell.height*0.39)
    let button=Button { activate(item.id) } label: {
      if skin.third {
        Text(full)
      } else {
        VStack(spacing:0) {
          GoldScript(text:language == .ja ? japanese : label,size:point,spacing:cell.width>=108 ? 2 : 0.5)
          GoldScript(text:language == .both ? japanese : item.english,
                     size:language == .both ? min(14,point*0.82) : min(12,point*0.74),
                     spacing:0.4,roman:language != .both)
        }
        .padding(.horizontal,2).frame(maxWidth:.infinity)
      }
    }
    return Group {
      if skin.third {
        button.buttonStyle(ThirdButtonStyle(skin:skin,key:item.image,height:cell.height,point:point))
      } else {
        button.buttonStyle(StripStyle(skin:skin,key:item.image,height:cell.height))
      }
    }
    .frame(width:cell.width,height:cell.height)
    .contentShape(Rectangle())
    .accessibilityIdentifier(item.id=="new" ? "start" : (item.id=="manual" ? "show-guide":item.id))
    .accessibilityLabel(full)
  }

  private func endTitleSession() {
    guard shelf.preserveSession() else { return }
    shelf.endSession(.exit)
    finishedSession=true
  }

  private func activate(_ id: String) {
    shelf.haptic()
    switch id {
    case "resume":
      guard mayContinue else { return }
      if skin.third { shelf.chooseResume(true) } else { shelf.load(0) }
    case "new":
      if mayContinue && shelf.prefs.confirm(.general) {
        if skin.third { confirmRestart=true } else { askRestart=true }
      } else { shelf.start() }
    case "extra": if let pc = shelf.index?.additionalPC { shelf.start(pc) }
    case "load": shelf.showSlots(writing: false)
    case "chapters": shelf.show(.chronicle)
    case "settings": shelf.show(.settings)
    case "manage": shelf.show(.manage)
    case "exit": if shelf.prefs.confirm(.exit) { confirmEnd=true } else { endTitleSession() }
    case "manual": if skin.guide.isEmpty { shelf.show(.readerHelp) } else { openGuide() }
    default: break
    }
    // SwiftUI Button calls activate only on a completed activation. Start
    // the cue after scene teardown, so an immediate stopAll cannot eat it.
    if skin.third { shelf.playTitleEffect(for:id) }
  }
}

/// Use each source row's own edges and pressed state. Only the lettered centre is replaced.
struct StripStyle: ButtonStyle {
  let skin: ClassicSkin
  let key: String
  let height: CGFloat
  @State private var hovered = false
  func makeBody(configuration: Configuration) -> some View {
    let manual = key == "manual"
    let x = (configuration.isPressed ? 1 : (hovered ? 2 : 0)) * (manual ? 496 : 696)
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
      .contentShape(Rectangle()).onHover { hovered = $0 }
  }
}
