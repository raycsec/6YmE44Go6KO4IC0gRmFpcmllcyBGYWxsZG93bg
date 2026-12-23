import SwiftUI

@MainActor
struct ClassicReader: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let margins: ReaderMargins

  var body: some View {
    GeometryReader { geo in
      let layout = StageLayout(geo.size, aspect: shelf.canvas.aspect)
      ZStack {
        PictureStage(swipeRegion:SwipeRegion(margins.scene,in:margins.base.screen))
          .overlay {
            if skin.third && shelf.readerFeatures.countdown {
              readingIndicator(layout).allowsHitTesting(false).accessibilityHidden(true)
            }
          }
          .scaleEffect(shelf.prefs.fullscreen ? 1 : 0.91)
          .background(Color.black)
        if shelf.stopped {
          ClassicDecisions(skin: skin)
        } else if !shelf.hidden && !margins.textOutside {
          VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
              if margins.location == nil, let name = shelf.line?.place?.clean {
                location(name, layout)
              }
              Spacer(minLength: 0)
              if !margins.separate {
                Button(shelf.prefs.rateLabel) { shelf.cycleSpeed() }
                  .buttonStyle(SlateButtonStyle(height:44,pointSize:16))
                  .frame(width:74).accessibilityIdentifier("playback-rate")
                  .accessibilityValue(Text(shelf.rateDescription))
              }
              if shelf.pace != .manual {
                Button {
                  shelf.pauseReading()
                } label: {
                  Text(shelf.pace == .automatic ? "自动阅读" : "快进中")
                    .font(Antique.type(15)).foregroundColor(Antique.ivory)
                    .frame(width: 102, height: 30)
                    .background {
                      let mode = shelf.pace == .automatic ? "auto":"skip"
                      let badge = shelf.prefs.marginText ? mode : "compact_" + mode
                      StoneBackdrop(skin:skin)
                        .overlay(SourceBezel(skin:skin,key:badge,columns:1,column:0))
                    }
                    .modifier(Beveled(metallic: true))
                    .frame(height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
              }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 5) {
              let textWidth = margins.separate ? layout.width * 0.9375 : layout.dialogueWidth
              if !shelf.textConcealed {
                ClassicDialogue(skin: skin, layout: layout, width: textWidth, separate: margins.separate)
              } else if !margins.separate {
                Spacer(minLength: 0)
              }
              if !margins.separate {
                if shelf.prefs.controlsConcealed {
                  Button("调节界面") { shelf.show(.appearance) }
                    .buttonStyle(SlateButtonStyle(height:44,pointSize:15))
                    .frame(width:layout.dockWidth).accessibilityIdentifier("restore-controls")
                } else {
                  ClassicDock(skin:skin,layout: layout).frame(width: layout.dockWidth).opacity(shelf.prefs.buttonsOpacity)
                }
              }
            }
            .padding(.bottom, margins.separate ? max(21, layout.dockInset) : layout.dockInset)
          }
          .padding(.leading, layout.width * 0.03125)
          .padding(.trailing, layout.width * (margins.separate ? 0.03125 : 0.0125))
        }
      }
      .frame(width: layout.width, height: layout.height)
    }
    .onDisappear { shelf.stopPace() }
  }

  @ViewBuilder private func readingIndicator(_ layout:StageLayout) -> some View {
    if let source=shelf.index?.story.performance?.indicator, let reader=shelf.engine,
       let key=ThirdInterface.indicatorKey(source,flags:reader.cursor.flags,
               enabled:shelf.prefs.option(.countdown,for:shelf.readerFeatures),
               hidden:shelf.hidden,panel:shelf.panel,transitioning:shelf.entrance != nil,
               finished:reader.finished),
       let image=skin.image(key) {
      let box=ThirdInterface.indicatorRect(source,image:image.size,canvas:shelf.canvas,viewport:layout.size)
      // Use the full canvas of the authored sprite and let the image's
      // transparent margin extend beyond the screen, without shifting it.
      Image(uiImage:image).resizable()
        .frame(width:box.width,height:box.height)
        .position(x:box.midX,y:box.midY)
        .frame(width:layout.width,height:layout.height).clipped()
    }
  }

  private func location(_ name: String, _ layout: StageLayout) -> some View {
    let limit = layout.width * (margins.separate ? 0.9375 : 0.95625)
      - (margins.separate ? 0 : 74) - (shelf.pace == .manual ? 0 : 102)
    let parts = limit < 158 ? [name] : name.components(separatedBy: " · ")
    let height = max(24, min(38, layout.height * 0.056))
    return Button {
      shelf.show(.library)
    } label: {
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
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityLabel(name + "，章节目录")
  }
}
@MainActor
struct OriginalNameTab: View {
  let skin: ClassicSkin
  let opacity: Double
  var body: some View {
    Group {
      if let plate = skin.image("readerName") {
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
    Group {
      if let image=skin.crop("dialogue",36,0,1070,184) {
        Image(uiImage:image).resizable(capInsets:EdgeInsets(top:9,leading:12,bottom:9,trailing:12))
      } else { Antique.night }
    }
    .opacity(opacity).allowsHitTesting(false).accessibilityHidden(true)
  }
}

@MainActor
struct OriginalTextBorder: View {
  let skin: ClassicSkin
  let opacity: Double
  var body: some View {
    Group {
      if skin.third, let border=skin.crop("dialogueFrame",36,0,1066,184),
         let right=skin.crop("dialogueFrame",1276,0,4,184) {
        // The desktop command column now lives in the touch rail. Reuse
        // its original right edge and retain the text plate's four-pixel inset.
        HStack(spacing:0) {
          Image(uiImage:border).resizable(capInsets:EdgeInsets(top:9,leading:12,bottom:9,trailing:0))
          Image(uiImage:right).resizable(capInsets:EdgeInsets(top:9,leading:0,bottom:9,trailing:0))
            .frame(width:4)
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
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let width: CGFloat
  let separate: Bool
  var body: some View {
    if let line = shelf.line {
      let both = line.secondary(in: shelf.prefs.subtitles) != nil
      let point = CGFloat(shelf.prefs.textSize) * (layout.phone ? 0.88 : 1)
      let minH = max(47, ceil(point * 1.38) * CGFloat(both ? 4 : (layout.phone ? 2 : 3)))
      let name = line.speaker(in: shelf.prefs.subtitles)
      let cue = shelf.replayCue
      let buttonHeight: CGFloat = layout.phone ? 48 : 62
      let buttonWidth = min(layout.phone ? 99 : 132, max(44, floor(width * 0.47)))
      let nameWidth = max(44,width - (cue == nil ? 0 : buttonWidth + 4))
      let header: CGFloat = cue != nil ? buttonHeight + 1 : (name.isEmpty ? 0 : layout.phone ? 38 : 48)
      let h = layout.dialogueHeight(min(layout.height * 0.48,minH+18),header:header,separate:separate)
      VStack(alignment: .leading, spacing: 1) {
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
              let source = cue.speaker(in:shelf.prefs.subtitles).clean ?? "旁白"
              let buttonSize = CGSize(width:buttonWidth,height:buttonHeight)
              Button {
                shelf.replay()
              } label: {
                Label(prior ? "最近配音" : "重播",systemImage:"play.fill")
                  .lineLimit(1).minimumScaleFactor(0.72)
              }
              .buttonStyle(BorderKeyStyle(skin:skin, key:skin.third ? "dock_voice":"dock_back",
                                           size:buttonSize,active:false,gold:true))
              .accessibilityIdentifier("replay")
              .accessibilityLabel((prior ? "重播最近配音，" : "重播配音，") + source)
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
    }
  }
}

@MainActor
private struct ClassicDock: View {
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
      Button("存档") { shelf.showSlots(writing: true) }
        .buttonStyle(SlateButtonStyle(height:layout.dockRow,pointSize:point,key:skin.third ? "dock_save":"blue"))
        .disabled(shelf.engine?.manualSlotsLocked == true)
        .accessibilityIdentifier("classic-save")
      Button("读档") { shelf.showSlots(writing: false) }
        .buttonStyle(SlateButtonStyle(height:layout.dockRow,pointSize:point,key:skin.third ? "dock_load":"blue"))
        .disabled(shelf.engine?.manualSlotsLocked == true)
        .accessibilityIdentifier("classic-load")
      Button(shelf.pace == .automatic ? "暂停" : "自动") { shelf.toggleAutomatic() }
        .buttonStyle(
          SlateButtonStyle(
            active: shelf.pace == .automatic, height: layout.dockRow, pointSize: point,
            key: "dock_auto")
        )
        .accessibilityIdentifier("automatic")
      Button(shelf.dialogueHidden ? "显字" : "隐字") { shelf.toggleDialogue() }
        .buttonStyle(SourceButtonStyle(skin:skin,key:"readerWindow",family:.operation,
                                      selected:shelf.dialogueHidden,height:layout.dockRow,pointSize:point))
        .accessibilityIdentifier("toggle-dialogue")
      Button("上页") { shelf.previousPage() }.disabled(!shelf.canGoBack)
        .accessibilityIdentifier("previous-line")
      Button("下页") { shelf.advance() }.accessibilityIdentifier("next-line")
        .accessibilityLabel("下页，" + (shelf.line?.primary(in: shelf.prefs.subtitles) ?? ""))
      Button("隐藏") { shelf.toggleHidden() }.accessibilityIdentifier("hide")
      Button("存图") { shelf.exportOriginal() }.accessibilityIdentifier("export-png")
      Button("菜单") { shelf.show(.menu) }.accessibilityIdentifier("reader-menu")
    }
    .buttonStyle(SlateButtonStyle(height: layout.dockRow, pointSize: point))
    .frame(height: layout.dockHeight)
  }
}
@MainActor
private struct ThirdChoiceStyle: ButtonStyle {
  let skin:ClassicSkin
  let selected:Bool
  @State private var hover=false
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration:Configuration) -> some View {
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
private struct ClassicDecisions: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin

  var body: some View {
    GeometryReader { geo in
      ZStack {
        Antique.night.opacity(0.57).ignoresSafeArea()
        ScrollView {
          VStack(spacing: 12) {
            if let engine = shelf.engine, engine.awaitingChoice {
              GoldScript(text: "请选择", size: 24, spacing: 4)
              if let prompt = shelf.line?.primary(in: shelf.prefs.subtitles).clean {
                Text(prompt).font(.callout).foregroundColor(.white)
                  .readingGuide(shelf.line,language:shelf.prefs.subtitles,
                                font:shelf.prefs.dialogueTypeface(16),tint:.white)
                  .multilineTextAlignment(.center)
                  .shadow(color: .black, radius: 1)
                  .padding(.bottom, 5)
                if let note=shelf.line?.ruby(in:shelf.prefs.subtitles), note.secondary {
                  RubyParagraph(caption:note,face:shelf.prefs.dialogueTypeface(15),tint:Antique.ivory,spacing:2)
                }
              }
              ForEach(engine.choices.indices, id: \.self) { offset in
                let selected=engine.highlight(offset,history:shelf.choiceHistory,preferences:shelf.prefs)
                let option=Button {
                  shelf.advance(offset)
                } label: {
                  ClassicChoiceStrip(
                    skin: skin, number: offset + 1,
                    title: engine.choices[offset].label(in:shelf.prefs.subtitles),
                    selected:selected)
                }
                Group {
                  if skin.third { option.buttonStyle(ThirdChoiceStyle(skin:skin,selected:selected)) }
                  else { option.buttonStyle(.plain) }
                }
                .accessibilityIdentifier("choice-\(offset)")
                .modifier(FocusedOption(row:offset))
              }
              HStack(spacing: 4) {
                Button("上页") { shelf.previousPage() }.disabled(!shelf.canGoBack)
                  .accessibilityIdentifier("previous-line")
                Button("存档") { shelf.showSlots(writing: true) }
                  .disabled(shelf.engine?.manualSlotsLocked == true)
                Button("读取") { shelf.showSlots(writing: false) }
                  .disabled(shelf.engine?.manualSlotsLocked == true)
                Button("菜单") { shelf.show(.menu) }
              }.buttonStyle(SlateButtonStyle())
            } else {
              GoldScript(
                text: "本段结束",
                size: 24, spacing: 3)
              Text(shelf.scene?.title(in: shelf.prefs.subtitles) ?? "")
                .font(Antique.type(21)).foregroundColor(Antique.ivory)
              HStack(spacing: 4) {
                Button("上页") { shelf.previousPage() }.disabled(!shelf.canGoBack)
                  .accessibilityIdentifier("previous-line")
                Button("回看") { shelf.show(.history) }
                Button("章节") { shelf.show(.library) }
                Button("返回标题") { shelf.returnHome() }
              }.buttonStyle(SlateButtonStyle())
            }
          }
          .padding(.vertical, 17)
          .frame(maxWidth: min(760, geo.size.width * 0.9))
          .frame(maxWidth: .infinity, minHeight: geo.size.height)
        }
        .modifier(ChoiceScrolling())
      }
    }
  }
}
