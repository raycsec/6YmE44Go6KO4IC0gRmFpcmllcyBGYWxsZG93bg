import SwiftUI

/// Measured together from a single UIKit window. A rotating scene may hand
/// SwiftUI the new size before delivering updated insets. Never subtract the
/// old measurements from that size, or widen an unrelated split-screen view.
struct ReaderPhoneSpan: Equatable {
    let screen: CGSize
    let side, top, bottom: CGFloat
    let cameraRight: Bool?

    init?(screen:CGSize, phone:Bool, left:CGFloat, right:CGFloat, top:CGFloat, bottom:CGFloat,
          cameraRight:Bool? = nil) {
        let edge=max(left,right)
        guard screen.width.isFinite, screen.height.isFinite, screen.width>screen.height,
              left.isFinite,right.isFinite,top.isFinite,bottom.isFinite,
              left>=0,right>=0,(phone || left==right),screen.width>2*edge,min(top,bottom)>=0,
              screen.height>top+bottom,(edge>0 || bottom>0) else { return nil }
        self.screen=screen
        self.side=edge
        self.top=top
        self.bottom=bottom
        self.cameraRight=phone && edge>0 && top==0 ? cameraRight : nil
    }

    func supports(_ canvas:CanvasSpec) -> Bool {
        Playfield(screen,canvas:canvas,edge:side,bottom:bottom,top:top).dock == .sides
    }

    func expansion(for size:CGSize) -> CGFloat {
        guard abs(size.width-screen.width)<0.25,
              min(abs(size.height-(screen.height-top-bottom)),
                  abs(size.height-(screen.height-top)))<0.25 else { return 0 }
        return side
    }

    func lowerExtension(for size:CGSize) -> CGFloat {
        guard abs(size.width-screen.width)<0.25,
              abs(size.height-(screen.height-top))<0.25 else { return 0 }
        return bottom
    }
}

/// Convert the expanded hosting view back to the original title and panel
/// rectangle, plus a separate media rectangle that owns the home edge.
private struct ReaderSurface {
  let normal:CGRect
  let media:CGRect
  let screen:CGSize
  let center:CGPoint
  let safeAreaInsets:EdgeInsets
  let viewport:MediaViewport
  let lens:Bool?
  var size:CGSize { normal.size }

  init(_ size:CGSize, insets:EdgeInsets, rails:ReaderPhoneSpan?, pad:Bool,
       canvas:CanvasSpec, maximize:Bool) {
    // Accept both proposals SwiftUI makes when a hosting view is inside
    // another layout. Reconstruct the physical stage once from UIKit; never
    // add the system edges to an already full-width or full-height proposal.
    if let rails, !pad, rails.top==0, rails.side>0,
       min(abs(size.width-rails.screen.width),
           abs(size.width-(rails.screen.width-2*rails.side)))<0.75,
       min(abs(size.height-rails.screen.height),
           abs(size.height-(rails.screen.height-rails.bottom)))<0.75 {
      screen=rails.screen
      center=CGPoint(x:size.width/2,y:screen.height/2)
      safeAreaInsets=EdgeInsets(top:0,leading:rails.side,bottom:rails.bottom,trailing:rails.side)
      lens=rails.cameraRight
      viewport=MediaViewport(screen,edge:rails.side,cameraRight:lens,maximize:maximize)
      normal=CGRect(x:rails.side,y:0,width:screen.width-2*rails.side,height:screen.height-rails.bottom)
      media=CGRect(x:viewport.expanded ? 0:normal.minX,y:0,
                   width:viewport.expanded ? screen.width:normal.width,height:screen.height)
      return
    }
    let side=rails?.expansion(for:size) ?? 0
    let lower=rails?.lowerExtension(for:size) ?? 0
    let width=max(0,size.width-2*side)
    let height=max(0,size.height-lower)
    var safe=EdgeInsets(top:insets.top,
                        leading:side>0 ? side : insets.leading,
                        bottom:lower>0 ? lower : insets.bottom,
                        trailing:side>0 ? side : insets.trailing)
    if pad, safe.top>0 || safe.leading>0 || safe.trailing>0 {
      // Movable tablet windows have a title bar. Keep side controls in
      // their original safe coordinates, without discarding the lower edge.
      let full=CGSize(width:width+safe.leading+safe.trailing,height:height+safe.top+safe.bottom)
      if Playfield(full,canvas:canvas,edge:max(safe.leading,safe.trailing),
                   bottom:safe.bottom,top:safe.top).dock == .sides {
        safe=EdgeInsets(top:0,leading:0,bottom:safe.bottom,trailing:0)
      }
    }
    safeAreaInsets=safe
    screen=CGSize(width:width+safe.leading+safe.trailing,height:height+safe.top+safe.bottom)
    center=CGPoint(x:screen.width/2-safe.leading+side,y:screen.height/2-safe.top)
    lens=side>0 ? rails?.cameraRight : nil
    viewport=MediaViewport(screen,edge:max(safe.leading,safe.trailing),cameraRight:lens,maximize:maximize)
    normal=CGRect(x:safe.leading,y:safe.top,width:width,height:height)
    media=CGRect(x:viewport.expanded ? 0 : safe.leading,y:safe.top,
                 width:viewport.expanded ? screen.width : width,height:height+safe.bottom)
  }
}

/// Keep the stage in a landscape coordinate space even when the OS supplies a narrow window.
@MainActor
struct OriginalStage: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  @EnvironmentObject private var pads: ReaderGamepads
  let skin: ClassicSkin
  var phoneRails:ReaderPhoneSpan?
  @State private var splash: Int?
  @State private var launchKey: String?
  @State private var hasEntered = false
  @State private var guideVisible = false
  @State private var menuEdge=MenuEdgeVisit.defaultValue

  @State private var cameraRight = false

  var body: some View {
    GeometryReader { proxy in
      let playing = shelf.engine != nil
      let area=ReaderSurface(proxy.size,insets:proxy.safeAreaInsets,rails:phoneRails,
                             pad:UIDevice.current.userInterfaceIdiom == .pad,
                             canvas:playing ? shelf.canvas : .standard,
                             maximize:shelf.renderer.maximizePicture)
      let insets=area.safeAreaInsets, screen=area.screen
      let normal=area.normal, media=area.media, viewport=area.viewport
      let field=readerField(screen,edge:max(insets.leading,insets.trailing),
                            bottom:playing ? 0 : insets.bottom,top:insets.top)
      let layout = ReaderMargins(field, marginText: playing && shelf.prefs.marginText,
                                 cameraRight:area.lens ?? cameraRight, reading:playing,
                                 deciding:shelf.stopped, hidden:shelf.hidden,viewport:viewport,
                                 hudReserve:playing && shelf.renderer.counter ? shelf.renderer.hudOptions.size.reserve : 0,
                                 hudHeight:shelf.renderer.hudOptions.size.height)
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
          if layout.separate && (!shelf.stopped || shelf.hidden) && (shelf.panel == nil || shelf.panel == .appearance) && splash == nil {
            OutsideControls(skin: skin, margins: layout)
              .allowsHitTesting(shelf.panel == nil)
              .accessibilityHidden(shelf.panel != nil)
          }
        } else {
          let titleCovered = shelf.panel != nil || splash != nil || shelf.resumePrompt || guideVisible
          // Keep the title rails inside the side insets, but center both
          // rails and artwork on the full height of a maximized phone.
          let titleArea = viewport.expanded && shelf.launchSelector == nil
            ? CGRect(x:normal.minX,y:media.minY,width:normal.width,height:media.height)
            : normal
          MediaViewportHost(normal:titleArea,expanded:media,viewport:viewport) { _,_ in
            if let picker=shelf.launchSelector {
              LaunchSelectorView(skin:skin,spec:picker)
            } else {
              ClassicCover(skin:skin, covered:titleCovered) { guideVisible=true }
            }
          }
          .disabled(titleCovered)
          .allowsHitTesting(!titleCovered)
          .accessibilityHidden(titleCovered)
          .coverVolumeRegion(splash != nil || guideVisible)
          if guideVisible {
            MediaViewportHost(normal:normal,expanded:media,viewport:viewport) { size,_ in
              let safe = StageLayout(size,aspect:max(1,size.width)/max(1,size.height))
              ReadingGuide(skin:skin,layout:safe) { guideVisible = false }
            }
          }
        }
        // Keep the menu mounted underneath its subpanels. Returning restores
        // the same scroll offset on a compact landscape display.
        if shelf.menuInPath {
          let box = Playfield(screen, edge:max(insets.leading,insets.trailing), bottom:insets.bottom, top:insets.top)
          let owner=MenuSheet.Visit(shelf), edge=menuEdge
          ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture {
              guard owner.active(shelf,panel:.menu), edge == menuEdge, edge.current,
                    edge.prompting == pads.hasPrompt, !pads.cancelTopPrompt() else { return }
              shelf.closePanel()
            }
            inPanel(box.scene) { art in OriginalPanels(skin: skin, panel: .menu, layout: art) }
          }
          .frame(width:screen.width,height:screen.height)
          .onPreferenceChange(MenuEdgeVisit.self) { menuEdge=$0 }
          .allowsHitTesting(shelf.panel == .menu)
          .accessibilityHidden(shelf.panel != .menu)
          .opacity(shelf.panel == .menu ? 1 : 0)
        }
        if let panel = shelf.panel, panel != .works && panel != .menu {
          if panel == .gallery || panel == .credits || panel == .chronicle || panel == .about || panel == .deskHelp || panel == .music || panel == .manage {
            // Give media pages the complete safe viewport. The picture and
            // edge controls are fitted together once by their own layout.
            MediaViewportHost(normal:normal,expanded:media,viewport:viewport) { size,_ in
              let aspect=max(1,size.width)/max(1,size.height)
              OriginalPanels(skin:skin,panel:panel,layout:StageLayout(size,aspect:aspect))
            }
          } else {
            let box = Playfield(screen, edge:max(insets.leading,insets.trailing), bottom:insets.bottom, top:insets.top)
            inPanel(box.scene, editsText:panel == .bookmarks || panel == .library,
                    editor:panel == .settings || panel == .speakers,media:media,viewport:viewport) { art in
              OriginalPanels(skin: skin, panel: panel, layout: art)
            }
          }
        } else if shelf.resumePrompt, let prior = shelf.slots[0] {
          resumeQuestion(prior,within:normal)
        } else if let page = splash {
          MediaViewportHost(normal:normal,expanded:media,viewport:viewport) { _,_ in
            if page == 0 {
              // Keep title input covered while checking the first card off the UI actor.
              Color.black.overlay { ProgressView().tint(.white) }
                .task(id:ObjectIdentifier(skin)) { await checkOpening() }
            } else if page == 4, let intro = skin.intro, let url = skin.introURL {
              FilmPlayer(film:intro,url:url) { splash = nil; shelf.endOpening() }
            } else { splashPage() }
          }
        }
      }
      .frame(width:screen.width, height:screen.height)
      .position(area.center)
    }
    .environment(\.localArt, skin)
    .statusBarHidden(true)
    .onAppear {
      updateRotation()
      if !hasEntered && !shelf.resumePrompt && skin.original && shelf.engine == nil && shelf.panel == nil && skin.canOpen {
        splash = 0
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

  private func checkOpening() async {
    let ready = await skin.instructionImage("splash1") != nil
    guard !Task.isCancelled, shelf.classic === skin, splash == 0 else { return }
    if ready { splash = 1 }
    else { splash = nil; shelf.endOpening() }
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
                                editsText: Bool = false, editor:Bool = false,
                                media:CGRect? = nil, viewport:MediaViewport = .standard,
                                @ViewBuilder content: @escaping (StageLayout) -> V) -> some View {
    let base = PanelViewport(bounds, interactive:interactive, title:title)
    let normal=CGRect(x:bounds.midX-base.visible.width/2,y:bounds.midY-base.visible.height/2,
                      width:base.visible.width,height:base.visible.height)
    let issue=editor && shelf.currentOutputWarning ? shelf.presentedNotice():nil
    return MediaViewportHost(normal:normal,expanded:media ?? normal,viewport:viewport) { size,active in
      let report=active ? nil : issue
      let height=max(0,size.height-(report == nil ? 0:OutputStopBar.height))
      let art=active ? StageLayout(size,aspect:max(1,size.width)/max(1,size.height))
                     : base.editorLayout(available:height)
      let panel = content(art).frame(width:art.width,height:art.height).clipped()
      VStack(spacing:0) {
        Group {
          // Retain the same scroll owner while opening a media overlay or
          // receiving an audio warning. Do not recreate the underlying page.
          if base.scrolls || editsText {
            ScrollView([.horizontal,.vertical]) { panel }
              .fontChooserViewport(editor && (art.width > size.width || art.height > height)
                                      ? CGSize(width:size.width,height:height) : .zero)
          } else {
            panel
          }
        }
        .frame(width:size.width,height:height)
        .panelVolumeViewport()
        if let report { OutputStopBar(message:report,sheet:nil) }
      }
    }
  }

  private struct ResumeMetrics {
    let width:CGFloat
    let side:CGFloat
    let top:CGFloat
    let gap:CGFloat
    let columns:Int
    let controls:CGFloat
    let scrollTogether:Bool

    init(size:CGSize, canContinue:Bool, wideLabels:Bool) {
      // At minimum scale the longest Japanese label still needs 96 points.
      let caption:CGFloat=wideLabels ? 100 : 64
      let count=canContinue ? 4 : 3
      width=min(540,max(44,size.width))
      side=min(width<300 ? 8:15,max(0,(width-caption)/2))
      let available=width-2*side
      if available >= CGFloat(count)*(caption+5)-5 { columns=count }
      else { columns=available>=2*caption+5 ? 2:1 }
      let rows=(count+columns-1)/columns
      controls=CGFloat(rows*49-5)
      top=size.height<240 ? 6:15
      gap=size.height<240 ? 6:12
      scrollTogether=size.height-2*top-gap-controls < 44
    }
  }

  private func resumeQuestion(_ save: Bookmark, within bounds:CGRect) -> some View {
    // A tap may finish after visiting the archive, even on the same save.
    let visit=MenuSheet.Visit(shelf)
    let active={
      guard shelf.resumePrompt, shelf.panel == nil, shelf.engine == nil,
            shelf.foreground, !shelf.exitCommitted, !shelf.loading, shelf.alert == nil,
            visit == MenuSheet.Visit(shelf), let current=shelf.slots[0] else { return false }
      return SaveBank.sameCard(current,save)
    }
    let resumeToTitle={
      guard active() else { return }
      if shelf.preserveSession() { shelf.resumePrompt=false }
    }
    return ZStack {
      Color.black.opacity(0.65)
      let metrics=ResumeMetrics(size:bounds.size,canContinue:save.cursor.canContinue,wideLabels:uiLanguage != .zh)
      let summary=VStack(spacing:metrics.gap) {
        GoldScript(text:uiLanguage.ui("上次读到这里"),size:uiLanguage == .both && metrics.width<360 ? 17:23,
                   spacing:metrics.width<360 ? 1:3)
        Text(save.place?.clean ?? save.title)
          .font(Antique.type(17)).foregroundColor(Antique.ivory)
        Text(save.clockText)
          .font(.system(size:15).monospacedDigit()).foregroundColor(.white)
        Text(save.preview(in:shelf.prefs.subtitles,index:shelf.index))
          .font(Antique.type(15)).foregroundColor(.white)
          .multilineTextAlignment(.center).lineLimit(2)
      }
      .frame(maxWidth:.infinity).fixedSize(horizontal:false,vertical:true)
      let column=GridItem(.flexible(minimum:44),spacing:5)
      let actions=LazyVGrid(columns:Array(repeating:column,count:metrics.columns),spacing:5) {
        if save.cursor.canContinue {
          Button(uiLanguage.ui("继续上次")) { if active() { shelf.chooseResume(true) } }.accessibilityIdentifier("resume-auto")
        }
        Button(uiLanguage.ui("重新开始")) { if active() { shelf.chooseResume(false) } }.accessibilityIdentifier("restart-new")
        Button(uiLanguage.ui("存档管理")) { if active() { shelf.showSlots(writing:false) } }.accessibilityIdentifier("archive-list")
        Button(uiLanguage.ui("标题"),action:resumeToTitle).accessibilityIdentifier("resume-title")
      }
      .buttonStyle(SlateButtonStyle()).frame(height:metrics.controls)
      Group {
        if metrics.scrollTogether {
          ScrollView(.vertical) {
            VStack(spacing:metrics.gap) { summary; actions }
          }
        } else {
          VStack(spacing:metrics.gap) {
            ViewThatFits(in:.vertical) {
              summary
              ScrollView(.vertical) { summary }
            }
            actions
          }
        }
      }
      .padding(.horizontal,metrics.side).padding(.vertical,metrics.top)
      .frame(width:metrics.width)
      .background(StoneBackdrop(skin:skin))
      .modifier(Beveled(metallic:true)).frame(maxHeight:bounds.height)
      .position(x:bounds.midX,y:bounds.midY)
    }.accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { resumeToTitle() }
      .modifier(ReaderBackPrompt(enabled:shelf.alert == nil,modalReturn:true,allowsBack:active,cancel:resumeToTitle))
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
  @State private var choice=ArtworkSelection()
  @State private var sheet:MenuSheet?
  @State private var failure:MenuSheet.Request?
  @State private var highlight:UIImage?

  private var language:SubtitleLanguage { shelf.prefs.subtitles }
  private var source:CGSize { CGSize(width:CGFloat(spec.width),height:CGFloat(spec.height)) }
  private var key:String { spec.items[selected].plate }
  private var ticket:MenuSheet.Request {
    .init(owner:ObjectIdentifier(skin),key:key,attempt:choice.attempt,artworkVisit:shelf.artworkVisit)
  }
  private var ready:Bool { sheet?.request == ticket }

  var body:some View {
    let count=skin.pictureText[key]==nil ? 4:6
    let target=ticket
    let visit=MenuSheet.Visit(shelf), revision=choice.revision
    let ownsLaunch={
      visit.active(shelf,panel:nil) && choice.revision==revision && target==ticket
    }
    let cancel={
      guard ownsLaunch(), !choice.hidden else { return }
      choice.change { $0.hidden=false }
      shelf.cancelLaunchSelection()
    }
    return ArtworkMenu(skin:skin,source:source,counts:(spec.items.count,count),hidden:choice.hidden) {
      ZStack {
        MenuPicture(skin:skin,key:key,prefix:"launch",label:label(selected),
                    choice:$choice,sheet:$sheet,failure:$failure)
        if ready,!choice.hidden,!choice.original,!choice.textHidden,
           let hover=preview,hover != selected,spec.items.indices.contains(hover),let highlight {
          let area=spec.items[hover].area
          Image(uiImage:highlight).resizable().scaledToFit().mask {
            GeometryReader { bounds in
              let x=bounds.size.width/source.width, y=bounds.size.height/source.height
              Rectangle()
                .frame(width:CGFloat(area[2])*x,height:CGFloat(area[3])*y)
                .offset(x:CGFloat(area[0])*x,y:CGFloat(area[1])*y)
            }
          }
          .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
    } leading: { cell in
      ForEach(spec.items.indices,id:\.self) { index in
        Button(label(index)) {
          guard ownsLaunch(), !choice.hidden, index != selected else { return }
          shelf.haptic()
          preview=nil
          highlight=nil
          sheet=nil
          choice.change { $0.attempt &+= 1 }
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
        guard ownsLaunch(), ready, !choice.hidden else { return }
        choice.change { $0.hidden=false }
        shelf.start(launchValue:selected)
      }
      .buttonStyle(ThirdButtonStyle(skin:skin,key:"new",height:cell.height))
      .frame(width:cell.width,height:cell.height)
      .disabled(!ready).accessibilityIdentifier("launch-confirm")
      Button(language.ui("返回标题","タイトルへ"),action:cancel)
        .buttonStyle(ThirdButtonStyle(skin:skin,key:"dock_title",height:cell.height))
        .frame(width:cell.width,height:cell.height)
        .accessibilityIdentifier("launch-cancel")
      ArtworkTools(skin:skin,key:key,prefix:"launch",size:cell,choice:$choice,sheet:$sheet,failure:$failure)
    }
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
    .modifier(ReaderBackPrompt(enabled:!choice.hidden && !choice.original,allowsBack:ownsLaunch) { cancel() })
    .modifier(ReaderBackPrompt(enabled:!choice.hidden && choice.original,allowsBack:ownsLaunch) { choice.change { $0.original=false } })
    .modifier(ReaderBackPrompt(enabled:choice.hidden,allowsBack:ownsLaunch) { choice.change { $0.hidden=false } })
    .task(id:target) {
      guard !Task.isCancelled,target==ticket else { return }
      highlight=nil
      let active=spec.items[selected].active
      let image=await skin.instructionImage(active)
      guard !Task.isCancelled,target==ticket else { return }
      highlight=image
    }
  }

  private func label(_ index:Int) -> String {
    let name=spec.items[index].label
    let japanese=["默认服装":"通常衣装","比基尼":"ビキニ","内衣":"下着","舞娘装":"踊り子衣装"]
    return language.ui(name,japanese[name] ?? name)
  }

}

private struct LaunchStyle: ReaderControlArt {
  let skin:ClassicSkin
  let index:Int
  let active:Bool
  let height:CGFloat
  @Binding var preview:Int?
  @State private var hover=false

  func paint(configuration:ButtonStyleConfiguration) -> some View {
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
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let covered: Bool
  let openGuide: () -> Void
  @State private var askRestart = false
  @State private var confirmRestart = false
  @State private var confirmEnd = false

  private var mayContinue: Bool {
    shelf.slots[0]?.cursor.canContinue == true
  }

  @State private var choice=ArtworkSelection()
  @State private var sheet:MenuSheet?
  @State private var failure:MenuSheet.Request?
  private var language:SubtitleLanguage { shelf.prefs.subtitles }
  private var modal:Bool { confirmRestart || confirmEnd || shelf.exitCommitted || askRestart }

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
    items.append(CoverEntry("exit","退出游戏","Exit","exit"))
    return items
  }

  var body:some View {
    let main=primary
    let auxiliary = shelf.bundledWorks == nil ? secondary :
      [CoverEntry("works","切换作品","Books",skin.third ? "manage":"exit")] + secondary
    let asset=skin.contains("title")
    let tools=asset ? (skin.pictureText["title"] == nil ? 2:4):0
    // The full-resolution image is decoded by MenuPicture off the main thread.
    let design=skin.pictureText["title"].map { CGSize(width:$0.width,height:$0.height) }
    let size=sheet?.source.size ?? design ?? CanvasSpec.standard.size
    let visit=MenuSheet.Visit(shelf), revision=choice.revision, artwork=shelf.artworkVisit
    let ownsTitle={
      visit.active(shelf,panel:nil) && !modal && choice.revision==revision && artwork==shelf.artworkVisit
    }
    return ZStack {
      ArtworkMenu(skin:skin,source:size,counts:(main.count+1,auxiliary.count+tools),hidden:choice.hidden) {
        if asset {
          if covered || modal {
            // A picture with an accessibility action remains discoverable even
            // when disabled. Draw the cached sheet without its input surface.
            Antique.night.overlay {
              if let sheet, sheet.request == MenuSheet.Request(owner:ObjectIdentifier(skin),
                  key:"title",attempt:choice.attempt,artworkVisit:artwork) {
                sheet.picture(choice,language)
              }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
          } else {
            MenuPicture(skin:skin,key:"title",prefix:"title",label:shelf.index?.story.title ?? uiLanguage.ui("标题画面"),
                        choice:$choice,sheet:$sheet,failure:$failure)
          }
        } else {
          Antique.night.overlay {
            GoldScript(text:shelf.index?.story.title ?? "Fairies",size:26,spacing:2)
          }
        }
      } leading: { cell in
        VStack(spacing:1) {
          if !choice.textHidden {
            GoldScript(text:shelf.index?.story.title ?? "Fairies",size:min(23,cell.width/4.8))
            if let subtitle=shelf.index?.story.subtitle, !subtitle.isEmpty {
              GoldScript(text:subtitle,size:min(12,cell.width/8),spacing:0.4,roman:true)
            }
          }
        }
        .frame(width:cell.width,height:cell.height)
        .accessibilityHidden(choice.textHidden)
        ForEach(main) { entry in titleButton(entry,cell:cell) }
      } trailing: { cell in
        ForEach(auxiliary) { entry in titleButton(entry,cell:cell) }
        if asset {
          if covered || modal {
            // Keep every rail slot, without leaving a shortcut or an accessibility
            // target behind the confirmation or the presented page.
            ForEach(0..<tools,id:\.self) { _ in
              Color.clear.frame(width:cell.width,height:cell.height).accessibilityHidden(true)
            }
          } else {
            ArtworkTools(skin:skin,key:"title",prefix:"title",size:cell,
                         choice:$choice,sheet:$sheet,failure:$failure)
          }
        }
      }
      .disabled(modal)
      .allowsHitTesting(!modal)
      .accessibilityHidden(covered || modal)
      .coverVolumeRegion(modal)
      .modifier(ReaderBackPrompt(enabled:choice.hidden && !modal && shelf.panel == nil,allowsBack:ownsTitle) {
        choice.change { $0.hidden=false }
      })
      .modifier(ReaderBackPrompt(enabled:choice.original && !choice.hidden && !modal && shelf.panel == nil,allowsBack:ownsTitle) {
        choice.change { $0.original=false }
      })
      if confirmRestart {
        GameConfirm(skin:skin,operation:.general,title:uiLanguage.ui("从头开始？"),
                    detail:uiLanguage.ui("当前进度会先单独归档，已有存档都会保留。"),accept:uiLanguage.ui("开始游戏")) {
          confirmRestart=false
          shelf.start()
        } cancel: { confirmRestart=false }
      } else if confirmEnd {
        GameConfirm(skin:skin,operation:.exit,title:uiLanguage.ui("结束本次游戏？"),
                    detail:uiLanguage.ui("保存进度后退出应用，已有存档会保留。"),accept:uiLanguage.ui("结束")) {
          confirmEnd=false
          endTitleSession()
        } cancel: { confirmEnd=false }
      }
    }
    .alert(uiLanguage.ui("从头开始"), isPresented: $askRestart) {
      Button(uiLanguage.ui("取消"), role: .cancel) {}
      Button(uiLanguage.ui("开始游戏")) { shelf.start() }
    } message: {
      Text(uiLanguage.ui("当前进度会先单独归档，已有存档都会保留。"))
    }
  }

  private func titleButton(_ item:CoverEntry,cell:CGSize) -> some View {
    let labels=["new":"はじめから","load":"ロード","settings":"設定",
                "chapters":skin.third ? "おまけ" : "年代記","extra":"追加編",
                "works":"作品選択","manage":"データ管理","manual":"操作説明","resume":"続きから","exit":"終了"]
    let label=item.id == "works" ? item.label : skin.name(skin.third ? item.image:item.id,item.label)
    let japanese=labels[item.id] ?? label
    // The title action exits the app, distinct from ending a session.
    let caption = item.id == "exit" ? "退出游戏" : label
    let full=language.ui(caption,japanese)
    let point=min(23,max(14,cell.width/5.8),cell.height*0.39)
    let owner=MenuSheet.Visit(shelf), revision=choice.revision, hadSave=mayContinue
    let identifier=item.id=="new" ? "start" : (item.id=="manual" ? "show-guide":item.id)
    return CoverAction(identifier:identifier,label:full,cell:cell,covered:covered || modal) {
      guard owner.active(shelf,panel:nil), shelf.engine == nil, shelf.launchSelector == nil,
            !shelf.loading, shelf.progress == nil, !modal, !choice.hidden,
            revision==choice.revision, hadSave==mayContinue else { return }
      // Invalidate picture and keyboard actions before presenting a child.
      choice.change { $0.hidden=false }
      activate(item.id)
    } artwork: { pressed, hovered in
      if skin.third {
        ThirdControlLabel(skin:skin,key:item.image,pressed:pressed,active:hovered,
                          height:cell.height,point:point,label:Text(full))
      } else {
        StripStyle(skin:skin,key:item.image,height:cell.height,pressed:pressed,hovered:hovered) {
          VStack(spacing:0) {
            GoldScript(text:language == .ja ? japanese : caption,size:point,spacing:cell.width>=108 ? 2 : 0.5)
            GoldScript(text:language == .both ? japanese : item.english,
                       size:language == .both ? min(14,point*0.82) : min(12,point*0.74),
                       spacing:0.4,roman:language != .both)
          }
          .padding(.horizontal,2).frame(maxWidth:.infinity)
        }
      }
    }.id(CoverTargetID(shelfID:ObjectIdentifier(shelf),action:identifier,owner:owner,
                      revision:revision,hadSave:hadSave,
      acceptsTouches:!covered && !modal && shelf.foreground && shelf.panel == nil))
  }

  private func endTitleSession() {
    shelf.endSession(.exit)
  }

  private func activate(_ id: String) {
    guard !shelf.exitCommitted else { return }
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
    case "works": shelf.show(.works)
    case "manage": shelf.show(.manage)
    case "exit": if shelf.prefs.confirm(.exit) { confirmEnd=true } else { endTitleSession() }
    case "manual": if skin.guide.isEmpty { shelf.show(.readerHelp) } else { openGuide() }
    default: break
    }
    // Start the cue after scene teardown, so an immediate stopAll cannot eat it.
    if skin.third { shelf.playTitleEffect(for:id) }
  }
}

@MainActor
private struct CoverAction<Artwork:View>: View {
  let identifier:String
  let label:String
  let cell:CGSize
  let covered:Bool
  let submit:()->Void
  @ViewBuilder let artwork:(Bool,Bool)->Artwork
  @State private var hovered=false

  var body:some View {
    // One control for focus, touch and VoiceOver. The parent keys it by visit
    // so that a press begun on an old title cannot be rebound after a change.
    if covered {
      // Keep the rail's pixels and scroll position. A covered title has
      // no button, shortcut or focus target behind the active panel.
      artwork(false,false)
        .frame(width:cell.width,height:cell.height)
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    } else {
      Button(action:submit) { Text(verbatim:label) }
        .buttonStyle(CoverArtworkStyle(cell:cell,hovered:hovered,artwork:artwork))
        .accessibilityLabel(Text(verbatim:label))
        .accessibilityIdentifier(identifier)
        .readerFocusAction(submit)
        .onHover { hovered=$0 }
        .onDisappear { hovered=false }
    }
  }
}

@MainActor
private struct CoverArtworkStyle<Artwork:View>: ButtonStyle {
  let cell:CGSize
  let hovered:Bool
  let artwork:(Bool,Bool)->Artwork

  func makeBody(configuration:Configuration) -> some View {
    artwork(configuration.isPressed,hovered)
      .frame(width:cell.width,height:cell.height)
      .clipped().contentShape(Rectangle())
  }
}

/// Use each source row's own edges and pressed state. Only the lettered centre is replaced.
@MainActor
private struct StripStyle<Caption:View>: View {
  let skin: ClassicSkin
  let key: String
  let height: CGFloat
  let pressed:Bool
  let hovered:Bool
  @ViewBuilder let caption:()->Caption

  var body:some View {
    let manual = key == "manual"
    let x = (pressed ? 1 : (hovered ? 2 : 0)) * (manual ? 496 : 696)
    return caption()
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

private struct CoverTargetID: Hashable {
  let shelfID:ObjectIdentifier
  let action:String
  let owner:MenuSheet.Visit
  let revision:UInt64
  let hadSave:Bool
  let acceptsTouches:Bool

  // Equality includes all Visit fields, including non-Hashable origin metadata.
  func hash(into h:inout Hasher) {
    h.combine(shelfID)
    h.combine(action)
    h.combine(owner.origin.page)
    h.combine(owner.sheet)
    h.combine(owner.input)
    h.combine(owner.alert)
    h.combine(owner.language.rawValue)
    h.combine(revision)
    h.combine(hadSave)
    h.combine(acceptsTouches)
  }
}

private extension PanelViewport {
  func editorLayout(available:CGFloat) -> StageLayout {
    guard !scrolls, available > 0, available < layout.height else { return layout }
    return layout.limitingEditorHeight(available)
  }
}
