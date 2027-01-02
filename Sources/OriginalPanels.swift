import SwiftUI
import UIKit

// The original replay command replaces one unavailable save cell. Chapter
// entries share readingMemory, so use the reader's resolved replay program.
@MainActor
extension Shelf {
  var sceneReturnKey: String? {
    guard !hidden, !stopped, !prefs.controlsConcealed, let skin = classic,
          let key = ThirdInterface.sceneReturn(third:skin.third,originalRecall:engine?.originalRecall == true),
          skin.contains(key) else { return nil }
    return key
  }

  fileprivate func requestSceneReturn(from ticket: UUID, visit: UInt64) {
    guard page == ticket, sheetVisit == visit, canRead, acceptsGamepadInput, sceneReturnKey != nil else { return }
    if prefs.confirm(.memory) { show(.sceneReturn) }
    else { endSession(.memory) }
  }

  fileprivate func answerSceneReturn(_ accepted: Bool, from ticket: UUID, visit: UInt64) {
    guard panel == .sceneReturn, page == ticket, sheetVisit == visit else { return }
    guard accepted, acceptsGamepadInput, sceneReturnKey != nil else { closePanel(); return }
    endSession(.memory)
  }
}

@MainActor
struct SceneReturnButton: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  var body: some View {
    let ticket = shelf.page, visit = shelf.sheetVisit
    Button(uiLanguage.ui("返回")) { shelf.requestSceneReturn(from:ticket,visit:visit) }
      .accessibilityLabel(uiLanguage.ui("退出回想，返回场景列表"))
      .accessibilityIdentifier("reader-scene-return")
  }
}

@MainActor
struct SceneReturnPrompt: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  var body: some View {
    let ticket = shelf.page, visit = shelf.sheetVisit
    GameConfirm(skin:skin,operation:.memory,title:ConfirmationKind.memory.title + "？",
                detail:uiLanguage.ui("返回场景列表，保留原有存档和阅读进度。"),accept:uiLanguage.ui("退出回想"),
                confirm:{ shelf.answerSceneReturn(true,from:ticket,visit:visit) },
                cancel:{ shelf.answerSceneReturn(false,from:ticket,visit:visit) })
  }
}

@MainActor
struct OriginalPanels: View {
  @EnvironmentObject private var shelf: Shelf
  @EnvironmentObject private var pads: ReaderGamepads
  let skin: ClassicSkin
  let panel: ReaderPanel
  let layout: StageLayout
  var body: some View {
    if panel == .library || panel == .gallery || panel == .menu || panel == .chronicle || shelf.storyCredits { content }
    else {
      content.accessibilityAction(.escape) {
        guard shelf.panel == panel else { return }
        // The settings preview, font selector and editors own their return
        // path. A parent-level accessibility escape must use the same owner.
        pads.dispatch(.back,to:shelf)
      }
    }
  }
  private var content: some View {
    Group {
      switch panel {
      case .bookmarks: ClassicFiles(skin: skin)
      case .settings, .speakers:
        OriginalSettings(skin: skin, layout: layout, speakersOnly: panel == .speakers)
      case .menu: PlayMenu(skin: skin, layout: layout)
      case .sceneReturn: SceneReturnPrompt(skin:skin)
      case .readerHelp: ReadingAssistance(skin:skin,layout:layout)
      case .deskHelp: OriginalKeySheet(skin:skin,layout:layout)
      case .about: OriginalAbout(skin:skin,layout:layout)
      case .appearance: LiveOpacityPanel(skin:skin,layout:layout)
      case .history: OriginalHistory(skin: skin, layout: layout)
      case .library: OriginalLibrary(skin: skin, layout: layout)
      case .manage, .chronicle: Chronicle(skin: skin, layout: layout, management: panel == .manage)
      case .music: MusicRoom(skin: skin, layout: layout)
      case .gallery: GalleryRoom(skin: skin, layout: layout)
      case .credits:
        if shelf.storyCredits {
          OriginalSlideshow(skin:skin,keys:skin.creditPages,opening:false,completion:shelf.finishStoryCredits)
        } else {
          CreditsRoom(skin:skin)
        }
      case .works: EmptyView()
      }
    }
    .frame(width: layout.width, height: layout.height)
    .readerFocusPanel(panel)
    .background(Color.black.opacity(panel == .appearance ? 0 : 0.52).contentShape(Rectangle()).onTapGesture {})
  }
}

/// SwiftUI resolves these commands before they can reach the UIKit responder.
/// Removing the binding leaves text entry and all touch targets intact.
enum ReaderShortcut {
    case confirm, cancel, letter(KeyEquivalent)
}

private struct ReaderShortcutBinding: ViewModifier {
    @AppStorage(ReaderInput.keyboardSetting) private var enabled = true
    @AppStorage(ReaderBindings.storageKey) private var settings = Data()
    let key: ReaderShortcut
    let active: Bool
    // SwiftUI resolves these keys ahead of the responder chain. A physical
    // key assigned elsewhere must not also trigger the default button.
    @MainActor private static var snapshot: (Data, ReaderBindings)?
    @MainActor private var available: Bool {
        let data = settings
        guard !data.isEmpty else { return true }
        if Self.snapshot?.0 != data {
            Self.snapshot = (data, ReaderBindings(data:data,swapPace:false,swapAB:false,reverseWheel:false))
        }
        guard let map = Self.snapshot?.1 else { return false }
        switch key {
        case .confirm: return map[.keyboard,"Enter"] == .accept
        case .cancel: return map[.keyboard,"Esc"] == .back
        case .letter(let key):
            if key.character == KeyEquivalent.upArrow.character { return map[.keyboard,"Up"] == .up }
            if key.character == KeyEquivalent.downArrow.character { return map[.keyboard,"Down"] == .down }
            return map[.keyboard,String(key.character).uppercased()] == .unbound
        }
    }
    @ViewBuilder func body(content: Content) -> some View {
        if enabled && active && available {
            switch key {
            case .confirm: content.keyboardShortcut(.defaultAction)
            case .cancel: content.keyboardShortcut(.cancelAction)
            case .letter(let letter): content.keyboardShortcut(letter,modifiers:[])
            }
        } else { content }
    }
}

extension View {
    func readerShortcut(_ key: ReaderShortcut, active: Bool = true) -> some View {
        modifier(ReaderShortcutBinding(key:key, active:active))
    }
}

/// A cover that is not a reader panel blocks every command except Back.
/// It uses the same per-presentation ticket as editable prompts.
@MainActor
struct ReaderBackPrompt: ViewModifier {
    @EnvironmentObject private var pads: ReaderGamepads
    @State private var ownTicket = UUID()
    @State private var answered = false
    var enabled=true
    var modalReturn=false
    var pageTicket:UUID? = nil
    var sheetRoot=false
    var presentedSheet=false
    var sheetPage=false
    var allowsBack:(() -> Bool)?=nil
    let cancel: () -> Void
    private var ticket:UUID { pageTicket ?? ownTicket }
    private func register(_ active:Bool) {
        answered=false
        if active { pads.showPrompt(ticket,modalReturn:modalReturn,sheetPage:sheetPage,sheetRoot:sheetRoot) }
        else { pads.hidePrompt(ticket) }
    }
    func body(content: Content) -> some View {
        content
            .readerFocusPrompt(enabled ? ticket : nil)
            .background {
                if enabled && presentedSheet {
                    ReaderSheetMarker(pads:pads,ticket:ticket)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onAppear { register(enabled) }
            .onChange(of:enabled) { register($0) }
            .onDisappear { pads.hidePrompt(ticket) }
            .onReceive(pads.presses) { event in
                guard enabled,event.0 == ticket, event.1 == .back, !answered else { return }
                guard allowsBack?() != false else { return }
                answered = true
                cancel()
            }
    }
}

/// The presenter can be visible behind a system picker. Ask the actual
/// view hierarchy which presentation owns the key window at dispatch time.
@MainActor
struct ReaderSheetMarker: UIViewRepresentable {
    let pads:ReaderGamepads
    let ticket:UUID

    final class Marker:UIView,UIGestureRecognizerDelegate {
        weak var controls:ReaderGamepads?
        var ticket:UUID?
        private lazy var secondary:UITapGestureRecognizer = {
            let tap=UITapGestureRecognizer(target:self,action:#selector(back(_:)))
            tap.delegate=self
            tap.buttonMaskRequired = .secondary
            tap.allowedTouchTypes=[NSNumber(value:UITouch.TouchType.indirectPointer.rawValue)]
            return tap
        }()
        private var current:UIView? {
            guard let window, window.isKeyWindow,
                  window.windowScene?.activationState == .foregroundActive,
                  var top=window.rootViewController?.presentedViewController else { return nil }
            while let child=top.presentedViewController { top=child }
            guard !top.isBeingDismissed, let view=top.viewIfLoaded,
                  isDescendant(of:view) else { return nil }
            return view
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            secondary.view?.removeGestureRecognizer(secondary)
            current?.addGestureRecognizer(secondary)
        }
        func bind(_ pads:ReaderGamepads,to id:UUID) {
            guard ticket != id || controls !== pads else { return }
            detach()
            ticket=id
            controls=pads
            pads.markSheet(id) { [weak self] in self?.current != nil }
            current?.addGestureRecognizer(secondary)
        }
        func detach() {
            claimedBack=nil
            if let ticket { controls?.forgetSheet(ticket) }
            controls=nil
            ticket=nil
            secondary.view?.removeGestureRecognizer(secondary)
        }
        private var claimedBack:(() -> Bool)?
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
            claimedBack=nil
            guard let ticket, let controls, controls.ownsSheet(ticket), ReaderInput().mouse,
                  let claim=controls.claimSheetBack?(touch) else { return false }
            claimedBack=claim
            return true
        }
        @objc private func back(_ tap:UITapGestureRecognizer) {
            defer { claimedBack=nil }
            guard tap.state == .ended, claimedBack?() == true, current === tap.view, current != nil,
                  let ticket, let controls, controls.ownsSheet(ticket), ReaderInput().mouse else { return }
            _=controls.cancelTopPrompt()
        }
    }
    func makeUIView(context:Context) -> Marker { Marker(frame:.zero) }
    func updateUIView(_ view:Marker,context:Context) { view.bind(pads,to:ticket) }
    static func dismantleUIView(_ view:Marker, coordinator:()) { view.detach() }
}

/// Child and parent share one physical button stream. The ticket prevents
/// the parent from handling the same press that just dismissed its child.
@MainActor
struct LocalMenuKeys: ViewModifier {
    @EnvironmentObject private var pads: ReaderGamepads
    @State private var ticket = UUID()
    let panel: ReaderPanel
    let enabled: Bool
    let pages: Bool
    let receive: (ReadingPadButton) -> Void

    init(panel: ReaderPanel, enabled: Bool, pages: Bool = false,
         receive: @escaping (ReadingPadButton) -> Void) {
        self.panel = panel
        self.enabled = enabled
        self.pages = pages
        self.receive = receive
    }

    func body(content: Content) -> some View {
        content.background {
            if enabled {
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    .onAppear { pads.mountMenu(panel,id:ticket,pages:pages) }
                    .onChange(of:pages) { value in pads.setMenuPages(panel,id:ticket,pages:value) }
                    .onDisappear { pads.unmountMenu(panel,id:ticket) }
                    .onReceive(pads.presses) { event in
                        if enabled && event.0 == ticket { receive(event.1) }
                    }
                    .id(panel)
            }
        }
    }
}

/// The SwiftUI layer retains the original button art and key equivalents.
/// Touch and VoiceOver share one concrete hit region, including any padding.
@MainActor
struct PromptHitTarget: UIViewRepresentable {
  let identifier: String
  let label: String
  let selected: Bool
  let value: String?
  let highlight: ((Bool) -> Void)?
  let submit: () -> Void
  @Environment(\.isEnabled) private var enabled

  init(_ identifier: String, label: String, selected: Bool, value: String? = nil,
       highlight: ((Bool) -> Void)? = nil, submit: @escaping () -> Void) {
    self.identifier=identifier
    self.label=label
    self.selected=selected
    self.value=value
    self.highlight=highlight
    self.submit=submit
  }

  final class HitButton: UIButton {
    var action: (() -> Void)?
    var highlight: ((Bool) -> Void)?
    @objc func activateChoice() {
      guard isEnabled, window != nil else { return }
      action?()
    }
    override var isHighlighted: Bool {
      didSet {
        guard isHighlighted != oldValue else { return }
        if let highlight { highlight(isHighlighted) }
        else { backgroundColor = isHighlighted ? UIColor.white.withAlphaComponent(0.16) : .clear }
      }
    }
    override var intrinsicContentSize: CGSize {
      CGSize(width: UIView.noIntrinsicMetric,height:44)
    }
  }

  func makeUIView(context: Context) -> HitButton {
    let button=HitButton(frame:.zero)
    button.isAccessibilityElement=true
    button.isPointerInteractionEnabled=true
    button.addTarget(button, action:#selector(HitButton.activateChoice), for:.primaryActionTriggered)
    return button
  }

  func updateUIView(_ button:HitButton, context:Context) {
    button.isEnabled=enabled
    button.accessibilityIdentifier=identifier
    button.accessibilityLabel=label
    button.accessibilityValue=value
    button.accessibilityTraits=selected ? [.button,.selected] : .button
    if !enabled { button.accessibilityTraits.insert(.notEnabled) }
    button.highlight=highlight
    button.action=submit
  }

  static func dismantleUIView(_ button:HitButton, coordinator:()) {
    button.action=nil
    button.highlight=nil
  }
}

struct GameConfirm: View {
  @Environment(\.interfaceLanguage) private var uiLanguage
  @EnvironmentObject private var pads: ReaderGamepads
  @State private var padToken = UUID()
  @State private var padFocus = ConfirmationFocus()
  let skin: ClassicSkin
  var operation: ConfirmationKind? = nil
  let title: String
  let detail: String
  let accept: String
  let confirm: () -> Void
  let cancel: () -> Void
  var allowsAnswer:(() -> Bool)? = nil

  // Check the presentation before consuming the one-shot focus. An input
  // received under a transient alert must not disable the restored prompt.
  func whileCurrent(_ permitted:@escaping ()->Bool) -> Self {
    var view=self
    view.allowsAnswer=permitted
    return view
  }

  var body: some View {
    let preferred = operation?.sourceDialog ?? "dlgConfirm"
    let key = skin.contains(preferred) ? preferred : "dlgConfirm"
    return ZStack {
      Color.black.opacity(0.65).contentShape(Rectangle()).onTapGesture { answer(false) }
        .accessibilityHidden(true)
      GeometryReader { proxy in
        let space=ConfirmSpace(proxy.size)
        let message=VStack(spacing: 7) {
          Text(title).font(Antique.type(21)).foregroundColor(Antique.ivory)
          Text(detail).font(Antique.type(15)).foregroundColor(.white)
            .multilineTextAlignment(.center)
        }
        .lineLimit(nil)
        .fixedSize(horizontal:false,vertical:true)
        .padding(12).frame(maxWidth: .infinity, minHeight: 84)
        .background {
          if let top = skin.dialogPaint(key) {
            Image(uiImage: top).resizable()
          } else {
            Antique.night
          }
        }
        let buttons=HStack(spacing: 12) {
          ZStack {
            Button(accept) { answer(true) }
              .buttonStyle(SourceButtonStyle(skin:skin,key:"dlgYes",columns:3))
              .readerShortcut(.confirm)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
            PromptHitTarget("confirm",label:accept,selected:padFocus.selection == true) { answer(true) }
              .frame(minWidth:44,maxWidth:.infinity,minHeight:44,maxHeight:44)
          }
          ZStack {
            Button(uiLanguage.ui("取消")) { answer(false) }
              .buttonStyle(SourceButtonStyle(skin:skin,key:"dlgNo",columns:3))
              .readerShortcut(.cancel)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
            PromptHitTarget("cancel",label:uiLanguage.ui("取消"),selected:padFocus.selection == false) { answer(false) }
              .frame(minWidth:44,maxWidth:.infinity,minHeight:44,maxHeight:44)
          }
        }
        // Keep the focus outline outside both buttons' accessibility trees.
        // An overlay on the individual button inherited its identifier in iOS 26.
        .overlay {
          HStack(spacing: 12) {
            padRing(true)
            padRing(false)
          }
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
        .padding(.horizontal, space.side)
          .frame(height:space.footer)
          .background {
            if let left = skin.crop(key,0,72,46,88),
               let middle = skin.crop(key,225,72,12,88),
               let right = skin.crop(key,418,72,46,88) {
              HStack(spacing:0) {
                Image(uiImage:left).resizable().frame(width:27)
                Image(uiImage:middle).resizable()
                Image(uiImage:right).resizable().frame(width:27)
              }
            } else if let paper = skin.tiledPaper {
              Image(uiImage: paper).resizable(resizingMode: .tile)
            } else {
              Antique.ivory
            }
          }
        Group {
          if space.together {
            ScrollView([.horizontal,.vertical]) {
              VStack(spacing:0) { message; buttons }
                .frame(width:space.width)
            }
          } else {
            VStack(spacing:0) {
              ViewThatFits(in:.vertical) {
                message
                ScrollView { message }
              }
              buttons.layoutPriority(1)
            }
          }
        }
        .frame(width:min(proxy.size.width,space.width))
        .modifier(Beveled(metallic:true))
        .position(x:proxy.size.width/2,y:proxy.size.height/2)
      }
      .frame(maxWidth:460)
    }
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
    .onAppear { padFocus = ConfirmationFocus(); pads.showPrompt(padToken) }
    .onDisappear { pads.hidePrompt(padToken) }
    .onReceive(pads.presses) { event in
      guard allowsAnswer?() != false else { return }
      guard event.0 == padToken, let result = padFocus.press(event.1) else { return }
      if result { confirm() } else { cancel() }
    }
  }

  private func answer(_ choice: Bool) {
    guard allowsAnswer?() != false else { return }
    guard let accepted = padFocus.submit(choice) else { return }
    if accepted { confirm() } else { cancel() }
  }

  private func padRing(_ answer: Bool) -> some View {
    RoundedRectangle(cornerRadius: 3)
      .strokeBorder(Antique.gilt, lineWidth: 3)
      .opacity(padFocus.selection == answer ? 1 : 0)
  }
}

/// All captions use one settings snapshot, just as the input dispatcher does.
struct ReadingInputHelp {
    let input: ReaderInput
    let language: SubtitleLanguage
    let dialogue: Bool
    private var target: String { dialogue ? "台词" : "界面" }
    private var japaneseTarget: String { dialogue ? "台詞" : "操作画面" }
    private func mapping(_ device: ReaderInput.Device, _ language: SubtitleLanguage) -> String {
        ReaderBindings.slots(device).compactMap { slot -> String? in
            let action = input.bindings[device,slot]
            guard action != .unbound else { return nil }
            return ReaderBindings.caption(slot,language:language) + " " + action.title(language)
        }.joined(separator:" · ")
    }

    var keyboard: String {
        guard input.keyboard else {
            return language.ui("键盘快捷键已关闭，仍可输入文字。","キーボードショートカットはオフです。文字入力は引き続き使えます。")
        }
        return language.ui(
            mapping(.keyboard,.zh) + "\n按住 Control 连续快进。Shift + ↑ 打开回看。用方向选择项目，确认进入或调节，返回结束调节。选中存档格后按回看键，可查看画面或操作备注。输入文字时保留系统按键。",
            mapping(.keyboard,.ja) + "\nControl 長押しで連続早送り、Shift + ↑ で履歴を開きます。方向キーで項目を選び、決定で開くか調整を開始し、戻るで終了します。セーブ枠で履歴キーを押すと、画像の確認やメモの操作ができます。文字入力中はシステム操作が優先されます。")
    }

    var controller: String {
        guard input.gamepad else {
            return language.ui("手柄操作已关闭。","コントローラ操作はオフです。")
        }
        return language.ui(
            mapping(.gamepad,.zh) + "\n十字键与左摇杆共用方向。选中存档格后按回看键可显示更多操作。确认框中先左右选择，再确认。阅读时返回可收起或恢复\(target)。",
            mapping(.gamepad,.ja) + "\n方向パッドと左スティックは共通です。セーブ枠で履歴ボタンを押すと、追加の操作が開きます。確認画面では左右で選んでから決定します。読書中は戻るで\(japaneseTarget)の表示を切り替えます。")
    }

    var pointer: String {
        guard input.mouse else {
            return language.ui("鼠标快捷操作已关闭，仍可轻点屏幕。","マウスのショートカットはオフです。タッチ操作は引き続き使えます。")
        }
        return language.ui(
            "阅读画面 · " + mapping(.mouse,.zh) + "\n左键直接选择分支。列表中滚轮滚动，菜单中右键返回。",
            "読書画面 · " + mapping(.mouse,.ja) + "\n左クリックで分岐を選びます。リスト内ではホイールでスクロールし、メニューでは右クリックで戻ります。")
    }

    var readerFooter: String {
        let zh = "轻点画面或文字继续阅读。隐藏界面后可双指缩放和拖动画面，轻点恢复。"
        let ja = "画面または文字をタップすると先に進みます。操作画面を隠すと、2 本指で画像を拡大・縮小したり、移動したりできます。タップで元に戻ります。"
        guard input.keyboard else {
            return language.ui(zh + "键盘快捷键已关闭。",ja + "キーボードショートカットはオフです。")
        }
        func summary(_ l:SubtitleLanguage) -> String {
            let commands:[ReaderCommand] = [.accept,.space,.automatic,.fast,.bookmarks,.history]
            return commands.compactMap { action -> String? in
                guard let key = input.bindings.slot(for:action,on:.keyboard) else { return nil }
                return ReaderBindings.caption(key,language:l) + " " + action.title(l)
            }.joined(separator:" · ")
        }
        return language.ui(zh + "按住 Control 连续快进。\n" + summary(.zh),
                           ja + "Control 長押しで連続早送りできます。\n" + summary(.ja))
    }

    func skipUnread(hold: Bool,button: Bool) -> String {
        let zh = input.keyboard ? (hold ? "长按画面或按住 Control 可跳过未读内容。" : "按住 Control 可跳过未读内容。")
                                : (hold ? "长按画面可跳过未读内容。" : "长按快进和键盘快捷键均已关闭。")
        let ja = input.keyboard ? (hold ? "画面または Control の長押しで未読もスキップできます。" : "Control の長押しで未読もスキップできます。")
                                : (hold ? "画面の長押しで未読もスキップできます。" : "画面の長押しによる早送りとキーボードショートカットはオフです。")
        return language.ui(zh + (button ? "快进按钮可跳过未读内容。" : "按钮快进遇到未读会停止。"),
                           ja + (button ? "早送りボタンでも未読をスキップできます。" : "早送りボタンでは未読で停止します。"))
    }
}

@MainActor
struct ReadingHelp: View {
  @Environment(\.scenePhase) private var devicePhase
  @State private var helpDevices = ReaderInput()
  private var inputHelp: ReadingInputHelp {
    ReadingInputHelp(input:helpDevices,language:uiLanguage,dialogue:shelf.readerFeatures.messageWindowKeys == true)
  }
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf

  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum:236),spacing:12,alignment:.topLeading)],
                alignment:.leading,spacing:12) {
        tip("hand.tap", uiLanguage.ui("轻点画面"), shelf.prefs.singleClick
            ? uiLanguage.ui("轻点前进一页。快进中轻点会停在当前台词。")
            : uiLanguage.ui("文字还在显示时，先轻点显示整句，再点一次翻页。"))
        tip("arrow.left.and.right", uiLanguage.ui("翻页手势"), shelf.prefs.swipes
            ? uiLanguage.ui("向左滑前进一页，向右滑返回上一页。")
            : uiLanguage.ui("滑动翻页已关闭，可在\(shelf.classic?.settingsTitle ?? "设置")中开启。", "スワイプでのページめくりは無効です。\(SubtitleLanguage.ja.ui(shelf.classic?.settingsTitle ?? "设置"))で有効にできます。"))
        if shelf.classic != nil {
          tip("text.alignleft", uiLanguage.ui("台词与回看"), uiLanguage.ui("在台词区域上下滑动翻阅长句。轻点台词打开回看，可重播指定的有声台词或回到当时的进度。"))
          tip("eye.slash", uiLanguage.ui("隐藏与存图"), shelf.prefs.marginText
              ? uiLanguage.ui("在菜单中点「隐藏台词」可单独收起对白。点「隐藏」收起全部界面，双指缩放，轻点恢复。存图按原始尺寸保存场景，不含台词和按钮。",
                              "メニューで台詞だけを隠せます。すべて隠すと、ピンチで拡大縮小、タップで再表示できます。画像は台詞とボタンを除き、元のサイズで保存します。")
              : uiLanguage.ui("隐字只收起对白。隐藏全部后可双指缩放，轻点恢复。存图按原始尺寸保存场景，不含台词和按钮。"))
        }
        tip("speaker.wave.2", uiLanguage.ui("重播配音"), uiLanguage.ui("优先重播当前台词。当前无声时，最近配音只取本段已读的有声台词。回看按钮始终对应所在行。"))
        tip("play.fill", uiLanguage.ui("自动阅读"), shelf.prefs.doubleTapAuto
            ? uiLanguage.ui("双击画面开关自动阅读。自动翻页会等配音结束，遇到需要选择的分支时暂停。")
            : uiLanguage.ui("用自动按钮连续阅读。双击自动阅读已关闭。"))
        if shelf.readerFeatures.forceSkipUnread == true {
          tip("forward.fill", uiLanguage.ui("快进"),
              inputHelp.skipUnread(hold:shelf.prefs.holdSkip,button:shelf.prefs.skipUnread))
        } else {
          tip("forward.fill", uiLanguage.ui("快进"), (shelf.prefs.holdSkip ? uiLanguage.ui("长按画面快进，松手停止。") : uiLanguage.ui("长按快进已关闭。")) +
              (shelf.prefs.skipUnread ? uiLanguage.ui("允许跳过未读内容。") : uiLanguage.ui("遇到未读内容会停止。")))
        }
        tip("bookmark", uiLanguage.ui("保存进度"), uiLanguage.ui("每次快速存档都会新增一个编号存档，快速读档读取最新的快速存档。","クイックセーブごとに番号付きセーブが追加されます。クイックロードで最新のものを読み込みます。"))
        tip("keyboard", uiLanguage.ui("外接键盘"), inputHelp.keyboard)
        tip("gamecontroller", uiLanguage.ui("外接手柄"), inputHelp.controller)
        tip("computermouse", uiLanguage.ui("鼠标与隐藏"), inputHelp.pointer)
        if let credit=shelf.index?.story.theme?.menu?["translationNotice"]?.clean {
          tip("text.book.closed", uiLanguage.ui("中文底稿署名与原说明"), credit)
        }
      }.padding(12)
    }.accessibilityIdentifier("reading-help")
    .onAppear { helpDevices = ReaderInput() }
    .onChange(of:devicePhase) { phase in
      if phase == .active { helpDevices = ReaderInput() }
    }
  }

  private func tip(_ icon:String, _ title:String, _ detail:String) -> some View {
    VStack(alignment:.leading,spacing:5) {
      Label(title,systemImage:icon).font(.headline).foregroundColor(Antique.gilt)
      Text(detail).font(.callout).foregroundColor(Antique.ivory)
        .lineSpacing(3).fixedSize(horizontal:false,vertical:true)
    }.frame(maxWidth:.infinity,alignment:.leading).padding(12)
      .background(Color.black.opacity(0.36),in:RoundedRectangle(cornerRadius:8))
      .accessibilityElement(children:.combine)
  }
}

@MainActor
private func panelCloseAction(_ shelf: Shelf, _ panel: ReaderPanel) -> () -> Void {
  let visit=MenuSheet.Visit(shelf), boundary=shelf.inputChangedAt
  return { [weak shelf] in
    guard let shelf, visit.active(shelf,panel:panel), shelf.inputChangedAt == boundary else { return }
    shelf.closePanel()
  }
}

/// Changing the alpha here only affects the active reader layout. Keep the
/// editor and its return key visible even when all controls have zero alpha.
@MainActor
private struct LiveOpacityPanel: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var dock = (atBottom:false, revision:UInt64(0))

  var body: some View {
    let close=panelCloseAction(shelf, .appearance)
    let (atBottom,revision)=dock
    let movement=MenuSheet.Visit(shelf)
    ZStack(alignment: atBottom ? .bottom : .top) {
      Color.clear.contentShape(Rectangle()).onTapGesture { close() }
      VStack(spacing:2) {
        HStack(spacing:5) {
          GoldScript(text:shelf.prefs.marginText ? uiLanguage.ui("边栏调节"):uiLanguage.ui("画内调节"),size:17,spacing:2)
          Spacer(minLength:2)
          Button(atBottom ? uiLanguage.ui("移到顶部"):uiLanguage.ui("移到底部")) {
            // Only the currently displayed command can move this visit of the panel.
            guard dock.revision==revision, movement.active(shelf,panel:.appearance) else { return }
            dock=(!atBottom,revision &+ 1)
          }.frame(width:88)
            .accessibilityIdentifier("live-opacity-move")
          Button(uiLanguage.ui("默认")) {
            guard dock.revision==revision, movement.active(shelf,panel:.appearance) else { return }
            shelf.restorePlate()
          }.frame(width:66)
            .accessibilityIdentifier("live-opacity-reset")
          Button(uiLanguage.ui("返回")) { close() }.frame(width:66)
            .accessibilityIdentifier("live-opacity-back")
        }.buttonStyle(SlateButtonStyle(height:44,pointSize:15))
        slider(uiLanguage.ui("底板"),\.frameOpacity,"plate")
        slider(uiLanguage.ui("外框"),\.borderOpacity,"border")
        slider(uiLanguage.ui("按钮"),\.buttonsOpacity,"buttons")
      }
      .padding(.horizontal,12).padding(.vertical,7)
      .frame(width:min(layout.width-28,464))
      .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
      .padding(.vertical,8)
    }
  }

  private func slider(_ name:String,_ key:WritableKeyPath<Preferences,Double>,_ suffix:String) -> some View {
    let title=uiLanguage.ui(suffix == "plate" ? "底板不透明度" : suffix == "border" ? "外框不透明度" : "按钮不透明度")
    return HStack(spacing:8) {
      Text(name).font(Antique.type(16)).foregroundColor(Antique.ivory)
      SettingSlider(label:title,identifier:"live-opacity-"+suffix,
                    value:shelf.bind(key),bounds:0...1,step:1.0/255,skin:skin)
        .whileEditing(shelf)
        .tint(Antique.gilt)
      Text("\(Int((shelf.prefs[keyPath:key]*255).rounded()))/255")
        .font(.system(size:14).monospacedDigit()).foregroundColor(Antique.ivory)
        .frame(width:72,alignment:.trailing)
        .accessibilityIdentifier("live-opacity-"+suffix+"-value")
    }
  }
}

@MainActor
private struct ReadingAssistance: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  var body: some View {
    let close=panelCloseAction(shelf, .readerHelp)
    let titleEntry=skin.third && shelf.engine == nil && !shelf.menuInPath
    ZStack {
      Color.black.opacity(0.67).contentShape(Rectangle()).onTapGesture { close() }
        .accessibilityHidden(true)
      VStack(spacing:0) {
        HStack(spacing:5) {
          GoldScript(text:uiLanguage.ui("操作帮助"),size:layout.phone ? 17:21,spacing:1)
            .layoutPriority(1)
          Spacer(minLength:0)
          if skin.contains("deskHelp") {
            Button(uiLanguage.ui("原版按键")) { shelf.show(.deskHelp) }
              .frame(maxWidth:118)
              .accessibilityIdentifier("help-original")
          }
          if !titleEntry {
            Button("透明度") { shelf.show(.appearance) }
              .buttonStyle(SourceButtonStyle(skin:skin,key:"readerOpacity",family:.operation))
              .frame(maxWidth:118)
              .accessibilityIdentifier("help-opacity")
          }
          if skin.contains("aboutSheet") && skin.contains("aboutClose") {
            Button(uiLanguage.ui("版本信息")) { shelf.show(.about) }
              .frame(maxWidth:118)
              .accessibilityIdentifier("help-about")
          }
          Button(titleEntry ? uiLanguage.ui("返回标题"):uiLanguage.ui("返回菜单")) { close() }
            .frame(maxWidth:118).accessibilityIdentifier("help-done")
        }
        .buttonStyle(FileButtonStyle(skin:skin))
        .padding(.horizontal,10).padding(.top,6)
        ReadingHelp().clipped()
      }
      .frame(width:min(layout.width*0.94,800),height:min(layout.height*0.91,540))
      .clipped()
      .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
    }
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
  }
}

@MainActor
private struct OriginalAbout: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  var body: some View {
    let close=panelCloseAction(shelf, .about)
    IllustratedPage(skin:skin,key:"aboutSheet",identifier:"about",controlCount:1) {
      if (skin.pictureText["aboutSheet"]?.lines.count ?? 0)<3 {
        legacyInfo
      }
    } controls: { _,_ in
      Button(shelf.prefs.subtitles.ui("返回","戻る")) { close() }
        .accessibilityIdentifier("about-back")
    }
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
  }

  // Earlier packs and the neutral test atlas supplied a heading only.
  private var legacyInfo:some View {
      GeometryReader { box in
        let factor=min(box.size.width/356,box.size.height/200)
        VStack(alignment:.leading,spacing:14*factor) {
          Text(skin.name("aboutName",shelf.index?.story.title ?? ""))
            .font(Antique.type(18*factor)).accessibilityIdentifier("about-name")
          Text(skin.name("aboutRights",""))
            .font(.system(size:12*factor)).accessibilityIdentifier("about-rights")
        }
        .foregroundColor(Antique.ivory).lineLimit(2).minimumScaleFactor(0.63)
        .frame(width:box.size.width*0.86,height:box.size.height*0.45,alignment:.leading)
        .position(x:box.size.width/2,y:box.size.height*0.41)
      }
  }
}

/// Both original layouts display the current state. The setting and the
/// reader control use the same persisted script flag.
struct ReaderInsertCommand {
  static let flag = 9993
  let active: Bool
  let sidebar: Bool
  let compact: Bool
  let enabled: Bool

  init(active: Bool, sidebar: Bool, width: CGFloat, manual: Bool, transitioning: Bool) {
    self.active = active
    self.sidebar = sidebar
    compact = width < 620
    enabled = manual && !transitioning
  }

  var key: String { ControlFrame.command(active ? "cutin_on" : "cutin_off", sidebar:sidebar) }
  var value: String { active ? "开" : "关" }
  var label: String { (compact ? "特写 " : "动态特写 ") + value }
}

// Only command-group changes and prompt presentation affect the menu edge.
// Playback, volume and animation ticks leave it untouched.
@MainActor
final class MenuEdgeClock: Equatable {
  var revision:UInt64 = 0
  nonisolated static func ==(lhs:MenuEdgeClock, rhs:MenuEdgeClock) -> Bool { lhs === rhs }
}

struct MenuEdgeVisit: Equatable, PreferenceKey {
  let commands:UInt64
  let prompting:Bool
  var clock:MenuEdgeClock? = nil
  var revision:UInt64 = 0
  @MainActor var current:Bool { clock?.revision == revision }

  static let defaultValue=MenuEdgeVisit(commands:0,prompting:false)
  static func reduce(value:inout MenuEdgeVisit,nextValue:()->MenuEdgeVisit) {
    value=nextValue()
  }
}

/// Preserve the fractional travel even when the window changes while away.
/// Recording a scroll tick must not invalidate the menu or the reader.
@MainActor
private final class CommandScrollAnchor {
  private(set) var fraction: CGFloat=0
  func reset() { fraction=0 }
  func record(_ rect:CGRect,in height:CGFloat) {
    guard height>0, height.isFinite, rect.minY.isFinite,
          rect.height.isFinite, rect.height>0 else { return }
    let distance=rect.height-height
    fraction=distance>0 ? min(1,max(0,-rect.minY/distance)) : 0
  }
}

@MainActor
private struct PlayMenu: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var confirm: ConfirmationKind?

  private func apply(_ kind:ConfirmationKind) {
    switch kind {
    case .cut,.rewind,.jump,.warp: shelf.navigate(kind)
    case .title,.memory: shelf.endSession(kind)
    case .save,.overwrite: shelf.submitSave(Shelf.quickSlot)
    case .load:
      shelf.loadLatestQuick()
    default: break
    }
  }
  @State private var group: ReaderCommandGroup = .all
  @State private var edgeClock=MenuEdgeClock()
  @State private var commandVisit: UInt64 = 0

  private var menuWidth: CGFloat { min(layout.width * 0.90, 795) }

  /// Home belongs to this work, even when the reader was opened from the
  /// gallery. Keep it above the scrolling commands and available in every tab.
  private func menuHeader(_ valid:@escaping () -> Bool) -> some View {
    let space=max(44, menuWidth - 32)
    let button:CGFloat=layout.phone ? 86 : 103
    let gap:CGFloat=6
    let tabs:CGFloat=layout.phone ? 210 : 256
    let home=Button(uiLanguage.ui("回到首页")) {
      guard valid(), confirm == nil else { return }
      request(.title)
    }
    .buttonStyle(SourceButtonStyle(skin:skin,key:skin.third ? "dock_title" :
                  ControlFrame.command("title",sidebar:shelf.prefs.marginText),
                  family:.operation,height:44,pointSize:layout.phone ? 15 : 17))
    .frame(width:button,height:44)
    .accessibilityIdentifier("return-home")
    .accessibilityHint(uiLanguage.ui("回到当前作品的首页。","現在の作品のタイトルへ戻ります。"))
    return HStack(spacing:gap) {
      if space < button + gap + 44 {
        ScrollView(.horizontal,showsIndicators:false) {
          HStack(spacing:gap) { home; groupSelector(valid) }
        }
      } else {
        home
        if space < button + 2 * gap + tabs {
          ScrollView(.horizontal,showsIndicators:false) { groupSelector(valid) }
        } else {
          if space >= button + tabs + 124 {
            GoldScript(text:shelf.index?.story.title ?? uiLanguage.ui("游戏菜单"),
                       size:layout.phone ? 17 : 21,spacing:2)
              .lineLimit(1).minimumScaleFactor(0.66)
          }
          Spacer(minLength:0)
          groupSelector(valid)
          if space >= button + tabs + 235 {
            Spacer(minLength:0)
            Text(shelf.scene?.title(in:uiLanguage) ?? "").lineLimit(1)
              .font(Antique.type(16)).foregroundColor(.white)
          }
        }
      }
    }.padding(.horizontal,4).frame(height:44)
  }

  private func edge(_ role:ReaderEdge) -> EdgeCommandStyle {
    EdgeCommandStyle(skin:skin,edge:role,pinned:shelf.prefs.pinCommandBar,
                     height:layout.phone ? 44:52,point:layout.phone ? 15:18)
  }

  @ViewBuilder
  private func dialogueControl(_ valid:@escaping ()->Bool) -> some View {
    let hidden=shelf.dialogueHidden
    let key = Button(hidden ? uiLanguage.ui("显示台词") : uiLanguage.ui("隐藏台词")) {
      guard valid(), !shelf.stopped, shelf.dialogueHidden == hidden else { return }
      shelf.closePanelForAction()
      shelf.toggleDialogue()
    }
    if shelf.prefs.marginText && !skin.third {
      key.buttonStyle(edge(.dialogue))
    } else {
      key.buttonStyle(SourceButtonStyle(skin:skin,key:"readerWindow",family:.operation,
                                        selected:shelf.dialogueHidden))
    }
  }

  // Keep group navigation available when a title has no tab atlas.
  // Its native button style already draws a fallback over the original frame.
  private func groupSelector(_ valid:@escaping ()->Bool) -> some View {
    HStack(spacing:4) {
      ForEach(ReaderCommandGroup.allCases) { target in
        Button(uiLanguage.ui(target.label)) {
          guard valid(), confirm == nil else { return }
          if group != target {
            edgeClock.revision &+= 1
            commandVisit &+= 1
            scrollAnchor.reset()
            group = target
          }
        }
          .buttonStyle(CommandGroupTab(skin:skin,group:target,active:target == group))
          .accessibilityIdentifier("menu-tab-" + String(target.id))
          .accessibilityAddTraits(group == target ? .isSelected : [])
      }
    }.frame(width:layout.phone ? 210 : 256, height:44)
      .layoutPriority(1)
  }

  @ViewBuilder private var frameRim: some View {
    if let key = group.frame, let border = skin.crop(key,0,group.blankRow*40,160,40) {
      Image(uiImage:border).resizable(capInsets:EdgeInsets(top:4,leading:6,bottom:4,trailing:6))
        .mask(Rectangle().strokeBorder(lineWidth:4))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }

  private func command(_ name:String) -> SourceButtonStyle {
    let key=skin.third ? (ThirdInterface.command(name) ?? "") :
      ControlFrame.command(name,sidebar:shelf.prefs.marginText)
    return SourceButtonStyle(skin:skin,key:key,
                      family:.operation,height:layout.phone ? 44:52,pointSize:layout.phone ? 15:18)
  }

  @ViewBuilder private func layerCommand(_ flag:Int,valid:@escaping ()->Bool) -> some View {
    if let item=shelf.index?.story.toggles?.first(where:{ $0.flag == flag }) {
      let binding=shelf.flagBinding(item)
      let active=binding.wrappedValue
      let slot=skin.third ? ThirdInterface.displaySlot(flag,active:active) :
        ControlFrame.layerCommand(flag,active:active,sidebar:shelf.prefs.marginText)
      if let key=slot,
         skin.contains(key) {
        let visible=skin.third ? ThirdInterface.Visibility(flag) : nil
        let value = visible.map { $0.shown(active) ? uiLanguage.ui("有"):uiLanguage.ui("无") } ?? (active ? uiLanguage.ui("开"):uiLanguage.ui("关"))
        let title=uiLanguage.ui(visible?.title ?? item.label)
        let ready = shelf.engine != nil && shelf.entrance == nil && shelf.authoredInsert == nil && shelf.pace == .manual
        Button(title + " " + value) {
          guard valid(), binding.wrappedValue == active else { return }
          guard shelf.engine != nil, shelf.entrance == nil, shelf.authoredInsert == nil, shelf.pace == .manual else { return }
          shelf.toggleReaderDisplay(item)
        }
        .buttonStyle(SourceButtonStyle(skin:skin,key:key,family:.operation,
                                      height:layout.phone ? 44:52,pointSize:layout.phone ? 15:18))
        .disabled(!ready)
        .accessibilityIdentifier("menu-layer-"+String(flag))
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value))
      }
    }
  }

  @ViewBuilder private func insertCommand(_ valid:@escaping ()->Bool) -> some View {
    if let setting = shelf.index?.story.toggles?.first(where: { $0.flag == ReaderInsertCommand.flag }) {
      let binding = shelf.flagBinding(setting)
      let control = ReaderInsertCommand(active:binding.wrappedValue, sidebar:shelf.prefs.marginText,
                                        width:layout.width, manual:shelf.pace == .manual,
                                        transitioning:shelf.entrance != nil)
      Button(uiLanguage.ui(control.label)) {
        guard valid(), control.enabled, binding.wrappedValue == control.active else { return }
        guard shelf.engine != nil, shelf.pace == .manual, shelf.entrance == nil else { return }
        binding.wrappedValue.toggle()
      }
      .buttonStyle(SourceButtonStyle(skin:skin,key:control.key,family:.operation,
                                     height:layout.phone ? 44:52,pointSize:layout.phone ? 15:18))
      .disabled(!control.enabled || shelf.engine == nil)
      .accessibilityLabel(uiLanguage.ui("动态特写"))
      .accessibilityValue(Text(control.value))
      .accessibilityIdentifier("menu-cutin")
    }
  }

  private func request(_ kind:ConfirmationKind, quick:Bool=false) {
    if shelf.prefs.confirm(kind,quick:quick) {
      edgeClock.revision &+= 1; commandVisit &+= 1
      confirm=kind
    } else { apply(kind) }
  }
  private var chapterNavigation: Bool { shelf.index?.story.theme?.usesChapterNavigation == true }
  private var navigationActions: [ConfirmationKind] {
    chapterNavigation ? [.rewind, .cut, .jump] : [.rewind, .cut, .jump, .warp]
  }
  private func prompt(_ kind:ConfirmationKind) -> String {
    switch kind {
    case .title: return uiLanguage.ui("回到本作首页？","この作品のタイトルへ戻りますか？")
    case .save: return uiLanguage.ui("写入快速档？")
    case .overwrite: return uiLanguage.ui("覆盖快速档？")
    case .load: return uiLanguage.ui("读取快速档？")
    default: return uiLanguage.ui(kind.title(chapters:chapterNavigation)+"？", SubtitleLanguage.ja.ui(kind.title(chapters:chapterNavigation))+"？")
    }
  }
  private func summary(_ kind:ConfirmationKind) -> String {
    switch kind {
    case .save: return uiLanguage.ui("新增一个编号存档，保留之前的快速存档。","番号付きセーブを追加し、前のクイックセーブを残します。")
    case .load,.overwrite: return shelf.quickWritePending ? uiLanguage.ui("快速档") : (shelf.latestQuickRecord?.clockText ?? uiLanguage.ui("快速档"))
    case .title,.memory: return uiLanguage.ui("当前进度会自动归档。")
    case .rewind: return uiLanguage.ui("回到这组剧情的开头，恢复进入时的分支状态。")
    case .cut: return chapterNavigation
      ? uiLanguage.ui("跳至下一章开头。遇到需要手动选择的分支时停下。")
      : uiLanguage.ui("跳至下一段。遇到需要你选择的分支时停下。")
    case .jump: return chapterNavigation
      ? uiLanguage.ui("沿当前路线跳到下一处需要手动选择的分支。没有后续选项时停在结尾。")
      : uiLanguage.ui("跳至下一处需要选择的分支或剧情停顿。")
    case .warp: return uiLanguage.ui("跳至下一个重要节点。遇到需要你选择的分支时停下。")
    default: return uiLanguage.ui("遇到选项时停下，略过的台词保留未读状态。")
    }
  }
  @State private var scrollAnchor = CommandScrollAnchor()

  // A hidden native scroll view can still expose its buttons to accessibility.
  // The parent owns the position, not the child view that is removed.
  private func commands(_ valid:@escaping ()->Bool) -> some View {
    let height=max(44,min(layout.height-75,layout.phone ? 320:390))
    let target=group.id
    return ScrollViewReader { reader in
      ScrollView(showsIndicators:true) {
        actionGrid
          .background {
            GeometryReader { size in
              let bounds=size.frame(in:.named("command-viewport"))
              Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onAppear {
                  guard valid(), group.id==target, scrollAnchor.fraction>0 else { return }
                  reader.scrollTo(target,anchor:UnitPoint(x:0.5,y:scrollAnchor.fraction))
                }
                .onChange(of:bounds) { rect in
                  guard valid(), group.id==target else { return }
                  scrollAnchor.record(rect,in:height)
                }
            }
          }
          .id(target)
      }
      .coordinateSpace(name:"command-viewport")
      .frame(height:height)
      .contentShape(Rectangle())
      .accessibilityIdentifier("menu-actions")
    }
    .id(target)
  }

  private var actionGrid: some View {
    let replayVisit=MenuSheet.Visit(shelf)
    let commands=commandVisit
    let active={
      replayVisit.active(shelf,panel:.menu) && commandVisit == commands && confirm == nil
    }
    let cueID=shelf.replayCue?.id
    let columns = Array(repeating: GridItem(.flexible(minimum: 44), spacing: 4), count: 4)
    return LazyVGrid(columns: columns, spacing: 2) {
      if group.includes(.game) {
        if shelf.engine?.originalRecall != true {
          Group {
            Button(uiLanguage.ui("存档")) { guard active() else { return }; shelf.showSlots(writing: true) }.buttonStyle(command("save")).accessibilityIdentifier("menu-saves")
            Button(uiLanguage.ui("读取存档")) { guard active() else { return }; shelf.showSlots(writing: false) }.buttonStyle(command("load")).accessibilityIdentifier("menu-load")
            Button(uiLanguage.ui("快速存档")) {
              guard active() else { return }
              request(.save, quick:true)
            }.buttonStyle(command("qsave")).accessibilityIdentifier("quick-save")
            let ticket=shelf.pendingQuickID
            Button(uiLanguage.ui("快速读取")) {
              guard active(), shelf.quickReadEnabled, shelf.pendingQuickID==ticket else { return }
              request(.load,quick:true)
            }
              .disabled(!shelf.quickReadEnabled).buttonStyle(command("qload")).accessibilityIdentifier("quick-load")
          }.disabled(shelf.engine?.manualSlotsLocked == true)
        }
      }
      if group.includes(.text) {
        Button(uiLanguage.ui("回看")) { guard active() else { return }; shelf.show(.history) }.buttonStyle(command("back")).accessibilityIdentifier("menu-history")
        Button(uiLanguage.ui("上页")) { guard active() else { return }; shelf.previousPage() }
          .disabled(!shelf.canGoBack)
        let automatic=shelf.automaticSelected
        Button(automatic ? uiLanguage.ui("暂停") : uiLanguage.ui("自动")) {
          guard active(), shelf.automaticSelected == automatic else { return }
          shelf.toggleAutomaticFromMenu()
        }.buttonStyle(command("auto")).disabled(shelf.stopped)
          .accessibilityIdentifier("menu-auto")
        Button(uiLanguage.ui("快进")) {
          guard active() else { return }
          shelf.closePanelForAction()
          shelf.beginSkip()
        }.buttonStyle(command("skip")).disabled(shelf.stopped)
        Button(!shelf.canReplay(shelf.line) && shelf.replayCue != nil ? uiLanguage.ui("重播最近配音"):uiLanguage.ui("重播配音")) {
          guard replayVisit.active(shelf,panel:.menu), commandVisit == commands, confirm == nil,
                let cueID, shelf.replayCue?.id == cueID else { return }
          shelf.closePanelForAction()
          shelf.replay()
        }.disabled(shelf.replayCue == nil).buttonStyle(command("voice")).accessibilityIdentifier("menu-replay")
      }
      if group.includes(.extras) {
        Button(uiLanguage.ui("角色调音")) { guard active() else { return }; shelf.show(.speakers) }.accessibilityIdentifier("menu-speakers")
        if !skin.third { insertCommand(active) }
      }
      if group.includes(.game) {
        Button(uiLanguage.ui(skin.settingsTitle)) { guard active() else { return }; shelf.show(.settings) }.buttonStyle(command("config")).accessibilityIdentifier("game-settings")
      }
      if group.includes(.extras) {
        if shelf.engine?.originalRecall != true {
          Button(uiLanguage.ui("章节目录")) { guard active() else { return }; shelf.show(.library) }.accessibilityIdentifier("menu-library")
          Button(uiLanguage.ui(skin.chronicleTitle)) { guard active() else { return }; shelf.show(.chronicle) }.accessibilityIdentifier("menu-chronicle")
        }
      }
      if group.includes(.extras) {
        Button(shelf.prefs.marginText ? uiLanguage.ui("画面叠加") : uiLanguage.ui("边栏台词")) {
          guard active() else { return }
          shelf.toggleTextLayout()
          shelf.closePanel()
        }.buttonStyle(edge(.layout)).accessibilityIdentifier("text-placement")
        Button(uiLanguage.ui("存图")) {
          guard active() else { return }
          shelf.closePanel()
          shelf.exportOriginal()
        }.disabled(shelf.exporting)
        dialogueControl(active).disabled(shelf.stopped).accessibilityIdentifier("menu-dialogue")
        Button(uiLanguage.ui("隐藏全部")) {
          guard active() else { return }
          shelf.closePanelForAction()
          shelf.toggleHidden()
        }
      }
      if group.includes(.text) {
        Button(uiLanguage.paired { $0.ui("倍速 ") + shelf.prefs.rateLabel }) { guard active() else { return }; shelf.cycleSpeed() }.accessibilityIdentifier("menu-rate")
      }
      Button(uiLanguage.ui("继续游戏")) { guard active() else { return }; shelf.dismissPanels() }.buttonStyle(edge(.collapse)).accessibilityIdentifier("panel-done")
      if group.includes(.extras) {
        Button(uiLanguage.ui("界面调节")) { guard active() else { return }; shelf.show(.appearance) }
          .buttonStyle(SourceButtonStyle(skin:skin,key:"readerOpacity",family:.operation))
          .accessibilityIdentifier("live-opacity")
        Button(uiLanguage.ui("操作帮助")) { guard active() else { return }; shelf.show(.readerHelp) }.buttonStyle(edge(.help)).accessibilityIdentifier("menu-help")
        if skin.third {
          ForEach(ThirdInterface.displayFlags,id:\.self) { layerCommand($0,valid:active) }
        } else {
          layerCommand(9991,valid:active)
          layerCommand(9992,valid:active)
        }
      }
      if group.includes(.game) {
        if shelf.engine?.originalRecall != true && !skin.tracks.isEmpty {
          Button(uiLanguage.ui("音乐鉴赏")) { guard active() else { return }; shelf.show(.music) }.buttonStyle(command("music")).accessibilityIdentifier("menu-music")
        }
        if shelf.engine?.originalRecall != true && !skin.catalogue.isEmpty {
          Button(uiLanguage.ui("图鉴")) { guard active() else { return }; shelf.show(.gallery) }.buttonStyle(command("picture")).accessibilityIdentifier("menu-gallery")
        }
      }
      if group.includes(.text) {
        if shelf.engine?.originalRecall != true {
          ForEach(navigationActions) { operation in
            Button(uiLanguage.ui(operation.title(chapters:chapterNavigation))) { guard active() else { return }; request(operation) }.buttonStyle(command(operation.rawValue))
              .disabled((shelf.stopped && operation != .rewind) ||
                        shelf.engine?.permitsNavigation(operation) != true)
              .accessibilityIdentifier("nav-"+operation.rawValue)
          }
        }
      }
      if group.includes(.game) {
        if shelf.readingMemory {
          // A chapter opened independently also sets readingMemory.
          // Only an actual replay has a scene-list parent.
          let origin=shelf.page, visit=shelf.sheetVisit
          let done = Button(uiLanguage.ui("退出回想")) {
            guard active(), shelf.panel == .menu, shelf.sheetVisit == visit, shelf.page == origin,
                  shelf.readingMemory, shelf.alert == nil, confirm == nil else { return }
            request(.memory)
          }
          Group {
            if let key=ThirdInterface.sceneReturn(third:skin.third,originalRecall:shelf.engine?.originalRecall==true) {
              done.buttonStyle(SourceButtonStyle(skin:skin,key:key,family:.operation))
            } else { done }
          }.accessibilityIdentifier("end-recall")
        }
      }
    }
    .buttonStyle(
      SlateButtonStyle(height: layout.phone ? 44 : 52, pointSize: layout.phone ? 15 : 18))
  }

  var body: some View {
    let owner=MenuSheet.Visit(shelf), visit=commandVisit, pending=confirm
    let valid={
      owner.active(shelf,panel:.menu) && commandVisit == visit && confirm == pending
    }
    return ZStack {
      if shelf.panel == .menu && pending == nil {
        Color.black.opacity(0.1).contentShape(Rectangle()).onTapGesture {
          if valid(), confirm == nil { shelf.closePanel() }
        }
        VStack(spacing: 3) {
          menuHeader(valid)
          commands(valid)
        }
        // The rim occupies four points inside the twelve-point trim. Keep
        // the entire mask behind the controls, even when switching groups
        // or remounting the menu after dismissing a child panel.
        .padding(12)
        .background {
          ZStack {
            StoneBackdrop(skin: skin)
            frameRim
          }
          .allowsHitTesting(false).accessibilityHidden(true)
        }
        .modifier(Beveled(metallic: true))
        .frame(width: menuWidth)
      }
      if shelf.panel == .menu, let which = pending {
        GameConfirm(
          skin:skin,operation:which,title:prompt(which),detail:summary(which),accept:uiLanguage.ui("确定")
        ) {
          guard valid(), confirm == which else { return }
          edgeClock.revision &+= 1; confirm=nil
          apply(which)
        } cancel: {
          guard valid(), confirm == which else { return }
          edgeClock.revision &+= 1; confirm=nil
        }.whileCurrent(valid).id(commandVisit)
      }
    }.accessibilityAction(.escape) {
      guard valid() else { return }
      if confirm != nil { edgeClock.revision &+= 1; confirm = nil }
      else { shelf.closePanel() }
    }
    .preference(key:MenuEdgeVisit.self,value:MenuEdgeVisit(commands:visit,prompting:pending != nil,
        clock:edgeClock,revision:edgeClock.revision))
    .modifier(LocalMenuKeys(panel:.menu,enabled:confirm == nil) { _ in
      if valid(), confirm == nil { shelf.closePanel() }
    })
  }
}

/// Only for a transcript row where the normal replay control is unavailable.
/// The index supplies an exact cue, never the nearest line or an actor sample.
struct HistoryVoiceRecovery: Equatable {
  enum Kind { case enable, recheck, otherLanguage }
  let kind:Kind
  let language:VoiceLanguage
  private let indexID:ObjectIdentifier
  private let take:String
  private let setting:NarrationMode
  private let preferred:VoiceLanguage

  @MainActor init?(_ line:Dialogue, in shelf:Shelf) {
    guard line.voice == nil, line.zh.clean != nil || line.ja?.clean != nil,
          let index=shelf.index, shelf.paths != nil else { return nil }
    let actor=index.speechIdentity(for:line)
    var settings=shelf.prefs
    let mode=settings.narrationMode
    // Model the explicit action without touching persistent settings.
    if mode == .off, actor == NarrationCatalog.actor { settings.narrationMode = .follow }
    let target=index.playbackLanguage(for:line,actor:actor,prefs:settings)
    func indexed(_ voice:VoiceLanguage) -> SpeechCue? {
      // No filesystem lookup during scrolling. For a supplemental character
      // line a grant alone is not evidence of an actual same-line recording.
      SpeechCue(line:line,project:index.story.projectID,language:voice,
                narration:index.narration,roles:index.roles,preparedChinese:index.chineseClips)
    }
    if let cue=indexed(target), cue.isNarration || cue.permit == nil {
      kind=cue.isNarration && mode == .off ? .enable : .recheck
      take=cue.take
      language=target
    } else {
      let other:VoiceLanguage=target == .zh ? .ja : .zh
      guard let cue=indexed(other), cue.permit == nil else { return nil }
      kind = .otherLanguage
      take=cue.take
      language=other
    }
    setting=mode
    preferred=settings.speechLanguage(for:actor)
    indexID=ObjectIdentifier(index)
  }

  @MainActor func perform(_ line:Dialogue, in shelf:Shelf) {
    guard kind != .otherLanguage, !shelf.loading, shelf.foreground,
          !shelf.cardPlaybackSuspended || shelf.cardNeedsRecovery,
          Self(line,in:shelf) == self else { return }
    if kind == .enable {
      guard shelf.prefs.narrationMode == .off else { return }
      shelf.narrationBinding.wrappedValue = .follow
    }
    // Replay resolves the live file and cache again, even for a stale miss.
    shelf.replay(line)
  }
}

@MainActor
struct HistoryVoiceControl: View {
  let request:HistoryVoiceRecovery
  let language:SubtitleLanguage
  let suffix:String
  var skin:ClassicSkin? = nil
  var phone=false
  let act:()->Void

  var body:some View {
    if request.kind == .otherLanguage {
      Text(request.language == .zh ? language.ui("仅中文录音","中国語のみ") : language.ui("仅日语录音","日本語のみ"))
        .font(.caption).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
        .foregroundColor(skin == nil ? Steel.silver : Antique.ivory)
        .frame(width:phone ? 80:96)
        .accessibilityIdentifier("history-other-language-"+suffix)
    } else {
      let enable=request.kind == .enable
      let label=enable ? language.ui("启用旁白","語りをオン") : language.ui("重查语音","音声再確認")
      let hint=enable ? language.ui("旁白改为跟随默认配音，并重播本句","語りを既定の音声に合わせ、この行を再生します") :
                        language.ui("重新查找本句配音，找到后播放","この行の音声を再確認し、見つかれば再生します")
      let button=Button(action:act) {
        Text(verbatim:label).font(Antique.type(phone ? 13:15))
          .lineLimit(language == .both ? 2:1).minimumScaleFactor(0.68).multilineTextAlignment(.center)
      }
      Group {
        if let skin {
          button.buttonStyle(BorderKeyStyle(skin:skin,key:skin.third ? "historyReplay":"dock_back",
                size:CGSize(width:phone ? 80:102,height:phone ? 50:56),active:false,gold:false))
        } else {
          button.readerInteractiveStyle(.bordered).tint(Steel.gold).frame(minHeight:44)
        }
      }
      .accessibilityIdentifier((enable ? "history-enable-narration-" : "history-recheck-")+suffix)
      .accessibilityHint(Text(verbatim:hint))
    }
  }
}

/// Both transcripts show the source resolved for this line. The language
/// preference or the existence of a synthesis permit alone cannot identify it.
@MainActor
struct HistoryReplayLabel: View {
  private let language:SubtitleLanguage
  private let phone:Bool
  private let preparing:Bool
  private let localAI:Bool
  let active:Bool

  init(_ line:Dialogue, in shelf:Shelf, phone:Bool) {
    language=shelf.prefs.subtitles
    self.phone=phone
    let playing=shelf.previewing && shelf.soundingID == line.id
    active=playing
    preparing=shelf.previewing && shelf.spokenID == line.id &&
      shelf.playback == nil && shelf.playbackNote == nil && !playing
    localAI=shelf.historyReplayUsesAI(line)
  }

  private func spoken(_ key:String) -> Text {
    Text(verbatim:language.paired { locale in
      let source=localAI ? locale.ui("，本机 AI 合成","、端末で生成した AI 音声") : ""
      return locale.ui(key) + source
    })
  }

  var actionLabel:Text {
    spoken(preparing ? "正在准备配音" : (active ? "正在播放，点按从头重播" : "重播配音"))
  }
  var lineHint:Text { spoken("重播这句配音") }

  var body:some View {
    let caption=preparing ? language.ui("准备中") : (active ? language.ui("重听","聴き直す") : language.ui("重播"))
    HStack(spacing:3) {
      // Stack the badge with the glyph, keeping the action and its two
      // language lines together inside the existing 80-point phone key.
      VStack(spacing:1) {
        Image(systemName:preparing ? "hourglass" : (active ? "speaker.wave.2.fill" : "play.fill"))
          .font(.system(size:12))
        if localAI {
          Text(verbatim:"[AI]").font(.system(size:phone ? 10:11,weight:.bold,design:.monospaced))
            .lineLimit(1)
        }
      }.fixedSize().accessibilityHidden(true)
      Text(verbatim:caption).font(Antique.type(phone ? 13:15))
        .multilineTextAlignment(.center).lineLimit(language == .both ? 2:1).minimumScaleFactor(0.78)
    }
  }
}

@MainActor
private struct OriginalHistory: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  @State private var viewport=HistoryViewport()
  @State private var edition=RoomEdition()
  @State private var lastScroll=0
  let skin: ClassicSkin
  let layout: StageLayout
  var body: some View {
    let stamp=MenuSheet.Visit(shelf)
    let frame=edition.revision
    let rows = shelf.engine?.trail ?? []
    let current = shelf.transcriptLine
    let events=shelf.engine?.transcriptPositions(includeCurrent:current != nil) ?? []
    return ZStack {
      VStack(spacing: 0) {
        HStack {
          GoldScript(text:shelf.prefs.subtitles.ui("台词回看","バックログ"), size: 19, spacing: 2)
          Text(uiLanguage.notice(shelf.historyReplayNotice ?? shelf.historyFeedback)).lineLimit(uiLanguage == .both ? 2 : 1).minimumScaleFactor(0.66)
            .font(Antique.type(15)).foregroundColor(.white)
            .accessibilityIdentifier("history-feedback").accessibilityValue(Text(shelf.historyValue))
          Spacer()
          RoomArtButton(skin:skin,key:"historyFrame",selection:$edition,compact:layout.width < 690)
          Button(shelf.prefs.subtitles.ui("返回","戻る")) {
            guard !edition.opened, edition.revision == frame, stamp.active(shelf,panel:.history) else { return }
            shelf.closePanel()
          }.buttonStyle(SlateButtonStyle(key:skin.third ? "historyReturn":"blue"))
            .frame(width: 80).accessibilityIdentifier("panel-done")
        }
        .padding(.leading, 10).background(StoneBackdrop(skin: skin))
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              if events.isEmpty {
                Text(uiLanguage.ui("当前没有更早的台词。")).foregroundColor(Antique.ivory).padding(23)
              }
              ForEach(events.indices, id: \.self) { position in
                let event=events[position]
                Group {
                  if let i=event.anchor {
                    if let choices = rows[i].labels(in:shelf.prefs.subtitles,index:shelf.index) {
                      let action = Button(uiLanguage.ui("回到选项 · ") + choices.joined(separator: " / ")) {
                        guard !edition.opened, edition.revision == frame, stamp.active(shelf,panel:.history),
                              let trail=shelf.engine?.trail, trail.indices.contains(i), trail[i] == rows[i] else { return }
                        shelf.rewind(i)
                      }
                      Group {
                        if rows[i].translatedMenu(shelf.index) != nil {
                          action.buttonStyle(FileButtonStyle(skin:skin,multiline:true))
                            .multilineTextAlignment(.leading)
                        } else {
                          action.buttonStyle(SlateButtonStyle())
                        }
                      }.accessibilityIdentifier("rewind-choice-\(i)")
                    } else if let line=shelf.index?.line(rows[i].lineID) {
                      historyRow(line,event)
                    }
                  } else if let current { historyRow(current,event) }
                }.id(position)
                  .onAppear { viewport.arrived(position) }.onDisappear { viewport.departed(position) }
              }
            }
          }
          .onAppear {
            lastScroll=shelf.historyScroll
            if let latest=events.indices.last { proxy.scrollTo(latest,anchor:.bottom) }
          }
          .onChange(of:shelf.historyScroll) { number in
            let delta=number &- lastScroll
            lastScroll=number
            guard !edition.opened else { return }
            let ids=Array(events.indices)
            if let target=viewport.target(delta,rows:ids,single:shelf.historySingleStep) {
              proxy.scrollTo(target,anchor:delta<0 ? .top : .bottom)
            }
          }
          .background {
            if let image = skin.crop("history", 5, 34, 975, 511) {
              Image(uiImage: image).resizable()
            } else {
              StoneBackdrop(skin: skin)
            }
          }
        }
      }
      .modifier(Beveled())
      .frame(
        width: layout.width, height: layout.height)
    }
    .roomArtwork(skin,$edition)
    .onChange(of:shelf.page) { _ in edition.invalidate() }
  }

  private func historyText(_ line: Dialogue) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      let name = line.speaker(in: shelf.prefs.subtitles)
      if !name.isEmpty { GoldScript(text: name, size: 16, spacing: 1.5) }
      let point = CGFloat(shelf.prefs.textSize)
      let face = shelf.prefs.dialogueTypeface(point)
      Text(line.primary(in: shelf.prefs.subtitles))
        .font(Font(face))
        .foregroundColor(.white)
        .readingGuide(line,language:shelf.prefs.subtitles,font:face,tint:.white)
      if let second = line.secondary(in: shelf.prefs.subtitles) {
        let small = shelf.prefs.dialogueTypeface(max(14,point * 0.80))
        Text(second).foregroundColor(Antique.ivory).font(Font(small))
          .readingGuide(line,language:shelf.prefs.subtitles,secondary:true,
                        font:small,tint:Antique.ivory)
      }
    }.multilineTextAlignment(.leading)
      .fixedSize(horizontal:false,vertical:true)
      .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
      .contentShape(Rectangle())
  }

  private func historyRow(_ line: Dialogue, _ event: ReaderCore.TranscriptPosition) -> some View {
    let stamp=MenuSheet.Visit(shelf)
    let frame=edition.revision
    let offset=event.anchor
    let visibleCursor=shelf.engine?.cursor
    let cursor=offset.flatMap { index -> Cursor? in
      guard let trail=shelf.engine?.trail, trail.indices.contains(index) else { return nil }
      return trail[index]
    }
    let activeRow={
      guard !edition.opened, edition.revision == frame, stamp.active(shelf,panel:.history) else { return false }
      guard let offset else {
        return visibleCursor != nil && shelf.engine?.cursor == visibleCursor && shelf.transcriptLine?.id == line.id
      }
      guard let cursor, let trail=shelf.engine?.trail, trail.indices.contains(offset) else { return false }
      return trail[offset] == cursor && cursor.lineID == line.id
    }
    let canPlay={ activeRow() && shelf.canReplay(line) }
    let suffix=event.suffix
    return HStack(spacing: 9) {
      if shelf.canReplay(line) {
        let replay=HistoryReplayLabel(line,in:shelf,phone:layout.phone)
        Button { if canPlay() { shelf.replay(line) } } label: { historyText(line) }
          .readerInteractiveStyle(.plain)
          .accessibilityIdentifier("history-line-" + suffix)
          .accessibilityHint(replay.lineHint)
        Button { if canPlay() { shelf.replay(line) } } label: { replay }
          .buttonStyle(BorderKeyStyle(skin:skin, key:skin.third ? "historyReplay":"dock_back",
              size:CGSize(width:layout.phone ? 80 : 102,height:layout.phone ? 50 : 56),
              active:replay.active,gold:replay.active))
          .contentShape(Rectangle())
          .accessibilityIdentifier("history-replay-" + suffix)
          .accessibilityLabel(replay.actionLabel)
      } else {
        historyText(line).accessibilityIdentifier("history-silent-" + suffix)
        if let request=HistoryVoiceRecovery(line,in:shelf) {
          HistoryVoiceControl(request:request,language:uiLanguage,suffix:suffix,skin:skin,phone:layout.phone) {
            guard activeRow() else { return }
            request.perform(line,in:shelf)
          }
        }
      }
      if let offset {
        Button(uiLanguage.ui("回退")) { guard activeRow() else { return }; shelf.rewind(offset) }.buttonStyle(SlateButtonStyle())
          .frame(width: 63).accessibilityIdentifier("rewind-"+suffix)
      } else if event.copy > 0 {
        Color.clear.frame(width:63,height:1).accessibilityHidden(true)
      } else {
        Text(uiLanguage.ui("当前")).font(Antique.type(16)).foregroundColor(Antique.gilt)
          .frame(width:63).accessibilityIdentifier("current-transcript")
      }
    }
    .padding(.vertical, 6).padding(.horizontal, 10)
    .overlay(alignment: .bottom) { Color.white.opacity(0.27).frame(height: 0.65) }
  }
}

@MainActor
private struct OriginalLibrary: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  private var directory = ChapterDirectory()
  @Environment(\.locale) private var directoryLocale
  @State private var matches = ChapterMatches()

  init(skin: ClassicSkin, layout: StageLayout) {
    self.skin = skin
    self.layout = layout
  }

  @FocusState private var searching: Bool
  @State private var edition=RoomEdition()
  @State private var pending: SceneBook?
  private var supportsRecall: Bool { shelf.index?.recallGroups.isEmpty == false }
  private var inRecall: Bool { supportsRecall && shelf.recallGroup != nil }
  private var recalls: [RecallItem] {
    guard let index=shelf.index else { return [] }
    let query = directory.query
    return (index.story.theme?.recalls ?? []).filter { item in
      if let group=shelf.recallGroup?.clean, group != item.group { return false }
      if query.isEmpty || item.group.localizedCaseInsensitiveContains(query) ||
          String(item.number)==query { return true }
      return item.chapters.contains { chapter in
        guard let number=index.sceneNumbers[chapter] else { return false }
        return index.story.scenes[number].title(in:shelf.prefs.subtitles).localizedCaseInsensitiveContains(query)
      }
    }
  }
  private var groups: [String] {
    guard let index = shelf.index else { return ["全部"] }
    if !index.sections.isEmpty { return ["全部"] + index.sections + ["已读"] }
    return index.additionalPC == nil ? ["全部","已读"] : ["全部","主篇","追加篇","已读"]
  }
  private var scenes: [SceneBook] {
    guard let index = shelf.index else { return [] }
    return matches.scenes(in:index, filter:directory.filter, query:directory.query,
                          scope:.original(group:directory.group, labels:groups, index:index),
                          visited:shelf.visited, locale:directoryLocale)
  }

  // A cell can stay alive after a search, an artwork overlay, a confirmation
  // or a round trip through a chapter. Capture values, not the State bindings.
  private func permitsAction() -> () -> Bool {
    let stamp=MenuSheet.Visit(shelf)
    let visit=directory.visit, frame=edition.revision
    let group=directory.group, filter=directory.filter, query=directory.query
    let recall=shelf.recallGroup, chapter=directory.selected?.id, request=pending?.id
    return {
      stamp.active(shelf,panel:.library) && !edition.opened && edition.revision == frame &&
        directory.visit == visit && group == directory.group && filter == directory.filter &&
        query == directory.query && recall == shelf.recallGroup &&
        chapter == directory.selected?.id && pending?.id == request
    }
  }

  private func back() {
    guard shelf.panel == .library else { return }
    if pending != nil { directory.invalidateCallbacks(); pending = nil }
    else if searching { searching = false }
    else if directory.selected != nil { directory.close() }
    else { shelf.closePanel() }
  }

  var body: some View {
    let valid=permitsAction()
    return ZStack {
      OriginalBackground(skin: skin, key: "library")
      if let chapter = directory.selected {
        let token = directory.visit
        let project = shelf.index?.story.projectID
        let owner = shelf.panel
        ChapterScenes(chapter: chapter, skin: skin, compact: layout.phone, focus: directory.focus,
                      startWithPages: directory.filter == .originals, routeSearch: directory.$routeSearch,
                      back: { if valid() { directory.back(from:token) } },
                      play: { if valid() { directory.play($0, shelf:shelf, from:token, projectID:project, owner:owner) } },
                      artSelection:$edition)
      } else {
        // A UIKit-backed text field can stay focusable under a SwiftUI overlay.
        // Remove the entire previous level while browsing one chapter's scenes.
        VStack(spacing: 4) {
          header
          if inRecall && skin.controls?.recallGroupSizes != nil { recallFilters }
          directoryGrid
        }.padding(.horizontal, layout.width * 0.036).padding(.vertical, 8)
          .accessibilityHidden(pending != nil)
          .allowsHitTesting(pending == nil)
      }
      if let chapter = pending {
        GameConfirm(
          skin: skin, title: uiLanguage.ui("进入「\(chapter.title(in:.zh))」？", "「\(chapter.title(in:.ja))」を開始しますか？"),
          detail: uiLanguage.ui("将以新进度进入该章节。要接续已有分支，请读取存档。"), accept: uiLanguage.ui("进入")
        ) {
          guard valid(), pending?.id == chapter.id, chapter.canStart(in:shelf.index) else { return }
          directory.invalidateCallbacks()
          pending=nil
          shelf.beginChapter(chapter)
        } cancel: {
          guard valid() else { return }
          directory.invalidateCallbacks()
          pending = nil
        }
      }
    }
    .accessibilityAction(.escape) { if valid() { back() } }
    .roomArtwork(skin,$edition)
    .onChange(of:directory.visit) { _ in edition.invalidate() }
    .onChange(of:directory.query) { _ in directory.invalidateCallbacks() }
    .onChange(of:directory.group) { _ in directory.invalidateCallbacks() }
    .onChange(of:directory.filter) { _ in directory.invalidateCallbacks() }
    .onChange(of:shelf.recallGroup) { _ in directory.invalidateCallbacks() }
    .onDisappear { directory.invalidateCallbacks() }
    .onDisappear { matches.clear() }
    .modifier(LocalMenuKeys(panel:.library,enabled:!edition.opened && pending == nil) { button in
      if button == .back && valid() { back() }
    })
  }

  private var header: some View {
    let valid=permitsAction()
    let all = shelf.index?.story.scenes ?? []
    let branches = all.contains(where: \.hasBranchRoutes)
    let pages = all.contains(where: \.hasOriginalPages)
    let compact = layout.width < 760
    return HStack(spacing: 4) {
      // The search field and Back keep their footprint while the filter
      // strip can scroll independently on narrow or split-screen windows.
      ScrollView(.horizontal,showsIndicators:false) {
        HStack(spacing:4) {
          filters(branches:branches,pages:pages,compact:compact)
        }.fixedSize(horizontal:true,vertical:false)
      }.frame(height:44)
      searchBox(branches:branches,compact:compact)
        .frame(width:max(144,min(315,layout.width * 0.27)))
      RoomArtButton(skin:skin,key:"library",selection:$edition,compact:compact) { searching=false }
      Button(shelf.prefs.subtitles.ui("返回","戻る")) { if valid() { back() } }
        .buttonStyle(FileButtonStyle(skin: skin)).frame(width: compact ? 61 : 84)
        .accessibilityIdentifier("panel-done")
    }
  }

  @ViewBuilder private func filters(branches:Bool,pages:Bool,compact:Bool) -> some View {
    let permits = permitsAction()
    if supportsRecall {
      Button(inRecall ? uiLanguage.ui("章节目录") : uiLanguage.ui("原版回想")) {
        searching = false
        shelf.recallGroup = inRecall ? nil : ""
        directory.group = 0
        directory.filter = .all
        directory.search = ""
      }
      .buttonStyle(FileButtonStyle(skin: skin)).frame(width: compact ? 83 : 103)
      .accessibilityIdentifier("recall-toggle")
    }
    if inRecall {
      Menu {
        Button(uiLanguage.ui("全部角色")) { shelf.recallGroup = "" }
        ForEach(shelf.index?.recallGroups ?? [], id: \.self) { name in
          Button(uiLanguage.ui(name)) { shelf.recallGroup = name }
        }
      } label: {
        Label((shelf.recallGroup?.clean).map { uiLanguage.ui($0) } ?? uiLanguage.ui("全部角色"), systemImage: "person.2.fill")
          .font(Antique.type(16)).lineLimit(uiLanguage == .both ? 2 : 1).minimumScaleFactor(0.77)
          .foregroundColor(Antique.ivory)
          .frame(minWidth: 108, minHeight: 44).padding(.horizontal, 6)
          .background(StoneBackdrop(skin: skin)).modifier(Beveled(metallic: true))
      }.accessibilityIdentifier("recall-groups")
      .readerFocusValues(Binding(get: { shelf.recallGroup ?? "" }, set: { if permits(), pending == nil { shelf.recallGroup = $0 } }),
                         values: [""] + (shelf.index?.recallGroups ?? []))
    } else {
      if groups.count <= (compact ? 3 : 5) && !branches && !pages {
        ForEach(groups.indices, id: \.self) { i in groupButton(i) }
      } else {
        Menu {
          ForEach(groups.indices, id: \.self) { i in
            Button(uiLanguage.ui(groups[i])) { directory.group = i }
          }
        } label: {
          HStack(spacing: 4) {
            Text(groups.indices.contains(directory.group) ? uiLanguage.ui(groups[directory.group]) : uiLanguage.ui("全部"))
              .font(Antique.type(16)).lineLimit(uiLanguage == .both ? 2 : 1).minimumScaleFactor(0.7)
            Image(systemName: "chevron.down").font(.caption)
          }
          .foregroundColor(Antique.ivory).frame(width: compact ? 84 : 112, height: 44)
          .background(StoneBackdrop(skin: skin)).modifier(Beveled(metallic: true))
        }.accessibilityIdentifier("chapter-groups")
        .readerFocusValues(Binding(get: { directory.group }, set: { index in
          if permits(), pending == nil, groups.indices.contains(index) { directory.group = index }
        }), values: Array(groups.indices))
      }
      if branches { scopeButton(.branches).frame(width: compact ? 53 : 74) }
      if pages { scopeButton(.originals).frame(width: compact ? 63 : 86) }
    }
  }

  private func searchBox(branches:Bool,compact:Bool) -> some View {
    let valid=permitsAction()
    let draft=directory.search
    return HStack(spacing: 0) {
      let queryLabel = !inRecall && branches ? uiLanguage.ui("搜索章节或选项") : uiLanguage.ui("搜索章节")
      TextField(queryLabel, text: directory.$search,
                prompt:Text(queryLabel).foregroundColor(Antique.ivory.opacity(0.78)))
        .foregroundColor(.white).font(Antique.type(compact ? 15 : 17))
        .textFieldStyle(.plain)
        .textInputAutocapitalization(.never).disableAutocorrection(true)
        .focused($searching).submitLabel(.search).onSubmit { searching = false }
        .padding(.leading, 8).frame(minWidth: 83, maxWidth:.infinity, minHeight: 44)
        .background {
          Color.clear.contentShape(Rectangle()).accessibilityHidden(true)
            .onTapGesture { if valid() && pending == nil { searching=true } }
        }
        .readerFocusAction { if valid() && pending == nil { searching = true } }
        .accessibilityIdentifier("chapter-search")
      if searching || !draft.isEmpty {
        // Reserve the clear cell for the whole editing session. The field and
        // its insertion point stay in place on first input and last deletion.
        Button {
          guard valid(), pending == nil, directory.search == draft, !draft.isEmpty else { return }
          directory.search = ""; searching = false
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundColor(Antique.ivory)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .readerInteractiveStyle(.plain).disabled(draft.isEmpty).opacity(draft.isEmpty ? 0 : 1)
        .accessibilityHidden(draft.isEmpty)
        .accessibilityLabel(uiLanguage.ui("清除搜索")).accessibilityIdentifier("chapter-search-clear")
      }
    }.background(StoneBackdrop(skin: skin)).modifier(Beveled(inset: true))
  }

  private var recallFilters: some View {
    let names = shelf.index?.recallGroups ?? []
    let settings = shelf.index?.story
    let options = settings?.catalogueSwitches.filter { option in
      settings?.recallSwitches.contains { $0.flag == option.flag } == true
    } ?? []
    return HStack(spacing:5) {
      ScrollView(.horizontal,showsIndicators:false) {
        HStack(spacing:4) {
          ArtFilter(skin:skin,slot:nil,label:uiLanguage.ui("全部"),selected:shelf.recallGroup=="") { shelf.recallGroup="" }
          ForEach(names.indices, id: \.self) { i in
            let name = names[i]
            let key = skin.controls?.cells["recallGroup_\(i)"] != nil ? "recallGroup_\(i)" : "galleryGroup_\(i)"
            let slot = skin.controls?.key(key,with:shelf.controlFlags)
            ArtFilter(skin:skin,slot:slot,label:uiLanguage.ui(name),selected:shelf.recallGroup==name) {
              shelf.recallGroup=name
            }.accessibilityIdentifier("recall-group-\(i)")
          }
        }
      }
      if !options.isEmpty { GallerySwitches(skin:skin,options:options,slotFlags:shelf.controlFlags) }
    }.frame(minHeight:44,maxHeight:48)
  }

  private func scopeButton(_ scope: ChapterFilter) -> some View {
    let active = directory.filter == scope
    return Button(uiLanguage.ui(scope.title)) {
      searching = false
      directory.toggle(scope)
    }
    .buttonStyle(FileButtonStyle(skin: skin, selected: active))
    .accessibilityIdentifier("chapter-" + scope.rawValue)
    .accessibilityAddTraits(active ? .isSelected : [])
    .accessibilityValue(active ? uiLanguage.ui("已选") : uiLanguage.ui("未选"))
  }

  private var directoryGrid: some View {
    let items = inRecall ? [] : scenes
    let original = inRecall ? recalls : []
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: layout.phone ? 235 : 292), spacing: 6)], spacing: 5) {
          if inRecall {
            ForEach(original) { item in recallRow(item).id(item.id) }
          } else {
            ForEach(items) { chapter in row(chapter).id(chapter.id) }
          }
        }
        if items.isEmpty && original.isEmpty {
          Text(uiLanguage.ui("没有匹配的章节")).foregroundColor(Antique.ivory)
            .padding(14).background(StoneBackdrop(skin: skin))
            .accessibilityIdentifier("chapter-search-empty")
        }
      }
      .scrollDismissesKeyboard(.immediately)
      .accessibilityIdentifier("chapter-list")
      .onAppear {
        if inRecall, let key = shelf.recallFocus { proxy.scrollTo(key, anchor: .center) }
        else if let restored = directory.restore(shelf: shelf) {
          if directory.selected == nil { proxy.scrollTo(restored, anchor: .center) }
        } else if let key = shelf.scene?.id { proxy.scrollTo(key, anchor: .center) }
      }
    }
  }

  private func recallRow(_ item: RecallItem) -> some View {
    let valid=permitsAction()
    let available=shelf.isRecallUnlocked(item)
    let focused=available && shelf.recallFocus==item.id
    let titles=item.chapters.compactMap { key -> String? in
      guard let index=shelf.index, let n=index.sceneNumbers[key] else { return nil }
      return index.story.scenes[n].title(in:shelf.prefs.subtitles)
    }
    return Button {
      guard valid(), pending == nil, directory.selected == nil, inRecall, available,
            let current=recalls.first(where:{ $0.id == item.id }),
            current.chapters == item.chapters, current.flags == item.flags,
            current.group == item.group, current.number == item.number,
            shelf.isRecallUnlocked(current) else { return }
      searching=false
      shelf.beginRecall(item)
    } label: {
      HStack(spacing:9) {
        if let key=skin.recallButton[item.id], skin.controls?.cells[key] != nil {
          ControlStamp(skin:skin,slot:key,selected:focused)
            .frame(width:layout.phone ? 85:114,height:52)
        }
        VStack(alignment:.leading,spacing:3) {
          Text(uiLanguage.paired { $0.ui(item.group) + "  " + String(format:"%02d",item.number) })
            .font(Antique.type(14)).foregroundColor(Antique.gilt)
          Text(available ? titles.joined(separator:"  ›  ") : uiLanguage.ui("未解锁"))
            .font(Antique.type(layout.phone ? 16 : 18)).foregroundColor(focused ? Antique.gilt : .white)
            .lineLimit(2).minimumScaleFactor(0.8)
        }
        Spacer(minLength:2)
        Image(systemName:available ? "play.fill" : "lock.fill").foregroundColor(Antique.ivory).font(.system(size:15))
      }
      .padding(.horizontal,12).padding(.vertical,7).frame(minHeight:62)
      .background(StoneBackdrop(skin:skin,opacity:0.96))
      .modifier(Beveled(metallic:focused)).contentShape(Rectangle())
    }.buttonStyle(OriginalPress()).disabled(!available)
      .opacity(available ? 1 : 0.72)
      .accessibilityIdentifier("recall-item-"+item.id)
      .accessibilityAddTraits(focused ? .isSelected : [])
  }

  private func groupButton(_ i: Int) -> some View {
    Button(uiLanguage.ui(groups[i])) { directory.group = i }
      .buttonStyle(FileButtonStyle(skin:skin,selected:directory.group == i))
      .accessibilityIdentifier("chapter-group-\(i)")
      .accessibilityAddTraits(directory.group == i ? .isSelected : [])
  }

  private func showScenes(_ chapter: SceneBook) {
    searching = false
    directory.open(chapter)
  }

  private func row(_ chapter: SceneBook) -> some View {
    let valid=permitsAction()
    let canRead = chapter.canStart(in: shelf.index)
    let current = shelf.scene?.id == chapter.id
    let visited = chapter.lines.reduce(0) { $0 + (shelf.visited.contains($1.id) ? 1 : 0) }
    let query = directory.query
    let match = query.isEmpty ? nil : chapter.routes?.first { $0.matchesDirectory(query) }
    let name = chapter.title(in: shelf.prefs.subtitles)
    return HStack(spacing: 3) {
      Button {
        guard valid(), !inRecall, directory.selected == nil, pending == nil,
              canRead == chapter.canStart(in:shelf.index) else { return }
        searching = false
        if !canRead { showScenes(chapter) }
        else if shelf.slots[0] == nil || !shelf.prefs.confirm(.general) { shelf.beginChapter(chapter) }
        else { directory.invalidateCallbacks(); pending = chapter }
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text(name).font(Antique.type(layout.phone ? 16 : 18))
            .foregroundColor(current ? Antique.gilt : .white).lineLimit(2).minimumScaleFactor(0.74)
          if let match {
            Label(match.title(in:shelf.prefs.subtitles), systemImage: "arrow.triangle.branch")
              .font(.caption).lineLimit(shelf.prefs.subtitles == .both && match.titleJa?.clean != nil ? 2:1)
              .foregroundColor(Antique.gilt)
          } else if canRead {
            Text(uiLanguage.ui("已读 \(visited) / \(chapter.lines.count)", "既読 \(visited) / \(chapter.lines.count)"))
              .font(.caption.monospacedDigit()).foregroundColor(Antique.gilt)
          }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 59, alignment: .leading)
        .contentShape(Rectangle())
      }
      .readerInteractiveStyle(.plain).accessibilityIdentifier("chapter-start-" + chapter.id)
      .accessibilityAddTraits(current ? .isSelected : [])
      if chapter.hasSceneDirectory {
        Button {
          guard valid(), !inRecall, directory.selected == nil, pending == nil else { return }
          showScenes(chapter)
        } label: {
          VStack(spacing: 2) {
            Text(uiLanguage.ui("场景")).font(Antique.type(16))
            if chapter.hasOriginalPages {
              Text(uiLanguage.ui("含保留页")).font(.caption2)
            } else if let count = chapter.routes?.count, count > 0 {
              Text(uiLanguage.ui("\(count) 条", "\(count) 件")).font(.caption.monospacedDigit())
            }
          }
          .foregroundColor(Antique.ivory)
          .frame(width: layout.phone ? 66 : 78, height: 51)
          .background(BrassBackdrop(skin: skin)).modifier(Beveled(metallic: true))
          .contentShape(Rectangle())
        }
        .readerInteractiveStyle(.plain).padding(.trailing, 4)
        .accessibilityIdentifier("chapter-scenes-" + chapter.id)
        .accessibilityLabel(name + uiLanguage.ui("，场景") + (chapter.hasOriginalPages ? uiLanguage.ui("，含原作保留页") : ""))
      }
    }
    .background(StoneBackdrop(skin: skin, opacity: 0.96))
    .modifier(Beveled(metallic: current))
  }
}

/// Keep a 44-point action pair in its original left/right order. In very
/// shallow windows the whole card scrolls; otherwise only long text scrolls.
private struct ConfirmSpace {
  let size:CGSize
  init(_ size:CGSize) { self.size=size }
  var width:CGFloat { max(100,min(460,size.width)) }
  var side:CGFloat { min(26,max(0,(width-100)/2)) }
  var footer:CGFloat { min(62,max(44,size.height-84)) }
  var together:Bool { size.height<88 || size.width<100 }
}
