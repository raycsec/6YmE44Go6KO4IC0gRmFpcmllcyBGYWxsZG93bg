import SwiftUI

@MainActor
struct ClassicReader: View {
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let wide = size.width > size.height * 1.08
            let strip = wide || shelf.hidden || shelf.stopped
            ZStack(alignment: .top) {
                StoneBackdrop(skin: skin).ignoresSafeArea()
                if strip {
                    PictureStage().frame(width: size.width, height: size.height)
                }
                if shelf.stopped {
                    ClassicDecisions(skin: skin)
                } else if !shelf.hidden {
                    if wide { landscape(size) }
                    else { portrait(size) }
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .onDisappear { shelf.stopPace() }
    }

    private func landscape(_ size: CGSize) -> some View {
        let dock = (size.width * 0.19375).clamped(to: 116 ... 248)
        let tall = size.height >= 354
        let target = max(44 * (tall ? 3.0 : 2.0), size.height * 0.237)
        let height: CGFloat = min(size.height * 0.52, target)
        return VStack(spacing: 0) {
            HStack {
                chapterBadge
                Spacer()
                if shelf.pace != .manual {
                    Text(shelf.pace == .automatic ? "自动阅读" : "快进")
                        .font(Antique.type(14)).foregroundColor(Antique.ivory)
                        .padding(9).background(Antique.night.opacity(0.82))
                        .modifier(Beveled(metallic: true))
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 5) {
                ClassicDialogue(skin: skin, portrait: false)
                    .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                ClassicDock(portrait: false, tall: tall)
                    .frame(width: dock)
            }
            .padding(.bottom, max(3, size.height * 0.024))
        }
        .padding(.leading, size.width * 0.03125)
        .padding(.trailing, size.width * 0.0125)
    }

    private func portrait(_ size: CGSize) -> some View {
        let area = size.height - 145
        let height = min(size.width * 9 / 16, area * 0.66)
        let rendered = shelf.line?.bg?.clean != nil || shelf.line?.layers?.isEmpty == false
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                chapterBadge
                Spacer(minLength: 4)
                if let scene = shelf.scene {
                    Text(scene.title(in: shelf.prefs.subtitles)).font(Antique.type(15))
                        .foregroundColor(Antique.ivory).lineLimit(1).minimumScaleFactor(0.72)
                }
            }
            .padding(.horizontal, 11)
            PictureStage()
                .frame(width: size.width, height: rendered ? height : area * 0.54)
            ClassicDialogue(skin: skin, portrait: true)
                .frame(maxHeight: .infinity)
            ClassicDock(portrait: true, tall: true)
                .padding(.horizontal, 8).padding(.bottom, 4)
        }
    }

    private var chapterBadge: some View {
        Button { shelf.show(.library) } label: {
            HStack(spacing: 7) {
                if let place = shelf.line?.place?.clean {
                    Text(place).font(Antique.type(15)).lineLimit(1)
                } else {
                    Image(systemName: "list.bullet")
                }
                if let scene = shelf.scene {
                    let row = (shelf.engine?.currentRow ?? 0) + 1
                    Text("\(row) / \(scene.lines.count)").font(.caption.monospacedDigit()).lineLimit(1)
                }
            }
            .foregroundColor(Antique.ivory)
            .padding(.horizontal, 12)
            .frame(height: 31)
            .background(Antique.night.opacity(0.79))
            .modifier(Beveled(metallic: true))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("章节目录")
    }
}

@MainActor
private struct ClassicDialogue: View {
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin
    let portrait: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let line = shelf.line {
                header(line)
                GeometryReader { geo in
                    ScrollView(showsIndicators: true) {
                        Button { shelf.advance() } label: {
                            text(line)
                                .frame(maxWidth: .infinity, minHeight: max(8, geo.size.height - 2),
                                       alignment: .topLeading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.space, modifiers: [])
                        .accessibilityLabel(line.primary(in: shelf.prefs.subtitles))
                        .accessibilityValue(line.secondary(in: shelf.prefs.subtitles) ?? "")
                        .accessibilityIdentifier("next-line")
                    }
                    .id(shelf.page)
                }
            }
        }
        .background(StoneBackdrop(skin: skin, opacity: portrait ? 1 : shelf.prefs.opacity))
        .overlay(alignment: .top) { Antique.gilt.opacity(0.7).frame(height: 1) }
        .overlay(alignment: .bottom) { Antique.gilt.opacity(0.45).frame(height: 1) }
        .shadow(color: Color.black.opacity(0.74), radius: 2, x: 1, y: 1)
    }

    private func header(_ line: Dialogue) -> some View {
        let text = line.speaker(in: shelf.prefs.subtitles)
        return HStack(spacing: 9) {
            GoldScript(text: text.isEmpty ? "旁白" : text, size: portrait ? 20 : 17, spacing: 2)
            Spacer(minLength: 4)
            if portrait && shelf.pace != .manual {
                Text(shelf.pace == .automatic ? "自动" : "快进")
                    .font(.caption).foregroundColor(Antique.gilt)
            }
            if line.voice?.clean != nil {
                if shelf.spokenID == line.id, let current = shelf.playback {
                    Text(current.language == current.requested ? current.language.label : "暂无中文 · 日语原声")
                        .font(.caption).foregroundColor(Antique.ivory)
                        .minimumScaleFactor(0.74).lineLimit(1)
                } else if shelf.spokenID == line.id && shelf.pace != .skip {
                    Text(shelf.prefs.volume == 0 ? "静音" : "缺少语音").font(.caption).foregroundColor(Antique.ivory)
                }
                ToolButton(icon: "speaker.wave.2", label: "重播") { shelf.replay() }
                    .keyboardShortcut("r", modifiers: [])
            } else {
                Image(systemName: "chevron.forward").font(.caption).foregroundColor(Antique.gilt)
                    .padding(.trailing, 9)
            }
        }
        .frame(height: portrait || line.voice?.clean != nil ? 44 : 32)
        .padding(.leading, portrait ? 18 : 13).padding(.trailing, 4)
    }

    private func text(_ line: Dialogue) -> some View {
        let size = CGFloat(shelf.prefs.textSize)
        let point = portrait ? size : max(16, size * 0.9)
        return VStack(alignment: .leading, spacing: 9) {
            Text(line.primary(in: shelf.prefs.subtitles))
                .font(.system(size: point, design: .serif))
                .lineSpacing(portrait ? 7 : 4)
                .fixedSize(horizontal: false, vertical: true)
            if let japanese = line.secondary(in: shelf.prefs.subtitles) {
                Text(japanese)
                    .font(.system(size: max(14, point * 0.85), design: .serif))
                    .foregroundColor(Antique.ivory.opacity(0.88))
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundColor(.white)
        .multilineTextAlignment(.leading)
        .shadow(color: .black, radius: 0.5, x: 0.9, y: 1)
        .padding(.horizontal, portrait ? 18 : 13)
        .padding(.bottom, 9)
    }
}

@MainActor
private struct ClassicDock: View {
    @EnvironmentObject private var shelf: Shelf
    let portrait: Bool
    let tall: Bool

    var body: some View {
        VStack(spacing: 0) {
            if portrait {
                HStack(spacing: 1) {
                    store
                    load
                    automatic
                    history
                }
                HStack(spacing: 1) {
                    conceal
                    Button("设定") { shelf.show(.settings) }
                    menu
                    Button("下一句") { shelf.advance() }
                }
            } else {
                if tall { HStack(spacing: 1) { store; load } }
                HStack(spacing: 1) { automatic; history }
                HStack(spacing: 1) { conceal; menu }
            }
        }
        .buttonStyle(SlateButtonStyle())
        .background(Antique.night.opacity(portrait ? 0.5 : 0.08))
    }

    private var store: some View {
        Button("存档") { shelf.showSlots(writing: true) }
            .accessibilityIdentifier("classic-save")
    }

    private var load: some View {
        Button("读取") { shelf.showSlots(writing: false) }
            .accessibilityIdentifier("classic-load")
    }

    private var automatic: some View {
        Button(shelf.pace == .automatic ? "暂停" : "自动") { shelf.toggleAutomatic() }
            .buttonStyle(SlateButtonStyle(active: shelf.pace == .automatic))
            .keyboardShortcut("a", modifiers: [])
    }

    private var history: some View {
        Button("回看") { shelf.show(.history) }
            .keyboardShortcut("h", modifiers: [])
    }

    private var conceal: some View {
        Button("隐藏") { shelf.toggleHidden() }
    }

    private var menu: some View {
        Button("菜单") { shelf.show(.menu) }.accessibilityIdentifier("reader-menu")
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
                                Button { shelf.advance(offset) } label: {
                                    ClassicChoiceStrip(skin: skin, number: offset + 1,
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
                            GoldScript(text: shelf.engine?.cursor.unavailable == true ? "到达未收录章节" : "本段结束",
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
