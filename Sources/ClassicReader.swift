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
        PictureStage()
        if shelf.stopped {
          ClassicDecisions(skin: skin)
        } else if !shelf.hidden && !margins.textOutside {
          VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
              if let name = shelf.line?.place?.clean {
                location(name, layout)
              }
              Spacer(minLength: 0)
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
              ClassicDialogue(skin: skin, layout: layout, width: textWidth)
              if !margins.separate {
                ClassicDock(layout: layout).frame(width: layout.dockWidth)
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
      TextPlate(size: CGSize(width: max(80, width-30), height: h-16), vertical: false,
                compact: layout.phone)
        .frame(width:width, height:h)
        .background(StoneBackdrop(skin:skin,opacity:shelf.prefs.opacity))
        .overlay(Rectangle().stroke(Antique.gilt.opacity(0.75),lineWidth:1).allowsHitTesting(false))
        .overlay(alignment:.topLeading) {
          if !name.isEmpty || line.voice?.clean != nil {
            Button {
              if line.voice != nil { shelf.replay() } else { shelf.show(.history) }
            } label: {
              HStack(spacing:7) {
                GoldScript(text:name,size:layout.phone ? 16 : 20)
                if line.voice != nil {
                  Image(systemName:"play.fill").font(.caption).foregroundColor(Antique.gilt)
                }
              }
              .padding(.horizontal,14).frame(minWidth:96, minHeight:30)
              .background(StoneBackdrop(skin:skin))
              .overlay(Rectangle().stroke(Antique.gilt.opacity(0.8),lineWidth:1))
              .frame(minHeight:44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("replay")
            .offset(y:-37)
          }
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
      Button("回看") { shelf.show(.history) }
        .accessibilityIdentifier("history").keyboardShortcut("h", modifiers: [])
      Button("隐藏") { shelf.toggleHidden() }.accessibilityIdentifier("hide")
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
                    title: engine.choices[offset].label)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("choice-\(offset)")
              }
              HStack(spacing: 4) {
                Button("存档") { shelf.showSlots(writing: true) }
                Button("读取") { shelf.showSlots(writing: false) }
                Button("菜单") { shelf.show(.menu) }
              }.buttonStyle(SlateButtonStyle())
            } else {
              GoldScript(
                text: shelf.engine?.cursor.unavailable == true ? "到达未收录章节" : "本段结束",
                size: 24, spacing: 3)
              Text(shelf.scene?.title(in: shelf.prefs.subtitles) ?? "")
                .font(Antique.type(21)).foregroundColor(Antique.ivory)
              HStack(spacing: 4) {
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
