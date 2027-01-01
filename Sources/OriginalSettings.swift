import SwiftUI

// The settings canvas can pan in two axes. Display the chooser on the
// visible window above the scroll view, without changing its scroll offset.
private struct FontChooserArea: EnvironmentKey {
  static var defaultValue: StageLayout? { nil }
}
private extension EnvironmentValues {
  var fontChooserArea: StageLayout? {
    get { self[FontChooserArea.self] }
    set { self[FontChooserArea.self] = newValue }
  }
}
private struct FontChooserOverlay: PreferenceKey {
  static var defaultValue: InstalledFontPanel? { nil }
  static func reduce(value: inout InstalledFontPanel?, nextValue: () -> InstalledFontPanel?) {
    if let panel = nextValue() { value = panel }
  }
}
extension View {
  func fontChooserViewport(_ size: CGSize) -> some View {
    environment(\.fontChooserArea, FontPanelFit.visibleLayout(size))
      .overlayPreferenceValue(FontChooserOverlay.self) { panel in
        if let panel { panel }
      }
  }
}

@MainActor
struct OriginalSettings: View {
  @State private var missingTuning: [VoiceLanguage:TuningRecording] = [:]
  @State private var japaneseSample: String?
  @State private var sampleVisit=0
  @State private var tuningFeedback: String?
  @State private var previewChannelID: Int?
  @State private var previewActor: String?
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let speakersOnly: Bool
  @State private var section = 0
  @State private var chosen = ""
  private enum ResetRequest: Equatable {
    case settings(SettingsRestore), choices
    func prompt(_ language:SubtitleLanguage) -> (title:String,detail:String,action:String) {
      switch self {
      case .settings(let value):
        return (language.ui(value.title),language.ui(value.detail),language.ui(value.action))
      case .choices:
        return (language.ui("将所有分支恢复为每次询问？","すべての分岐を「毎回選択」に戻しますか？"),
                language.ui("仅清除本作的分支预设。其他设置、存档和阅读进度会保留。",
                            "この作品の分岐の設定だけを解除します。他の設定、セーブデータ、既読情報は残ります。"),
                language.ui("重置"))
      }
    }
    @MainActor func apply(to shelf:Shelf) {
      switch self {
      case .settings(let value): value.apply(to:shelf)
      case .choices:
        for key in shelf.index?.presetNames ?? [] { shelf.setChoice(key,-1) }
      }
    }
  }
  @State private var restore: ResetRequest?
  @State private var restoreVisit=UUID()
  @State private var showingHints = false
  @State private var compareHints = false
  @Environment(\.fontChooserArea) private var fontChooserArea
  @State private var inputEditor:UUID?
  @State private var fontListOpen = false
  @State private var fontVersion = 0
  @State private var hovered: String?
  @State private var artwork: SettingsArtwork?
  @State private var edition=RoomEdition()
  @State private var artworkVisit=UUID()
  @State private var browsedFrame: Int?
  private let tabs = ["声音", "字幕", "触控", "调音", "画面", "选项", "确认"]
  private var names: [String] { shelf.index?.speakers ?? [] }
  private var optionsCovered:Bool {
    inputEditor != nil || restore != nil || showingHints || fontListOpen || artwork != nil || edition.opened
  }
  private var speaker: String {
    if names.contains(chosen) { return chosen }
    if let now = shelf.currentSpeaker, names.contains(now) { return now }
    return names.first ?? ""
  }

  // A direct visit starts on the requested tab. Reappearing within that
  // visit must preserve the tab the reader has since selected.
  init(skin: ClassicSkin, layout: StageLayout, speakersOnly: Bool) {
    self.skin = skin
    self.layout = layout
    self.speakersOnly = speakersOnly
    _section = State(initialValue: speakersOnly ? 3 : 0)
  }

  var body: some View {
    let editor=shelf.editorVisit
    let owner=fontVersion, hadFonts=fontListOpen
    let frameOwner=artworkVisit, hadArtwork=artwork != nil
    let currentFontVisit=SettingSlider.editPermission(shelf) {
      owner==fontVersion && hadFonts==fontListOpen
    }
    ZStack {
      if let paper = skin.tiledPaper {
        Image(uiImage: paper).resizable(resizingMode: .tile)
      } else {
        Antique.ivory
      }
      VStack(spacing: 3) {
        if artwork != nil {
          Color.clear.frame(height:46).allowsHitTesting(false).accessibilityHidden(true)
        } else { toolbar }
        Color.clear.frame(height:6).allowsHitTesting(false).accessibilityHidden(true)
          .volumeRegion(picture:.zero,reserved:[],active:section != 0 && inputEditor == nil && !showingHints &&
                        restore == nil && !fontListOpen && artwork == nil && !edition.opened,surface:.settingsTabs)
        if artwork != nil {
          if skin.third {
            Color.clear.frame(height:44).allowsHitTesting(false).accessibilityHidden(true)
          }
        } else if skin.third { tabStrip }
        ZStack {
          Group {
            switch section {
            case 0: audio
            case 1: subtitles
            case 2: touch
            case 3: character
            case 4: visual
            case 5: branches
            default: confirmations
            }
          }
          .padding(layout.phone ? 7 : 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
          // Sample unlettered parchment. The active tab owns the geometry
          // so the texture can never force either toolbar off screen.
          if let interior=skin.crop(skin.pictureText["settings1"]?.background ?? "settings1",620,55,650,205) {
            GeometryReader { box in
              Image(uiImage:interior).resizable().scaledToFill()
                .frame(width:box.size.width,height:box.size.height).clipped()
                .allowsHitTesting(false)
            }
          }
        }
        .modifier(Beveled(metallic: true, inset: true))
      }
      .padding(.horizontal, 7).padding(.bottom, 7)
      .frame(width: layout.width, height: layout.height)
      // Preserve both ScrollViews, their loaded preview and the retry ticket.
      // Hide the descendants at their own container, before adding any viewer.
      .disabled(optionsCovered)
      .allowsHitTesting(!optionsCovered)
      .accessibilityElement(children:optionsCovered ? .ignore:.contain)
      .accessibilityHidden(optionsCovered)
      .opacity(artwork == nil && !edition.opened ? 1:0)
      if fontListOpen {
        let layout = fontChooserArea ?? self.layout
        let active = {
          currentFontVisit() && fontListOpen && !edition.opened &&
            restore == nil && !showingHints && artwork == nil
        }
        let popup = InstalledFontPanel(skin:skin,layout:layout,active:active) {
          guard active() else { return }
          fontListOpen=false; fontVersion += 1
        }
        if fontChooserArea != nil {
          Color.clear.allowsHitTesting(false).preference(key:FontChooserOverlay.self,value:popup)
        } else { popup }
      } else if showingHints {
        hintPage
      } else if let hovered, let entry = skin.hintsByKey[hovered], restore == nil {
        VStack {
          Spacer()
          Text(uiLanguage.ui(entry.body)).font(Antique.type(15)).foregroundColor(Antique.ivory)
            .fixedSize(horizontal:false,vertical:true).padding(10)
            .frame(maxWidth:min(layout.width-28,720))
            .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
        }.padding(.bottom,12).allowsHitTesting(false).accessibilityHidden(true)
      }
      if let pending = restore {
        let token=restoreVisit
        let current=SettingSlider.editPermission(shelf,visible:{ restoreVisit==token && restore==pending })
        let message=pending.prompt(uiLanguage)
        GameConfirm(skin:skin,title:message.title,detail:message.detail,accept:message.action) {
          guard current() else { return }
          pending.apply(to: shelf)
          restore = nil
        } cancel: { if current() { restore = nil } }
        .whileCurrent(current)
        .id(token)
        .accessibilityAction(.escape) { if current() { restore = nil } }
      }
    }
    .allowsHitTesting(artwork == nil && inputEditor == nil)
    .accessibilityHidden(artwork != nil || inputEditor != nil)
    .disabled(artwork != nil || inputEditor != nil)
    .overlay {
      if let session=inputEditor {
        ReaderInputEditor(language:uiLanguage) {
          guard session==inputEditor else { return }
          edition.invalidate()
          inputEditor=nil
        }.id(session)
      } else if let artwork {
        let visit=artworkVisit
        // Each presentation owns one modal container and its own Escape behavior.
        sampleViewer(artwork,visit:visit)
      }
    }
    .modifier(LocalMenuKeys(panel:speakersOnly ? .speakers : .settings,
                            enabled:inputEditor == nil && !edition.opened && restore == nil,pages:artwork?.number != nil) { key in
      guard inputEditor == nil, !edition.opened, currentFontVisit(),
            frameOwner==artworkVisit, hadArtwork==(artwork != nil) else { return }
      if let artwork {
        if key == .back { self.artwork=nil }
        else if key == .left || key == .right { turnSample(artwork,key == .left ? -1 : 1) }
        return
      }
      guard key == .back else { return }
      if fontListOpen { fontListOpen = false; fontVersion += 1 }
      else if showingHints { showingHints = false }
      else if restore == nil { shelf.closePanel() }
    })
    .roomArtwork(skin,$edition)
    .onChange(of:restore != nil || showingHints || fontListOpen || artwork != nil) { _ in edition.invalidate() }
    .onDisappear { if editor==shelf.editorVisit { shelf.cancelVoiceTrial() } }
    .onChange(of: showingHints) { open in if !open { compareHints = false } }
    .onChange(of: section) { _ in japaneseSample=nil; edition.invalidate(); hovered=nil; shelf.stopAudition() }
    .onChange(of:shelf.prefs.insertWait) { _ in if artwork == nil { browsedFrame=nil } }
    .onChange(of: chosen) { _ in japaneseSample=nil; tuningFeedback=nil; edition.invalidate(); shelf.stopAudition() }
  }

  /// Render the source tooltip only on request. All slots are scoped to
  /// this title, so newly added mobile preferences have no synthetic art.
  @ViewBuilder private func comparison(_ hint: SettingsHint.Display) -> some View {
    if compareHints, hint.key == "pinCommandBar", !skin.third {
      // In these three source tables this label is the idle background.
      // Only the original control has a distinct visual for the setting.
      if let control = skin.image(hint.sourceControl) {
        Image(uiImage:control).resizable().scaledToFit()
          .frame(width:min(layout.width * 0.80,control.size.width))
          .allowsHitTesting(false).accessibilityHidden(true)
      }
    } else if compareHints, let label = skin.image(hint.sourceLabel) {
      let preview = skin.image(hint.sourceControl)
      let plate = hint.sourcePlate.flatMap { skin.image($0) }
      let width = min(760,layout.width*0.90) - 42
      let captionWidth = min(width, label.size.width)
      let controlWidth = max(preview?.size.width ?? 0, plate?.size.width ?? 0)
      let compact = controlWidth + captionWidth + 12 > width
      let flow = compact ? AnyLayout(VStackLayout(alignment:.leading,spacing:4))
                         : AnyLayout(HStackLayout(alignment:.center,spacing:12))
      flow {
        if preview != nil || plate != nil {
          VStack(alignment:.leading,spacing:4) {
            if let plate {
              Image(uiImage:plate).resizable().scaledToFit()
                .frame(width:min(width,plate.size.width))
            }
            if let preview {
              Image(uiImage:preview).resizable().scaledToFit()
                .frame(width:min(width,preview.size.width))
            }
          }
        }
        Image(uiImage:label).resizable().scaledToFit().frame(width:captionWidth)
      }
      .fixedSize(horizontal:false,vertical:true)
      .padding(6)
      .background(Color.black.opacity(0.32))
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }

  private var hintPage: some View {
    let hints = skin.settingsHelp.filter { $0.section == section || $0.section == -1 }
    let flags = shelf.controlFlags
    return ZStack {
      Color.black.opacity(0.68).contentShape(Rectangle()).onTapGesture { showingHints=false }
        .accessibilityHidden(true)
      VStack(spacing:0) {
        let narrow = layout.width * 0.90 < (uiLanguage == .both ? 580 : 500)
        let heading = GoldScript(text:uiLanguage.ui(tabs[section]+"说明"),
                                 size:narrow ? 17:20, spacing:narrow ? 1:2)
        let actions = HStack(spacing:6) {
          if hints.contains(where:{ skin.contains($0.sourceLabel) }) {
            Button(compareHints ? uiLanguage.ui("收起原图") : uiLanguage.ui("原版对照")) { compareHints.toggle() }
              .buttonStyle(FileButtonStyle(skin:skin,selected:compareHints)).frame(minWidth:100,maxWidth:130,minHeight:44)
              .accessibilityIdentifier("settings-help-original")
              .accessibilityAddTraits(compareHints ? .isSelected : [])
              .accessibilityValue(compareHints ? uiLanguage.ui("已展开"):uiLanguage.ui("已收起"))
          }
          Button(uiLanguage.ui("返回设置")) { showingHints=false }
            .buttonStyle(FileButtonStyle(skin:skin)).frame(minWidth:100,maxWidth:130,minHeight:44)
            .accessibilityIdentifier("settings-help-close")
        }
        Group {
          if narrow {
            VStack(spacing:2) { heading; actions }.padding(.vertical,3)
          } else {
            HStack(spacing:8) { heading; Spacer(minLength:2); actions }
          }
        }.padding(.horizontal,10).background(BrassBackdrop(skin:skin))
        ScrollView {
          LazyVStack(alignment:.leading,spacing:12) {
            ForEach(hints) { item in
              let hint = item.display(for:shelf.index?.referenceClips[item.title], flags:flags)
              VStack(alignment:.leading,spacing:4) {
                Text(uiLanguage.ui(hint.title)).font(Antique.type(layout.phone ? 17:19)).foregroundColor(Antique.gilt)
                Text(uiLanguage.ui(hint.body)).font(Antique.type(layout.phone ? 16:18)).lineSpacing(3)
                  .foregroundColor(.white).fixedSize(horizontal:false,vertical:true)
                comparison(hint)
              }
              .frame(maxWidth:.infinity,alignment:.leading)
              .accessibilityElement(children:.combine)
              .accessibilityIdentifier("help-row-"+hint.key)
              Divider().overlay(Antique.gilt.opacity(0.24))
            }
          }.padding(14)
        }
      }
      .frame(width:min(760,layout.width*0.90),height:layout.height*0.92)
      .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
    }
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { showingHints=false }
  }

  private func hint(_ key: String, _ entered: Bool) {
    if entered {
      hovered = skin.hintsByKey[key] == nil ? nil : key
    } else if hovered == key { hovered = nil }
  }

  private var tabStrip: some View {
    let allowed=editingSession(), sample=artworkVisit
    return HStack(spacing: 3) {
      ForEach(tabs.indices, id: \.self) { i in
        if !skin.third || ThirdInterface.settingPage(i) == ThirdInterface.settingPage(section) {
          Button(i == 6 && skin.third ? uiLanguage.ui("确认与存档") : uiLanguage.ui(tabs[i])) {
            if sample==artworkVisit && allowed() { section = i }
          }
            .buttonStyle(FileButtonStyle(skin: skin, selected: section == i))
            .accessibilityAddTraits(section == i ? .isSelected : [])
            .accessibilityIdentifier("settings-tab-\(i)").id(i)
        }
      }
    }
  }

  private var thirdPages: some View {
    let allowed=editingSession(), sample=artworkVisit
    return HStack(spacing:3) {
      ForEach(0..<3,id:\.self) { page in
        let key="settings_9901_"+String(page)
        let current=ThirdInterface.settingPage(section) == page
        Button(uiLanguage.ui(skin.name(key,["声音","系统","其他"][page]))) {
          guard sample==artworkVisit && allowed() else { return }
          if !current { section = [0,1,5][page] }
        }
        .buttonStyle(ThirdButtonStyle(skin:skin,key:key,active:current))
        .accessibilityAddTraits(current ? .isSelected:[])
        .accessibilityIdentifier("third-settings-page-\(page)")
      }
    }
  }

  private var toolbar: some View {
    let allowed=editingSession(), sample=artworkVisit
    return HStack(spacing: 3) {
      if skin.third { thirdPages }
      else if tabStripScrolls {
        ScrollViewReader { proxy in
          ScrollView(.horizontal,showsIndicators:false) {
            tabStrip.frame(minWidth:tabStripMinimum)
          }
          .onAppear { if section != 0 { proxy.scrollTo(section,anchor:.center) } }
        }.frame(height:44)
      } else { tabStrip }
      RoomArtButton(skin:skin,key:"settings"+String(ThirdInterface.settingPage(section)+1),
                    selection:$edition,compact:true) {
        hovered=nil
        shelf.stopAudition()
      }
      if !skin.settingsHelp.isEmpty {
        Button(uiLanguage.ui("说明")) {
          guard sample==artworkVisit && allowed() else { return }
          hovered=nil; shelf.stopAudition(); showingHints=true
        }
          .buttonStyle(FileButtonStyle(skin:skin))
          .accessibilityIdentifier("settings-help")
          .accessibilityLabel(uiLanguage.ui(tabs[section]+"设置说明"))
          .frame(width:actionWidth)
      }
      Button(uiLanguage.ui("还原")) {
        guard sample==artworkVisit && allowed() && shelf.canRevertSettings else { return }
        restoreVisit=UUID()
        restore = .settings(.entry)
      }
        .buttonStyle(SourceButtonStyle(skin:skin,key:"cfgRetry",columns:3))
        .disabled(!shelf.canRevertSettings)
        .accessibilityHint(uiLanguage.ui("恢复打开设置时的所有数值"))
        .accessibilityIdentifier("settings-revert")
        .onHover { hint("settings-revert",$0) }
        .frame(width: actionWidth)
      Button(uiLanguage.ui("重置")) {
        guard sample==artworkVisit && allowed() else { return }
        restoreVisit=UUID()
        restore = .settings(.defaults)
      }
        .buttonStyle(SourceButtonStyle(skin:skin,key:"cfgInit",columns:3))
        .accessibilityHint(uiLanguage.ui("恢复本作的默认设定"))
        .accessibilityIdentifier("settings-reset")
        .onHover { hint("settings-reset",$0) }
        .frame(width: actionWidth)
      Button(uiLanguage.ui("返回")) {
        if sample==artworkVisit && allowed() { shelf.closePanel() }
      }
        .buttonStyle(SourceButtonStyle(skin:skin,key:skin.third ? "settings_9902_0":"cfgExit",columns:3))
        .accessibilityIdentifier("panel-done")
        .frame(width: actionWidth)
    }
    .frame(height: 46)
  }

  private var actionWidth: CGFloat {
    let count: CGFloat = skin.settingsHelp.isEmpty ? 11:12
    let minimum: CGFloat = uiLanguage == .zh ? 44 : 52
    return min(105,max(minimum,(layout.width-14-3*(count-1))/count))
  }

  private var tabStripMinimum: CGFloat {
    let preferred: CGFloat = uiLanguage == .zh ? 56 : 62
    return preferred * CGFloat(tabs.count) + CGFloat(3 * (tabs.count - 1))
  }

  private var tabStripScrolls: Bool {
    let actions: CGFloat = skin.settingsHelp.isEmpty ? 3 : 4
    let fixed = 44 + actions * actionWidth + 3 * (actions+1)
    return layout.width - 14 - fixed < tabStripMinimum
  }

  private var masterReference: ListeningClip? {
    guard let theme = shelf.index?.story.theme, let key = theme.voicePreview else { return nil }
    return theme.listening?.first { $0.kind == .startup && $0.key == key }
  }

  private func previewMasterVoice() {
    shelf.previewVoiceLevel()
  }

@ViewBuilder
  private var narrationSettings: some View {
    if let index = shelf.index, index.samples[NarrationCatalog.actor] != nil {
      let selected = shelf.narratorControl(current: editingSession())
      Text(uiLanguage.ui("旁白", "ナレーション"))
        .font(Antique.type(16)).foregroundColor(Antique.gilt)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 4) {
        ForEach(shelf.narrationChoices) { mode in
          let active = selected.wrappedValue == mode
          Button(mode.shortLabel(uiLanguage)) { selected.wrappedValue = mode }
            .buttonStyle(FileButtonStyle(skin: skin, selected: active))
            .accessibilityLabel(uiLanguage.ui(mode.label))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("settings-narrator-" + mode.rawValue)
        }
      }
      let summary = uiLanguage.paired { index.narratorSummary($0, prefs: shelf.prefs) }
      if !summary.isEmpty { note(summary).accessibilityIdentifier("settings-narrator-hint") }
    }
  }

  @ViewBuilder
  private var audio: some View {
    let current=editingSession()
    HStack(alignment: .top, spacing: 9) {
      ScrollView {
        VStack(spacing: 5) {
          HStack(spacing:4) {
            Button(uiLanguage.ui("试听音乐")) { if current() { shelf.previewMusic() } }
              .disabled(shelf.index?.story.theme?.titleBgm == nil || shelf.prefs.musicVolume <= 0)
              .accessibilityIdentifier("settings-preview-music")
            Button(uiLanguage.ui("试听音效")) { if current() { shelf.previewEffect() } }
              .disabled(shelf.index?.story.theme?.sampleEffect == nil || shelf.prefs.effectVolume <= 0)
              .accessibilityIdentifier("settings-preview-effect")
          }.buttonStyle(FileButtonStyle(skin:skin))
          SystemSoundControl()
          control(uiLanguage.ui("音乐音量"), shelf.bind(\.musicVolume), id: "settings-music", endpoints: .volume)
          control(uiLanguage.ui("音效音量"), shelf.bind(\.effectVolume), id: "settings-effects", endpoints: .volume,
                  commit: { if shelf.prefs.effectVolume > 0 { shelf.previewEffect() } })
          control(uiLanguage.ui("配音音量"), shelf.bind(\.volume), id: "settings-voice", endpoints: .volume,
                  reference: masterReference, commit: previewMasterVoice)
          control(uiLanguage.ui("播放倍速"), shelf.bind(\.speed), 0.5...2, 0.05, "×", id: "settings-播放倍速")
          Text(uiLanguage.ui("默认配音"))
            .font(Antique.type(16)).foregroundColor(Antique.gilt)
            .frame(maxWidth: .infinity, alignment: .leading)
          HStack(spacing: 4) {
            ForEach(VoiceLanguage.allCases) { language in
              Button(uiLanguage.ui(language.label)) { if current() { shelf.bind(\.voice).wrappedValue = language } }
                .buttonStyle(FileButtonStyle(skin: skin, selected: shelf.prefs.voice == language))
                .accessibilityAddTraits(shelf.prefs.voice == language ? .isSelected : [])
            }
          }
          toggle(uiLanguage.ui("跟随默认配音语言", "既定の音声言語に従う"), shelf.bind(\.followsDefaultVoice),
                 help: "default-voice")
            .accessibilityHint(uiLanguage.ui("使用系统设置中的游戏语言。双语时使用中文配音。",
                                             "システム設定のゲーム言語に従います。二言語表示では中国語音声を使います。"))
          narrationSettings
          ModelTrialControl(skin:skin) { current() }
          if shelf.index?.story.theme?.mix?.independentChannels != true {
            control(uiLanguage.ui("女声音量"), shelf.bind(\.femaleVolume), id: "settings-女声音量", endpoints: .volume)
            control(uiLanguage.ui("男声音量"), shelf.bind(\.maleVolume), id: "settings-男声音量", endpoints: .volume)
          }
          if shelf.index?.channelSamples.contains(where: { $0.sampleChannel == 0 }) != true {
            control(uiLanguage.ui("其他角色"), shelf.bind(\.otherVolume), id: "settings-其他角色", endpoints: .volume)
          }
          toggle(uiLanguage.ui("翻页停止配音"),shelf.bind(\.stopOnTurn),option:"stopOnTurn")
          toggle(uiLanguage.ui("播放配音时隐字"),shelf.bind(\.hideDuringSpeech),option:"hideDuringSpeech")
          if let index = shelf.index {
            if index.chineseRecordingCount > 0 {
              note(uiLanguage.paired { index.recordingSummary($0) + $0.ui("\n部分配音由 AI 合成。优先播放导入录音。中文未就绪时，有同句日语原声才会回退。调速保留音高。") })
            }
          }
        }
      }.frame(maxWidth:.infinity)
      actorVolumes.frame(maxWidth:.infinity)
    }
  }

  private var actorVolumes: some View {
    let current=editingSession()
    let clips = shelf.index?.channelSamples ?? []
    let others = names.filter { shelf.index?.referenceClips[$0] == nil }
    let stopping = shelf.canStopAudition
    return VStack(spacing: 4) {
      HStack(spacing: 3) {
        Text(clips.isEmpty ? uiLanguage.ui("角色音量") : uiLanguage.ui("原版声道")).font(Antique.type(16)).foregroundColor(Antique.gilt)
          .padding(.leading, 10)
        Spacer(minLength: 0)
        Button(uiLanguage.ui(stopping ? "停止试听" : "试听")) {
          guard current(), stopping == shelf.canStopAudition else { return }
          if stopping { shelf.stopAudition() }
          else if let previewChannelID, let clip = clips.first(where: { $0.sampleChannel == previewChannelID }) {
            shelf.previewChannel(clip)
          } else if let previewActor, others.contains(previewActor) {
            shelf.previewAdjustment(for:previewActor)
          } else if let clip = clips.first { shelf.previewChannel(clip) }
          else if let name = others.first { shelf.previewAdjustment(for:name) }
          else { shelf.previewVoiceLevel() }
        }
        .buttonStyle(FileButtonStyle(skin: skin)).frame(width: 92)
        .accessibilityIdentifier(stopping ? "reference-stop" : "reference-audition")
      }
      .background(StoneBackdrop(skin: skin))
      ScrollView {
        LazyVStack(spacing: 4) {
          ForEach(clips) { clip in
            if let channel = clip.sampleChannel {
              let gain = shelf.bind(\.[voiceChannel: channel])
              control(channel == 0 ? uiLanguage.ui(clip.title) : shelf.voiceLabel(clip.title), gain, id: "reference-gain-\(channel)", endpoints: .volume,
                      reference: clip, commit: {
                        previewChannelID = channel
                        previewActor = nil
                        shelf.previewChannel(clip)
                      })
            }
          }
          if !clips.isEmpty {
            note(uiLanguage.ui("调节声道会影响使用该声道的所有角色。在「角色调音」里可以单独微调。"))
          }
          if !others.isEmpty && !clips.isEmpty {
            Text(uiLanguage.ui("单独角色")).font(Antique.type(16)).foregroundColor(Antique.gilt)
              .padding(.leading, 10).frame(maxWidth:.infinity,minHeight:38,alignment:.leading)
              .background(StoneBackdrop(skin:skin))
          }
          ForEach(others, id: \.self) { name in
            control(shelf.voiceLabel(name), shelf.gainBinding(name), id: "actor-gain-" + name, endpoints: .volume,
                    commit: {
                      previewActor = name
                      previewChannelID = nil
                      shelf.previewAdjustment(for:name)
                    })
          }
          if names.isEmpty && clips.isEmpty { note(uiLanguage.ui("当前没有可调节的角色录音。")) }
        }
      }
    }
  }

  private var subtitles: some View {
    let current=editingSession(), owner=fontVersion
    return HStack(alignment: .top, spacing: 10) {
      ScrollView {
        VStack(spacing: 5) {
          HStack(spacing: 3) {
            ForEach(SubtitleLanguage.allCases) { language in
              Button(uiLanguage.ui(language.label)) { if current() { shelf.bind(\.subtitles).wrappedValue = language } }
                .buttonStyle(
                  FileButtonStyle(skin: skin, selected: shelf.prefs.subtitles == language)
                )
                .frame(minWidth: language == .zh && uiLanguage != .zh ? 96 : 44)
                .disabled(language != .zh && shelf.index?.hasJapanese != true)
                .accessibilityIdentifier("settings-language-"+language.rawValue)
                .accessibilityAddTraits(shelf.prefs.subtitles == language ? .isSelected : [])
            }
          }
          if shelf.index?.hasJapanese == true {
            toggle(uiLanguage.ui("跟随默认游戏语言"), shelf.bind(\.followsDefaultLanguage), help: "default-language")
          }
          HStack(spacing: 4) {
            ForEach([true, false], id: \.self) { margin in
              Button(margin ? uiLanguage.ui("边栏台词") : uiLanguage.ui("画面叠加")) { if current() { shelf.setTextLayout(margin: margin) } }
                .buttonStyle(SourceButtonStyle(skin:skin,key:margin ? "option_layoutOne_on":"option_layoutOne_off",
                                               selected:shelf.prefs.marginText == margin))
                .accessibilityAddTraits(shelf.prefs.marginText == margin ? .isSelected : [])
                .accessibilityIdentifier(margin ? "layout-margin" : "layout-overlay")
                .onHover { hint("marginText",$0) }
            }
          }
          control(uiLanguage.ui("文字大小"), shelf.bind(\.textSize), 16...32, 1, "pt", id: "settings-文字大小")
          control(uiLanguage.ui("底板不透明度"), shelf.bind(\.frameOpacity), 0...1, 1.0/255, id:"plate-opacity")
          control(uiLanguage.ui("外框不透明度"), shelf.bind(\.borderOpacity), 0...1, 1.0/255, id:"border-opacity")
          control(uiLanguage.ui("按钮不透明度"), shelf.bind(\.buttonsOpacity), 0...1, 1.0/255, id:"button-opacity")
          HStack(spacing:3) {
            ForEach(DialogueFont.allCases) { item in
              Button(uiLanguage.ui(item.label)) { if current() { shelf.bind(\.font).wrappedValue=item } }
                .buttonStyle(FileButtonStyle(skin:skin,selected:shelf.prefs.installedFont == nil && shelf.prefs.font == item))
                .accessibilityIdentifier("font-"+item.rawValue)
                .accessibilityAddTraits(shelf.prefs.installedFont == nil && shelf.prefs.font == item ? .isSelected : [])
            }
          }
          LocalFontMenu(skin:skin,open:{
            guard current(), owner==fontVersion else { return }
            hovered=nil; fontListOpen=true
          })
            .id(fontVersion).padding(.horizontal,8).background(StoneBackdrop(skin:skin))
            .onHover { hint("font",$0) }
          toggle(uiLanguage.ui("加粗字体"),shelf.bind(\.bold),option:"bold")
          if skin.third {
            control(uiLanguage.ui("文字速度"),shelf.bind(\.thirdTextSlider),0...100,1,"ms",id: "text-interval",endpoints: .interval)
            speeds("text-interval",shelf.bind(\.thirdTextSlider))
            control(uiLanguage.ui("自动等待"),shelf.bind(\.thirdAutoWait),0...8500,1,"ms",id: "auto-interval",endpoints: .interval)
            speeds("auto-interval",shelf.bind(\.thirdAutoWait))
          } else {
            control(uiLanguage.ui("逐字间隔"),shelf.bind(\.typeDelay),0...100,1,"ms",id: "text-interval",endpoints: .interval)
            control(uiLanguage.ui("自动等待"),shelf.bind(\.autoWait),500...8500,1,"ms",id: "auto-interval",endpoints: .interval)
          }
          control(uiLanguage.ui("播放倍速"), shelf.bind(\.speed), 0.5...2, 0.05, "×", id: "settings-播放倍速")
          if let index = shelf.index {
            note(uiLanguage.ui("日文文本覆盖 \(index.sourceCount) / \(index.positions.count) 句。其余台词显示中文。", "日本語テキストは\(index.sourceCount) / \(index.positions.count)行です。残りの台詞は中国語で表示されます。"))
          }
        }
      }.accessibilityIdentifier("subtitle-controls")
      ScrollView {
        VStack(alignment: .leading, spacing: 9) {
          let sample = shelf.line ?? shelf.index?.story.scenes.first?.lines.first
          let face = shelf.prefs.dialogueTypeface(shelf.prefs.textSize)
          GoldScript(text: sample?.speaker(in: shelf.prefs.subtitles).clean ??
                       shelf.prefs.subtitles.ui("预览","プレビュー"), size: 19)
            .padding(.horizontal,10).frame(minWidth:78,minHeight:34)
            .background(OriginalNameTab(skin:skin,opacity:shelf.prefs.frameOpacity))
            .overlay(Rectangle().strokeBorder(Antique.gilt.opacity(0.84*shelf.prefs.borderOpacity),
                                               lineWidth:1).allowsHitTesting(false))
            .accessibilityIdentifier("settings-preview-speaker")
          Text(sample?.primary(in: shelf.prefs.subtitles) ?? "")
            .font(Font(face)).lineSpacing(4)
            .readingGuide(sample,language:shelf.prefs.subtitles,
                          font:face,tint:.white,spacing:4)
            .accessibilityIdentifier("settings-preview-primary")
          if let extra = sample?.secondary(in: shelf.prefs.subtitles) {
            Text(extra).font(Font(face)).lineSpacing(4)
              .foregroundColor(Antique.ivory)
              .readingGuide(sample,language:shelf.prefs.subtitles,secondary:true,
                            font:face,tint:Antique.ivory,spacing:4)
              .accessibilityIdentifier("settings-preview-secondary")
          }
        }
        .foregroundColor(.white).frame(maxWidth: .infinity, minHeight: 115, alignment: .topLeading)
        .padding(12).background(StoneBackdrop(skin: skin, opacity: shelf.prefs.frameOpacity))
        .overlay(Rectangle().strokeBorder(Antique.gilt.opacity(0.85 * shelf.prefs.borderOpacity),
                                          lineWidth: 1.5).allowsHitTesting(false))
        note(shelf.prefs.marginText
          ? uiLanguage.ui("优先使用画面外的留白。长台词上下滑动，轻点查看全文，点人名可重播。")
          : uiLanguage.ui("对白横排叠在画面下方。点「隐字」收起，点「显字」恢复。"))
      }
    }
  }

  private var touch: some View {
    let current=editingSession()
    return ScrollView {
      Button {
        guard current(), section==2, !optionsCovered else { return }
        edition.invalidate()
        hovered=nil
        inputEditor=UUID()
      } label: {
        Label(uiLanguage.ui("操作方式","操作設定"),systemImage:"gamecontroller")
          .frame(maxWidth:.infinity,minHeight:44)
      }
      .buttonStyle(FileButtonStyle(skin:skin))
      .accessibilityIdentifier("settings-input-mapping")
      .padding(.bottom,4)
      LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 5) {
        toggle(uiLanguage.ui("滑动翻页和回看"), shelf.bind(\.swipes), help:"swipes")
        toggle(uiLanguage.ui("双击自动阅读"), shelf.bind(\.doubleTapAuto), help:"doubleTapAuto")
        toggle(uiLanguage.ui("长按快进"), shelf.bind(\.holdSkip), help:"holdSkip")
        toggle(shelf.readerFeatures.forceSkipUnread == true ? uiLanguage.ui("按钮快进可跳未读") : uiLanguage.ui("允许跳过未读"),
               shelf.bind(\.skipUnread),option:"onlyRead",help:"skipUnread")
        toggle(uiLanguage.ui("触控反馈"), shelf.bind(\.haptics), help:"haptics")
        toggle(uiLanguage.ui("单击直接翻页"), shelf.bind(\.singleClick),option:"singleClick")
        toggle(uiLanguage.ui("固定操作栏"),shelf.bind(\.pinCommandBar),option:"pinCommandBar")
        if shelf.readerFeatures.messageStyle != nil {
          toggle(uiLanguage.ui("已读台词变色"),shelf.bind(\.highlightReadText),option:"highlightReadText")
        }
        toggle(uiLanguage.ui("已选分支变色"),shelf.bind(\.highlightChoices),option:"highlightChoices")
        if shelf.readerFeatures.resumeAfterChoice != nil {
          toggle(uiLanguage.ui("选择后继续自动"),shelf.readerBinding(.resumeAutomatic),option:"resumeAutomatic")
          toggle(uiLanguage.ui("选择后继续快进"),shelf.readerBinding(.resumeSkip),option:"resumeSkip")
        }
      }
      if shelf.readerFeatures.forceSkipUnread == true {
        note(shelf.prefs.holdSkip
             ? uiLanguage.ui("按住 Control 或长按画面时可跳过未读内容。松开即停，遇到选项也会停。")
             : uiLanguage.ui("按住 Control 可跳过未读内容。松开即停，遇到选项也会停。"))
      }
      note(uiLanguage.ui("关闭单击直接翻页后，逐字显示中第一次轻点会显示整句。操作栏可固定，也可以在边缘收起。"))
      note(shelf.prefs.marginText
           ? uiLanguage.ui("点画面或左滑翻到下页，右滑返回上页。点台词或「回看」查看历史，上下滑动翻阅长台词。宽屏平板可点「调节」调整界面透明度。「自动」遇到选项会暂停。「隐藏」收起全部界面，此时可双指缩放，轻点恢复，长按边栏存图。",
                           "画面をタップするか左にスワイプすると次へ、右にスワイプすると前へ戻ります。台詞か履歴ボタンでバックログを開き、長い台詞は上下にスクロールできます。横幅の広いiPadでは「調整」で操作部の透明度を変えられます。オート再生は選択肢で一時停止します。すべて隠すと、ピンチで拡大縮小、タップで再表示、サイドバーの長押しで画像を保存できます。")
           : uiLanguage.ui("点画面或左滑翻到下页，右滑返回上页。点台词全屏回看，上下滑动翻阅长台词。「自动」连续播放，遇到选项暂停。「隐字」只收起对白，「隐藏」收起全部界面。全部隐藏后可双指缩放，轻点恢复，长按边栏存图。"))
    }.accessibilityIdentifier("touch-controls")
  }

  private var visual: some View {
    HStack(alignment:.top,spacing:9) {
      ScrollView {
        VStack(spacing:5) {
          toggle(uiLanguage.ui("全屏显示"),shelf.bind(\.fullscreen),option:"fullscreen")
          toggle(uiLanguage.ui("闪光与震动"),shelf.bind(\.graphicEffect),option:"graphicEffect")
          if shelf.readerFeatures.countdown {
            toggle(uiLanguage.ui("倒数提示"),shelf.readerBinding(.countdown),option:"countdown")
          }
          if shelf.readerFeatures.fades != nil {
            toggle(uiLanguage.ui("画面淡入淡出"),shelf.readerBinding(.fades),option:"fades")
          }
          if shelf.readerFeatures.animations != nil {
            toggle(uiLanguage.ui("播放动画"),shelf.readerBinding(.animations),option:"animations")
            note(uiLanguage.ui("关闭后从下一段动画生效，正在播放的动画会继续。"))
          }
          toggle(uiLanguage.ui("减少动态效果"),shelf.bind(\.reducedMotion),help:"reducedMotion")
          ForEach(shelf.index?.story.toggles ?? []) { setting in
            let value=shelf.flagBinding(setting)
            if skin.third, let display=ThirdInterface.Visibility(setting.flag) {
              toggle(uiLanguage.ui(display.title),display.binding(value),option:display.key,help:"drawingVariants")
            } else {
              toggle(uiLanguage.ui(setting.label),value,option:ControlFrame.option(setting.flag),
                     help:setting.flag == 9993 ? "dynamicInserts" : (setting.flag == 9999 ? "contentSwitch" : "drawingVariants"))
            }
          }
          if shelf.index?.story.toggles?.contains(where: { $0.flag == 9993 }) == true {
            control(uiLanguage.ui("特写间隔"),shelf.bind(\.insertWait),500...2000,1,"ms",id: "insert-interval",endpoints: .interval)
            toggle(uiLanguage.ui("特写预览"),shelf.bind(\.previewInserts),option:"previewInserts")
          }
        }
      }.accessibilityIdentifier("visual-controls")
      ScrollView {
        VStack(spacing:6) {
          note(uiLanguage.ui("全屏优先利用屏幕长边。关闭后会在画面四周留出边框，两种方式都保留完整构图。"))
          if shelf.prefs.previewInserts, let line=shelf.line, let insert=line.insert,
             shelf.engine?.cursor.flags[insert.flag ?? 9993] != 0 {
            let sampleVisit=artworkVisit
            InsertSample(line:line,sequence:insert,open:openSample) {
              sampleVisit==artworkVisit && section==4 && !optionsCovered
            }
              .onHover { hint("insertPreview",$0) }
          } else if shelf.prefs.previewInserts && skin.hasSpeedPreview {
            SettingsSpeedPreview(skin:skin,interval:Int(shelf.prefs.insertWait),
                                 reduced:shelf.prefs.reducedMotion,browsed:$browsedFrame,
                                 permits:speedPreviewSession(),open:speedOpenAction())
              .onHover { hint("insertPreview",$0) }
          }
          note(uiLanguage.ui("分辨率、帧率、MetalFX、HDR 和性能显示位于系统「设置」的 App 页面。"))
          if shelf.sharesScreen {
            note(uiLanguage.ui("四作共用全屏、闪光与震动、减少动态效果，以及支持的淡入淡出和动画开关。",
                               "全画面、点滅と振動、視差効果の軽減は4作品共通です。フェードとアニメーションも対応作品で共通です。"))
          }
        }
      }
    }
  }

  private func speedOpenAction() -> (SettingsArtwork) -> Void {
    let allowed=speedPreviewSession()
    return { value in
      guard allowed() else { return }
      openSample(value)
    }
  }

  private func speedPreviewSession() -> () -> Bool {
    let origin=MenuSheet.Visit(shelf), sample=artworkVisit, parent=shelf.panel
    let revision=edition.revision, images=shelf.artworkVisit
    let enabled=section==4 && !optionsCovered && shelf.prefs.previewInserts
    return {
      enabled && sample==artworkVisit && revision==edition.revision && section==4 &&
      images==shelf.artworkVisit && !optionsCovered && shelf.prefs.previewInserts &&
      origin.active(shelf,panel:parent)
    }
  }

  private func openSample(_ sample:SettingsArtwork) {
    guard artwork == nil, section == 4, !showingHints, restore == nil, !fontListOpen else { return }
    hovered=nil
    artworkVisit=UUID()
    browsedFrame=sample.number
    artwork=sample
  }

  private func closeSample(_ visit:UUID) {
    guard visit==artworkVisit else { return }
    artwork=nil
  }

  private func turnSample(_ current:SettingsArtwork,_ distance:Int) {
    guard let number=current.number, artwork?.number == number,
          let next=current.turn(distance) else { return }
    artworkVisit=UUID()
    browsedFrame=next.number
    artwork=next
  }

  @ViewBuilder private func sampleViewer(_ sample:SettingsArtwork,visit:UUID) -> some View {
    let language=shelf.prefs.subtitles
    switch sample {
    case .speed(let number):
      IllustratedPage(skin:skin,key:"speedSample\(number)",identifier:"settings-speed",
                      label:language.ui("预览帧 \(number)", "プレビュー \(number)"),
                      swipe:{ if visit==artworkVisit { turnSample(sample,$0) } },controlCount:4) {
        EmptyView()
      } controls: { _,text in
        if text {
          Text("\(number) / \(SettingsArtwork.last)").foregroundColor(Antique.ivory)
            .accessibilityIdentifier("settings-speed-label")
        }
        Button(language.ui("上一帧","前のコマ")) { if visit==artworkVisit { turnSample(sample,-1) } }
          .disabled(number==1).accessibilityIdentifier("settings-speed-prev")
        Button(language.ui("下一帧","次のコマ")) { if visit==artworkVisit { turnSample(sample,1) } }
          .disabled(number==SettingsArtwork.last).accessibilityIdentifier("settings-speed-next")
        Button(language.ui("返回","戻る")) { closeSample(visit) }
          .accessibilityIdentifier("settings-speed-close")
      }
      .accessibilityElement(children:.contain)
      .accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { closeSample(visit) }
    case .insert(let frame,let canvas):
      FrameViewer(skin:skin,frame:frame,canvas:canvas,title:language.ui("特写预览","カットイン"),
                  identifier:"settings-insert") { closeSample(visit) }
    }
  }

  private func presetLabel(_ offset: Int, localized: String?, fallback: String) -> String {
    if let localized { return localized }
    guard skin.third else {
      // These are short preference labels, never the script's changing option text.
      switch fallback {
      case "里面": return uiLanguage.ui(fallback,"中")
      case "外面": return uiLanguage.ui(fallback,"外")
      case "嘴里": return uiLanguage.ui(fallback,"口内")
      case "脸上": return uiLanguage.ui(fallback,"顔")
      case "佩戴": return uiLanguage.ui(fallback,"着ける")
      case "不佩戴","不戴": return uiLanguage.ui(fallback,"着けない")
      default: return uiLanguage.ui(fallback)
      }
    }
    let japanese: String
    if offset < 0 { japanese = "毎回選択" }
    else if fallback == "第一项" || fallback == "第二项" { japanese = offset == 0 ? "一つ目" : "二つ目" }
    else { return uiLanguage.ui(fallback) }
    switch shelf.prefs.subtitles {
    case .zh: return fallback
    case .ja: return japanese
    case .both: return fallback + "\n" + japanese
    }
  }

  // Some games have more presets than sheets. Borrow only the bezel from
  // the same column of another row, never its label, selection or action.
  private func presetBezel(_ group:String, offset:Int) -> String {
    func key(_ row:String) -> String? {
      skin.third ? ThirdInterface.presetSlot(row,offset:offset) : ControlFrame.preset(row,offset:offset)
    }
    if let own = key(group), skin.contains(own) { return own }
    for other in shelf.index?.presetNames ?? [] where other != group {
      if let frame = key(other), skin.contains(frame) { return frame }
    }
    return ""
  }

  private var branches: some View {
    let current=editingSession()
    return ScrollView {
      VStack(spacing:6) {
        let available=shelf.index?.presetNames ?? []
        if available.isEmpty { note(uiLanguage.ui("当前作品没有可预设的选项。")) }
        ForEach(available,id: \.self) { group in
          let labels=shelf.index?.story.theme?.choicePrompts?[group]
          let heading=skin.third ? ThirdInterface.presetHeading(group,in:shelf.prefs.subtitles) : nil
          let name=heading ?? labels?.first.map { uiLanguage.ui($0) } ?? group
          let selected=shelf.prefs.choice(group)
          let room=layout.width - (layout.phone ? 38:52)
          let stacked=room < 368
          let row=stacked ? AnyLayout(VStackLayout(spacing:4)):AnyLayout(HStackLayout(spacing:4))
          let choices=room < 260 ? AnyLayout(VStackLayout(spacing:4)):AnyLayout(HStackLayout(spacing:4))
          row {
            Text(name).font(Antique.type(layout.phone ? 15:18))
              .lineLimit(nil).fixedSize(horizontal:false,vertical:true)
              .foregroundColor(Antique.ivory).multilineTextAlignment(.center)
              .frame(width:stacked ? nil:layout.width*0.23).frame(minHeight:44)
              .accessibilityAddTraits(.isHeader).accessibilityIdentifier("default-heading-"+group)
            choices {
              ForEach([-1,0,1],id: \.self) { i in
                let caption=i < 0 ? "每次询问" : ((labels?.count==3 ? labels?[i+1] : nil) ?? (i==0 ? "第一项":"第二项"))
                let localized = shelf.index?.translatedPrompt(group,offset:i,in:shelf.prefs.subtitles)
                let label = presetLabel(i,localized:localized,fallback:caption)
                let key = presetBezel(group,offset:i)
                Button(label) { if current() { shelf.setChoice(group,i) } }
                  .buttonStyle(SourceButtonStyle(skin:skin,key:key,family:.preset,selected:selected == i))
                  .accessibilityIdentifier("default-"+group+"-"+String(i))
                  .accessibilityValue(selected == i ? uiLanguage.ui("已选"):uiLanguage.ui("未选"))
                  .accessibilityAddTraits(selected == i ? .isSelected : [])
              }
            }
          }.padding(5).background(StoneBackdrop(skin:skin))
            .modifier(Beveled(metallic:true)).onHover { hint(group,$0) }
        }
        if !available.isEmpty {
          if available.contains(where: { key in
            shelf.index?.story.theme?.choicePrompts?[key]?.suffix(2).elementsEqual(["第一项","第二项"]) == true
          }) {
            note(uiLanguage.ui("同组选项的内容可能不同。「第一项」和「第二项」按每次出现时的排列顺序选择。"))
          }
          note(uiLanguage.ui("仅用于原作允许预设的二选一。其他选项和结局始终由你决定。上页可回到刚才的选项。"))
          let origin=restoreVisit
          Button(uiLanguage.ui("全部恢复每次询问")) {
            guard origin==restoreVisit && current() else { return }
            restoreVisit=UUID()
            restore = .choices
          }
            .buttonStyle(FileButtonStyle(skin:skin)).frame(maxWidth:290)
            .accessibilityIdentifier("settings-choices-reset")
        }
      }
    }
  }

  private var inputPanel: some View {
    VStack(alignment:.leading,spacing:5) {
      SystemInputSummary()
      Text(uiLanguage.backupSettingsLocation(shared: true))
        .fixedSize(horizontal:false,vertical:true)
        .accessibilityIdentifier("backup-management-guide")
    }
    .font(Antique.type(layout.phone ? 14 : 16)).foregroundColor(Antique.ivory)
    .padding(8).background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
  }

  private var confirmations: some View {
    let current=editingSession()
    let chapters = shelf.index?.story.theme?.usesChapterNavigation == true
    return ScrollView {
      inputPanel
      HStack(spacing:5) {
        let all = shelf.prefs.allConfirmations(true,independent:shelf.independentConfirmations,chapters:chapters)
        let none = shelf.prefs.allConfirmations(false,independent:shelf.independentConfirmations,chapters:chapters)
        Button(uiLanguage.ui("全部开启")) { if current() { shelf.setAllConfirmations(true) } }
          .buttonStyle(OriginalCheckStyle(skin:skin,name:"allOn",checked:all,showCaption:true))
          .accessibilityIdentifier("confirm-all").accessibilityValue(all ? uiLanguage.ui("已选"):uiLanguage.ui("未选"))
          .accessibilityAddTraits(all ? .isSelected : [])
        Button(uiLanguage.ui("全部关闭")) { if current() { shelf.setAllConfirmations(false) } }
          .buttonStyle(OriginalCheckStyle(skin:skin,name:"allOff",checked:none,showCaption:true))
          .accessibilityIdentifier("confirm-none").accessibilityValue(none ? uiLanguage.ui("已选"):uiLanguage.ui("未选"))
          .accessibilityAddTraits(none ? .isSelected : [])
      }
      .onHover { hint("confirm-all",$0) }
      LazyVGrid(columns:[GridItem(.flexible(),spacing:6),GridItem(.flexible())],spacing:5) {
        ForEach(ConfirmationKind.available(chapters:chapters)) { kind in
          toggle(uiLanguage.ui(kind.title(chapters:chapters)),shelf.confirmBinding(kind),confirmation:kind)
        }
        if shelf.independentConfirmations {
          toggle(uiLanguage.ui("快速存档"),shelf.confirmBinding(.save,quick:true),option:"quickSave")
          toggle(uiLanguage.ui("快速读档"),shelf.confirmBinding(.load,quick:true),option:"quickLoad")
        }
      }
      if shelf.independentConfirmations {
        note(uiLanguage.ui("快速存读和普通存读分别设置。快速覆盖沿用快速存档确认。自动保存不受影响。"))
      } else {
        note(uiLanguage.ui("快速存读默认一步完成。手动设置写入、覆盖或读取确认后，快速档也会跟随。关闭删除或覆盖确认后，点击存档即生效。自动保存不受影响。"))
      }
    }.accessibilityIdentifier("confirmation-controls")
  }

  @ViewBuilder
  private var character: some View {
    let current=editingSession()
    if speaker.isEmpty {
      note(uiLanguage.ui("导入含有角色语音的资源后即可调音。"))
    } else {
      let visit = sampleVisit
      let audition = TuningAudition(shelf:shelf, actor:speaker, choice:japaneseSample, missing:missingTuning,
                                    current:{ current() && visit == sampleVisit }, feedback:$tuningFeedback)
      let stopping = audition.stopping
      HStack(alignment: .top, spacing: 9) {
        ScrollView {
          LazyVStack(spacing: 1) {
            ForEach(names, id: \.self) { name in
              Button(shelf.voiceLabel(name)) { if current() { chosen = name } }
                .buttonStyle(FileButtonStyle(skin: skin, selected: speaker == name))
                .accessibilityAddTraits(speaker == name ? .isSelected : [])
            }
          }
        }.frame(width: max(116, layout.width * 0.23))
        ScrollView {
          VStack(spacing: 6) {
            HStack(spacing: 4) {
              if speaker == NarrationCatalog.actor {
                let selection = audition.binding(shelf.narratorControl(current: current))
                ForEach(shelf.narrationChoices) { mode in
                  Button(uiLanguage.ui(mode.label)) { selection.wrappedValue = mode }
                    .buttonStyle(FileButtonStyle(skin:skin, selected:selection.wrappedValue == mode))
                    .accessibilityAddTraits(selection.wrappedValue == mode ? .isSelected : [])
                    .accessibilityIdentifier("narration-" + mode.rawValue)
                }
              } else {
                Button(uiLanguage.ui("跟随默认")) { audition.binding(shelf.speakerBinding(speaker)).wrappedValue = nil }
                  .buttonStyle(FileButtonStyle(skin:skin, selected:shelf.prefs.perSpeaker[speaker] == nil))
                  .accessibilityAddTraits(shelf.prefs.perSpeaker[speaker] == nil ? .isSelected : [])
                ForEach(VoiceLanguage.allCases) { language in
                  Button(uiLanguage.ui(shelf.tuningLabel(for:speaker,language:language))) { audition.binding(shelf.speakerBinding(speaker)).wrappedValue = language }
                    .buttonStyle(
                      FileButtonStyle(
                        skin: skin, selected: shelf.prefs.perSpeaker[speaker] == language))
                    .accessibilityAddTraits(shelf.prefs.perSpeaker[speaker] == language ? .isSelected : [])
                }
              }
            }
            if speaker == NarrationCatalog.actor, let index = shelf.index {
              let hint = uiLanguage.paired { index.narratorSummary($0, prefs: shelf.prefs, tuning: true) }
              if !hint.isEmpty { note(hint) }
            }
            HStack(spacing: 4) {
              if let reference = shelf.index?.referenceClips[speaker] {
                Button(uiLanguage.ui("原版样音")) { if current() { shelf.previewReference(reference) } }
                  .accessibilityIdentifier("tuning-reference")
                  .accessibilityValue(Text(shelf.historyValue))
              }
              Button(uiLanguage.ui(stopping ? "停止试听" : "试听")) {
                audition.toggle(stopping:stopping)
              }
              .accessibilityIdentifier(stopping ? "tuning-stop" : "tuning-preview")
            }.buttonStyle(FileButtonStyle(skin: skin))
            if let tuningFeedback, !stopping { note(tuningFeedback) }
            control(uiLanguage.ui("角色音量"), shelf.gainBinding(speaker), id: "tuning-gain", endpoints: .volume,
                    commit: { audition.preview() })
            if speaker != NarrationCatalog.actor || shelf.index?.japaneseNarrationSample != nil {
              tuning(.ja)
            }
            tuning(.zh)
            if let line = shelf.tuningCaption(for:speaker, choice:japaneseSample) {
              note(line.text).accessibilityIdentifier("tuning-preview-caption")
              if shelf.spokenID == line.id, shelf.previewing {
                note(uiLanguage.notice(shelf.historyFeedback)).accessibilityIdentifier("tuning-preview-status")
              }
            }
            note(uiLanguage.paired { language in
              let range = language.ui("各语言可调 ±4 半音，每步 0.1 半音，语速不变。试听时可按需在本机生成语音。")
              return speaker == NarrationCatalog.actor ? range :
                range + language.ui("补配日语角色台词需日文稿和匹配的同角色录音。")
            })
          }
        }.id(speaker)
      }
    }
  }

  private func tuning(_ language: VoiceLanguage) -> some View {
    let current=editingSession()
    let sample = shelf.tuningSample(for:speaker, language:language, choice:japaneseSample)
    let source=sampleVisit
    let probe=TuningRecording(shelf, sample:sample, language:language)
    let canListen = {
        guard current(), source==sampleVisit else { return false }
        guard let probe, missingTuning[language] == probe else { return true }
        return shelf.canPreview(sample,language:language,missingTuningTake:probe.take)
    }
    let ready = shelf.canPreview(sample, language:language,
        missingTuningTake:missingTuning[language] == probe ? probe?.take:nil)
    let binding = shelf.pitchBinding(speaker, language: language)
    return VStack(spacing: 1) {
      if language == .ja, let next=shelf.otherJapaneseSample(for:speaker,sample:sample) {
          let title=next.voice == nil ? uiLanguage.ui("切换到日语独立声线","独自の日本語ボイスに切替")
              : uiLanguage.ui("切换到日语原声","日本語の原音に切替")
          Button(title) {
              guard current(), source==sampleVisit else { return }
              sampleVisit &+= 1
              shelf.stopAudition()
              japaneseSample=next.id
          }.buttonStyle(SlateButtonStyle())
          .accessibilityIdentifier("tuning-japanese-source")
      }
      control(language == .ja ? uiLanguage.ui("日语音高") : uiLanguage.ui("中文音高"), binding, -4...4, 0.1, "st",
              id: "tuning-pitch-" + language.rawValue,
              commit: { if canListen() { shelf.previewAdjustment(for: speaker, language: language, japanese:japaneseSample) } })
      HStack(spacing: 3) {
        Button(uiLanguage.ui("归零")) {
          guard current() else { return }
          binding.wrappedValue = 0
          if canListen() { shelf.previewAdjustment(for: speaker, language: language, japanese:japaneseSample) }
        }
        .accessibilityIdentifier("tuning-pitch-reset-" + language.rawValue)
        Button(uiLanguage.ui("原调")) {
          if canListen(), let sample { shelf.play(sample, preferred: language, originalPitch: true) }
        }
        .disabled(!ready)
        Button(ready ? uiLanguage.ui("试听") : (speaker == NarrationCatalog.actor ? uiLanguage.ui("暂不可用") : uiLanguage.ui("暂无录音"))) { if canListen(), let sample { shelf.play(sample, preferred: language) } }
          .disabled(!ready)
      }.buttonStyle(SlateButtonStyle())
    }
    .task(id:probe) {
        let missing=await probe?.missing(in:shelf.paths)
        if !Task.isCancelled { missingTuning[language]=missing }
    }
  }

  private func note(_ value: String) -> some View {
    Text(value).font(.system(size: layout.phone ? 14 : 16, design: .serif))
      .foregroundColor(.white).lineSpacing(3)
      .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
      .padding(9).frame(maxWidth: .infinity, alignment: .leading)
      .background(StoneBackdrop(skin: skin, opacity: 0.96))
      .modifier(Beveled(metallic: true))
  }

  @ViewBuilder
  private func speeds(_ identifier:String,_ value:Binding<Double>) -> some View {
    if let speed=ThirdInterface.Speed(identifier) {
      let current=editingSession()
      VStack(alignment:.leading,spacing:2) {
        Text(uiLanguage.ui("原作档位  ·  1 慢  /  10 快  ·  滑杆可自定"))
          .font(Antique.type(14)).foregroundColor(Antique.ivory)
        LazyVGrid(columns:[GridItem(.adaptive(minimum:44),spacing:2)],spacing:2) {
          ForEach(1..<11,id:\.self) { level in
            let wait=speed.automaticWait(level)
            let selected=wait.map { Double($0)==value.wrappedValue } ??
              (level==shelf.prefs.textSpeed(for:shelf.readerFeatures))
            let hint=wait.map { uiLanguage.ui("自动等待第\(level)档，\($0)毫秒", "オート待ち時間レベル\(level)、\($0)ミリ秒") } ??
              (level==10 ? uiLanguage.ui("文字第10档，立即显示"):uiLanguage.ui("文字第\(level)档", "文字速度レベル\(level)"))
            Button(String(level)) {
              guard current() else { return }
              if let wait { value.wrappedValue=Double(wait) }
              else { shelf.selectTextSpeed(level) }
            }
            .buttonStyle(ThirdNumberStyle(skin:skin,key:speed.slot(level),active:selected))
            .accessibilityIdentifier(identifier+"-preset-"+String(level))
            .accessibilityLabel(hint)
            .accessibilityAddTraits(selected ? .isSelected:[])
          }
        }
      }.padding(4).background(StoneBackdrop(skin:skin))
    }
  }

  private func toggleStyle(_ option: String?, enabled: Bool) -> SourceButtonStyle {
    if let option {
      // Only the original read-only switch is inverse to the mobile option.
      let state = option == "onlyRead" ? !enabled : enabled
      let key = "option_" + option + (state ? "_on":"_off")
      if skin.contains(key) {
        return SourceButtonStyle(skin:skin,key:key,
                                 columns:ControlFrame.optionColumns(option),selected:enabled)
      }
    }
    // Extra switches borrow the same game's unlettered yes/no bezel.
    let key = skin.third ? (ThirdInterface.settingFace("animations",active:enabled) ?? "")
                         : "option_graphicEffect_" + (enabled ? "on":"off")
    return SourceButtonStyle(skin:skin,key:key,selected:enabled)
  }

  private func toggle(_ label: String, _ binding: Binding<Bool>, option: String? = nil,
                      confirmation: ConfirmationKind? = nil, help: String? = nil) -> some View {
    let helpKey = help ?? confirmation.map { "confirm-"+$0.rawValue } ?? option ?? ""
    return HStack(spacing: 5) {
      Text(label).font(Antique.type(layout.phone ? 15 : 17))
        .foregroundColor(.white).lineLimit(uiLanguage == .both ? 4 : 2).minimumScaleFactor(0.73)
      Spacer(minLength: 0)
      let enabled = binding.wrappedValue
      let key=confirmation?.rawValue ?? option
      let face=skin.third ? ThirdInterface.settingFace(key,active:enabled) : nil
      let fallback=enabled ? uiLanguage.ui("开"):uiLanguage.ui("关")
      let caption=uiLanguage.ui(face.map { skin.name($0,fallback) } ?? fallback)
      let current=editingSession()
      let button = Button(caption) {
        guard current(), binding.wrappedValue == enabled else { return }
        binding.wrappedValue.toggle()
      }
      Group {
        if let face {
          button.buttonStyle(ThirdButtonStyle(skin:skin,key:face,active:enabled))
            .accessibilityIdentifier(confirmation.map { "confirm-option-"+$0.rawValue } ??
                                     "setting-option-"+(option ?? helpKey))
        } else if let confirmation {
          button.buttonStyle(OriginalCheckStyle(skin:skin,name:confirmation.rawValue,checked:enabled))
            .accessibilityIdentifier("confirm-option-"+confirmation.rawValue)
        } else {
          button.buttonStyle(toggleStyle(option,enabled:enabled))
            .accessibilityIdentifier("setting-option-"+(option ?? help ?? label))
        }
      }
      .frame(width:65).accessibilityLabel(label)
      .accessibilityAddTraits(enabled ? .isSelected : [])
      .accessibilityValue(caption)
      .accessibilityHint(uiLanguage.ui(skin.hintsByKey[helpKey]?.body ?? ""))
    }.padding(.horizontal, 9).frame(minHeight: 48)
      .background(BrassBackdrop(skin: skin)).modifier(Beveled(metallic: true))
      .onHover { hint(helpKey,$0) }
  }

  // Capture the visit when creating the button, not inside its delayed action.
  private func editingSession() -> ()->Bool {
    SettingSlider.editPermission(shelf,visible:visibleControls())
  }

  private func visibleControls() -> ()->Bool {
    let tab=section, target=chosen, visit=edition.revision
    return {
      tab==section && target==chosen && visit==edition.revision && !edition.opened && inputEditor==nil &&
        restore == nil && !showingHints && !fontListOpen && artwork == nil
    }
  }

  private func control(
    _ label: String, _ binding: Binding<Double>,
    _ bounds: ClosedRange<Double> = 0...1, _ step: Double = 0.01,
    _ unit: String = "%", id: String? = nil, endpoints: SettingSlider.Endpoints = .none,
    reference: ListeningClip? = nil, commit: (() -> Void)? = nil
  ) -> some View {
    let value = binding.wrappedValue
    let identifier = id ?? "settings-" + label
    let display: String
    switch unit {
    case "pt": display = String(format: "%.0f pt", value)
    case "ms":
      if identifier=="text-interval", let level=shelf.prefs.textSpeed(for:shelf.readerFeatures) {
        display = level==10 ? uiLanguage.ui("10 档 · 立即") : uiLanguage.ui("原作 \(level) 档", "原作レベル\(level)")
      } else { display = value == 0 ? uiLanguage.ui("立即") : String(Int(value))+" ms" }
    case "×": display = shelf.prefs.rateLabel
    case "st": display = String(format: "%+.1f", value)
    default: display = "\(Int((value*100).rounded()))%"
    }
    let indicator = VStack(spacing: 0) {
      Text(label).font(Antique.type(layout.phone ? 14 : 16))
        .lineLimit(uiLanguage == .both ? 4 : 2).minimumScaleFactor(0.67)
        .multilineTextAlignment(.center)
      HStack(spacing: 3) {
        if let reference {
          Image(systemName: shelf.soundingID == "!" + reference.key ? "speaker.wave.2.fill" : "play.fill")
            .font(.system(size: 11)).foregroundColor(Antique.gilt)
        }
        Text(display).font(.system(size: 13, weight: .medium, design: .monospaced))
          .lineLimit(uiLanguage == .both ? 4 : 2).minimumScaleFactor(0.75)
          .multilineTextAlignment(.center)
          .accessibilityIdentifier(identifier + "-value")
      }
    }
    .foregroundColor(.white).shadow(color: .black, radius: 0.6, x: 1, y: 1)
    .padding(.horizontal, 3)
    .frame(maxWidth: .infinity, minHeight: 46)
    .background(BrassBackdrop(skin: skin)).contentShape(Rectangle())
    let current=editingSession()
    let heading = Group {
      if let reference {
        Button {
          guard current() else { return }
          if reference.kind == .startup { previewMasterVoice() }
          else { shelf.previewReference(reference) }
        } label: { indicator }
          .readerInteractiveStyle(.plain)
          .accessibilityLabel(uiLanguage.auditionLabel(label, original:true))
          .accessibilityIdentifier(reference.sampleChannel.map { "reference-play-\($0)" } ?? "voice-preview")
          .accessibilityValue(Text(shelf.historyValue.isEmpty ? display : shelf.historyValue))
      } else {
        indicator
      }
    }
    let slider = SettingSlider(label: label, identifier: identifier, value: binding,
                               bounds: bounds, step: step, endpoints: endpoints, commit: commit, skin: skin)
      .whileEditing(shelf,visible:visibleControls())
      .tint(Antique.gilt)
    // The menu canvas is at least 568 points wide. Budget 242 per column,
    // preserving both 44-point endpoints and the live level on narrow phones.
    let row = HStack(spacing: 4) {
      heading.frame(width: layout.phone ? 80 : 114)
      slider
    }
    .padding(.trailing, 4)
    .background {
      Group {
        if let field = skin.crop(skin.pictureText["settings2"]?.background ?? "settings2", 200, 185, 360, 36) {
          Image(uiImage: field).resizable()
        } else {
          Antique.deep
        }
      }
      .allowsHitTesting(false).accessibilityHidden(true)
    }
    .modifier(Beveled(metallic: true))
    // Leave the UIKit slider as the only contact surface when there is
    // no hover text for this control. Keep authored help when present.
    return Group {
      if skin.hintsByKey[identifier] != nil {
        row.onHover { hint(identifier,$0) }
      } else { row }
    }
  }
}

/// Capture exactly what the user tapped. The underlying order, timer and
/// active story frame must not replace it while the viewer or Photos is open.
private enum SettingsArtwork {
  case speed(Int)
  case insert(FrameSpec,CanvasSpec)
  static let last=5

  var number:Int? {
    if case .speed(let n)=self { return n }
    return nil
  }

  func turn(_ direction:Int) -> Self? {
    guard let number,(1...Self.last).contains(number),direction == 1 || direction == -1,
          (1...Self.last).contains(number+direction) else { return nil }
    return .speed(number+direction)
  }
}

/// Menu sprites are independent of the reader. Restart an interrupted sample
/// when the interval changes and release the task when leaving this panel.
@MainActor
private struct SettingsSpeedPreview: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  let skin: ClassicSkin
  let interval: Int
  let reduced: Bool
  @Binding var browsed: Int?
  let permits: () -> Bool
  let open: (SettingsArtwork) -> Void
  @EnvironmentObject private var shelf: Shelf
  @Environment(\.accessibilityReduceMotion) private var accessibilityReduced
  @State private var frame = 1
  @State private var ticket = 0
  private var automatic: Bool { !reduced && !accessibilityReduced }
  private var request: String { "\(interval)-\(ticket)-\(automatic)-\(shelf.foreground)-\(browsed != nil)" }
  var body: some View {
    VStack(spacing:4) {
      let displayed=browsed ?? frame
      let epoch=ticket, paused=browsed
      let live={
        permits() && epoch==ticket && paused==browsed && displayed==(browsed ?? frame)
      }
      if let source = skin.image("speedSample\(displayed)") {
        Button { if live() { open(.speed(displayed)) } } label: {
          Image(uiImage:source).resizable().scaledToFit()
            .frame(maxWidth:275,maxHeight:154).modifier(Beveled(metallic:true))
            .contentShape(Rectangle())
        }.readerInteractiveStyle(.plain)
          .accessibilityElement(children:.ignore)
          .accessibilityLabel(uiLanguage.ui("预览帧 \(displayed)", "プレビュー \(displayed)"))
          .accessibilityHint(uiLanguage.ui("打开全幅预览和存图"))
          .accessibilityIdentifier("settings-speed-frame")
      }
      Button(automatic ? uiLanguage.ui("重播预览") : uiLanguage.ui("下一帧")) {
        guard live() else { return }
        ticket &+= 1
        if !automatic { frame = displayed % SettingsArtwork.last + 1 }
        browsed=nil
      }.buttonStyle(SlateButtonStyle()).frame(minHeight:44)
       .accessibilityIdentifier("settings-speed-replay")
    }
    .task(id:request) {
      guard automatic, shelf.foreground, browsed == nil else { return }
      frame=1
      for n in 2...SettingsArtwork.last {
        let delay = max(500,min(2000,interval)) + (n == 2 ? 350 : 0)
        do { try await Task.sleep(nanoseconds:UInt64(delay)*1_000_000) } catch { return }
        guard !Task.isCancelled else { return }
        frame=n
      }
    }
  }
}

@MainActor
private struct InsertSample: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf:Shelf
  let line:Dialogue
  let sequence:FrameSequence
  let open:(SettingsArtwork) -> Void
  let acceptsSample:() -> Bool
  @State private var sample:Int?
  @State private var scripted:FrameSpec?
  @State private var run=0
  private var currentFrame:FrameSpec {
    scripted ?? FrameSpec(line,flags:shelf.engine?.cursor.flags ?? [:],step:sample)
  }
  var body:some View {
    let frame=currentFrame
    let canvas=shelf.canvas
    let available=acceptsSample()
    VStack {
      GalleryImage(specification:frame,thumbnail:false,sourceCanvas:canvas,
                   input:available ? .init(identifier:"settings-insert-open",label:uiLanguage.ui("全幅预览特写"),activate:{
                     run=0
                     open(.insert(frame,canvas))
                   }) : nil,ownsAction:{ key in acceptsSample() && key.specification==currentFrame })
        .aspectRatio(canvas.aspect,contentMode:.fit)
        .accessibilityHidden(!available)
      if available {
        Button(uiLanguage.ui("按当前间隔预览")) { if acceptsSample() { run+=1 } }
          .buttonStyle(SlateButtonStyle()).disabled(sample != nil || scripted != nil)
          .accessibilityIdentifier("settings-insert-replay")
      } else {
        Color.clear.frame(height:44).allowsHitTesting(false).accessibilityHidden(true)
      }
    }
    .task(id:run) {
      guard run>0 else { return }
      defer { sample=nil; scripted=nil }
      if let index=shelf.index, let plan=index.insertPlan(for:line) {
        let flags=shelf.engine?.cursor.flags ?? [:]
        let base=index.insertCanvas(plan,for:line,flags:flags)
        let timeline=InsertTimeline(plan:plan,motion:!shelf.prefs.reducedMotion,sequence:sequence)
        for phase in timeline.phases {
          guard !Task.isCancelled else { return }
          scripted=plan.frame(sequence,base:base,flags:flags,step:phase.step,shade:phase.shade)
          let ms=phase.duration(interval:Int(shelf.prefs.insertWait),automatic:true,skipping:false) ?? 0
          do { try await Task.sleep(nanoseconds:UInt64(ms)*1_000_000) } catch { return }
        }
        return
      }
      for (i,step) in sequence.steps.enumerated() {
        guard !Task.isCancelled else { return }
        sample=i
        let duration=Double(step.milliseconds)*shelf.prefs.insertWait/1000
        do { try await Task.sleep(nanoseconds:UInt64(duration*1_000_000)) } catch { return }
      }
    }
  }
}

