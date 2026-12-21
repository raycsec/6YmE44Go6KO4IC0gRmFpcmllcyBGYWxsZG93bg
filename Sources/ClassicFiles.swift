import SwiftUI

struct FileButtonStyle: ButtonStyle {
  let skin: ClassicSkin
  var selected = false
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(Antique.type(16)).foregroundColor(Antique.ivory)
      .lineLimit(1).minimumScaleFactor(0.66)
      .shadow(color: .black, radius: 0.7, x: 1, y: 1)
      .padding(.horizontal, 3)
      .frame(minWidth: 44, maxWidth: .infinity, minHeight: 37)
      .background(BrassBackdrop(skin: skin))
      .overlay { if selected { Antique.gilt.opacity(0.25) } }
      .modifier(Beveled(metallic: true, inset: configuration.isPressed || selected))
      .frame(minHeight: 44).contentShape(Rectangle())
      .opacity(enabled ? 1 : 0.5)
  }
}
@MainActor
struct ClassicFiles: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  @State private var pending: Int?
  @State private var operation: ConfirmationKind = .load
  @State private var deleting = false
  @State private var renaming = false
  @State private var name = ""
  @State private var editing: Int?
  @State private var memoPage = 0
  @State private var memo = ""
  @State private var memoVisible = false
  @State private var requestedPage = ""
  @State private var jumpVisible = false
  private var write: Bool { shelf.engine != nil && shelf.classicWrite }
  private var sheet: String { write ? "slots" : "slotsLoad" }
  private var last: Int? {
    shelf.slots.filter { $0.key > 0 }
      .max { $0.value.timestamp < $1.value.timestamp }?.key
  }

  var body: some View {
    GeometryReader { geo in
      let layout = StageLayout(geo.size)
      let recent = last
      ZStack {
        if let paper = skin.paper {
          Image(uiImage: paper).resizable(resizingMode: .tile)
        } else {
          Antique.ivory
        }
        VStack(spacing: 0) {
          header(layout).frame(height: max(48, layout.slotHeader))
          if layout.needsTallGrid {
            ScrollView {
              grid(layout, recent: recent)
            }.id(shelf.filePage)
          } else {
            grid(layout, recent: recent)
            Spacer(minLength: 0)
          }
        }
        .allowsHitTesting(pending == nil)
        .accessibilityHidden(pending != nil)
        if let number = pending {
          let heading=number == 0 ? "自动进度" : "存档 \(number)"
          let verb = operation == .delete ? "删除" : operation == .overwrite ? "覆盖" : operation == .save ? "写入" : "读取"
          GameConfirm(
            skin:skin,title:verb+heading+"？",detail:shelf.slots[number]?.preview ?? shelf.line?.zh ?? "",accept:verb
          ) {
            apply(number,operation)
            pending=nil
          } cancel: { pending=nil }
        }
      }
      .frame(width: layout.width, height: layout.height)
      .alert("修改存档名称", isPresented: Binding(get: { editing != nil }, set: {
        if !$0 { editing = nil }
      })) {
        TextField("名称", text: $name).accessibilityIdentifier("save-name")
        Button("取消", role: .cancel) { editing = nil }
        Button("确定") {
          if let number = editing { shelf.rename(number, to: name) }
          renaming = false
          editing = nil
        }.accessibilityIdentifier("rename-done")
      } message: { Text("留空会恢复日期和时间。") }
      .alert("第 \(memoPage+1) 页备注", isPresented: $memoVisible) {
        TextField("本页备注", text:$memo).accessibilityIdentifier("page-note-field")
        Button("取消",role:.cancel) {}
        Button("保存") { shelf.changeMemo(memo,page:memoPage) }
          .accessibilityIdentifier("page-note-save")
      } message: { Text("最多 140 字，留空即可清除。") }
      .alert("前往存档页",isPresented:$jumpVisible) {
        TextField("页码",text:$requestedPage).keyboardType(.numberPad)
          .accessibilityIdentifier("page-jump-field")
        Button("取消",role:.cancel) {}
        Button("前往") {
          if let target=StageLayout.displayIndex(requestedPage,last:StageLayout.maxPage) {
            shelf.filePageChanged(target)
          }
        }.disabled(StageLayout.displayIndex(requestedPage,last:StageLayout.maxPage)==nil)
          .accessibilityIdentifier("page-jump-go")
      } message: { Text("输入页码即可前往，空白页也能直接存档。") }
    }
  }

  private func header(_ layout: StageLayout) -> some View {
    HStack(spacing: layout.phone ? 3 : 7) {
      if let plate = skin.crop(sheet, 15, 7, 240, 39) {
        Image(uiImage: plate).resizable().scaledToFit().frame(width: layout.width * (layout.phone ? 0.13:0.17))
          .accessibilityLabel(write ? "存档" : "读档")
      } else {
        Text(write ? "存档" : "读档").font(Antique.type(19)).foregroundColor(.black)
      }
      Button {
        memoPage=shelf.filePage
        memo=shelf.pageMemo
        memoVisible=true
      } label: {
        HStack(spacing:4) {
          Image(systemName:shelf.pageMemo.isEmpty ? "square.and.pencil" : "note.text")
          if !layout.phone || layout.width>625 {
            Text(shelf.pageMemo.clean ?? "备注").lineLimit(1).truncationMode(.tail)
          }
        }.frame(maxWidth:.infinity)
      }.accessibilityLabel("本页备注").accessibilityValue(shelf.pageMemo)
        .accessibilityIdentifier("page-note")
      if shelf.slots[0] != nil && !write {
        Button("自动档") {
          request(0,deleting ? .delete:.load)
        }.disabled(renaming).accessibilityIdentifier("load-0")
      }
      Button(renaming ? "取消" : "改名") { renaming.toggle(); deleting = false }
        .buttonStyle(FileButtonStyle(skin: skin, selected: renaming))
        .accessibilityIdentifier("rename-mode")
      Button(deleting ? "取消" : "删除") { deleting.toggle(); renaming = false }
        .buttonStyle(FileButtonStyle(skin: skin, selected: deleting)).accessibilityIdentifier(
          "delete-mode")
      if shelf.engine != nil {
        Button(write ? "读档" : "存档") {
          deleting = false
          renaming = false
          shelf.classicWrite.toggle()
        }.accessibilityIdentifier("switch-slots")
      }
      step(-1)
      Menu {
        Button("输入页码…") { requestedPage="";jumpVisible=true }
          .accessibilityIdentifier("type-page")
        ForEach(shelf.pageNumbers, id: \.self) { page in
          let suffix=shelf.fileMemos[page].map { "　"+String($0.prefix(12)) } ?? ""
          Button("第 \(page + 1) 页"+suffix) { shelf.filePageChanged(page) }
        }
      } label: {
        Text("第\(shelf.filePage+1)页")
          .font(.system(size: 15, weight: .semibold, design: .serif))
          .foregroundColor(Antique.ivory)
          .lineLimit(1).minimumScaleFactor(0.58)
          .frame(width: layout.phone ? 60 : 86, height: 36)
          .background(Antique.night).modifier(Beveled(metallic: true, inset: true))
          .frame(height: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain).accessibilityIdentifier("pick-page")
      step(1)
      Button("返回") { shelf.closePanel() }.accessibilityIdentifier("panel-done")
    }
    .buttonStyle(FileButtonStyle(skin: skin)).padding(.horizontal, 6)
  }

  private func step(_ delta: Int) -> some View {
    let goal = shelf.filePage + delta
    let allowed = (0...StageLayout.maxPage).contains(goal)
    return Button {
      shelf.filePageChanged(goal)
    } label: {
      Group {
        if let arrow = skin.sprite(
          delta < 0 ? "slotsLeft" : "slotsRight", columns: 4, state: allowed ? 0 : 3)
        {
          Image(uiImage: arrow).resizable().scaledToFit().frame(width: 32, height: 39)
        } else {
          Image(systemName: delta < 0 ? "chevron.left" : "chevron.right").foregroundColor(.black)
        }
      }
      .frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .buttonStyle(.plain).disabled(!allowed)
    .accessibilityLabel(delta < 0 ? "上一页" : "下一页")
    .accessibilityIdentifier(delta < 0 ? "previous-page" : "next-page")
  }

  private func grid(_ layout: StageLayout, recent: Int?) -> some View {
    let height = max(61, layout.slotHeight)
    let width = layout.slotWidth
    return ZStack(alignment: .topLeading) {
      if let image = skin.crop(sheet, 4, 76, 1272, 624) {
        Image(uiImage: image).resizable().frame(width: width * 3, height: height * 6)
      } else {
        Antique.indigo
      }
      VStack(spacing: 0) {
        ForEach(0..<6, id: \.self) { row in
          HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { col in
              if let n = StageLayout.slot(shelf.filePage, row * 3 + col) {
                tile(n, recent: recent, width: width, height: height, small: layout.phone)
              } else {
                Color.black.opacity(0.65).frame(width: width, height: height)
              }
            }
          }
        }
      }
    }
    .frame(width: width * 3, height: height * 6)
    .simultaneousGesture(
      DragGesture(minimumDistance: 40).onEnded { movement in
        if abs(movement.translation.width) > max(55, abs(movement.translation.height) * 1.7) {
          shelf.filePageChanged(shelf.filePage + (movement.translation.width < 0 ? 1 : -1))
        }
      })
  }

  private func request(_ slot:Int,_ action:ConfirmationKind) {
    guard shelf.prefs.confirm(action) else { apply(slot,action); return }
    operation=action
    pending=slot
  }
  private func apply(_ slot:Int,_ action:ConfirmationKind) {
    switch action {
    case .delete: shelf.erase(slot)
    case .save,.overwrite: shelf.save(slot)
    case .load: shelf.load(slot)
    default: break
    }
  }

  private func tile(_ slot: Int, recent: Int?, width: CGFloat, height: CGFloat, small: Bool)
    -> some View
  {
    let record = shelf.slots[slot]
    let number = String(format: "%03lld", Int64(slot))
    return Button {
      if renaming, let record {
        editing = slot
        name = record.displayName
      } else if deleting { request(slot,.delete) }
      else if write { request(slot,record != nil ? .overwrite:.save) }
      else { request(slot,.load) }
    } label: {
      HStack(spacing: 0) {
        ZStack {
          if record != nil {
            ClassicThumbnail(entry: record)
          } else if let empty = skin.image("slotsEmpty") {
            Image(uiImage: empty).resizable().scaledToFit()
          } else {
            Text("空").foregroundColor(.white)
          }
        }
        .frame(width: width * 0.335, height: height * 0.77)
        .clipped()
        .padding(.leading, width * 0.019).padding(.trailing, width * 0.02)
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 2) {
            if let record {
              Text((record.automatic == true ? "自动 · " : "") + (record.label?.clean ?? ("No." + number)))
                .font(Antique.type(small ? 11 : 14)).lineLimit(1)
              Spacer(minLength: 1)
              if recent == slot, let badge = skin.image("slotsNew") {
                Image(uiImage: badge).resizable().scaledToFit().frame(width: width * 0.139)
              }
            } else {
              Text("No.\(number)").font(Antique.type(small ? 11 : 14))
              Spacer(minLength: 1)
            }
          }
          .lineLimit(1).minimumScaleFactor(0.67)
          .foregroundColor(.white).shadow(color: .black, radius: 0.7, x: 1, y: 1)
          .frame(height: height * 0.30)
          details(record, small: small).frame(height: height * 0.61)
        }
        .padding(.horizontal, width * 0.014)
        .frame(maxWidth: .infinity)
      }
      .frame(width: width, height: height)
      .clipped().contentShape(Rectangle())
      .overlay {
        if deleting, record != nil, let film = skin.image("slotsDeleting") {
          Image(uiImage: film).resizable().allowsHitTesting(false)
        }
      }
    }
    .buttonStyle(.plain)
    .disabled(record == nil && (!write || deleting || renaming))
    .accessibilityLabel("存档 \(slot) " + (record?.displayName ?? "空白"))
    .accessibilityValue([record?.label, record?.place, record?.clockText].compactMap { $0 }.joined(separator: " "))
    .accessibilityIdentifier((write ? "save-" : "load-") + String(slot))
  }

  private func details(_ entry: Bookmark?, small: Bool) -> some View {
    let line = shelf.index?.line(entry?.cursor.lineID)
    let title = shelf.index?.scene(entry?.cursor.lineID)?.title(in: shelf.prefs.subtitles)
    return VStack(alignment: .leading, spacing: 2) {
      if let entry {
        Text(entry.place?.clean ?? line?.place?.clean ?? title ?? entry.title)
          .font(Antique.type(small ? 12 : 16))
          .lineLimit(1).minimumScaleFactor(0.70).foregroundColor(Antique.ivory)
        Text(entry.clockText).font(.system(size: small ? 11 : 14).monospacedDigit())
          .lineLimit(1).minimumScaleFactor(0.78).foregroundColor(Antique.highlight)
      } else {
        Text("空白存档").font(Antique.type(small ? 12 : 15))
          .lineLimit(1).foregroundColor(Antique.highlight.opacity(0.8))
      }
    }
    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
  }
}
@MainActor
private struct ClassicThumbnail: View {
  @EnvironmentObject private var shelf: Shelf
  let entry: Bookmark?
  @State private var frame: UIImage?

  var body: some View {
    let line = shelf.index?.line(entry?.cursor.lineID)
    let spec = FrameSpec(line, flags: entry?.cursor.flags ?? [:])
    return ZStack {
      Color(red: 0.34, green: 0.40, blue: 0.42)
      if let frame {
        Image(uiImage: frame).resizable().scaledToFit()
      } else if line != nil {
        Color.black
      }
    }
    .task(id: spec) {
      guard let paths = shelf.paths, line != nil else {
        frame = nil
        return
      }
      let image = await Compositor.thumbnails.frame(spec, media: paths, canvas: shelf.canvas, thumbnail: true)
      if !Task.isCancelled { frame = image }
    }
    .accessibilityHidden(true)
  }
}
