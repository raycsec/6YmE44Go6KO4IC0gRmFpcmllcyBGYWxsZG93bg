import SwiftUI

@MainActor
struct Chronicle: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let management: Bool

  var body: some View {
    ZStack {
      OriginalBackground(skin: skin, key: "extras")
      VStack(spacing: 0) {
        HStack {
          if management {
            GoldScript(text: "资源管理", size: 20).padding(7).background(StoneBackdrop(skin: skin))
          }
          Spacer()
          Button("返回") { shelf.closePanel() }
            .buttonStyle(FileButtonStyle(skin: skin)).frame(width: 93)
            .accessibilityIdentifier("panel-done")
        }
        .padding(.trailing, 7).frame(height: max(45, layout.height * 0.105))
        Spacer(minLength: 1)
        if management {
          manager
        } else {
          VStack(spacing: max(1, layout.height * 0.009)) {
            entry("图鉴", "Gallery", "extrasArt", "album") { shelf.show(.gallery) }
            entry("音乐鉴赏", "Music", "extrasMusic", "music") { shelf.show(.music) }
            entry("章节回想", "Memory", "extrasRead", "chapters-index") { shelf.show(.library) }
            entry("制作人员", "Staff", "extrasStage", "staff") { shelf.show(.credits) }
            entry("资源管理", "Library", "extrasMusic", "manage-works") { shelf.show(.manage) }
          }.frame(width: layout.width * 0.8)
        }
        Spacer(minLength: 4)
      }
    }
  }

  private var manager: some View {
    VStack(spacing: 5) {
      Text(shelf.index?.story.title ?? "").font(Antique.type(22)).foregroundColor(Antique.ivory)
      if let index = shelf.index {
        Text("已收录 \(index.availableCount) 章　·　\(index.positions.count) 句")
          .font(.system(size: 16, design: .serif)).foregroundColor(.white)
        Text("日语原声 \(index.speechKeys.count) 条　·　中文录音 \(index.chineseClips.count) 条")
          .font(.system(size: 15, design: .serif)).foregroundColor(.white)
      }
      HStack(spacing: 4) {
        Button("导入资源包") {
          shelf.closePanel()
          shelf.requestImport()
        }.accessibilityIdentifier("update-pack")
        Button("重新载入") {
          shelf.closePanel()
          Task { await shelf.reload() }
        }
        if shelf.paths?.catalog.works.isEmpty == false {
          Button("切换作品") { shelf.show(.works) }
        }
      }.buttonStyle(FileButtonStyle(skin: skin)).disabled(shelf.isDemo)
      Text("从“文件”导入 .ffpack 资源、译文或中文录音包。已保存的进度按作品分别保留。")
        .font(.footnote).foregroundColor(Antique.ivory)
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
    .padding(15).background(StoneBackdrop(skin: skin)).modifier(Beveled(metallic: true))
    .frame(width: min(640, layout.width * 0.86))
  }

  private func entry(
    _ label: String, _ latin: String, _ key: String, _ id: String,
    _ action: @escaping () -> Void
  ) -> some View {
    let h = max(44, min(layout.height * 0.135, 90))
    return Button(action: action) {
      VStack(spacing: 0) {
        GoldScript(text: label, size: min(30, h * 0.46), spacing: 6)
        GoldScript(text: latin, size: max(10, h * 0.22), spacing: 1.4, roman: true)
      }
      .frame(maxWidth: .infinity, minHeight: h)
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
    }.buttonStyle(.plain).accessibilityIdentifier(id).accessibilityLabel(label)
  }
}

@MainActor
struct MusicRoom: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  private func move(_ delta: Int) {
    let n = skin.tracks.count
    if n > 0 { shelf.listen(((shelf.musicIndex ?? (delta > 0 ? -1 : 0)) + delta + n) % n) }
  }
  var body: some View {
    ZStack {
      OriginalBackground(skin: skin, key: "tracks")
      VStack(spacing: 0) {
        HStack(spacing: 4) {
          if layout.phone { Text("音量").font(Antique.type(14)).foregroundColor(.white) }
          Slider(value: shelf.bind(\.musicVolume), in: 0...1).tint(Antique.gilt)
            .frame(maxWidth: layout.width * 0.21, minHeight: 44).accessibilityLabel("背景音乐音量")
          transport("上一首", "trackPrev") { move(-1) }
          transport("播放", "trackPlay") {
            if shelf.musicPaused { shelf.pauseTrack() } else { shelf.listen(shelf.musicIndex ?? 0) }
          }
          transport("暂停", "trackPause") { shelf.pauseTrack() }
          transport("停止", "trackStop") { shelf.stopTrack() }
          transport("下一首", "trackNext") { move(1) }
          Spacer(minLength: 2)
          Button("返回") { shelf.show(.chronicle) }.buttonStyle(FileButtonStyle(skin: skin))
            .frame(width: layout.phone ? 62 : 118).accessibilityIdentifier("panel-done")
        }
        .padding(.horizontal, 6).frame(height: layout.phone ? 45 : layout.height * 0.098)
        .background(StoneBackdrop(skin: skin, opacity: 0.93))
        if skin.tracks.isEmpty {
          Spacer()
          Text("尚未导入音乐。").font(Antique.type(19)).padding(10)
            .background(StoneBackdrop(skin: skin))
          Spacer()
        } else if layout.phone {
          Spacer()
          LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 4) {
            ForEach(skin.tracks.indices, id: \.self) { number in
              track(number)
            }
          }.padding(.horizontal, 10)
          Spacer()
        } else {
          HStack(alignment: .top) {
            VStack(spacing: 0) {
              ForEach(skin.tracks.indices, id: \.self) { number in
                track(number)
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

  private func transport(_ name: String, _ key: String, _ action: @escaping () -> Void) -> some View
  {
    Button(action: action) {
      Group {
        if let tile = skin.sprite(key, columns: 4) {
          Image(uiImage: tile).resizable().scaledToFit()
        } else {
          Text(name).font(Antique.type(14))
        }
      }
      .frame(width: layout.phone ? 49 : 70, height: 44)
      .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(name)
  }
  private func track(_ number: Int) -> some View {
    let selected = shelf.musicIndex == number
    let id = "track\(number)"
    return Button {
      shelf.listen(number)
    } label: {
      ZStack {
        if let image = skin.sprite(id, columns: 4, state: selected ? 3 : 0) {
          Image(uiImage: image).resizable()
        } else {
          StoneBackdrop(skin: skin)
          GoldScript(text: skin.tracks[number], size: 18)
        }
      }
      .frame(height: layout.phone ? 39 : layout.height * 0.0888)
      .overlay(alignment: .trailing) {
        if selected {
          Image(systemName: shelf.musicPaused ? "pause.fill" : "speaker.wave.2.fill")
            .foregroundColor(.white).shadow(radius: 2).padding(6)
        }
      }
      .frame(height: layout.phone ? 46 : layout.height * 0.1)
      .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityIdentifier(id).accessibilityLabel("曲目 \(number+1)")
  }
}

@MainActor
struct GalleryRoom: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var mode = 0
  @State private var index: Int?
  @State private var seen: [FrameSpec] = []
  private var pages: [FrameSpec] {
    mode == 0 ? skin.backdrops.map { FrameSpec(background: $0) } : seen
  }
  var body: some View {
    let values = pages
    return ZStack {
      OriginalBackground(skin: skin, key: "album")
      VStack(spacing: 4) {
        HStack(spacing: 4) {
          Button("场景背景") { mode = 0 }.buttonStyle(FileButtonStyle(skin: skin, selected: mode == 0))
          Button("已读画面") { mode = 1 }.buttonStyle(FileButtonStyle(skin: skin, selected: mode == 1))
          Text("\(values.count) 幅").lineLimit(1).font(Antique.type(16))
            .foregroundColor(.white).padding(.horizontal, 10).frame(height: 36)
            .background(StoneBackdrop(skin: skin))
          Spacer(minLength: 4)
          Button("返回") { shelf.show(.chronicle) }.buttonStyle(FileButtonStyle(skin: skin))
            .accessibilityIdentifier("panel-done")
        }.frame(maxWidth: 660)
        ScrollView {
          LazyVGrid(
            columns: Array(
              repeating: GridItem(.flexible(), spacing: 5), count: layout.phone ? 3 : 4), spacing: 5
          ) {
            ForEach(values.indices, id: \.self) { n in
              Button {
                index = n
              } label: {
                GalleryImage(specification: values[n], thumbnail: true)
                  .aspectRatio(16 / 9, contentMode: .fit)
                  .modifier(Beveled(metallic: true))
              }.buttonStyle(.plain).accessibilityLabel("第 \(n+1) 幅")
            }
          }.id(mode)
          if values.isEmpty {
            Text("阅读后可在这里查看已解锁的画面。").font(Antique.type(17))
              .padding(16).background(StoneBackdrop(skin: skin))
          }
        }
      }.padding(.horizontal, 12).padding(.bottom, 7).accessibilityHidden(index != nil)
      if let i = index, values.indices.contains(i) {
        GalleryImage(specification: values[i], thumbnail: false)
          .frame(width: layout.width, height: layout.height)
          .contentShape(Rectangle()).onTapGesture { index = nil }
          .gesture(
            DragGesture(minimumDistance: 35).onEnded { delta in
              if abs(delta.translation.width) > 40 {
                index = (i + (delta.translation.width < 0 ? 1 : -1)).clamped(
                  to: 0...(values.count - 1))
              }
            }
          )
          .overlay(alignment: .topLeading) {
            Button("存图") { shelf.exportOriginal(values[i]) }
              .disabled(shelf.exporting)
              .font(Antique.type(16)).foregroundColor(Antique.ivory)
              .frame(width: 72, height: 44).background(Color.black.opacity(0.75))
              .accessibilityLabel("保存这幅原图到相册")
          }
          .overlay(alignment: .topTrailing) {
            Button("\(i+1) / \(values.count)   ×") { index = nil }
              .font(.callout).foregroundColor(.white)
              .padding(.horizontal, 12).frame(height: 44).background(Color.black.opacity(0.74))
          }
      }
    }
    .onAppear {
      guard let book = shelf.index?.story else { return }
      var found = Set<FrameSpec>()
      var frames: [FrameSpec] = []
      for chapter in book.scenes where chapter.included {
        for line in chapter.lines where shelf.visited.contains(line.id) {
          var states: [[Int: Int]] = [[:]]
          if let variant = line.variant {
            states = []
            let seenAlt = shelf.seenVariants.contains("alt:" + line.id)
            if !seenAlt || shelf.seenVariants.contains("base:" + line.id) {
              states.append([variant.flag: variant.value == 0 ? 1 : 0])
            }
            if seenAlt { states.append([variant.flag: variant.value]) }
          }
          for flags in states {
            let spec = FrameSpec(line, flags: flags)
            if spec.bg == nil && spec.layers.isEmpty { continue }
            if found.insert(spec).inserted { frames.append(spec) }
          }
        }
      }
      seen = frames
    }
  }
}

@MainActor
private struct GalleryImage: View {
  @EnvironmentObject private var shelf: Shelf
  let specification: FrameSpec
  let thumbnail: Bool
  @State private var bitmap: UIImage?
  var body: some View {
    ZStack {
      Color.black
      if let bitmap {
        Image(uiImage: bitmap).resizable().scaledToFit()
      } else {
        ProgressView().tint(.white)
      }
    }
    .task(id: specification) {
      guard let paths = shelf.paths else { return }
      bitmap = nil
      let result = await (thumbnail ? Compositor.thumbnails : Compositor.gallery).frame(specification, media: paths, canvas: shelf.canvas, thumbnail: thumbnail)
      if !Task.isCancelled { bitmap = result }
    }
  }
}

@MainActor
struct CreditsRoom: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  var body: some View {
    ZStack(alignment: .bottom) {
      OriginalBackground(skin: skin, key: "staff")
      HStack {
        GoldScript(text: shelf.index?.story.title ?? "", size: 21, spacing: 3)
        Spacer()
        Button("返回年代记") { shelf.show(.chronicle) }
          .buttonStyle(FileButtonStyle(skin: skin)).frame(width: 130)
          .accessibilityIdentifier("panel-done")
      }
      .padding(.horizontal, 9).padding(.vertical, 3).background(StoneBackdrop(skin: skin))
    }
  }
}
