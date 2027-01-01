import SwiftUI
import UIKit

/// The two pointer states belong to manual waits in the first three titles.
private enum ReaderPointerField {
  static func asset(reading: Bool, active: Bool, manual: Bool, blocked: Bool, speaking: Bool) -> String? {
    guard reading, active, manual, !blocked else { return nil }
    return speaking ? "pointerSpeaking" : "pointerWaiting"
  }

  static func exposed(layout: StageLayout, outside: Bool, separate: Bool, dialogue: CGFloat) -> CGRect {
    let top: CGFloat = outside ? 0 : 44
    let dock: CGFloat = separate ? 0 : layout.dockViewport
    let bottom: CGFloat = outside ? 0 : max(dock, dialogue) + (separate ? max(21,layout.dockInset) : layout.dockInset)
    return CGRect(x:0,y:top,width:layout.width,height:max(0,layout.height-top-bottom))
  }

  static func region(layout: StageLayout, outside: Bool, separate: Bool, dialogue: CGFloat) -> CGRect {
    let field=exposed(layout:layout,outside:outside,separate:separate,dialogue:dialogue)
    // Only the desktop cursor needs 32 points of clearance within the exposed area.
    return CGRect(x:field.minX,y:field.minY,width:max(0,field.width-32),height:max(0,field.height-32))
  }
}

private struct DialogueExtent {
  let button: CGFloat
  let header: CGFloat
  let body: CGFloat

  init(layout: StageLayout, separate: Bool, size: Double, bilingual: Bool, named: Bool, cue: Bool) {
    let point = CGFloat(size) * (layout.phone ? 0.88 : 1)
    let minimum = max(47, ceil(point * 1.38) * CGFloat(bilingual ? 4 : (layout.phone ? 2 : 3)))
    button = layout.phone ? 48 : 62
    header = cue ? button + 1 : (named ? (layout.phone ? 38 : 48) : 0)
    body = layout.dialogueHeight(min(layout.height * 0.48, minimum + 18), header: header, separate: separate)
  }
}

/// At very short heights a top and bottom toolbar can consume the stage.
/// Keep a clear tap target between the location and rate controls instead
/// of making any command shorter than 44 points.
private struct ReaderTopBand {
  let locationWidth:CGFloat?
  let pauseWidth:CGFloat
  let bottomInset:CGFloat
  let headerSpacing:CGFloat
  let replayLimit:CGFloat
  private let opening:CGRect?

  init(_ layout:StageLayout, separate:Bool, running:Bool) {
    let h=layout.height, w=layout.width
    let normalInset=separate ? max(21,layout.dockInset) : layout.dockInset
    let tallest=max(separate ? 0:layout.dockViewport,49+h*0.48)
    guard layout.phone, h>=132, w>=232, h-normalInset-tallest<88 else {
      locationWidth=nil
      pauseWidth=102
      bottomInset=normalInset
      headerSpacing=1
      replayLimit = .greatestFiniteMagnitude
      opening=nil
      return
    }
    let leading=w*0.03125
    let right=w-w*(separate ? 0.03125:0.0125)
    let available=right-leading-(separate ? 0:74)
    pauseWidth=min(102,max(60,available-92))
    let room=available-(running ? pauseWidth:0)
    let label=max(44,min(120,room-46))
    locationWidth=label
    opening=CGRect(x:leading+label,y:0,width:room-label,height:44)
    bottomInset=separate ? normalInset:min(normalInset,max(0,h-137))
    headerSpacing=h<133 ? 0:1
    replayLimit=max(44,h-88-bottomInset-headerSpacing)
  }

  func surface(_ available:CGRect) -> CGRect {
    guard available.height<44, let opening else { return available }
    return opening
  }
}

/// A transparent region over the scene. The hosting view owns the pointer
/// interaction so this view never intercepts a tap, swipe or Pencil event.
/// UI updates are local to the pointer image, outside the SwiftUI page loop.
@MainActor
private struct ReaderPointer: UIViewRepresentable {
  let image: UIImage

  func makeUIView(context: Context) -> Marker {
    Marker(frame: .zero)
  }
  func updateUIView(_ view: Marker, context: Context) {
    view.setImage(image)
  }
  static func dismantleUIView(_ view: Marker, coordinator: ()) {
    view.disconnect()
  }

  final class Marker: UIView, UIPointerInteractionDelegate {
    private let cursor = UIImageView()
    private weak var host: UIView?
    private lazy var interaction = UIPointerInteraction(delegate: self)
    private lazy var hover = UIHoverGestureRecognizer(target: self, action: #selector(track(_:)))
    private var area = CGRect.null
    private var location: CGPoint?
    private var entered = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
      cursor.isHidden = true
      cursor.isUserInteractionEnabled = false
      addSubview(cursor)
      hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
      hover.cancelsTouchesInView = false
    }

    required init?(coder: NSCoder) { nil }

    func setImage(_ image: UIImage) {
      guard cursor.image !== image else { return }
      cursor.image = image
      cursor.bounds.size = CGSize(width: 32, height: 32)
    }

    func disconnect() {
      guard let host else { return }
      self.host = nil
      entered = false
      cursor.isHidden = true
      location = nil
      area = .null
      host.removeInteraction(interaction)
      host.removeGestureRecognizer(hover)
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      disconnect()
      guard let root = window?.rootViewController?.viewIfLoaded else { return }
      host = root
      root.addGestureRecognizer(hover)
      root.addInteraction(interaction)
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let host else { return }
      let next = convert(bounds, to: host).intersection(host.bounds)
      guard next != area else { return }
      area = next
      entered = false
      cursor.isHidden = true
      location = nil
      interaction.invalidate()
    }

    private func place(at point: CGPoint) {
      guard let host else { return }
      // Both supplied 32x32 cursors have their hotspot at the top left.
      let local = convert(point, from: host)
      cursor.frame.origin = local
      location = point
    }

    @objc private func track(_ gesture: UIHoverGestureRecognizer) {
      guard let host, gesture.state == .began || gesture.state == .changed else {
        cursor.isHidden = true
        location = nil
        return
      }
      let point = gesture.location(in: host)
      guard area.contains(point) else {
        cursor.isHidden = true
        location = nil
        return
      }
      place(at: point)
      cursor.isHidden = !entered
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest,
                            defaultRegion: UIPointerRegion) -> UIPointerRegion? {
      guard let host, cursor.image != nil, !area.isEmpty, area.contains(request.location),
            host.window?.isKeyWindow == true, !UIAccessibility.isVoiceOverRunning,
            !UIAccessibility.isSwitchControlRunning else { return nil }
      place(at: request.location)
      return UIPointerRegion(rect: area)
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
      guard let point = location, area.contains(point), cursor.image != nil, host != nil else { return nil }
      entered = true
      cursor.isHidden = false
      return .hidden()
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, willExit region: UIPointerRegion,
                            animator: UIPointerInteractionAnimating) {
      entered = false
      cursor.isHidden = true
      location = nil
    }
  }
}

/// Only the original indicator texture changes alpha. The compositor can
/// finish the fade without publishing frame-by-frame changes to the reader.
private struct CountdownSprite: View {
  let image:UIImage
  let box:CGRect
  let fade:StageIndicator.Fade?
  let now:Double
  @State private var running=false

  var body:some View {
    Image(uiImage:image).resizable()
      .frame(width:box.width,height:box.height)
      .position(x:box.midX,y:box.midY)
      .opacity(fade.map { running ? $0.target : $0.opacity(at:now) } ?? 1)
      .onAppear {
        guard let fade else { return }
        let remaining=fade.remaining(at:ProcessInfo.processInfo.systemUptime)
        if remaining>0 {
          withAnimation(.linear(duration:remaining)) { running=true }
        } else { running=true }
      }
  }
}

@MainActor
struct ClassicReader: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let margins: ReaderMargins

  var body: some View {
    GeometryReader { geo in
      let layout = StageLayout(geo.size, aspect: shelf.canvas.aspect)
      let band=ReaderTopBand(layout,separate:margins.separate,running:shelf.pace != .manual)
      // In maximum mode the scene has already been fitted to the clear
      // rectangle between the controls. Do not letterbox it a second time.
      let stageScale:CGFloat=(shelf.hidden || margins.fillsMediaArea || shelf.prefs.fullscreen) ? 1 : 0.91
      ZStack {
        PictureStage(swipeRegion:SwipeRegion(margins.scene,in:margins.base.screen),
                     readingArea:readingArea(layout),stageScale:stageScale)
          .accessibilityHidden(shelf.stopped && !shelf.hidden)
          .overlay {
            if !shelf.hidden && skin.third && shelf.readerFeatures.countdown {
              readingIndicator(layout)
                .scaleEffect(stageScale)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
          }
          .background(Color.black)
          .overlay(alignment:.topLeading) { if !shelf.hidden { pointer(layout) } }
        if !shelf.stopped && !shelf.hidden && !margins.textOutside {
          VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
              if margins.location == nil, let name = shelf.line?.place?.clean {
                location(name, layout, width:band.locationWidth)
                  .reserveVolumeArea(shelf.panel == nil)
              }
              Spacer(minLength: 0)
              if !margins.separate {
                Button(shelf.prefs.rateLabel, action:shelf.readerCommand { $0.cycleSpeed() })
                  .buttonStyle(SlateButtonStyle(height:44,pointSize:16))
                  .frame(width:74).accessibilityIdentifier("playback-rate")
                  .accessibilityValue(Text(shelf.rateDescription))
                  .reserveVolumeArea(shelf.panel == nil)
              }
              if shelf.pace != .manual && !margins.separate {
                Button(action:shelf.readerCommand(paceSensitive:true) {
                  if $0.pace == .skip { $0.endSkip() } else { $0.pauseReading() }
                }) {
                  Text(shelf.pace == .automatic ? uiLanguage.ui("自动阅读") : uiLanguage.ui("快进中"))
                    .font(Antique.type(uiLanguage == .both ? 12:15)).foregroundColor(Antique.ivory)
                    .multilineTextAlignment(.center).lineLimit(uiLanguage == .both ? 2:1).minimumScaleFactor(0.72)
                    .frame(width:band.pauseWidth,height:30)
                    .background {
                      let mode = shelf.pace == .automatic ? "auto":"skip"
                      let badge = shelf.prefs.marginText ? mode : "compact_" + mode
                      StoneBackdrop(skin:skin)
                        .overlay(SourceBezel(skin:skin,key:badge,columns:1,column:0))
                    }
                    .modifier(Beveled(metallic: true))
                    .frame(height: 44).contentShape(Rectangle())
                }.readerInteractiveStyle(.plain).reserveVolumeArea(shelf.panel == nil)
              }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 5) {
              let textWidth = margins.separate ? layout.width * 0.9375 : layout.dialogueWidth
              if !shelf.textConcealed {
                ClassicDialogue(skin: skin, layout: layout, width: textWidth, separate: margins.separate, band:band)
              } else if !margins.separate {
                Spacer(minLength: 0)
              }
              if !margins.separate {
                if shelf.prefs.controlsConcealed {
                  Button(uiLanguage.ui("调节界面"), action:shelf.readerCommand { $0.show(.appearance) })
                    .buttonStyle(SlateButtonStyle(height:44,pointSize:15))
                    .frame(width:layout.dockWidth).accessibilityIdentifier("restore-controls")
                } else {
                  ClassicDock(skin:skin,layout: layout).frame(width: layout.dockWidth).opacity(shelf.prefs.buttonsOpacity)
                }
              }
            }
            .reserveVolumeArea(shelf.panel == nil)
            .padding(.bottom,band.bottomInset)
          }
          .padding(.leading, layout.width * 0.03125)
          .padding(.trailing, layout.width * (margins.separate ? 0.03125 : 0.0125))
        }
      }
      .frame(width: layout.width, height: layout.height)
      // A fitted stage can differ from the proposed size after pixel rounding.
      .position(x:geo.size.width/2, y:geo.size.height/2)
    }
    .onDisappear { if shelf.pace == .skip { shelf.stopPace() } }
  }

  private func dialogueHeight(_ layout:StageLayout) -> CGFloat {
    guard !shelf.textConcealed, let line=shelf.line else { return 0 }
    let parts = DialogueExtent(layout:layout, separate:margins.separate, size:shelf.prefs.textSize,
                               bilingual:line.secondary(in:shelf.prefs.subtitles) != nil,
                               named:!line.speaker(in:shelf.prefs.subtitles).isEmpty, cue:shelf.replayCue != nil)
    return parts.header+parts.body
  }

  private func readingArea(_ layout:StageLayout) -> CGRect? {
    guard !shelf.hidden, !margins.textOutside, !shelf.stopped else { return nil }
    let available=ReaderPointerField.exposed(layout:layout,outside:false,separate:margins.separate,
                                              dialogue:dialogueHeight(layout))
    return ReaderTopBand(layout,separate:margins.separate,running:shelf.pace != .manual).surface(available)
  }

  @ViewBuilder private func pointer(_ layout: StageLayout) -> some View {
    if !skin.third, UIDevice.current.userInterfaceIdiom == .pad,
       shelf.line != nil,
       let key = ReaderPointerField.asset(
         reading: shelf.canRead, active: shelf.foreground, manual: shelf.pace == .manual,
         blocked: shelf.entrance != nil || shelf.authoredInsert != nil || shelf.insertStep != nil ||
                  shelf.alert != nil || shelf.selectFile || shelf.loading || shelf.progress != nil,
         speaking: shelf.soundingID != nil),
       let image = skin.image(key), image.cgImage?.width == 32, image.cgImage?.height == 32 {
      let area = ReaderPointerField.region(layout:layout, outside:margins.textOutside,
                                           separate:margins.separate,dialogue:dialogueHeight(layout))
      if !area.isEmpty {
        ReaderPointer(image:image)
          .frame(width:area.width,height:area.height)
          .offset(x:area.minX,y:area.minY)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }

  @ViewBuilder private func readingIndicator(_ layout:StageLayout) -> some View {
    let now=ProcessInfo.processInfo.systemUptime
    let fade=shelf.indicatorFade
    if let source=shelf.index?.story.performance?.indicator, let reader=shelf.engine,
       let key=ThirdInterface.indicatorKey(source,flags:reader.cursor.flags,
               enabled:shelf.prefs.option(.countdown,for:shelf.readerFeatures),
               hidden:shelf.hidden || shelf.textConcealed,panel:shelf.panel,transitioning:shelf.entrance != nil,
               finished:reader.finished,fade:fade,now:now),
       let image=skin.image(key) {
      let box=ThirdInterface.indicatorRect(source,image:image.size,canvas:shelf.canvas,viewport:layout.size)
      // Use the full canvas of the authored sprite and let the image's
      // transparent margin extend beyond the screen, without shifting it.
      CountdownSprite(image:image,box:box,fade:fade,now:now)
        .id(fade)
        .frame(width:layout.width,height:layout.height).clipped()
    }
  }

  private func location(_ name:String, _ layout:StageLayout, width:CGFloat?) -> some View {
    let limit = width ?? (layout.width * (margins.separate ? 0.9375 : 0.95625)
      - (margins.separate ? 0 : 74) - (shelf.pace == .manual ? 0 : 102))
    let parts = limit < 158 ? [name] : name.components(separatedBy: " · ")
    let height = max(24, min(38, layout.height * 0.056))
    return Button(action:shelf.readerCommand { $0.show(.library) }) {
      HStack(spacing: 0) {
        ForEach(parts.indices, id: \.self) { i in
          Text(parts[i]).font(Antique.type(layout.phone ? 14 : 17))
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundColor(Color.black.opacity(0.9))
            .padding(.horizontal, 12)
            .frame(minWidth: min(i == 0 ? 99 : 51, max(44,limit / CGFloat(parts.count))), minHeight: height)
            .background {
              if let plate = skin.image(i == 0 ? "place" : "time") {
                Image(uiImage: plate).resizable()
              } else {
                Antique.ivory
              }
            }
        }
      }
      .frame(width:width)
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .readerInteractiveStyle(.plain).accessibilityLabel(name + uiLanguage.ui("，章节目录"))
  }
}
@MainActor
struct OriginalNameTab: View {
  let skin: ClassicSkin
  let opacity: Double
  var body: some View {
    Group {
      if let plate = skin.namePlate {
        Image(uiImage:plate).resizable(capInsets:EdgeInsets(top:8,leading:14,bottom:8,trailing:14))
          .overlay(Color.black.opacity(0.63))
      } else {
        StoneBackdrop(skin:skin)
      }
    }
    .opacity(opacity).allowsHitTesting(false).accessibilityHidden(true)
  }
}

@MainActor
struct ThirdDialoguePlate: View {
  let skin:ClassicSkin
  let opacity:Double
  var body: some View {
    StoneBackdrop(skin:skin,opacity:opacity)
  }
}

@MainActor
struct OriginalTextBorder: View {
  let skin: ClassicSkin
  let opacity: Double
  var body: some View {
    Group {
      if skin.third, let border=skin.crop("dialogueFrame",36,44,1066,136),
         let rim=skin.crop("dialogueFrame",36,44,4,136) {
        // The original right edge is a bank of buttons. Reflect the plain
        // left edge instead, so seams between buttons cannot enter the rim.
        HStack(spacing:0) {
          Image(uiImage:border).resizable(capInsets:EdgeInsets(top:4,leading:4,bottom:4,trailing:0))
          Image(uiImage:rim).resizable(capInsets:EdgeInsets(top:4,leading:0,bottom:4,trailing:0))
            .frame(width:4).scaleEffect(x:-1,y:1)
        }
      } else if let border = skin.crop("readerFrame",36,560,980,136) {
        Image(uiImage:border).resizable(capInsets:EdgeInsets(top:4,leading:4,bottom:4,trailing:4))
      } else {
        Rectangle().stroke(Antique.gilt,lineWidth:1)
      }
    }
    .opacity(opacity).allowsHitTesting(false).accessibilityHidden(true)
  }
}

@MainActor
private struct ClassicDialogue: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let width: CGFloat
  let separate: Bool
  let band:ReaderTopBand
  var body: some View {
    if let line = shelf.line {
      let both = line.secondary(in: shelf.prefs.subtitles) != nil
      let name = line.speaker(in: shelf.prefs.subtitles)
      let cue = shelf.replayCue
      let parts = DialogueExtent(layout:layout, separate:separate, size:shelf.prefs.textSize,
                                 bilingual:both, named:!name.isEmpty, cue:cue != nil)
      let buttonHeight = min(parts.button,band.replayLimit)
      let buttonWidth = min(layout.phone ? 99 : 132, max(44, floor(width * 0.47)))
      let nameWidth = max(44,width - (cue == nil ? 0 : buttonWidth + 4))
      let h = parts.body
      VStack(alignment:.leading,spacing:band.headerSpacing) {
        if !name.isEmpty || cue != nil {
          HStack(spacing: 4) {
            if !name.isEmpty {
              GoldScript(text:name,size:layout.phone ? 17 : 22)
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal,nameWidth < 100 ? 5 : 16)
                .frame(minWidth:min(100,nameWidth),minHeight:layout.phone ? 37 : 47)
                .background(OriginalNameTab(skin:skin,opacity:shelf.prefs.frameOpacity))
                .overlay(Rectangle().stroke(Antique.gilt.opacity(0.84 * shelf.prefs.borderOpacity),lineWidth:1))
            }
            if let cue {
              let prior = cue.id != line.id
              let playing = shelf.soundingID == cue.id
              let voiceTitle = uiLanguage.paired { locale in
                let speaker = cue.speaker(in:locale).clean ?? locale.ui("旁白")
                return (prior ? locale.ui("重播最近配音，") : locale.ui("重播配音，")) + speaker
              }
              let buttonSize = CGSize(width:buttonWidth,height:buttonHeight)
              let replayPage = shelf.page, replayOwner = shelf.inputChangedAt
              Button {
                guard replayPage == shelf.page, replayOwner == shelf.inputChangedAt, shelf.panel == nil else { return }
                shelf.replay()
              } label: {
                HStack(spacing:3) {
                  if buttonWidth >= 76 {
                    Image(systemName:playing ? "speaker.wave.2.fill" : "play.fill").font(.system(size:12))
                  }
                  Text(prior ? uiLanguage.ui("最近配音") : uiLanguage.ui("重播"))
                    .font(Antique.type(buttonWidth < 60 ? 11 : (buttonWidth < 86 ? 13:15)))
                    .multilineTextAlignment(.center).lineLimit(uiLanguage == .both ? 2:1).minimumScaleFactor(0.66)
                }
              }
              .buttonStyle(BorderKeyStyle(skin:skin, key:skin.third ? "dock_voice":"dock_back",
                                           size:buttonSize,active:playing,gold:true))
              .contentShape(Rectangle())
              .accessibilityIdentifier("replay")
              .accessibilityValue(playing ? uiLanguage.ui("正在播放") : "")
              .accessibilityLabel(voiceTitle)
            }
          }.frame(width:width,alignment:.leading)
        }
        TextPlate(size: CGSize(width: max(80, width-30), height: max(44,h-16)), vertical: false,
                  compact: layout.phone, identifier: "history")
          .frame(width:width, height:h)
          .background {
            if skin.third { ThirdDialoguePlate(skin:skin,opacity:shelf.prefs.frameOpacity) }
            else { StoneBackdrop(skin:skin,opacity:shelf.prefs.frameOpacity) }
          }
          .overlay(OriginalTextBorder(skin:skin,opacity:shelf.prefs.borderOpacity))
      }
      .shadow(color:.black.opacity(0.6),radius:2,x:1,y:1)
      .accessibilityElement(children:.contain)
      .accessibilitySortPriority(1)
    }
  }
}

@MainActor
private struct ClassicDock: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  var body: some View {
    if layout.needsDockScroll {
      CommandScroll(height:layout.dockViewport, identifier:"reader-dock-scroll") { grid }
    } else { grid }
  }

  private var grid: some View {
    let columns = Array(
      repeating: GridItem(.flexible(minimum: 44), spacing: 2), count: layout.dockColumns)
    let point: CGFloat = layout.phone ? 15 : 17
    return LazyVGrid(columns: columns, spacing: 0) {
      if let key = shelf.sceneReturnKey {
        SceneReturnButton()
          .buttonStyle(SourceButtonStyle(skin:skin,key:key,family:.operation,
                                         height:layout.dockRow,pointSize:point))
      } else {
        Button(uiLanguage.ui("存档"), action:shelf.readerCommand { $0.showSlots(writing:true) })
          .buttonStyle(SlateButtonStyle(height:layout.dockRow,pointSize:point,key:skin.third ? "dock_save":"blue"))
          .disabled(shelf.engine?.manualSlotsLocked == true)
          .accessibilityIdentifier("classic-save")
      }
      Button(uiLanguage.ui("读档"), action:shelf.readerCommand { $0.showSlots(writing:false) })
        .buttonStyle(SlateButtonStyle(height:layout.dockRow,pointSize:point,key:skin.third ? "dock_load":"blue"))
        .disabled(shelf.engine?.manualSlotsLocked == true)
        .accessibilityIdentifier("classic-load")
      Button(action:shelf.readerCommand(paceSensitive:true) { $0.toggleAutomatic() }) {
        AutomaticMeter.Title(shelf.pace == .automatic ? uiLanguage.ui("暂停") : uiLanguage.ui("自动"))
      }
        .buttonStyle(
          SlateButtonStyle(
            active: shelf.pace == .automatic, height: layout.dockRow, pointSize: point,
            key: "dock_auto")
        )
        .modifier(AutomaticMeter(enabled:true))
        .accessibilityIdentifier("automatic")
      Button(shelf.dialogueHidden ? uiLanguage.ui("显字") : uiLanguage.ui("隐字")) { [page = shelf.page, owner = shelf.inputChangedAt] in
          guard page == shelf.page, owner == shelf.inputChangedAt, shelf.panel == nil else { return }
          shelf.toggleDialogue()
      }
        .buttonStyle(SourceButtonStyle(skin:skin,key:"readerWindow",family:.operation,
                                      selected:shelf.dialogueHidden,height:layout.dockRow,pointSize:point))
        .accessibilityIdentifier("toggle-dialogue")
      Button(uiLanguage.ui("上页"), action:shelf.readerCommand { $0.previousPage() }).disabled(!shelf.canGoBack)
        .accessibilityIdentifier("previous-line")
      Button(uiLanguage.ui("下页"), action:shelf.readerCommand { $0.advance() }).accessibilityIdentifier("next-line")
        .accessibilityLabel(uiLanguage.readerTurn(shelf.line,concealed:shelf.textConcealed))
      Button(uiLanguage.ui("隐藏")) { [visit=ReaderImageVisit(shelf)] in
          visit.hide(shelf)
      }.accessibilityIdentifier("hide")
      Button(uiLanguage.ui("存图")) { [visit=ReaderImageVisit(shelf)] in
          visit.save(shelf)
      }.accessibilityIdentifier("export-png")
      Button(uiLanguage.ui("菜单"), action:shelf.readerCommand { $0.show(.menu) }).accessibilityIdentifier("reader-menu")
    }
    .buttonStyle(SlateButtonStyle(height: layout.dockRow, pointSize: point))
    .frame(height: layout.dockHeight)
  }
}
@MainActor
private struct ThirdChoiceStyle: ReaderControlArt {
  let skin:ClassicSkin
  let selected:Bool
  @State private var hover=false
  @Environment(\.isEnabled) private var enabled
  func paint(configuration:ButtonStyleConfiguration) -> some View {
    let state=ControlFrame.column(columns:3,enabled:enabled,selected:selected,
                                  pressed:configuration.isPressed,hover:hover)
    return configuration.label
      .background {
        if let image=skin.thirdFrame("thirdChoice",state:state) {
          Image(uiImage:image).resizable(capInsets:EdgeInsets(top:6,leading:9,bottom:6,trailing:9))
            .overlay(Color.black.opacity(0.24))
        } else { Antique.deep }
      }
      .overlay(Rectangle().strokeBorder(Antique.gilt.opacity(selected ? 1:0.32),lineWidth:selected ? 1.5:0.6))
      .onHover { hover=$0 }
  }
}

@MainActor
struct ClassicDecisions: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin

  var body: some View {
    GeometryReader { geo in
      ZStack {
        StoneBackdrop(skin:skin).modifier(Beveled(metallic:true))
        ScrollView {
          VStack(spacing: 12) {
            HStack(spacing:4) {
              Button(shelf.prefs.subtitles.ui("隐字","非表示")) { [visit=ReaderImageVisit(shelf)] in
                  visit.hide(shelf)
              }
                .accessibilityIdentifier("choice-hide")
              Button(shelf.prefs.subtitles.ui("存图","保存")) { [visit=ReaderImageVisit(shelf)] in
                  visit.save(shelf)
              }
                .disabled(shelf.exporting).accessibilityIdentifier("choice-export")
            }
            .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
            if let engine = shelf.engine, engine.awaitingChoice {
              GoldScript(text: uiLanguage.ui("请选择"), size: 24, spacing: 4)
              DecisionPrompt(primaryTint:.white,secondaryTint:Antique.ivory)
                .shadow(color: .black, radius: 1)
                .padding(.bottom, 5)
              let presentation=shelf.choicePresentation
              ForEach(engine.choices.indices, id: \.self) { offset in
                let selected=engine.highlight(offset,history:shelf.choiceHistory,preferences:shelf.prefs)
                let option=Button {
                  shelf.consumeChoice(offset,from:presentation)
                } label: {
                  ClassicChoiceStrip(
                    skin: skin, number: offset + 1,
                    title: engine.choices[offset].label(in:shelf.prefs.subtitles),
                    selected:selected)
                }
                Group {
                  if skin.third { option.buttonStyle(ThirdChoiceStyle(skin:skin,selected:selected)) }
                  else { option.readerInteractiveStyle(.plain) }
                }
                .accessibilityIdentifier("choice-\(offset)")
                .modifier(FocusedOption(row:offset))
              }
              LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),
                                      count:geo.size.width>=390 ? 4:2),spacing:4) {
                Button(uiLanguage.ui("上页"), action:shelf.readerCommand { $0.previousPage() }).disabled(!shelf.canGoBack)
                  .accessibilityIdentifier("previous-line")
                Button(uiLanguage.ui("存档"), action:shelf.readerCommand { $0.showSlots(writing:true) })
                  .disabled(shelf.engine?.manualSlotsLocked == true)
                Button(uiLanguage.ui("读取"), action:shelf.readerCommand { $0.showSlots(writing:false) })
                  .disabled(shelf.engine?.manualSlotsLocked == true)
                Button(uiLanguage.ui("菜单"), action:shelf.readerCommand { $0.show(.menu) })
              }.buttonStyle(SlateButtonStyle())
            } else {
              GoldScript(
                text: uiLanguage.ui("本段结束"),
                size: 24, spacing: 3)
              Text(shelf.scene?.endingTitle(in: shelf.prefs.subtitles) ?? "")
                .font(Antique.type(21)).foregroundColor(Antique.ivory)
                .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                .accessibilityIdentifier("ending-scene-title")
              LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),
                                      count:geo.size.width>=390 ? 4:2),spacing:4) {
                Button(uiLanguage.ui("上页"), action:shelf.readerCommand { $0.previousPage() }).disabled(!shelf.canGoBack)
                  .accessibilityIdentifier("previous-line")
                Button(uiLanguage.ui("回看"), action:shelf.readerCommand { $0.show(.history) }).accessibilityIdentifier("ending-history")
                Button(uiLanguage.ui("章节"), action:shelf.readerCommand { $0.show(.library) }).accessibilityIdentifier("ending-directory")
                Button(uiLanguage.ui("返回标题"), action:shelf.readerCommand { $0.returnHome() }).accessibilityIdentifier("ending-title")
              }.buttonStyle(SlateButtonStyle())
            }
          }
          .padding(.vertical, 17)
          .frame(maxWidth: min(760, geo.size.width * 0.9))
          .frame(maxWidth: .infinity, minHeight: geo.size.height)
        }
        .accessibilityElement(children:.contain)
        .accessibilityIdentifier("decision-scroll")
        .modifier(ChoiceScrolling(viewport:geo.size))
      }
    }
  }
}

// Keep the two physical reading layouts on the same VoiceOver contract.
// Hidden captions must not come back through a navigation button.
extension SubtitleLanguage {
    func readerTurn(_ line:Dialogue?, concealed:Bool) -> String {
        guard !concealed,let line,let text=line.primary(in:self).clean else { return ui("下页") }
        if self == .both {
            guard let other=line.secondary(in:self) else { return ui("下页")+"\n"+text }
            return ui(SubtitleLanguage.zh.ui("下页，")+text,SubtitleLanguage.ja.ui("下页，")+other)
        }
        return ui("下页，")+text
    }
}
