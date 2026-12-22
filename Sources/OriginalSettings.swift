import SwiftUI

@MainActor
struct OriginalSettings: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let speakersOnly: Bool
  @State private var section = 0
  @State private var chosen = ""
  @State private var restore: SettingsRestore?
  private let tabs = ["声音", "字幕", "触控", "调音", "画面", "选项", "确认"]
  private var names: [String] { shelf.index?.speakers ?? [] }
  private var speaker: String {
    if names.contains(chosen) { return chosen }
    if let now = shelf.line?.audioIdentity, names.contains(now) { return now }
    return names.first ?? ""
  }

  var body: some View {
    ZStack {
      if let paper = skin.paper {
        Image(uiImage: paper).resizable(resizingMode: .tile)
      } else {
        Antique.ivory
      }
      VStack(spacing: 3) {
        toolbar
        ZStack {
          // The supplied picture contains its original printed labels. Use the blank
          // architectural and parchment areas around them for localized controls.
          if let interior = skin.crop("settings1", 620, 55, 650, 205) {
            Image(uiImage: interior).resizable().scaledToFill()
              .frame(width: layout.width - 14, height: layout.height - 59).clipped()
          }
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
        .modifier(Beveled(metallic: true, inset: true))
      }
      .padding(.horizontal, 7).padding(.bottom, 7)
      .frame(width: layout.width, height: layout.height)
      .accessibilityHidden(restore != nil)
      .allowsHitTesting(restore == nil)
      if let pending = restore {
        GameConfirm(skin: skin, title: pending.title, detail: pending.detail, accept: pending.action) {
          pending.apply(to: shelf)
          restore = nil
        } cancel: { restore = nil }
        .accessibilityAction(.escape) { restore = nil }
      }
    }
    .onAppear { if speakersOnly { section = 3 } }
    .onChange(of: section) { _ in shelf.stopAudition() }
    .onChange(of: chosen) { _ in shelf.stopAudition() }
  }

  private var tabStrip: some View {
    HStack(spacing: 3) {
      ForEach(tabs.indices, id: \.self) { i in
        Button(tabs[i]) { section = i }
          .buttonStyle(FileButtonStyle(skin: skin, selected: section == i))
          .accessibilityAddTraits(section == i ? .isSelected : [])
          .accessibilityIdentifier("settings-tab-\(i)")
      }
    }
  }

  private var toolbar: some View {
    HStack(spacing: 3) {
      tabStrip
      Button("还原") { restore = .entry }
        .buttonStyle(FileButtonStyle(skin: skin))
        .disabled(!shelf.canRevertSettings)
        .accessibilityHint("恢复打开设置时的所有数值")
        .accessibilityIdentifier("settings-revert")
        .frame(width: actionWidth)
      Button("重置") { restore = .defaults }
        .buttonStyle(FileButtonStyle(skin: skin))
        .accessibilityHint("恢复本作的默认设定")
        .accessibilityIdentifier("settings-reset")
        .frame(width: actionWidth)
      Button("返回") { shelf.closePanel() }.buttonStyle(FileButtonStyle(skin: skin))
        .accessibilityIdentifier("panel-done")
        .frame(width: actionWidth)
    }
    .frame(height: 46)
  }

  private var actionWidth: CGFloat { min(105, max(44, (layout.width - 41) / 10)) }

  @ViewBuilder
  private var audio: some View {
    HStack(alignment: .top, spacing: 9) {
      ScrollView {
        VStack(spacing: 5) {
          HStack(spacing:4) {
            Button("试听音乐") { shelf.previewMusic() }
            Button("试听音效") { shelf.previewEffect() }
              .disabled(shelf.index?.story.theme?.sampleEffect==nil)
          }.buttonStyle(FileButtonStyle(skin:skin))
          control("音乐音量", shelf.bind(\.musicVolume), id: "settings-music", endpoints: .volume)
          control("音效音量", shelf.bind(\.effectVolume), id: "settings-effects", endpoints: .volume,
                  commit: { if shelf.prefs.effectVolume > 0 { shelf.previewEffect() } })
          control("配音音量", shelf.bind(\.volume), id: "settings-voice", endpoints: .volume)
          control("播放倍速", shelf.bind(\.speed), 0.5...2, 0.05, "×")
          HStack(spacing: 4) {
            ForEach(VoiceLanguage.allCases) { language in
              Button(language.label) { shelf.bind(\.voice).wrappedValue = language }
                .buttonStyle(FileButtonStyle(skin: skin, selected: shelf.prefs.voice == language))
            }
          }
          let have = shelf.index?.chineseClips.count ?? 0
          let all = shelf.index?.speechKeys.count ?? 0
          note("中文语音 \(have) / \(all)，含 AI 试配。优先使用导入录音。没有就绪的中文语音时，立即播放日语原声。调速保留音高。")
          control("女声音量", shelf.bind(\.femaleVolume), endpoints: .volume)
          control("男声音量", shelf.bind(\.maleVolume), endpoints: .volume)
          if shelf.index?.channelSamples.contains(where: { $0.sampleChannel == 0 }) != true {
            control("其他角色", shelf.bind(\.otherVolume), endpoints: .volume)
          }
          toggle("翻页停止配音",shelf.bind(\.stopOnTurn))
          toggle("播放配音时隐字",shelf.bind(\.hideDuringSpeech))
        }
      }
      actorVolumes
    }
  }

  private var actorVolumes: some View {
    let clips = shelf.index?.channelSamples ?? []
    let others = names.filter { shelf.index?.referenceClips[$0] == nil }
    return ScrollView {
      LazyVStack(spacing: 4) {
        if !clips.isEmpty {
          HStack(spacing: 3) {
            Text("原版样音").font(Antique.type(16)).foregroundColor(Antique.gilt)
              .padding(.leading, 10)
            Spacer(minLength: 0)
            Button("停止试听") { shelf.stopAudition() }
              .buttonStyle(FileButtonStyle(skin: skin)).frame(width: 92)
              .disabled(shelf.soundingID == nil)
              .accessibilityIdentifier("reference-stop")
          }
          .background(StoneBackdrop(skin: skin))
          ForEach(clips) { clip in
            if let channel = clip.sampleChannel {
              let gain = channel == 0 ? shelf.bind(\.otherVolume) : shelf.gainBinding(clip.title)
              control(clip.title, gain, id: "reference-gain-\(channel)", endpoints: .volume,
                      reference: clip, commit: { shelf.previewReference(clip) })
            }
          }
        }
        ForEach(others, id: \.self) { name in
          control(name, shelf.gainBinding(name), id: "actor-gain-" + name, endpoints: .volume,
                  commit: { shelf.previewAdjustment(for: name) })
        }
        if names.isEmpty && clips.isEmpty { note("当前没有可调节的角色录音。") }
      }
    }
  }

  private var subtitles: some View {
    HStack(alignment: .top, spacing: 10) {
      ScrollView {
        VStack(spacing: 5) {
          HStack(spacing: 3) {
            ForEach(SubtitleLanguage.allCases) { language in
              Button(language.label) { shelf.bind(\.subtitles).wrappedValue = language }
                .buttonStyle(
                  FileButtonStyle(skin: skin, selected: shelf.prefs.subtitles == language)
                )
                .disabled(language != .zh && shelf.index?.hasJapanese != true)
            }
          }
          HStack(spacing: 4) {
            ForEach([true, false], id: \.self) { margin in
              Button(margin ? "边栏台词" : "画面叠加") { shelf.setTextLayout(margin: margin) }
                .buttonStyle(FileButtonStyle(skin: skin, selected: shelf.prefs.marginText == margin))
                .accessibilityAddTraits(shelf.prefs.marginText == margin ? .isSelected : [])
                .accessibilityIdentifier(margin ? "layout-margin" : "layout-overlay")
            }
          }
          control("文字大小", shelf.bind(\.textSize), 16...32, 1, "pt")
          control("底板透明度", shelf.bind(\.frameOpacity), id: "plate-opacity")
          control("外框透明度", shelf.bind(\.borderOpacity), id: "border-opacity")
          control("按钮透明度", shelf.bind(\.buttonsOpacity), 0.15...1, id: "button-opacity")
          HStack(spacing:3) {
            ForEach(DialogueFont.allCases) { item in
              Button(item.label) { shelf.bind(\.font).wrappedValue=item }
                .buttonStyle(FileButtonStyle(skin:skin,selected:shelf.prefs.font == item))
                .accessibilityIdentifier("font-"+item.rawValue)
            }
          }
          toggle("加粗字体",shelf.bind(\.bold))
          control("逐字间隔",shelf.bind(\.typeDelay),0...100,1,"ms",id: "text-interval",endpoints: .interval)
          control("自动等待",shelf.bind(\.autoWait),500...8500,100,"ms",id: "auto-interval",endpoints: .interval)
          control("播放倍速", shelf.bind(\.speed), 0.5...2, 0.05, "×")
          if let index = shelf.index {
            note("日文可对照 \(index.sourceCount) / \(index.positions.count) 句，其他句子显示中文。")
          }
        }
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 9) {
          let sample = shelf.line ?? shelf.index?.story.scenes.first?.lines.first
          GoldScript(text: sample?.speaker(in: shelf.prefs.subtitles).clean ?? "预览", size: 19)
          Text(sample?.primary(in: shelf.prefs.subtitles) ?? "")
            .font(Font(shelf.prefs.dialogueTypeface(shelf.prefs.textSize))).lineSpacing(4)
          if let extra = sample?.secondary(in: shelf.prefs.subtitles) {
            Text(extra).font(.system(size: shelf.prefs.textSize * 0.85, design: .serif))
              .foregroundColor(Antique.ivory)
          }
        }
        .foregroundColor(.white).frame(maxWidth: .infinity, minHeight: 115, alignment: .topLeading)
        .padding(12).background(StoneBackdrop(skin: skin, opacity: shelf.prefs.frameOpacity))
        .overlay(Rectangle().strokeBorder(Antique.gilt.opacity(0.85 * shelf.prefs.borderOpacity),
                                          lineWidth: 1.5).allowsHitTesting(false))
        note(shelf.prefs.marginText
          ? "优先使用画面外的留白。长台词上下滑动，轻点查看全文，点人名可重播。"
          : "对白横排叠在画面下方。点「隐字」收起，点「显字」恢复。")
      }
    }
  }

  private var touch: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 5) {
        toggle("滑动翻页和回看", shelf.bind(\.swipes))
        toggle("双击自动阅读", shelf.bind(\.doubleTapAuto))
        toggle("长按快进", shelf.bind(\.holdSkip))
        toggle("允许跳过未读", shelf.bind(\.skipUnread))
        toggle("触控反馈", shelf.bind(\.haptics))
        toggle("单击直接翻页", shelf.bind(\.singleClick))
        toggle("固定操作栏",shelf.bind(\.pinCommandBar))
        toggle("已选分支变色",shelf.bind(\.highlightChoices))
      }
      note("关闭单击直接翻页后，逐字显示中第一次轻点会显示整句。操作栏可固定，也可以在边缘收起。")
      note("点画面或左滑翻到下页，右滑返回上页。点台词全屏回看，上下滑动翻阅长台词。「自动」连续播放，遇到选项暂停。「隐字」只收起对白，「隐藏」收起全部界面。全部隐藏后可双指缩放，轻点恢复，长按边栏存图。")
    }
  }

  private var visual: some View {
    HStack(alignment:.top,spacing:9) {
      ScrollView {
        VStack(spacing:5) {
          toggle("全屏显示",shelf.bind(\.fullscreen))
          toggle("减少动态效果",shelf.bind(\.reducedMotion))
          ForEach(shelf.index?.story.toggles ?? []) { setting in
            toggle(setting.label,shelf.flagBinding(setting))
          }
          if shelf.index?.story.toggles?.contains(where: { $0.flag == 9993 }) == true {
            control("特写间隔",shelf.bind(\.insertWait),500...2000,50,"ms",id: "insert-interval",endpoints: .interval)
            toggle("特写预览",shelf.bind(\.previewInserts))
          }
        }
      }
      ScrollView {
        VStack(spacing:6) {
          note("全屏优先利用屏幕长边。关闭后会在画面四周留出边框，两种方式都保留完整构图。")
          if shelf.prefs.previewInserts, let line=shelf.line, let insert=line.insert,
             shelf.engine?.cursor.flags[insert.flag ?? 9993] != 0 {
            InsertSample(line:line,sequence:insert)
          } else if shelf.prefs.previewInserts && skin.hasSpeedPreview {
            SettingsSpeedPreview(skin:skin,interval:Int(shelf.prefs.insertWait),
                                 reduced:shelf.prefs.reducedMotion)
          }
          note("分辨率、帧率、MetalFX、HDR 和性能显示位于系统「设置」的 App 页面。")
        }
      }
    }
  }

  private var branches: some View {
    ScrollView {
      VStack(spacing:6) {
        let available=shelf.index?.presetNames ?? []
        if available.isEmpty { note("当前作品没有可预设的选项。") }
        ForEach(available,id: \.self) { group in
          let labels=shelf.index?.story.theme?.choicePrompts?[group]
          let name=labels?.first ?? group
          let selected=shelf.prefs.choice(group)
          HStack(spacing:4) {
            Text(name).font(Antique.type(layout.phone ? 15:18)).lineLimit(2).minimumScaleFactor(0.66)
              .foregroundColor(Antique.ivory).frame(width:layout.width*0.25)
            ForEach([-1,0,1],id: \.self) { i in
              let caption=i < 0 ? "每次询问" : ((labels?.count==3 ? labels?[i+1] : nil) ?? (i==0 ? "第一项":"第二项"))
              Button(caption) { shelf.setChoice(group,i) }
                .buttonStyle(FileButtonStyle(skin:skin,selected:selected == i))
                .accessibilityIdentifier("default-"+group+"-"+String(i))
                .accessibilityValue(selected == i ? "已选":"未选")
            }
          }.padding(5).background(StoneBackdrop(skin:skin))
        }
        if !available.isEmpty {
          note("仅用于原作允许预设的二选一。其他选项和结局始终由你决定。上页可回到刚才的选项。")
          Button("全部恢复每次询问") { for key in available { shelf.setChoice(key,-1) } }
            .buttonStyle(FileButtonStyle(skin:skin)).frame(maxWidth:290)
        }
      }
    }
  }

  private var confirmations: some View {
    ScrollView {
      HStack(spacing:5) {
        Button("全部开启") { shelf.setAllConfirmations(true) }.accessibilityIdentifier("confirm-all")
        Button("全部关闭") { shelf.setAllConfirmations(false) }.accessibilityIdentifier("confirm-none")
      }.buttonStyle(FileButtonStyle(skin:skin))
      LazyVGrid(columns:[GridItem(.flexible(),spacing:6),GridItem(.flexible())],spacing:5) {
        ForEach(ConfirmationKind.allCases) { kind in
          toggle(kind.title,shelf.confirmBinding(kind))
        }
      }
      note("开启后，执行对应操作前会询问。关闭删除或覆盖确认后，点击存档即生效。自动保存不受影响。")
    }
  }

  @ViewBuilder
  private var character: some View {
    if speaker.isEmpty {
      note("导入含有角色语音的资源后即可调音。")
    } else {
      HStack(alignment: .top, spacing: 9) {
        ScrollView {
          LazyVStack(spacing: 1) {
            ForEach(names, id: \.self) { name in
              Button(name) { chosen = name }
                .buttonStyle(FileButtonStyle(skin: skin, selected: speaker == name))
            }
          }
        }.frame(width: max(116, layout.width * 0.23))
        ScrollView {
          VStack(spacing: 6) {
            HStack(spacing: 4) {
              Button("跟随默认") { shelf.speakerBinding(speaker).wrappedValue = nil }
                .buttonStyle(
                  FileButtonStyle(skin: skin, selected: shelf.prefs.perSpeaker[speaker] == nil))
              ForEach(VoiceLanguage.allCases) { language in
                Button(language.label) { shelf.speakerBinding(speaker).wrappedValue = language }
                  .buttonStyle(
                    FileButtonStyle(
                      skin: skin, selected: shelf.prefs.perSpeaker[speaker] == language))
              }
            }
            if let reference = shelf.index?.referenceClips[speaker] {
              HStack(spacing: 4) {
                Button("原版样音") { shelf.previewReference(reference) }
                  .accessibilityIdentifier("tuning-reference")
                  .accessibilityValue(Text(shelf.historyValue))
                Button("停止试听") { shelf.stopAudition() }
                  .accessibilityIdentifier("tuning-stop").disabled(shelf.soundingID == nil)
              }.buttonStyle(FileButtonStyle(skin: skin))
            }
            control("角色音量", shelf.gainBinding(speaker), id: "tuning-gain", endpoints: .volume,
                    commit: { shelf.previewAdjustment(for: speaker) })
            tuning(.ja)
            tuning(.zh)
            if let line = shelf.previewLine(for: speaker) {
              note(line.zh)
              if shelf.spokenID == line.id, let result = shelf.playbackNote { note(result) }
            }
            note("每种语言都可以单独调节 ±4 半音，每步 0.1 半音。调音不会改变语速，也不会生成中文配音。")
          }
        }.id(speaker)
      }
    }
  }

  private func tuning(_ language: VoiceLanguage) -> some View {
    let sample = shelf.previewLine(for: speaker)
    let ready = shelf.paths?.clips(sample?.voice, preferred: language).first?.language == language
    let binding = shelf.pitchBinding(speaker, language: language)
    return VStack(spacing: 1) {
      control(language == .ja ? "日语音高" : "中文音高", binding, -4...4, 0.1, "st",
              id: "tuning-pitch-" + language.rawValue,
              commit: { shelf.previewAdjustment(for: speaker, language: language) })
      HStack(spacing: 3) {
        Button("归零") {
          binding.wrappedValue = 0
          shelf.previewAdjustment(for: speaker, language: language)
        }
        Button("原调") {
          if let sample { shelf.play(sample, preferred: language, originalPitch: true) }
        }
        .disabled(!ready)
        Button(ready ? "试听" : "暂无录音") { if let sample { shelf.play(sample, preferred: language) } }
          .disabled(!ready)
      }.buttonStyle(SlateButtonStyle())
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

  private func toggle(_ label: String, _ binding: Binding<Bool>) -> some View {
    HStack(spacing: 5) {
      Text(label).font(Antique.type(layout.phone ? 15 : 17))
        .foregroundColor(.white).lineLimit(2).minimumScaleFactor(0.73)
      Spacer(minLength: 0)
      Button(binding.wrappedValue ? "开" : "关") { binding.wrappedValue.toggle() }
        .buttonStyle(SlateButtonStyle(active: binding.wrappedValue))
        .frame(width: 65).accessibilityLabel(label)
        .accessibilityValue(binding.wrappedValue ? "开" : "关")
    }.padding(.horizontal, 9).frame(minHeight: 48)
      .background(BrassBackdrop(skin: skin)).modifier(Beveled(metallic: true))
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
    case "ms": display = value == 0 ? "立即" : value >= 500 ? String(format:"%.2fs",value/1000) : String(Int(value))+"ms"
    case "×": display = shelf.prefs.rateLabel
    case "st": display = String(format: "%+.1f", value)
    default: display = "\(Int((value*100).rounded()))%"
    }
    let indicator = VStack(spacing: 0) {
      Text(label).font(Antique.type(layout.phone ? 14 : 16))
        .lineLimit(1).minimumScaleFactor(0.67)
      HStack(spacing: 3) {
        if let reference {
          Image(systemName: shelf.soundingID == "!" + reference.key ? "speaker.wave.2.fill" : "play.fill")
            .font(.system(size: 11)).foregroundColor(Antique.gilt)
        }
        Text(display).font(.system(size: 13, weight: .medium, design: .monospaced))
          .lineLimit(1).minimumScaleFactor(0.75)
          .accessibilityIdentifier(identifier + "-value")
      }
    }
    .foregroundColor(.white).shadow(color: .black, radius: 0.6, x: 1, y: 1)
    .padding(.horizontal, 3)
    .frame(maxWidth: .infinity, minHeight: 46)
    .background(BrassBackdrop(skin: skin)).contentShape(Rectangle())
    let heading = Group {
      if let reference, let channel = reference.sampleChannel {
        Button { shelf.previewReference(reference) } label: { indicator }
          .buttonStyle(.plain)
          .accessibilityLabel("试听" + label + "原版样音")
          .accessibilityIdentifier("reference-play-\(channel)")
          .accessibilityValue(Text(shelf.historyValue.isEmpty ? display : shelf.historyValue))
      } else {
        indicator
      }
    }
    let slider = SettingSlider(label: label, identifier: identifier, value: binding,
                               bounds: bounds, step: step, endpoints: endpoints, commit: commit)
      .tint(Antique.gilt)
    // The menu canvas is at least 568 points wide. Budget 242 per column,
    // preserving both 44-point endpoints and the live level on narrow phones.
    return HStack(spacing: 4) {
      heading.frame(width: layout.phone ? 80 : 114)
      slider
    }
    .padding(.trailing, 4)
    .background {
      if let field = skin.crop("settings2", 200, 185, 360, 36) {
        Image(uiImage: field).resizable()
      } else {
        Antique.deep
      }
    }
    .modifier(Beveled(metallic: true))
  }
}

/// Menu sprites are independent of the reader. Restart an interrupted sample
/// when the interval changes and release the task when leaving this panel.
@MainActor
private struct SettingsSpeedPreview: View {
  let skin: ClassicSkin
  let interval: Int
  let reduced: Bool
  @EnvironmentObject private var shelf: Shelf
  @Environment(\.accessibilityReduceMotion) private var accessibilityReduced
  @State private var frame = 1
  @State private var ticket = 0
  private var automatic: Bool { !reduced && !accessibilityReduced }
  private var request: String { "\(interval)-\(ticket)-\(automatic)-\(shelf.foreground)" }
  var body: some View {
    VStack(spacing:4) {
      if let source = skin.image("speedSample\(frame)") {
        Image(uiImage:source).resizable().scaledToFit()
          .frame(maxWidth:275,maxHeight:154).modifier(Beveled(metallic:true))
          .accessibilityElement(children:.ignore)
          .accessibilityLabel("预览帧 \(frame)")
          .accessibilityIdentifier("settings-speed-frame")
      }
      Button(automatic ? "重播预览" : "下一帧") {
        if automatic { ticket += 1 } else { frame = frame % 5 + 1 }
      }.buttonStyle(SlateButtonStyle()).frame(minHeight:44)
       .accessibilityIdentifier("settings-speed-replay")
    }
    .task(id:request) {
      guard automatic, shelf.foreground else { return }
      frame=1
      for n in 2...5 {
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
  @EnvironmentObject private var shelf:Shelf
  let line:Dialogue
  let sequence:FrameSequence
  @State private var sample:Int?
  @State private var run=0
  var body:some View {
    VStack {
      GalleryImage(specification:FrameSpec(line,flags:shelf.engine?.cursor.flags ?? [:],step:sample),
                   thumbnail:false)
        .aspectRatio(shelf.canvas.aspect,contentMode:.fit)
      Button("按当前间隔预览") { run+=1 }
        .buttonStyle(SlateButtonStyle()).disabled(sample != nil)
    }
    .task(id:run) {
      guard run>0 else { return }
      defer { sample=nil }
      for (i,step) in sequence.steps.enumerated() {
        guard !Task.isCancelled else { return }
        sample=i
        let duration=Double(step.milliseconds)*shelf.prefs.insertWait/1000
        do { try await Task.sleep(nanoseconds:UInt64(duration*1_000_000)) } catch { return }
      }
    }
  }
}

