import SwiftUI

@MainActor
struct ClassicReader: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin

  var body: some View {
    GeometryReader { geo in
      let layout = StageLayout(geo.size)
      ZStack {
        PictureStage()
        if shelf.stopped {
          ClassicDecisions(skin: skin)
        } else if !shelf.hidden {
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
              ClassicDialogue(skin: skin, layout: layout)
                .frame(width: layout.dialogueWidth)
              ClassicDock(layout: layout).frame(width: layout.dockWidth)
            }
            .padding(.bottom, max(4, layout.height * 0.025))
          }
          .padding(.leading, layout.width * 0.03125)
          .padding(.trailing, layout.width * 0.0125)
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
  private var point: CGFloat {
    let requested = CGFloat(shelf.prefs.textSize)
    return layout.phone ? max(15, requested * 0.85) : requested
  }
  var body: some View {
    if let line = shelf.line {
      let both = line.secondary(in: shelf.prefs.subtitles) != nil
      let size = min(layout.height * 0.50, max(layout.dockHeight, point * (both ? 6.5 : 4.15)))
      VStack(alignment: .leading, spacing: 0) {
        let name = line.speaker(in: shelf.prefs.subtitles)
        if !name.isEmpty || line.voice?.clean != nil {
          HStack(spacing: 8) {
            if !name.isEmpty {
              GoldScript(text: name, size: layout.phone ? 16 : 20, spacing: 1.5)
            }
            Spacer(minLength: 3)
            if shelf.spokenID == line.id, let current = shelf.playback,
              current.language != current.requested
            {
              Text("暂无中文 · 日语原声")
                .font(.caption).foregroundColor(Antique.ivory)
            }
            if line.voice != nil {
              Button {
                shelf.replay()
              } label: {
                HStack(spacing: 5) {
                  Image(systemName: "speaker.wave.2.fill")
                  Text("重播").font(Antique.type(14))
                }.font(.caption).foregroundColor(Antique.ivory)
                  .frame(minWidth: 62, minHeight: 44).contentShape(Rectangle())
              }
              .buttonStyle(.plain).accessibilityIdentifier("replay")
              .keyboardShortcut("r", modifiers: [])
            }
          }
          .padding(.horizontal, 11)
          .frame(height: layout.phone ? 32 : 41)
        }
        GeometryReader { geo in
          ScrollView(showsIndicators: true) {
            Button {
              shelf.advance()
            } label: {
              VStack(alignment: .leading, spacing: 7) {
                Text(line.primary(in: shelf.prefs.subtitles))
                  .font(.system(size: point, design: .serif)).lineSpacing(layout.phone ? 3 : 5)
                  .fixedSize(horizontal: false, vertical: true)
                if let japanese = line.secondary(in: shelf.prefs.subtitles) {
                  Text(japanese)
                    .font(.system(size: max(14, point * 0.85), design: .serif))
                    .foregroundColor(Antique.ivory)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
              }
              .multilineTextAlignment(.leading)
              .foregroundColor(.white)
              .shadow(color: .black, radius: 0.6, x: 1, y: 1)
              .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
              .frame(
                maxWidth: .infinity, minHeight: max(8, geo.size.height - 1), alignment: .topLeading
              )
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(line.primary(in: shelf.prefs.subtitles))
            .accessibilityValue(line.secondary(in: shelf.prefs.subtitles) ?? "")
            .accessibilityIdentifier("next-line")
          }.id(shelf.page)
        }
      }
      .frame(height: size)
      .background(StoneBackdrop(skin: skin, opacity: shelf.prefs.opacity))
      .overlay(alignment: .bottomTrailing) {
        if let image = skin.sprite("page", columns: 16, state: 2) {
          Image(uiImage: image).resizable().frame(width: 14, height: 14).padding(3)
            .allowsHitTesting(false)
        }
      }
      .shadow(color: .black.opacity(0.62), radius: 2, x: 1, y: 1)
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
