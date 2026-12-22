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
              }
              if shelf.pace != .manual {
                Button {
                  shelf.stopPace()
                } label: {
                  Text(shelf.pace == .automatic ? "自动阅读" : "快进中")
                    .font(Antique.type(15)).foregroundColor(Antique.ivory)
                    .frame(width: 102, height: 30).background(StoneBackdrop(skin: skin))
                    .modifier(Beveled(metallic: true))
                    .frame(height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
              }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 5) {
              let textWidth = margins.separate ? layout.width * 0.9375 : layout.dialogueWidth
              if !shelf.textConcealed {
                ClassicDialogue(skin: skin, layout: layout, width: textWidth)
              } else if !margins.separate {
                Spacer(minLength: 0)
              }
              if !margins.separate {
                ClassicDock(layout: layout).frame(width: layout.dockWidth).opacity(shelf.prefs.buttonsOpacity)
              }
            }
            .padding(.bottom, margins.separate ? max(21, layout.height * 0.025) : max(4, layout.height * 0.025))
          }
          .padding(.leading, layout.width * 0.03125)
          .padding(.trailing, layout.width * (margins.separate ? 0.03125 : 0.0125))
        } else if shelf.hidden && !margins.separate {
          Color.clear.contentShape(Rectangle()).onTapGesture { shelf.toggleHidden() }
            .onLongPressGesture { shelf.exportOriginal() }
        }
      }
      .frame(width: layout.width, height: layout.height)
    }
    .onDisappear { shelf.stopPace() }
  }

  private func location(_ name: String, _ layout: StageLayout) -> some View {
    let parts = name.components(separatedBy: " · ")
    let height = max(24, min(38, layout.height * 0.056))
    return Button {
      shelf.show(.library)
    } label: {
      HStack(spacing: 0) {
        ForEach(parts.indices, id: \.self) { i in
          Text(parts[i]).font(Antique.type(layout.phone ? 14 : 17))
            .foregroundColor(Color.black.opacity(0.9))
            .padding(.horizontal, 12)
            .frame(minWidth: i == 0 ? 99 : 51, minHeight: height)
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
private struct ClassicDialogue: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let width: CGFloat
  var body: some View {
    if let line = shelf.line {
      let both = line.secondary(in: shelf.prefs.subtitles) != nil
      let point = CGFloat(shelf.prefs.textSize) * (layout.phone ? 0.88 : 1)
      let minH = max(47, ceil(point * 1.38) * CGFloat(both ? 4 : (layout.phone ? 2 : 3)))
      let h = min(layout.height * 0.48, minH + 18)
      let name = line.speaker(in: shelf.prefs.subtitles)
      VStack(alignment: .leading, spacing: 1) {
        if !name.isEmpty || line.voice?.clean != nil {
          HStack(spacing: 4) {
            if !name.isEmpty {
              GoldScript(text:name,size:layout.phone ? 17 : 22)
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal,16).frame(minWidth:100, minHeight:layout.phone ? 37 : 47)
                .background(StoneBackdrop(skin: skin, opacity: shelf.prefs.frameOpacity))
                .overlay(Rectangle().stroke(Antique.gilt.opacity(0.84 * shelf.prefs.borderOpacity),lineWidth:1))
            }
            if line.voice?.clean != nil {
              let buttonSize = CGSize(width:layout.phone ? 99 : 132,height:layout.phone ? 48 : 62)
              Button {
                shelf.replay()
              } label: {
                Label("重播",systemImage:"play.fill")
              }
              .buttonStyle(BorderKeyStyle(skin:skin, key:"dock_back",size:buttonSize,active:false,gold:true))
              .accessibilityIdentifier("replay")
              .accessibilityLabel("重播" + name + "的配音")
            }
          }
        }
        TextPlate(size: CGSize(width: max(80, width-30), height: h-16), vertical: false,
                  compact: layout.phone, identifier: "history")
          .frame(width:width, height:h)
          .background(StoneBackdrop(skin:skin,opacity:shelf.prefs.frameOpacity))
          .overlay(Rectangle().stroke(Antique.gilt.opacity(0.75 * shelf.prefs.borderOpacity),lineWidth:1).allowsHitTesting(false))
      }
      .shadow(color:.black.opacity(0.6),radius:2,x:1,y:1)
    }
  }
}

@MainActor
private struct ClassicDock: View {
  @EnvironmentObject private var shelf: Shelf
  let layout: StageLayout
  var body: some View {
    let columns = Array(
      repeating: GridItem(.flexible(minimum: 44), spacing: 2), count: layout.dockColumns)
    let point: CGFloat = layout.phone ? 15 : 17
    return LazyVGrid(columns: columns, spacing: 0) {
      Button("存档") { shelf.showSlots(writing: true) }
        .accessibilityIdentifier("classic-save")
      Button("读档") { shelf.showSlots(writing: false) }
        .accessibilityIdentifier("classic-load")
      Button(shelf.pace == .automatic ? "暂停" : "自动") { shelf.toggleAutomatic() }
        .buttonStyle(
          SlateButtonStyle(
            active: shelf.pace == .automatic, height: layout.dockRow, pointSize: point,
            key: "dock_auto")
        )
        .accessibilityIdentifier("automatic")
        .keyboardShortcut("a", modifiers: [])
      Button(shelf.dialogueHidden ? "显字" : "隐字") { shelf.toggleDialogue() }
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
                  .multilineTextAlignment(.center)
                  .shadow(color: .black, radius: 1)
                  .padding(.bottom, 5)
              }
              ForEach(engine.choices.indices, id: \.self) { offset in
                Button {
                  shelf.advance(offset)
                } label: {
                  ClassicChoiceStrip(
                    skin: skin, number: offset + 1,
                    title: engine.choices[offset].label,
                    selected: shelf.prefs.highlightChoices && shelf.choiceHistory.contains(engine.mark(for:offset)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("choice-\(offset)")
              }
              HStack(spacing: 4) {
                Button("上页") { shelf.previousPage() }.disabled(!shelf.canGoBack)
                  .accessibilityIdentifier("previous-line")
                Button("存档") { shelf.showSlots(writing: true) }
                Button("读取") { shelf.showSlots(writing: false) }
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
      }
    }
  }
}
