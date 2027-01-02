import SwiftUI

/// Original save slots run top to bottom, then left to right. Only the
/// display order changes. The stored IDs, including quick and live, are stable.
struct FileGridLayout {
  static let rows = 6
  static let columns = 3
  let rowHeight: CGFloat
  let headerHeight: CGFloat
  let scrolls: Bool

  init(_ layout: StageLayout) {
    headerHeight = max(48,layout.slotHeader)
    rowHeight = max(74,layout.slotHeight)
    scrolls = headerHeight + rowHeight * CGFloat(Self.rows) > layout.height
  }

  static func slot(_ page:Int,row:Int,column:Int) -> Int? {
    guard (0..<rows).contains(row), (0..<columns).contains(column) else { return nil }
    return StageLayout.slot(page,column * rows + row)
  }

}

private struct FileArrowStyle: ReaderControlArt {
  let skin: ClassicSkin
  let delta: Int
  @State private var hover = false
  @Environment(\.isEnabled) private var enabled
  func paint(configuration: ButtonStyleConfiguration) -> some View {
    let state=ControlFrame.column(columns:4,enabled:enabled,selected:false,
                                  pressed:configuration.isPressed,hover:hover)
    return Group {
      if let arrow=skin.sprite(delta < 0 ? "slotsLeft" : "slotsRight",columns:4,state:state) {
        Image(uiImage:arrow).resizable().scaledToFit().frame(width:32,height:39)
      } else {
        configuration.label.foregroundColor(.black).opacity(enabled ? 1:0.52)
      }
    }
    .frame(width:44,height:44).contentShape(Rectangle())
    .onHover { hover=$0 }
  }
}

private struct FileTileStyle: ReaderControlArt {
  let skin: ClassicSkin
  let selected: Bool
  let deleting: Bool
  let writing: Bool
  @State private var hover = false
  @Environment(\.isEnabled) private var enabled
  @ViewBuilder
  func paint(configuration: ButtonStyleConfiguration) -> some View {
    if skin.third {
      let state=ControlFrame.column(columns:3,enabled:enabled,selected:selected,
                                    pressed:configuration.isPressed,hover:hover)
      configuration.label
        .background {
          if let plate=skin.thirdFrame(writing ? "saveSlot":"loadSlot",state:state) {
            Image(uiImage:plate).resizable().overlay(Color.black.opacity(0.25))
          } else { Antique.deep }
        }
        .overlay(Rectangle().strokeBorder(deleting ? Color.red:Antique.gilt,
                                          lineWidth:selected || hover ? 2:0.45))
        .opacity(enabled ? 1:0.63)
        .onHover { hover=$0 }
    } else { earlier(configuration) }
  }
  private func earlier(_ configuration:ButtonStyleConfiguration) -> some View {
    let highlight = enabled && (hover || configuration.isPressed)
    let key = deleting ? "slotsDeleting" : selected ? "slotsOverlay" : "slotsActive"
    return configuration.label.overlay {
      if selected || highlight, let image=skin.image(key) {
        Image(uiImage:image).resizable().allowsHitTesting(false).accessibilityHidden(true)
      }
    }
    .onHover { hover=$0 }
  }
}

/// The same anchored editor is used by save pages and gallery indices.
/// Each destination owns its validation and accessibility identifiers.
protocol ReaderTextTarget {
    var title: String { get }
    var fields: (label: String, id: String, action: String, button: String) { get }
    var isJump: Bool { get }
    var message: String { get }
    var limit: Int { get }
    var cancelLabel: String { get }
    var cancelID: String { get }
    func accepts(_ input: String) -> Bool
}

enum FileTextTarget: Hashable, ReaderTextTarget {
    case name(Int), note(Int), jump

    var cancelLabel: String { "取消" }
    var cancelID: String { "file-edit-cancel" }

    var title: String {
        switch self {
        case .name: return "修改存档名称"
        case .note(let page): return "第 \(page+1) 页备注"
        case .jump: return "前往存档页"
        }
    }
    var fields: (label: String, id: String, action: String, button: String) {
        switch self {
        case .name: return ("名称", "save-name", "确定", "rename-done")
        case .note: return ("本页备注", "page-note-field", "保存", "page-note-save")
        case .jump: return ("页码", "page-jump-field", "前往", "page-jump-go")
        }
    }
    var isJump: Bool {
        if case .jump = self { return true }
        return false
    }

    var message:String {
        switch self {
        case .name(let slot): return "存档 \(slot) · 留空恢复日期和时间"
        case .note: return "留空即可清除本页备注"
        case .jump: return "输入页码即可前往空白页或已有存档页"
        }
    }

    var limit:Int {
        switch self {
        case .name: return 64
        case .note: return 140
        case .jump: return 20
        }
    }

    func accepts(_ input:String) -> Bool {
        if isJump { return StageLayout.displayIndex(input,last:StageLayout.maxPage) != nil }
        // Keep in-progress IME composition intact. Never store a truncated draft.
        return input.trimmingCharacters(in:.whitespacesAndNewlines).count <= limit
    }
}

typealias SlotEditGate = @MainActor (Int, @escaping @MainActor @Sendable (Bool) -> Void) -> Void

/// One editor stays attached to the selected card, even when a keyboard or a
/// menu changes the system presentation window. Only this subtree observes typing.
@MainActor
struct FileEditPrompt<Target: ReaderTextTarget>: View {
    @Environment(\.interfaceLanguage) private var uiLanguage
  @EnvironmentObject private var pads: ReaderGamepads
  @State private var ticket=UUID()
  @State private var answered=false
  @State private var draft:String
  @FocusState private var typing:Bool
  let skin:ClassicSkin?
  let target:Target
  let prepareName: SlotEditGate?
  @State private var waiting: UUID?
  let commit:(String)->Void
  let cancel:()->Void
  let allowsAnswer:()->Bool

  init(skin:ClassicSkin?, target:Target, initial:String, prepareName:SlotEditGate? = nil,
       allowsAnswer:@escaping ()->Bool = { true },
       commit:@escaping (String)->Void, cancel:@escaping ()->Void) {
    self.skin=skin
    self.target=target
    self.prepareName=prepareName
    self.allowsAnswer=allowsAnswer
    self.commit=commit
    self.cancel=cancel
    _draft=State(initialValue:initial)
  }

  private func deferRename(_ accept:Bool) -> Bool {
    if !accept { waiting=nil; return false }
    guard let prepareName, let file=target as? FileTextTarget, case .name(let slot)=file else { return false }
    guard waiting == nil else { return true }
    let ticket=UUID(), value=draft
    waiting=ticket
    prepareName(slot) { ready in
      guard waiting == ticket else { return }
      waiting=nil
      guard ready, !answered, draft == value, allowsAnswer() else { return }
      answered=true
      typing=false
      commit(value)
    }
    return true
  }

  private func finish(_ accept:Bool) {
    guard allowsAnswer() else { return }
    guard !answered, !accept || target.accepts(draft) else { return }
    if deferRename(accept) { return }
    answered=true
    typing=false
    if accept { commit(draft) } else { cancel() }
  }

  @ViewBuilder private func button(_ label:String, accept:Bool) -> some View {
    if let skin {
      Button(label) { finish(accept) }
        .buttonStyle(FileButtonStyle(skin:skin,multiline:label.contains("\n")))
    } else {
      Button(label) { finish(accept) }.readerInteractiveStyle(.bordered).frame(minHeight:44)
    }
  }

  // One accessible UIKit action per button. The SwiftUI face draws the
  // original game states and binds the optional hardware shortcut only.
  private func actionButton(_ name:String,id:String,accept:Bool) -> some View {
    ZStack {
      button(name,accept:accept)
        .readerShortcut(accept ? .confirm:.cancel)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      PromptHitTarget(id,label:name,selected:false) { finish(accept) }
        .frame(maxWidth:.infinity,minHeight:44,maxHeight:44)
    }
    .frame(width:70,height:44)
  }

  var body:some View {
    let fields=target.fields
    let valid=waiting == nil && target.accepts(draft)
    return GeometryReader { geo in
      // Compact landscape keeps the same row under the finger throughout editing.
      let topAligned=typing || geo.size.height < 540
      ZStack(alignment:topAligned ? .top:.center) {
        Color.black.opacity(0.64).contentShape(Rectangle())
          .onTapGesture { guard !answered, allowsAnswer() else { return }; if typing { typing=false } else { finish(false) } }
          .accessibilityHidden(true)
        VStack(spacing:6) {
          HStack(spacing:8) {
            Text(uiLanguage.notice(target.title)).font(Antique.type(18)).foregroundColor(Antique.ivory)
              .lineLimit(2).minimumScaleFactor(0.75)
            Spacer(minLength:4)
            if waiting != nil {
              ProgressView().controlSize(.small).tint(.white).accessibilityLabel(uiLanguage.ui(fields.action))
            } else if target.isJump && topAligned {
              Text(uiLanguage.notice(target.message)).font(Antique.type(14)).foregroundColor(.white)
                .lineLimit(2).minimumScaleFactor(0.75)
            } else if !target.isJump {
              Text("\(draft.count)/\(target.limit)").font(.caption.monospacedDigit())
                .foregroundColor(valid ? Antique.highlight:.red)
            }
          }
          if !topAligned {
            Text(uiLanguage.notice(target.message)).font(Antique.type(14)).foregroundColor(.white)
              .frame(maxWidth:.infinity,alignment:.leading)
          }
          HStack(spacing:6) {
            TextField("",text:$draft,prompt:Text(uiLanguage.ui(fields.label)).foregroundColor(.white.opacity(0.8)))
              .keyboardType(target.isJump ? .numberPad:.default)
              .autocorrectionDisabled().textInputAutocapitalization(.never)
              .font(Antique.type(16)).foregroundColor(.white)
              .focused($typing).textFieldStyle(.plain)
              .padding(.horizontal,9).frame(height:44)
              .background {
                if let panel=skin?.image("slotsEdit") {
                  Image(uiImage:panel).resizable().accessibilityHidden(true)
                } else { Antique.indigo }
              }
              .disabled(waiting != nil || answered)
              .submitLabel(.done).onSubmit { finish(true) }
              .accessibilityLabel(uiLanguage.ui(fields.label)).accessibilityHint(uiLanguage.notice(target.message))
              .accessibilityIdentifier(fields.id)
            actionButton(uiLanguage.ui(fields.action),id:fields.button,accept:true)
              .disabled(!valid || answered)
            actionButton(uiLanguage.ui(target.cancelLabel),id:target.cancelID,accept:false)
              .disabled(answered)
          }
        }
        .padding(.horizontal,12).padding(.vertical,topAligned ? 5:12).frame(maxWidth:508)
        .background {
          if let top=skin?.dialogPaint() {
            Image(uiImage:top).resizable().accessibilityHidden(true)
          } else { Antique.night }
        }
        .modifier(Beveled(metallic:true))
        .padding(.horizontal,6).padding(.top,topAligned ? 6:0)
      }
      .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { guard !answered, allowsAnswer() else { return }; if typing { typing=false } else { finish(false) } }
      .background {
        if skin == nil {
          ReaderSheetMarker(pads:pads,ticket:ticket)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .onAppear { pads.showPrompt(ticket) }
      .onDisappear { waiting=nil; pads.hidePrompt(ticket) }
      .task(id:ticket) {
        guard target.isJump else { return }
        await Task.yield()
        guard !Task.isCancelled, !answered else { return }
        guard allowsAnswer() else { return }
        typing=true
      }
      .onReceive(pads.presses) { entry in
        guard entry.0 == ticket else { return }
        if entry.1 == .back { finish(false) }
        else if entry.1 == .accept { finish(true) }
      }
    }
  }
}

@MainActor
private struct SlotCommentPrompt: View {
  private enum PadChoice { case play, stay, cancel }
  @State private var padChoice:PadChoice?
  @Environment(\.interfaceLanguage) private var uiLanguage
  @EnvironmentObject private var pads: ReaderGamepads
  @State private var ticket=UUID()
  @State private var answered=false
  let skin: ClassicSkin
  let slot: Int
  let operation: ConfirmationKind
  let detail: String
  // Editing should not regenerate the whole page menu and its slot list on every keystroke.
  @State private var draft: String
  @FocusState private var typing: Bool
  @State private var waiting: UUID?
  let prepare: SlotEditGate
  let save: (String, Bool) -> Void
  let cancel: () -> Void
  let allowsAnswer: () -> Bool

  init(skin: ClassicSkin, slot: Int, operation: ConfirmationKind, detail: String,
       draft: String, prepare:@escaping SlotEditGate, allowsAnswer:@escaping ()->Bool,
       save: @escaping (String, Bool) -> Void, cancel: @escaping () -> Void) {
    self.skin=skin
    self.slot=slot
    self.operation=operation
    self.detail=detail
    _draft=State(initialValue:draft)
    self.prepare=prepare
    self.save=save
    self.allowsAnswer=allowsAnswer
    self.cancel=cancel
  }

  // A return key may be delivered as both onSubmit and a default shortcut.
  // A single decision owns the complete lifetime of this editor.
  private func finish(stay: Bool?) {
    guard allowsAnswer() else { return }
    guard !answered, stay == nil || draft.count <= Bookmark.commentLimit else { return }
    guard let stay else {
      waiting=nil
      answered=true
      typing=false
      cancel()
      return
    }
    guard waiting == nil else { return }
    let request=UUID(), value=draft
    waiting=request
    prepare(slot) { ready in
      guard waiting == request else { return }
      waiting=nil
      guard ready, !answered, draft == value, allowsAnswer() else { return }
      answered=true
      typing=false
      save(value,stay)
    }
  }

  var body: some View {
    let overwrite = operation == .overwrite
    let key = operation.sourceDialog ?? "dlgConfirm"
    let count = draft.count
    let valid = !answered && waiting == nil && count <= Bookmark.commentLimit
    ZStack(alignment:typing ? .top:.center) {
      Color.black.opacity(0.65).contentShape(Rectangle()).onTapGesture {
        guard !answered, allowsAnswer() else { return }; if typing { typing=false } else { finish(stay:nil) }
      }.accessibilityHidden(true)
      VStack(spacing:6) {
        if !typing {
          HStack {
            Text(uiLanguage.ui((overwrite ? "覆盖存档 " : "写入存档 ") + String(slot), (overwrite ? "上書きセーブ " : "新規セーブ ") + String(slot)))
              .font(Antique.type(20)).foregroundColor(Antique.ivory)
            Spacer(minLength:8)
          }
        }
        if !detail.isEmpty && !typing {
          Text(detail).font(Antique.type(14)).foregroundColor(.white).lineLimit(1)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        HStack(spacing:6) {
          // The IME owns marked text. Never write a shortened string back
          // during an edit, even while composing across the character limit.
          TextField("",text:$draft,prompt:Text(uiLanguage.ui("存档备注（可留空）")).foregroundColor(.white.opacity(0.78)))
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .font(Antique.type(16)).foregroundColor(.white)
            .focused($typing).textFieldStyle(.plain)
            .padding(.horizontal,9).frame(height:44)
            .background {
              if let panel=skin.image("slotsEdit") {
                Image(uiImage:panel).resizable().accessibilityHidden(true)
              } else { Antique.indigo }
            }
            .disabled(waiting != nil || answered)
            .submitLabel(.done).onSubmit { finish(stay:false) }
            .accessibilityLabel(uiLanguage.ui("存档备注"))
            .accessibilityHint(uiLanguage.ui("可留空", "空欄でも保存できます"))
            .accessibilityIdentifier("slot-comment-field")
          Group {
            if waiting != nil {
              ProgressView().controlSize(.small).tint(Antique.highlight)
            } else {
              Text(verbatim:"\(count)/\(Bookmark.commentLimit)")
                .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                .foregroundColor(count <= Bookmark.commentLimit ? Antique.highlight : .red)
                .accessibilityIdentifier("slot-comment-length")
            }
          }.frame(width:58,alignment:.trailing)
        }
        .frame(height:44)
        HStack(spacing:6) {
          Button(overwrite ? uiLanguage.ui("覆盖并继续") : uiLanguage.ui("保存并继续")) { finish(stay:false) }
            .buttonStyle(SourceButtonStyle(skin:skin,key:"dlgYes",columns:3,selected:padChoice == .play))
            .accessibilityAddTraits(padChoice == .play ? .isSelected:[])
            .disabled(!valid)
            .accessibilityIdentifier("confirm").readerShortcut(.confirm)
          Button(overwrite ? uiLanguage.ui("覆盖并留在本页") : uiLanguage.ui("保存并留在本页")) { finish(stay:true) }
            .buttonStyle(FileButtonStyle(skin:skin,selected:padChoice == .stay)).accessibilityIdentifier("save-and-stay")
            .accessibilityAddTraits(padChoice == .stay ? .isSelected:[])
            .disabled(!valid)
          Button(uiLanguage.ui("取消")) { finish(stay:nil) }
            .buttonStyle(SourceButtonStyle(skin:skin,key:"dlgNo",columns:3,selected:padChoice == .cancel))
            .accessibilityAddTraits(padChoice == .cancel ? .isSelected:[])
            .accessibilityIdentifier("cancel").readerShortcut(.cancel)
        }
      }
      .padding(.horizontal,12).padding(.vertical,typing ? 0 : 12).frame(maxWidth:490)
      .background {
        if let top=skin.dialogPaint(key) {
          Image(uiImage:top).resizable()
        } else { Antique.night }
      }
      .modifier(Beveled(metallic:true))
    }
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { guard !answered, allowsAnswer() else { return }; if typing { typing=false } else { finish(stay:nil) } }
    .onAppear { pads.showPrompt(ticket,padButtons:true) }
    .onDisappear { waiting=nil; pads.hidePrompt(ticket) }
    .onChange(of:typing) { focused in if focused { padChoice=nil } }
    .onChange(of:draft) { _ in padChoice=nil }
    .onChange(of:allowsAnswer()) { active in if !active { waiting=nil; padChoice=nil } }
    .onReceive(pads.presses) { event in
      guard event.0 == ticket, !answered, allowsAnswer() else { return }
      if event.1 == .back { finish(stay:nil); return }
      if typing {
        guard event.1 == .left || event.1 == .right else { return }
        typing=false
      }
      // A repeated A that opened this prompt must never commit an overwrite.
      // Focus from either edge first; one step inwards selects save-and-stay.
      switch event.1 {
      case .left:
        if valid { padChoice = padChoice == .cancel ? .stay:.play }
      case .right:
        padChoice = valid && padChoice == .play ? .stay:.cancel
      case .accept:
        switch padChoice {
        case .play: finish(stay:false)
        case .stay: finish(stay:true)
        case .cancel: finish(stay:nil)
        case nil: break
        }
      case .up,.down,.back,.history: break
      }
    }
  }
}

struct FileButtonStyle: ReaderControlArt {
    @Environment(\.interfaceLanguage) private var uiLanguage
  let skin: ClassicSkin
  var selected = false
  var multiline = false
  var portraitPoint:CGFloat?=nil
  var portraitCell:CGFloat?=nil
  @Environment(\.isEnabled) private var enabled
  func paint(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label.font(Antique.type(portraitPoint ?? 16))
      .foregroundColor(selected ? Antique.gilt : Antique.ivory)
      .multilineTextAlignment(.center).lineLimit(multiline ? nil : (uiLanguage == .both ? 2 : 1)).minimumScaleFactor(0.66)
      .shadow(color: .black, radius: 0.7, x: 1, y: 1)
      .padding(.horizontal, 3)
      .frame(minWidth:portraitCell ?? 44,maxWidth:portraitCell ?? .infinity,
             minHeight:portraitCell ?? 37,maxHeight:portraitCell)
      .background {
        if skin.third && skin.contains("saveReturn") {
          let state=ControlFrame.column(columns:3,enabled:enabled,selected:selected,
                                         pressed:configuration.isPressed,hover:false)
          SourceBezel(skin:skin,key:"saveReturn",columns:3,column:state)
            .overlay(Color.black.opacity(configuration.isPressed ? 0.42 : (selected ? 0.39 : 0.29)))
        } else {
          BrassBackdrop(skin:skin)
            .overlay(Color.black.opacity(selected ? 0.22 : 0))
        }
      }
      .modifier(Beveled(metallic: true, inset: configuration.isPressed || selected))
      .overlay(alignment:.bottom) {
        if selected { Antique.gilt.frame(height:2).allowsHitTesting(false).accessibilityHidden(true) }
      }
      .frame(minHeight: 44).contentShape(Rectangle())
      .opacity(enabled ? 1 : 0.5)
  }
}
/// A page menu is a separate visit. Its controls must remain usable on a
/// short landscape screen and must not expose the slots underneath to AX.
private enum FilePageChoice: Hashable {
  case jump, inheritance, pictures, page(Int), picture(Int), back

  var identifier:String {
    switch self {
    case .jump: return "type-page"
    case .inheritance: return "room-art-open-inheritSave"
    case .pictures: return "saved-pictures"
    case .picture(let slot): return "saved-picture-\(slot)"
    case .page(let page): return "choose-save-page-\(page+1)"
    case .back: return "file-menu-back"
    }
  }
}

@MainActor
private struct FilePagePanel: View {
  @EnvironmentObject private var pads: ReaderGamepads
  @Environment(\.interfaceLanguage) private var language
  @State private var ticket=UUID()
  @State private var selection:FilePageChoice?
  let skin:ClassicSkin
  let title:String
  let choices:[FilePageChoice]
  let current:FilePageChoice?
  let label:(FilePageChoice)->String
  let select:(FilePageChoice)->Void

  private func move(_ delta:Int,_ proxy:ScrollViewProxy) {
    guard !choices.isEmpty else { return }
    let initial=delta < 0 ? choices.count : -1
    let start=selection.flatMap { choices.firstIndex(of:$0) } ?? initial
    let target=choices[min(choices.count-1,max(0,start+delta))]
    // A confirmation sampled before this move must not choose the new row.
    pads.revokePending()
    selection=target
    proxy.scrollTo(target,anchor:.center)
  }

  private func pageArrows(_ proxy:ScrollViewProxy)->some View {
    HStack(spacing:8) {
      Button { move(-1,proxy) } label: { Image(systemName:"chevron.up") }
        .buttonStyle(FileButtonStyle(skin:skin)).frame(width:44)
        .accessibilityLabel(Text(verbatim:language.ui("上一项","前の項目")))
        .accessibilityIdentifier("file-menu-up")
        .readerShortcut(.letter(.upArrow))
      Button { move(1,proxy) } label: { Image(systemName:"chevron.down") }
        .buttonStyle(FileButtonStyle(skin:skin)).frame(width:44)
        .accessibilityLabel(Text(verbatim:language.ui("下一项","次の項目")))
        .accessibilityIdentifier("file-menu-down")
        .readerShortcut(.letter(.downArrow))
    }
  }

  private func bar(_ proxy:ScrollViewProxy, arrows:Bool)->some View {
    HStack(spacing:8) {
      GoldScript(text:title,size:17)
      Spacer(minLength:0)
      if arrows {
        pageArrows(proxy)
      }
      Button(language.ui("返回","戻る")) { select(.back) }
        .buttonStyle(FileButtonStyle(skin:skin))
        .frame(width:68)
        .readerShortcut(.cancel)
        .accessibilityIdentifier(FilePageChoice.back.identifier)
    }
  }

  private var rows:some View {
    LazyVStack(spacing:5) {
      ForEach(choices,id:\.self) { item in
        Button { select(item) } label: {
          HStack(spacing:4) {
            Text(verbatim:label(item)).frame(maxWidth:.infinity,alignment:.leading)
            if item == current { Image(systemName:"checkmark").accessibilityHidden(true) }
            if item == .pictures { Image(systemName:"chevron.right").accessibilityHidden(true) }
          }
          .padding(.horizontal,8)
          .frame(minHeight:44).contentShape(Rectangle())
        }
        .buttonStyle(FileButtonStyle(skin:skin,selected:current==item,multiline:true))
        // The cursor is where Confirm will go. Keep the current page marked
        // until the reader actually changes pages.
        .overlay {
          if selection == item {
            Rectangle().strokeBorder(Antique.ivory,lineWidth:1.5).padding(3)
              .allowsHitTesting(false).accessibilityHidden(true)
          }
        }
        .accessibilityLabel(Text(verbatim:label(item)))
        .accessibilityIdentifier(item.identifier)
        .accessibilityAddTraits(current==item ? .isSelected:[])
        .readerShortcut(.confirm,active:selection==item)
        .id(item)
      }
    }
  }

  var body:some View {
    GeometryReader { bounds in
      ZStack {
        Color.black.opacity(0.63).ignoresSafeArea().contentShape(Rectangle())
          .onTapGesture { select(.back) }.accessibilityHidden(true)
        ScrollViewReader { proxy in
          VStack(spacing:6) {
            if bounds.size.height >= 132 { bar(proxy,arrows:bounds.size.width>=300) }
            ScrollView {
              if bounds.size.height < 132 { bar(proxy,arrows:bounds.size.width>=300) }
              // Keep both key equivalents mounted when the bar only fits Back.
              if bounds.size.width < 300 { pageArrows(proxy) }
              rows
            }
          }
          .padding(8)
          .frame(width:min(418,max(1,bounds.size.width-16)),
                 height:min(max(1,bounds.size.height-12),76+CGFloat(choices.count)*54))
          .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
          .onReceive(pads.presses) { event in
            guard event.0==ticket else { return }
            switch event.1 {
            case .back: select(.back)
            case .up,.left: move(-1,proxy)
            case .down,.right: move(1,proxy)
            case .accept: if let selection { select(selection) }
            case .history: break
            }
          }
        }
      }
      .frame(width:bounds.size.width,height:bounds.size.height)
    }
    .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { select(.back) }
    .onAppear { pads.showPrompt(ticket,padButtons:true) }
    .onDisappear { pads.hidePrompt(ticket) }
  }
}

@MainActor
struct ClassicFiles: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  @State private var pending: Int?
  @State private var pendingRevision=UUID()
  @State private var operation: ConfirmationKind = .load
  @State private var comment = ""
  @State private var viewingNote: Int?
  /// The same context actions as a long press, accessible via the assigned
  /// History button on a focused slot. No slot is acted on until confirmation.
  private struct SlotOptions {
    let id = UUID()
    let slot: Int
    let snapshot: Bookmark?
    let writing: Bool
    let hasImage: Bool
    let hasNote: Bool
    let owner: MenuSheet.Visit
    let page: Int
    let edition: UInt64
  }
  private enum SlotAction { case view, note, save, cancel }
  @State private var slotOptions: SlotOptions?

  // A redraw refreshes a callback. The card being confirmed must remain
  // the one from the initial tap, even after a delayed import completes.
  @State private var promptCard: Bookmark?
  private struct SavedPicture {
    let id=UUID()
    let slot:Int
    let frame:FrameSpec
    let canvas:CanvasSpec
  }
  @State private var picture:SavedPicture?
  private struct PageMenu {
    let id=UUID()
    let page:Int
    let pictures:Bool
    let choices:[FilePageChoice]
    let snapshots:[Int:Bookmark]
  }
  @State private var pageMenu:PageMenu?
  @State private var edition=RoomEdition()
  private var pictureLabel:String { shelf.prefs.subtitles.ui("查看存档画面","セーブ画像を見る") }
  private var pictureSlots:[Int] {
    let manual=(0..<(FileGridLayout.rows*FileGridLayout.columns)).compactMap {
      StageLayout.slot(shelf.filePage,$0)
    }
    return ([0,Shelf.quickSlot]+manual).filter { slot in
      guard let entry=shelf.slots[slot] else { return false }
      return shelf.index?.line(entry.cursor.lineID) != nil
    }
  }
  private func openPicture(_ slot:Int) {
    guard shelf.panel == .bookmarks, !obscured, viewingNote == nil, matchesPage(slot),
          let record=shelf.slots[slot], shelf.index?.line(record.cursor.lineID) != nil else { return }
    edition.invalidate()
    let frame=record.previewFrame(in:shelf.index)
    // The resolved frame may intentionally hide every underlying layer.
    guard frame.screenColor == nil, frame.bg?.clean != nil || !frame.layers.isEmpty else {
      shelf.alert=uiLanguage.ui("当前没有可保存的场景图。")
      return
    }
    picture=SavedPicture(slot:slot,frame:frame,canvas:shelf.canvas)
  }
  @State private var deleting = false
  @State private var renaming = false
  @State private var editor: FileTextTarget?
  @State private var editorVisit = UUID()
  @State private var failedDraft:String?
  private func beginEdit(_ field:FileTextTarget) {
    guard !obscured, viewingNote == nil else { return }
    edition.invalidate()
    editorVisit = UUID()
    failedDraft=nil
    if case .name(let slot)=field { promptCard=shelf.slots[slot]?.shortRecord }
    else { promptCard=nil }
    editor = field
  }
  // A sheet can be popped while its last button callback is queued.
  // Reject it before consuming the editor's one-shot answer or keyboard focus.
  private func permitsFilePrompt(_ number:Int? = nil) -> () -> Bool {
    let owner=MenuSheet.Visit(shelf), page=shelf.filePage
    let form=editor, formID=editorVisit, slot=pending, token=pendingRevision
    let kind=operation, writing=write
    let record=number.flatMap { shelf.slots[$0] }
    return {
      owner.active(shelf,panel:.bookmarks) && shelf.acceptsGamepadInput &&
      page==shelf.filePage && writing==write && formID==editorVisit && form==editor &&
      token==pendingRevision && slot==pending && kind==operation &&
      picture==nil && !edition.opened && viewingNote==nil &&
      (number.map { sameRecord(record,at:$0) } ?? true)
    }
  }

  private var editedSlot:Int? {
    if case .name(let slot)? = editor { return slot }
    return nil
  }

  private var obscured:Bool { pending != nil || editor != nil || picture != nil || pageMenu != nil || slotOptions != nil || edition.opened }
  private var write: Bool { shelf.engine != nil && shelf.classicWrite }
  private var writingNote: Bool { operation == .save || operation == .overwrite }
  private var sheet: String { write ? "slots" : "slotsLoad" }

  var body: some View {
    GeometryReader { geo in
      let layout = StageLayout(geo.size)
      let gridLayout = FileGridLayout(layout)
      let recent = shelf.recentManual
      let pageBar:CGFloat=skin.third ? 46:0
      let noteVisit=edition.revision
      let closeNote={ if edition.revision==noteVisit { viewingNote=nil } }
      ZStack {
        if let paper = skin.tiledPaper {
          Image(uiImage: paper).resizable(resizingMode: .tile)
        } else {
          Antique.ivory
        }
        VStack(spacing: 0) {
          VStack(spacing:0) {
            if obscured {
              HStack {
                filePlate(layout)
                Spacer(minLength:0)
                Text(uiLanguage.ui("第\(shelf.filePage+1)页", "\(shelf.filePage+1)ページ目"))
                  .font(Antique.type(17)).foregroundColor(.black)
              }.padding(.horizontal,6)
                .frame(height:gridLayout.headerHeight)
                .accessibilityHidden(true)
              if skin.third { Color.clear.frame(height:pageBar) }
            } else {
              header(layout).id(edition.revision).frame(height:gridLayout.headerHeight)
              if skin.third { originalPages.frame(height:pageBar) }
            }
          }.frame(height:gridLayout.headerHeight + pageBar)
          if gridLayout.scrolls || (skin.third && gridLayout.headerHeight + pageBar +
                                    gridLayout.rowHeight*CGFloat(FileGridLayout.rows)>layout.height) {
            ScrollView {
              grid(layout, height:gridLayout.rowHeight, recent:recent)
            }.id(shelf.filePage)
          } else {
            grid(layout, height:gridLayout.rowHeight, recent:recent)
            Spacer(minLength: 0)
          }
        }
        .disabled(obscured)
        .allowsHitTesting(!obscured)
        .accessibilityElement(children:obscured ? .ignore:.contain)
        .accessibilityHidden(obscured)
        if let number = pending, !writingNote {
          let revision=pendingRevision
          let heading=SaveBank.slotName(number)
          let verb = operation == .delete ? uiLanguage.ui("删除") : uiLanguage.ui("读取")
          GameConfirm(
            skin:skin,operation:operation,title:uiLanguage.slotAction(operation == .delete ? "删除" : "读取", target:heading),
            detail:shelf.slots[number]?.comment?.clean
              ?? shelf.slots[number]?.preview(in:shelf.prefs.subtitles,index:shelf.index) ?? "",accept:verb
          ) {
            guard pending == number, pendingRevision == revision else { return }
            pending=nil
            guard matchesPage(number), verifyPromptCard(number) else { return }
            apply(number,operation)
          } cancel: {
            if pending == number && pendingRevision == revision { pending=nil }
          }.whileCurrent(permitsFilePrompt(number)).id(revision)
        }
      }
      .frame(width: layout.width, height: layout.height)
      .alert(uiLanguage.ui("存档备注"),isPresented:Binding(get:{ viewingNote != nil },set:{ if !$0 { closeNote() } })) {
        Button(uiLanguage.ui("关闭"),role:.cancel) { closeNote() }
      } message: { Text(viewingNote.flatMap { shelf.slots[$0]?.comment } ?? "") }
    }
    .overlay {
      if let options = slotOptions {
        optionsPanel(options).id(options.id)
      } else if let menu=pageMenu {
        pagePanel(menu).id(menu.id)
      } else if let picture {
        FrameViewer(skin:skin,frame:picture.frame,canvas:picture.canvas,
                    title:uiLanguage.notice(SaveBank.slotName(picture.slot)),identifier:"saved-frame") {
          if self.picture?.id==picture.id { self.picture=nil }
        }.id(picture.id)
      } else if let target=editor {
        let token = editorVisit
        FileEditPrompt(skin:skin,target:target,initial:failedDraft ?? initialInput(target),
                       prepareName:shelf.prepareName,allowsAnswer:permitsFilePrompt(editedSlot)) { input in
          guard editorVisit == token, editor == target, target.accepts(input) else { return }
          let finish:@MainActor (Bool)->Void = { accepted in
            guard editorVisit == token, editor == target else { return }
            if accepted {
              editor=nil
              failedDraft=nil
              if case .name=target { renaming=false }
            } else {
              failedDraft=input
              editorVisit=UUID()
            }
          }
          switch target {
          case .name(let number):
            guard matchesPage(number), verifyPromptCard(number) else { editor=nil; return }
            shelf.submitRename(number,to:input,finished:finish)
          case .note(let page):
            guard page == shelf.filePage else { editor=nil; return }
            shelf.submitMemo(input,page:page,finished:finish)
          case .jump:
            guard let page=StageLayout.displayIndex(input,last:StageLayout.maxPage) else { editor=nil; return }
            finish(true)
            shelf.filePageChanged(page)
          }
        } cancel: {
          if editorVisit == token && editor == target { editor=nil; failedDraft=nil }
        }.id(token)
      } else if let slot=pending, writingNote {
        let revision=pendingRevision
        let record=shelf.slots[slot]
        let detail=[record?.label,record?.place,record?.clockText].compactMap { $0 }.joined(separator:" · ")
        SlotCommentPrompt(skin:skin,slot:slot,operation:operation,detail:detail,draft:comment,
                          prepare:shelf.prepareName,allowsAnswer:permitsFilePrompt(slot)) { text,stay in
          guard pending == slot, pendingRevision == revision else { return }
          guard write, !renaming, !deleting, matchesPage(slot), verifyPromptCard(slot),
                (operation == .overwrite) == (shelf.slots[slot] != nil) else { pending=nil; comment=""; return }
          shelf.submitSave(slot,comment:text,stayOnPage:stay) { accepted in
            guard pending == slot, pendingRevision == revision else { return }
            if accepted { pending=nil; comment="" }
            else { comment=text; pendingRevision=UUID() }
          }
        } cancel: {
          guard pending == slot, pendingRevision == revision else { return }
          pending=nil
          comment=""
        }.id(revision)
      }
    }
    .roomArtwork(skin,$edition)
    .onChange(of:sheet) { _ in pageMenu=nil; slotOptions=nil; edition.invalidate() }
    .onChange(of:shelf.filePage) { _ in pageMenu=nil; slotOptions=nil; edition.invalidate() }
    .onDisappear { editorVisit=UUID(); editor=nil; failedDraft=nil; pendingRevision=UUID(); pending=nil; comment=""; picture=nil; viewingNote=nil; pageMenu=nil; slotOptions=nil }
    .modifier(LocalMenuKeys(panel:.bookmarks,enabled:!edition.opened && pending==nil && editor==nil && viewingNote == nil && pageMenu==nil && slotOptions==nil,
                            pages:picture == nil) { button in
      guard !edition.opened, shelf.panel == .bookmarks, pending==nil, editor==nil, viewingNote == nil, pageMenu==nil, slotOptions==nil else { return }
      if picture != nil {
        if button == .back { picture=nil }
        return
      }
      switch button {
      case .back: shelf.closePanel()
      case .left,.right:
        let next = shelf.filePage + (button == .left ? -1 : 1)
        if (0...StageLayout.maxPage).contains(next) { selectFilePage(next) }
      default: break
      }
    })
  }

  private func initialInput(_ target:FileTextTarget) -> String {
    switch target {
    case .name(let number): return shelf.slots[number]?.displayName ?? ""
    case .note(let page): return shelf.fileMemos[page] ?? ""
    case .jump: return ""
    }
  }

  @ViewBuilder
  private func filePlate(_ layout: StageLayout) -> some View {
    let title=write ? shelf.prefs.subtitles.ui("存档","セーブ"):shelf.prefs.subtitles.ui("读档","ロード")
    let small=layout.width < 710
    let width:CGFloat=small ? 74:min(142,layout.width*0.15)
    if skin.pictureText[sheet] != nil, !obscured {
      let visit=edition.revision
      let key=sheet
      let parent=shelf.panel
      let presentation=MenuSheet.Visit(shelf)
      Button {
        guard presentation.active(shelf,panel:parent) else { return }
        guard !obscured,viewingNote == nil,sheet == key else { return }
        edition.open(key,at:visit)
      } label: {
        Label(title,systemImage:"photo.on.rectangle")
      }
      .frame(width:width,height:44)
      .accessibilityLabel(Text(uiLanguage.ui(write ? "存档底图":"读档底图",write ? "セーブ背景":"ロード背景")))
      .accessibilityIdentifier("room-art-open-"+sheet)
    } else {
      Text(title).font(Antique.type(19)).foregroundColor(.black)
        .multilineTextAlignment(.center).lineLimit(uiLanguage == .both ? 2:1)
        .minimumScaleFactor(0.68).frame(width:width,height:44)
    }
  }

  // A press on Load must never turn into Delete if the other finger
  // changes mode before release. A returning page is a distinct owner too.
  private func permitsFileAction() -> () -> Bool {
    let visit=MenuSheet.Visit(shelf), revision=edition.revision
    let page=shelf.filePage, writing=write, rename=renaming, remove=deleting
    return {
      visit.active(shelf,panel:.bookmarks) && revision==edition.revision &&
      !obscured && viewingNote == nil && page==shelf.filePage &&
      writing==write && rename==renaming && remove==deleting
    }
  }

  private func sameRecord(_ snapshot:Bookmark?, at slot:Int) -> Bool {
    let now=shelf.slots[slot]
    guard let now, let snapshot else { return now == nil && snapshot == nil }
    return SaveBank.sameCard(now,snapshot)
  }

  private func verifyPromptCard(_ slot:Int) -> Bool {
    guard sameRecord(promptCard,at:slot) else {
      deleting=false
      renaming=false
      comment=""
      failedDraft=nil
      shelf.alert=shelf.prefs.subtitles.ui("存档已更新，请核对后再操作。","セーブデータが更新されました。内容を確認してから再度操作してください。")
      return false
    }
    return true
  }

  private func selectFilePage(_ target:Int) {
    if target != shelf.filePage { edition.invalidate() }
    shelf.filePageChanged(target)
  }

  private func presentPages(pictures:Bool=false) {
    let slots=pictureSlots
    let preview=pictures && !slots.isEmpty
    var choices:[FilePageChoice]=[]
    if preview {
      choices=slots.map(FilePageChoice.picture)
    } else {
      choices.append(.jump)
      if !slots.isEmpty { choices.append(.pictures) }
      if skin.pictureText["inheritSave"] != nil { choices.append(.inheritance) }
      choices.append(contentsOf:shelf.pageNumbers.map(FilePageChoice.page))
    }
    edition.invalidate()
    var snapshots=[Int:Bookmark]()
    if preview {
      for slot in slots { snapshots[slot]=shelf.slots[slot]?.shortRecord }
    }
    pageMenu=PageMenu(page:shelf.filePage,pictures:preview,choices:choices,snapshots:snapshots)
  }

  private func pageTitle(_ item:FilePageChoice) -> String {
    switch item {
    case .jump: return uiLanguage.ui("输入页码…")
    case .inheritance: return uiLanguage.ui("继承存档底图","引き継ぎ画面")
    case .pictures: return pictureLabel
    case .picture(let slot): return uiLanguage.notice(SaveBank.slotName(slot))
    case .page(let page):
      let suffix=shelf.fileMemos[page].map { "　"+String($0.prefix(12)) } ?? ""
      return uiLanguage.paired { $0.ui("第 \(page+1) 页","\(page+1)ページ目")+suffix }
    case .back: return uiLanguage.ui("返回","戻る")
    }
  }

  private func pagePanel(_ menu:PageMenu) -> some View {
    let owner=MenuSheet.Visit(shelf), revision=edition.revision
    let heading=menu.pictures ? pictureLabel : pageCaption(menu.page+1)
    return FilePagePanel(skin:skin,title:heading,choices:menu.choices,
                         current:menu.pictures ? nil : .page(menu.page),label:pageTitle) { item in
      guard pageMenu?.id==menu.id, edition.revision==revision, !edition.opened,
            owner.active(shelf,panel:.bookmarks), shelf.filePage==menu.page,
            editor==nil, pending==nil, viewingNote==nil, picture==nil else { return }
      pageMenu=nil
      edition.invalidate()
      switch item {
      case .back: if menu.pictures { presentPages() }
      case .jump: beginEdit(.jump)
      case .pictures: presentPages(pictures:true)
      case .inheritance:
        let visit=edition.revision
        edition.open("inheritSave",at:visit)
      case .page(let page): selectFilePage(page)
      case .picture(let slot):
        guard let snapshot=menu.snapshots[slot], sameRecord(snapshot,at:slot),
              shelf.slots[slot]?.insertPosition==snapshot.insertPosition else {
          presentPages(pictures:true)
          return
        }
        openPicture(slot)
      }
    }
  }

  private func header(_ layout: StageLayout) -> some View {
    let active=permitsFileAction()
    let automatic=shelf.slots[0], quick=shelf.slots[Shelf.quickSlot]
    return HStack(spacing: layout.phone ? 3 : 7) {
      filePlate(layout)
      if quick != nil && (deleting || !write) {
        // A pre-1.3.31 save remains accessible until explicitly removed.
        // New quick saves are ordinary cards in the numbered grid.
        Button(uiLanguage.ui("旧快速档", "旧クイック")) {
          guard active(), !renaming, sameRecord(quick,at:Shelf.quickSlot) else { return }
          request(Shelf.quickSlot,deleting ? .delete : .load)
        }
          .disabled(renaming)
          .accessibilityLabel(deleting ? uiLanguage.ui("删除快速档") : uiLanguage.ui("读取旧快速档","旧クイックセーブをロード"))
          .accessibilityIdentifier(deleting ? "delete-quick" : "load-legacy-quick")
      }
      if !deleting || quick == nil {
        Button { [page = shelf.filePage] in
          guard active(), page == shelf.filePage else { return }
          beginEdit(.note(page))
        } label: {
          HStack(spacing:4) {
            Image(systemName:shelf.pageMemo.isEmpty ? "square.and.pencil" : "note.text")
            if !layout.phone || layout.width>625 {
              Text(shelf.pageMemo.clean ?? uiLanguage.ui("备注"))
                .lineLimit(shelf.pageMemo.clean == nil && uiLanguage == .both ? 2:1).truncationMode(.tail)
            }
          }.frame(maxWidth:.infinity)
        }.accessibilityLabel(uiLanguage.ui("本页备注")).accessibilityValue(shelf.pageMemo)
          .accessibilityIdentifier("page-note")
      }
      if automatic != nil && !write {
        Button(uiLanguage.ui("自动档")) {
          guard active(), !renaming, sameRecord(automatic,at:0) else { return }
          request(0,deleting ? .delete:.load)
        }.disabled(renaming).accessibilityIdentifier("load-0")
      }
      Button(renaming ? uiLanguage.ui("取消") : uiLanguage.ui("改名")) {
        guard active() else { return }
        edition.invalidate()
        renaming.toggle(); deleting = false
      }
        .buttonStyle(FileButtonStyle(skin: skin, selected: renaming))
        .accessibilityIdentifier("rename-mode")
        .accessibilityAddTraits(renaming ? .isSelected : [])
        .accessibilityHidden(obscured)
      Button(deleting ? uiLanguage.ui("取消") : uiLanguage.ui("删除")) {
        guard active() else { return }
        edition.invalidate()
        deleting.toggle(); renaming = false
      }
        .buttonStyle(SourceButtonStyle(skin:skin,key:skin.third ? (write ? "saveDelete":"loadDelete"):"slotsDelete",
                                       columns:3,selected:deleting))
        .accessibilityIdentifier("delete-mode")
        .accessibilityAddTraits(deleting ? .isSelected : [])
      if shelf.engine != nil {
        Button(write ? uiLanguage.ui("读档") : uiLanguage.ui("存档")) {
          guard active() else { return }
          edition.invalidate()
          deleting = false
          renaming = false
          shelf.classicWrite.toggle()
        }.buttonStyle(SourceButtonStyle(skin:skin,key:write ? "slotsSwitch" : "slotsWrite"))
          .accessibilityIdentifier("switch-slots")
      }
      step(-1)
      Button {
        guard active() else { return }
        presentPages()
      } label: {
        Text(verbatim:pageCaption(shelf.filePage+1))
          .font(.system(size: 15, weight: .semibold, design: .serif))
          .foregroundColor(Antique.ivory)
          .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.58)
          .frame(width: layout.phone ? 60 : 86, height: 36)
          .background(Antique.night).modifier(Beveled(metallic: true, inset: true))
          .frame(height: 44).contentShape(Rectangle())
          .accessibilityLabel(uiLanguage.ui("第\(shelf.filePage+1)页", "\(shelf.filePage+1)ページ目"))
      }
      .readerInteractiveStyle(.plain).accessibilityIdentifier("pick-page")
      step(1)
      Button { if active() { shelf.closePanel() } } label: {
        Text(verbatim:shelf.prefs.subtitles.ui("返回","戻る"))
          .lineLimit(2).minimumScaleFactor(0.68).multilineTextAlignment(.center)
      }
        .buttonStyle(SourceButtonStyle(skin:skin,key:skin.third ? (write ? "saveReturn":"loadReturn"):"slotsBack",
                                       columns:3))
        .accessibilityIdentifier("panel-done")
    }
    .buttonStyle(FileButtonStyle(skin: skin)).padding(.horizontal, 6)
  }

  /// The ten original page keys are shortcuts. The arrows, page picker and
  /// arbitrary page entry remain available beyond the desktop page count.
  private var originalPages: some View {
    let active=permitsFileAction()
    return HStack(spacing:3) {
      ForEach(0..<10,id:\.self) { page in
        if let key=ThirdInterface.fileKey(writing:write,page:page) {
          Button(String(page+1)) { if active() { selectFilePage(page) } }
            .buttonStyle(ThirdNumberStyle(skin:skin,key:key,active:page == shelf.filePage))
            .accessibilityLabel(uiLanguage.ui("第\(page+1)页", "\(page+1)ページ目"))
            .accessibilityIdentifier("file-page-\(page+1)")
            .accessibilityAddTraits(page == shelf.filePage ? .isSelected:[])
        }
      }
    }.padding(.horizontal,7)
  }

  private func step(_ delta: Int) -> some View {
    let goal = shelf.filePage + delta
    let allowed = (0...StageLayout.maxPage).contains(goal)
    let active=permitsFileAction()
    return Button {
      guard active(), allowed else { return }
      selectFilePage(goal)
    } label: {
      Image(systemName:delta < 0 ? "chevron.left" : "chevron.right")
    }
    .buttonStyle(FileArrowStyle(skin:skin,delta:delta)).disabled(!allowed)
    .accessibilityLabel(delta < 0 ? uiLanguage.ui("上一页") : uiLanguage.ui("下一页"))
    .accessibilityIdentifier(delta < 0 ? "previous-page" : "next-page")
  }

  private func grid(_ layout: StageLayout, height:CGFloat, recent: Int?) -> some View {
    let active=permitsFileAction()
    let width = layout.slotWidth
    return ZStack(alignment: .topLeading) {
      if let image = skin.crop(skin.pictureText[sheet]?.background ?? sheet, 4, 76, 1272, 624) {
        Image(uiImage: image).resizable().frame(width: width * 3, height: height * 6)
      } else {
        Antique.indigo
      }
      VStack(spacing: 0) {
        ForEach(0..<6, id: \.self) { row in
          HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { col in
              if let n = FileGridLayout.slot(shelf.filePage,row:row,column:col) {
                // Covered cards must not expose stale actions to an editor,
                // a save comment, or a read/delete confirmation.
                if obscured {
                  tileFace(n,recent:recent,width:width,height:height,small:layout.phone)
                    .background(Antique.deep)
                    .accessibilityHidden(true)
                } else {
                  tile(n, recent: recent, width: width, height: height, small: layout.phone)
                }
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
      DragGesture(minimumDistance: 40).onEnded { [page = shelf.filePage] movement in
        guard active(), page == shelf.filePage else { return }
        if abs(movement.translation.width) > max(55, abs(movement.translation.height) * 1.7) {
          selectFilePage(shelf.filePage + (movement.translation.width < 0 ? 1 : -1))
        }
      })
  }

  private func matchesPage(_ slot:Int) -> Bool {
    if slot <= 0 { return slot == 0 || slot == Shelf.quickSlot }
    return (slot - 1) / StageLayout.perPage == shelf.filePage
  }

  private func request(_ slot:Int,_ action:ConfirmationKind, editNote:Bool=false) {
    guard !obscured, viewingNote == nil, matchesPage(slot) else { return }
    if action == .save || action == .overwrite {
      guard write, !renaming, !deleting, (action == .overwrite) == (shelf.slots[slot] != nil) else { return }
    }
    edition.invalidate()
    guard editNote || shelf.prefs.confirm(action) else { apply(slot,action); return }
    if action == .save || action == .overwrite {
      comment=shelf.slots[slot]?.comment ?? ""
    }
    promptCard=shelf.slots[slot]?.shortRecord
    operation=action
    pendingRevision=UUID()
    pending=slot
  }
  private func apply(_ slot:Int,_ action:ConfirmationKind) {
    switch action {
    case .delete:
      shelf.erase(slot)
      if shelf.slots[slot] == nil { deleting=false }
    case .save,.overwrite: shelf.submitSave(slot)
    case .load:
      let active=permitsFileAction()
      shelf.loadFromDirectory(slot) { active() }
    default: break
    }
  }

  // Keep every digit on the narrow page key. VoiceOver always gets the complete ordinal.
  private func pageCaption(_ page:Int) -> String {
    let digits=String(page)
    if digits.count<=4 { return uiLanguage.ui("第\(page)页", "\(page)ページ目") }
    if digits.count<=9 { return digits }
    let split=digits.count/2
    return String(digits.prefix(split))+"\n"+String(digits.dropFirst(split))
  }

  private func slotHeading(_ number:String,_ custom:String?,automatic:Bool) -> String {
    let name=custom?.clean
    if name == nil && number.count>7 {
      let tag=automatic ? uiLanguage.compactUI("自动")+" · " : ""
      return tag+"No.\n"+number
    }
    let title=name ?? "No."+number
    guard automatic else { return title }
    if title.count>7 { return uiLanguage.compactUI("自动")+"\n"+title }
    return uiLanguage.paired { $0.ui("自动 · ")+title }
  }

  private func tileFace(_ slot: Int, recent: Int?, width: CGFloat, height: CGFloat, small: Bool)
    -> some View
  {
    let record = shelf.slots[slot]
    let number = String(format: "%03lld", Int64(slot))
    return HStack(spacing: 0) {
      ZStack {
        if record != nil {
          ClassicThumbnail(entry: record)
        } else if let empty = skin.image("slotsEmpty") {
          Image(uiImage: empty).resizable().scaledToFit()
        } else {
          Text(uiLanguage.ui("空")).foregroundColor(.white)
        }
      }
      .frame(width: width * (skin.third ? 144.0/424:0.335),
             height: height * (skin.third ? 81.0/104:0.77))
      .clipped()
      .padding(.leading, width * (skin.third ? 7.0/424:0.019)).padding(.trailing, width * 0.02)
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 2) {
          let normal=slotHeading(number,record?.label,automatic:record?.automatic == true)
          let heading=record?.isQuickSave == true
            ? uiLanguage.ui("快速存档 · " + normal,"クイック · " + normal) : normal
          let point:CGFloat=small ? 11:14
          Text(verbatim:heading)
            .font(Antique.type(heading.contains("\n") ? min(point,height*0.14):point))
            .lineLimit(heading.contains("\n") ? 2:1)
          Spacer(minLength: 1)
          if record != nil, recent == slot, let badge = skin.image("slotsNew") {
            Image(uiImage: badge).resizable().scaledToFit().frame(width: width * 0.139)
          }
        }
        .minimumScaleFactor(0.67)
        .foregroundColor(.white).shadow(color: .black, radius: 0.7, x: 1, y: 1)
        .frame(height: height * 0.30)
        details(record, small:small)
          .frame(maxWidth:.infinity,alignment:.leading)
          .frame(height:height * 0.64)
          .background {
            if record != nil, let back=skin.image("slotsEdit") {
              Image(uiImage:back).resizable().accessibilityHidden(true)
            }
          }
      }
      .padding(.horizontal, width * 0.014)
      .frame(maxWidth: .infinity)
    }
    .frame(width: width, height: height)
    .clipped().contentShape(Rectangle())
  }

  private func choose(_ action: SlotAction, in options: SlotOptions) {
    guard slotOptions?.id == options.id else { return }
    slotOptions = nil
    guard action != .cancel, options.owner.active(shelf, panel: .bookmarks),
          options.edition == edition.revision, options.page == shelf.filePage,
          options.writing == write, !renaming, !deleting, !obscured, viewingNote == nil,
          matchesPage(options.slot), sameRecord(options.snapshot, at: options.slot) else { return }
    switch action {
    case .view:
      if options.hasImage { openPicture(options.slot) }
    case .note:
      if options.hasNote { edition.invalidate(); viewingNote = options.slot }
    case .save:
      if write { request(options.slot, options.snapshot == nil ? .save : .overwrite, editNote: true) }
    case .cancel: break
    }
  }

  private func optionsPanel(_ options: SlotOptions) -> some View {
    let close = { choose(.cancel, in: options) }
    return ZStack {
      Color.black.opacity(0.64).contentShape(Rectangle()).onTapGesture(perform: close)
      ScrollView {
        VStack(spacing: 6) {
          Text(uiLanguage.notice(SaveBank.slotName(options.slot))).font(Antique.type(17))
            .foregroundColor(Antique.ivory)
          if options.hasImage { Button(pictureLabel) { choose(.view, in: options) } }
          if options.hasNote { Button(uiLanguage.ui("查看存档备注")) { choose(.note, in: options) } }
          if options.writing { Button(uiLanguage.ui("填写备注并保存")) { choose(.save, in: options) } }
          Button(uiLanguage.ui("返回","戻る"), action: close)
        }
        .buttonStyle(FileButtonStyle(skin: skin)).padding(10)
      }
      .frame(maxWidth: 320, maxHeight: 280)
      .background(StoneBackdrop(skin: skin)).modifier(Beveled(metallic: true))
      .padding(8)
    }
    .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
    .accessibilityIdentifier("save-slot-actions")
    .accessibilityAction(.escape, close)
    .modifier(ReaderBackPrompt(presentedSheet: true, cancel: close))
  }

  private func tile(_ slot: Int, recent: Int?, width: CGFloat, height: CGFloat, small: Bool)
    -> some View
  {
    let record = shelf.slots[slot]
    let active=permitsFileAction()
    let valid={ active() && sameRecord(record,at:slot) }
    let artVisit=edition.revision
    let sourceWrite=write, sourceRename=renaming, sourceDelete=deleting
    return Button {
      guard artVisit == edition.revision, sourceWrite == write, sourceRename == renaming, sourceDelete == deleting, valid() else { return }
      guard !obscured, viewingNote == nil, matchesPage(slot) else { return }
      if renaming, record != nil {
        beginEdit(.name(slot))
      } else if deleting { request(slot,.delete) }
      else if write { request(slot,record != nil ? .overwrite:.save) }
      else { request(slot,.load) }
    } label: {
      tileFace(slot,recent:recent,width:width,height:height,small:small)
    }
    .id(artVisit)
    .buttonStyle(FileTileStyle(skin:skin,selected:pending == slot && (writingNote || deleting),
                               deleting:deleting && record != nil,writing:write))
    .contextMenu {
      if !renaming && !deleting {
        if let record, shelf.index?.line(record.cursor.lineID) != nil {
          Button(pictureLabel) { guard valid(), artVisit == edition.revision else { return }; openPicture(slot) }.accessibilityIdentifier("view-slot-image")
        }
        if record?.comment?.clean != nil {
          Button(uiLanguage.ui("查看存档备注")) {
            guard valid(), matchesPage(slot), artVisit == edition.revision else { return }
            edition.invalidate()
            viewingNote=slot
          }
            .accessibilityIdentifier("view-slot-comment")
        }
        if write {
          Button(uiLanguage.ui("填写备注并保存")) { guard valid(), artVisit == edition.revision else { return }; request(slot,record == nil ? .save:.overwrite,editNote:true) }
            .accessibilityIdentifier("write-slot-comment")
        }
      }
    }
    .readerFocusAlternate(!renaming && !deleting && (write || record != nil)) {
      guard valid(), artVisit == edition.revision, matchesPage(slot), !renaming, !deleting,
            sourceWrite == write, !obscured, viewingNote == nil else { return }
      let image = record.map { shelf.index?.line($0.cursor.lineID) != nil } ?? false
      let note = record?.comment?.clean != nil
      guard image || note || write else { return }
      edition.invalidate()
      slotOptions = SlotOptions(slot: slot, snapshot: record?.shortRecord, writing: write,
                                hasImage: image, hasNote: note, owner: MenuSheet.Visit(shelf),
                                page: shelf.filePage, edition: edition.revision)
    }
    .disabled(record == nil && (!write || deleting || renaming))
    .accessibilityLabel(uiLanguage.paired {
      (record?.isQuickSave == true ? $0.ui("快速存档") + " · " : "") +
      $0.ui("存档 \(slot) ", "セーブ \(slot) ") + (record?.displayName ?? $0.ui("空白"))
    })
    .accessibilityValue([record?.label,record?.place,record?.clockText,record?.comment].compactMap { $0 }.joined(separator:" "))
    .accessibilityHint(!deleting && !renaming ?
        (record != nil ? (write ? uiLanguage.ui("长按查看画面或填写备注") : uiLanguage.ui("长按查看画面")) : (write ? uiLanguage.ui("长按可填写备注并保存") : "")) : "")
    .accessibilityIdentifier((write ? "save-" : "load-") + String(slot))
    .accessibilityHidden(obscured)
  }

  private func details(_ entry: Bookmark?, small: Bool) -> some View {
    let line = shelf.index?.line(entry?.cursor.lineID)
    let title = shelf.index?.scene(entry?.cursor.lineID)?.title(in: shelf.prefs.subtitles)
    return VStack(alignment: .leading, spacing: 1) {
      if let entry {
        Text(entry.place?.clean ?? line?.place?.clean ?? title ?? entry.title)
          .font(Antique.type(small ? 12 : 16))
          .lineLimit(1).minimumScaleFactor(0.70).foregroundColor(Antique.ivory)
        Text(entry.clockText).font(.system(size: small ? 11 : 14).monospacedDigit())
          .lineLimit(1).minimumScaleFactor(0.78).foregroundColor(Antique.highlight)
        if let note=entry.comment?.clean {
          Text(note).font(Antique.type(small ? 11 : 13))
            .lineLimit(1).truncationMode(.tail).foregroundColor(.white)
        }
      } else {
        Text(uiLanguage.ui("空白存档")).font(Antique.type(small ? 12 : 15))
          .lineLimit(uiLanguage == .both ? 2:1).minimumScaleFactor(0.7).foregroundColor(Antique.highlight.opacity(0.8))
      }
    }
    .padding(.horizontal,3)
    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
  }
}
@MainActor
private struct ClassicThumbnail: View {
  @EnvironmentObject private var shelf: Shelf
  let entry: Bookmark?
  private struct Options: Equatable {
    let canvas: CanvasSpec
    let roots: [URL]
    let native: Bool
  }
  private struct Request: Equatable {
    let spec: FrameSpec
    let options: Options
    let populated: Bool
    let visit: UInt64
  }
  @State private var preview: (spec:FrameSpec,options:Options,image:UIImage)?

  @State private var generation:UInt64=0
  var body: some View {
    let line = shelf.index?.line(entry?.cursor.lineID)
    let spec = entry?.previewFrame(in:shelf.index) ?? FrameSpec(nil,flags:[:])
    let paths = shelf.paths
    let options = Options(canvas:shelf.canvas,roots:paths?.contentRoots ?? [],
                          native:shelf.renderer.nativeThumbnails)
    let key = Request(spec:spec,options:options,populated:line != nil,visit:shelf.artworkVisit)
    return ZStack {
      Color(red: 0.34, green: 0.40, blue: 0.42)
      if let preview, preview.spec == spec, preview.options == options, key.populated {
        Image(uiImage: preview.image).resizable().scaledToFit()
      } else if line != nil {
        Color.black
      }
    }
    .task(id:key) {
      guard !Task.isCancelled else { return }
      generation &+= 1
      let ticket=generation
      guard let paths, key.populated else {
        preview = nil
        return
      }
      let image = await Compositor.thumbnails.frame(spec,media:paths,canvas:options.canvas,
                                                     thumbnail:true,nativeThumbnails:options.native)
      if !Task.isCancelled, generation==ticket { preview = image.map { (spec:spec,options:options,image:$0) } }
    }
    .onDisappear { generation &+= 1; preview=nil }
    .accessibilityHidden(true)
  }
}
