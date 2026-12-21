import SwiftUI

@MainActor
struct PreferencesPanel: View {
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        Form {
            reading
            sound
            controls
            if let switches = shelf.index?.story.toggles, !switches.isEmpty {
                Section {
                    ForEach(switches) { option in
                        Toggle(option.label, isOn: shelf.flagBinding(option))
                    }
                } header: { Text("剧情设置") }
                footer: { Text("从头开始或从目录进入章节时生效。读取存档会恢复存档中的设置。") }
                .listRowBackground(Steel.panel)
            }
        }
        .scrollContentBackground(.hidden).background(Steel.ink)
    }

    @ViewBuilder
    private var reading: some View {
        Section {
            if shelf.index?.hasJapanese == true {
                Picker("字幕语言", selection: shelf.bind(\.subtitles)) {
                    ForEach(SubtitleLanguage.allCases) { language in
                        Text(language.label).tag(language)
                    }
                }.pickerStyle(.segmented).accessibilityIdentifier("language-selector")
                if let index = shelf.index, index.sourceCount < index.positions.count {
                    Text("日文文本覆盖 \(index.sourceCount) / \(index.positions.count) 句。其余台词显示中文。")
                        .font(.footnote).foregroundColor(Steel.silver)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                LabeledContent("字幕语言", value: "简体中文")
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("阅读字号  \(Int(shelf.prefs.textSize)) pt").font(.callout)
                Slider(value: shelf.bind(\.textSize), in: 16 ... 32, step: 1)
                    .accessibilityLabel("阅读字号")
                Text("月光穿过林间，落在铠甲上。")
                    .font(.system(size: shelf.prefs.textSize, design: .serif))
                    .foregroundColor(Steel.ivory)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Steel.ink.opacity(shelf.prefs.opacity), in: RoundedRectangle(cornerRadius: 8))
            }.padding(.vertical, 6)
            percent("横屏对话框不透明度", \.opacity, range: 0.6 ... 1)
            VStack(alignment: .leading, spacing: 5) {
                Text("自动阅读速度  " + String(format: "%.1f ×", shelf.prefs.speed))
                Slider(value: shelf.bind(\.speed), in: 0.5 ... 2.0, step: 0.1)
                    .accessibilityLabel("自动阅读速度")
            }.font(.callout).padding(.vertical, 4)
        } header: { Text("文字与阅读") }
        footer: { Text("自动阅读会等当前语音结束，并在需要选择时暂停。") }
        .listRowBackground(Steel.panel)
    }

    @ViewBuilder
    private var sound: some View {
        Section {
            Picker("默认配音", selection: shelf.bind(\.voice)) {
                ForEach(VoiceLanguage.allCases) { language in Text(language.label).tag(language) }
            }
            if let index = shelf.index, !index.speechKeys.isEmpty {
                LabeledContent("本机中文配音", value: "\(index.chineseClips.count) / \(index.speechKeys.count) 句")
                    .font(.footnote).foregroundColor(Steel.silver)
            }
            if shelf.index?.speakers.isEmpty == false {
                NavigationLink {
                    SpeakerPanel().navigationTitle("角色配音")
                } label: {
                    Label("角色语言与音调", systemImage: "waveform")
                }
            }
            percent("配音", \.volume)
            percent("背景音乐", \.musicVolume)
            percent("音效", \.effectVolume)
        } header: { Text("声音") }
        footer: { Text("中文配音包独立导入。缺少中文录音时，该句将播放日语原声，并使用该角色的日语音调。") }
        .listRowBackground(Steel.panel)
    }

    @ViewBuilder
    private var controls: some View {
        Section {
            Toggle("上滑查阅历史，下滑隐藏文字", isOn: shelf.bind(\.swipes))
            Toggle("双击画面切换自动阅读", isOn: shelf.bind(\.doubleTapAuto))
            Toggle("长按画面快进", isOn: shelf.bind(\.holdSkip))
            if shelf.prefs.holdSkip {
                Toggle("允许跳过未读台词", isOn: shelf.bind(\.skipUnread))
            }
            Toggle("轻触反馈", isOn: shelf.bind(\.haptics))
            Toggle("减少动态效果", isOn: shelf.bind(\.reducedMotion))
        } header: { Text("操作") }
        footer: { Text("单击画面或文字继续阅读。隐藏文字后可以双指缩放和拖动画面，轻点恢复。外接键盘支持空格前进、A 自动、H 历史、R 重听。") }
        .listRowBackground(Steel.panel)
    }

    private func percent(_ label: String, _ key: WritableKeyPath<Preferences, Double>,
                         range: ClosedRange<Double> = 0 ... 1) -> some View {
        let binding = shelf.bind(key)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text("\(Int((binding.wrappedValue * 100).rounded()))%")
                    .monospacedDigit().foregroundColor(Steel.silver)
            }
            Slider(value: binding, in: range, step: 0.01)
                .accessibilityLabel(label)
        }
        .font(.callout).padding(.vertical, 4)
    }
}

@MainActor
struct SpeakerPanel: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var query = ""

    private var names: [String] {
        let current = shelf.line?.audioIdentity
        var speakers = shelf.index?.speakers ?? []
        if let current, let pos = speakers.firstIndex(of: current) {
            speakers.remove(at: pos)
            speakers.insert(current, at: 0)
        }
        return speakers.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            Section {
                Picker("默认配音", selection: shelf.bind(\.voice)) {
                    ForEach(VoiceLanguage.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            } footer: {
                Text("选择角色，独立调整中、日语配音的音高。没有中文配音的台词会自动回退日语。")
            }.listRowBackground(Steel.panel)
            Section {
                ForEach(names, id: \.self) { speaker in
                    NavigationLink {
                        VoiceInspector(speaker: speaker).navigationTitle(speaker)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: shelf.line?.audioIdentity == speaker ? "waveform" : "person")
                                .foregroundColor(Steel.gold).frame(width: 24)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(speaker).font(.headline)
                                if shelf.index?.chineseSamples[speaker] != nil {
                                    Text("可试听中文").font(.caption).foregroundColor(Steel.gold)
                                }
                                let zh = shelf.prefs.pitch(for: speaker, language: .zh)
                                let ja = shelf.prefs.pitch(for: speaker, language: .ja)
                                if zh != 0 || ja != 0 {
                                    Text(String(format: "中 %+.1f   日 %+.1f", zh, ja))
                                        .font(.caption.monospacedDigit()).foregroundColor(Steel.silver)
                                }
                            }
                            Spacer(minLength: 4)
                            Text(shelf.prefs.perSpeaker[speaker]?.label ?? "跟随默认")
                                .font(.footnote).foregroundColor(Steel.silver)
                        }.frame(minHeight: 44)
                    }
                }
            }.listRowBackground(Steel.panel)
        }
        .scrollContentBackground(.hidden).background(Steel.ink)
        .searchable(text: $query, prompt: "查找角色")
    }
}

@MainActor
private struct VoiceInspector: View {
    @EnvironmentObject private var shelf: Shelf
    let speaker: String

    var body: some View {
        let sample = shelf.previewLine(for: speaker)
        return ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                Eyebrow(text: "角色配音")
                Picker("角色配音", selection: shelf.speakerBinding(speaker)) {
                    Text("跟随默认").tag(VoiceLanguage?.none)
                    ForEach(VoiceLanguage.allCases) { language in
                        Text(language.label).tag(Optional(language))
                    }
                }.pickerStyle(.segmented)
                if let sample {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(text: "试听台词")
                        Text(sample.zh).font(.system(size: 17, design: .serif))
                            .foregroundColor(Steel.ivory).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                        if shelf.spokenID == sample.id, let note = shelf.playbackNote {
                            Text(note).font(.footnote).foregroundColor(Steel.scarlet)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(15)
                    .modifier(PanelSurface())
                }
                tuning(.zh, sample: sample)
                tuning(.ja, sample: sample)
                Text("调整范围为 −4 到 +4 半音，步进 0.1 半音。语速保持不变。设置仅影响所选角色和语言，下一次播放时生效。")
                    .font(.footnote).foregroundColor(Steel.silver)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
        .background(Steel.ink)
    }

    private func tuning(_ language: VoiceLanguage, sample: Dialogue?) -> some View {
        let setting = shelf.pitchBinding(speaker, language: language)
        let clips = shelf.paths?.clips(sample?.voice, preferred: language) ?? []
        let exact = clips.first?.language == language
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(language.label).font(.headline).foregroundColor(Steel.ivory)
                Spacer()
                Text(String(format: "%+.1f 半音", setting.wrappedValue))
                    .font(.callout.monospacedDigit()).foregroundColor(Steel.gold)
                ToolButton(icon: "arrow.counterclockwise", label: "重置\(language.label)音高") {
                    setting.wrappedValue = 0
                }
            }
            HStack(spacing: 0) {
                ToolButton(icon: "minus", label: "降低 0.1 半音") { setting.wrappedValue -= 0.1 }
                Slider(value: setting, in: -4 ... 4, step: 0.1)
                    .accessibilityLabel("\(language.label)音高")
                ToolButton(icon: "plus", label: "升高 0.1 半音") { setting.wrappedValue += 0.1 }
            }
            if let sample, exact {
                HStack(spacing: 8) {
                    ValueButton(title: "A 原调", icon: "play.fill") {
                        shelf.play(sample, preferred: language, originalPitch: true)
                    }
                    ValueButton(title: "B 调整后", icon: "waveform", primary: true) {
                        shelf.play(sample, preferred: language)
                    }
                }
            } else {
                Text("这句还没有\(language.label)，可先保存音调设置。")
                    .font(.footnote).foregroundColor(Steel.silver)
            }
        }
        .padding(15).modifier(PanelSurface())
    }
}
