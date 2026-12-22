import SwiftUI

private extension ReaderMargins.Action {
    var caption: String {
        ["存档", "读档", "隐藏", "存图", "自动", "回看", "菜单", "下页", "隐字", "上页", "倍速"][rawValue]
    }
    var key: String {
        ["dock_save", "dock_load", "dock_cut", "dock_picture",
         "dock_auto", "dock_back", "blue", "dock_jump", "dock_cut", "dock_back", "dock_auto"][rawValue]
    }
    var identifier: String {
        ["classic-save", "classic-load", "hide", "export-png",
         "automatic", "history", "reader-menu", "next-line", "toggle-dialogue", "previous-line", "playback-rate"][rawValue]
    }
}

struct Chamfer: Shape {
    func path(in r: CGRect) -> Path {
        let d = min(4, min(r.width, r.height) / 6)
        var p = Path()
        p.addLines([
            CGPoint(x:r.minX+d, y:r.minY), CGPoint(x:r.maxX-d, y:r.minY),
            CGPoint(x:r.maxX, y:r.minY+d), CGPoint(x:r.maxX, y:r.maxY-d),
            CGPoint(x:r.maxX-d, y:r.maxY), CGPoint(x:r.minX+d, y:r.maxY),
            CGPoint(x:r.minX, y:r.maxY-d), CGPoint(x:r.minX, y:r.minY+d)])
        p.closeSubpath()
        return p
    }
}

struct BorderKeyStyle: ButtonStyle {
    let skin: ClassicSkin
    let key: String
    let size: CGSize
    let active: Bool
    let gold: Bool
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        let lit = active || down || gold
        let state = !enabled ? 3 : (down ? 2 : (active ? 1 : 0))
        return configuration.label
            .font(Antique.type(size.width < 58 ? 15 : size.width < 82 ? 16 : size.width < 110 ? 18 : 21))
            .lineLimit(1).minimumScaleFactor(0.78)
            .foregroundColor(lit ? Antique.ivory : Color(red: 0.055, green: 0.08, blue: 0.15))
            .shadow(color: lit ? .black : .white.opacity(0.85), radius: 0.4, x: 0.6, y: 1)
            .frame(width: size.width - 2, height: size.height - 6)
            .background {
                if gold {
                    BrassBackdrop(skin: skin)
                } else if let sheet = skin.image(key)?.cgImage {
                    let w = sheet.width / 4
                    let tip = max(3, w / 8)
                    HStack(spacing: 0) {
                        if let l = skin.crop(key, state * w, 0, tip, sheet.height) {
                            Image(uiImage: l).resizable()
                        }
                        if let r = skin.crop(key, (state+1)*w-tip, 0, tip, sheet.height) {
                            Image(uiImage: r).resizable()
                        }
                    }
                } else {
                    lit ? Antique.indigo : Color(red: 0.54, green: 0.64, blue: 0.77)
                }
            }
            .modifier(Beveled(metallic: gold, inset: down))
            .clipShape(Chamfer())
            .overlay(Chamfer().stroke(Antique.gilt.opacity(0.7), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
            .opacity(enabled ? 1 : 0.58)
            .brightness(down ? 0.18 : 0)
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
    }
}

struct OriginalTrim: View {
    let skin: ClassicSkin
    let margins: ReaderMargins
    var body: some View {
        ZStack {
            Antique.night
            if let image = skin.stone {
                Image(uiImage: image).resizable(resizingMode: .tile)
            }
            LinearGradient(colors: [.black.opacity(0.6), .clear, .black.opacity(0.6)],
                           startPoint: .leading, endPoint: .trailing)
            Rectangle().stroke(Antique.bronze, lineWidth: 3.5)
                .frame(width: margins.scene.width + 3.5, height: margins.scene.height + 3.5)
                .overlay(Rectangle().stroke(Antique.gilt, lineWidth: 0.9))
                .position(x: margins.scene.midX, y: margins.scene.midY)
            let bars = margins.trimRects
            ForEach(bars.indices, id: \.self) { i in
                let bar = bars[i]
                ZStack {
                    LinearGradient(colors:[.clear,Antique.gilt,.clear], startPoint:.top,endPoint:.bottom)
                        .frame(width:1, height:bar.height)
                    ForEach(-1...1, id: \.self) { mark in
                        Rectangle().fill(mark == 0 ? Antique.night : Antique.bronze)
                            .overlay(Rectangle().stroke(Antique.gilt,lineWidth:1))
                            .frame(width:mark == 0 ? 10 : 5, height:mark == 0 ? 10 : 5)
                            .rotationEffect(.degrees(45)).offset(y:CGFloat(mark) * bar.height * 0.31)
                    }
                }
                .position(x:bar.midX, y:bar.midY)
            }
        }
        .frame(width: margins.base.screen.width, height: margins.base.screen.height)
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

@MainActor
struct OutsideControls: View {
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin
    let margins: ReaderMargins
    @State private var expanded = false
    private var compact:Bool { !shelf.prefs.pinCommandBar && !expanded }

    var body: some View {
        ZStack {
            if shelf.hidden {
                ForEach(margins.gutter.indices, id: \.self) { i in
                    let square = margins.gutter[i]
                    Color.clear.frame(width: square.width, height: square.height)
                        .contentShape(Rectangle())
                        .gesture(LongPressGesture(minimumDuration: 0.5).exclusively(before: TapGesture())
                            .onEnded { value in
                                switch value {
                                case .first: shelf.exportOriginal()
                                case .second: shelf.toggleHidden()
                                }
                            })
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("显示控制栏，长按存图")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { shelf.toggleHidden() }
                        .accessibilityAction(named: "保存原图") { shelf.exportOriginal() }
                        .position(x: square.midX, y: square.midY)
                }
            } else {
                ForEach(ReaderMargins.Action.allCases) { id in
                    if let square = margins.commands[id] {
                        if compact && id == .menu {
                            Button("展开") { expanded=true }
                                .buttonStyle(BorderKeyStyle(skin:skin,key:"blue",size:square.size,
                                                            active:false,gold:true))
                                .accessibilityIdentifier("expand-dock")
                                .position(x:square.midX,y:square.midY)
                        } else if !compact || id == .turn || id == .previous || (id == .auto && shelf.pace != .manual) {
                            edgeButton(id,square)
                        }
                    }
                }
                if let location = margins.location, let place = shelf.line?.place?.clean {
                    locationTag(place, square:location)
                }
                if !shelf.dialogueHidden, let speaker = margins.speaker {
                    nameplate(speaker)
                }
                if let text = margins.text, !shelf.textConcealed {
                    TextPlate(size: text.size, vertical: margins.sideText, compact: margins.sideText,
                              identifier: margins.commands[.history] == nil ? "history" : "subtitle-text",
                              alignTop:true, swipeRegion:SwipeRegion(text,in:margins.base.screen))
                        .background(Antique.night.opacity(shelf.prefs.frameOpacity * 0.56))
                        .overlay(alignment: .top) {
                            Antique.gilt.opacity(0.72 * shelf.prefs.borderOpacity)
                                .frame(height: 0.7).allowsHitTesting(false)
                        }
                        .overlay(alignment: .bottom) {
                            if margins.sideText {
                                Antique.gilt.opacity(0.72 * shelf.prefs.borderOpacity)
                                    .frame(height: 0.7).allowsHitTesting(false)
                            }
                        }
                        .position(x: text.midX, y: text.midY)
                } else if let text = margins.text, shelf.dialogueHidden {
                    Button("显字") { shelf.toggleDialogue() }
                        .buttonStyle(BorderKeyStyle(skin:skin, key:"dock_cut",
                            size: CGSize(width:min(118,text.width), height:min(text.height,62)),
                            active:true, gold:true))
                        .accessibilityIdentifier("restore-dialogue")
                        .position(x:text.midX, y:text.midY)
                }
            }
        }
        .frame(width: margins.base.screen.width, height: margins.base.screen.height)
        .onChange(of:shelf.page) { _ in expanded=false }
        .task(id:expanded) {
            guard expanded else { return }
            do { try await Task.sleep(nanoseconds:6_000_000_000) } catch { return }
            if !Task.isCancelled { expanded=false }
        }
    }

    private func locationTag(_ place: String, square: CGRect) -> some View {
        Group {
            if margins.sideText {
                let text = place.replacingOccurrences(of: " · ", with: " ")
                Text(text.map(String.init).joined(separator:"\n"))
                    .font(Antique.type(13)).lineSpacing(0)
                    .multilineTextAlignment(.center).minimumScaleFactor(0.61)
                    .foregroundColor(Antique.gilt)
            } else {
                GoldScript(text:place, size:19, spacing:2)
            }
        }
        .frame(width:square.width, height:square.height)
        .accessibilityLabel(place).allowsHitTesting(false)
        .position(x:square.midX, y:square.midY)
    }

    private func nameplate(_ rect: CGRect) -> some View {
        let name = shelf.line?.speaker(in: shelf.prefs.subtitles) ?? ""
        let available = shelf.line?.voice?.clean != nil
        let side = margins.sideText
        return Button {
            if available { shelf.replay() } else { shelf.show(.history) }
        } label: {
            VStack(spacing: 1) {
                Text(name.clean ?? "旁白")
                    .font(Antique.type(side ? 15 : 20))
                    .multilineTextAlignment(.center)
                    .lineLimit(side ? 2 : 1).minimumScaleFactor(0.68)
                if available {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill").font(.system(size: side ? 12 : 15))
                        Text("重播").font(Antique.type(side ? 15 : 18))
                    }
                    .foregroundColor(Antique.ivory)
                }
            }
            .foregroundColor(Antique.gilt)
            .padding(.horizontal,3)
            .frame(width: rect.width, height: rect.height)
            .background(LinearGradient(colors: [.black.opacity(0.4),Antique.bronze.opacity(0.35)],
                                       startPoint: .top, endPoint: .bottom).clipShape(Chamfer()))
            .overlay(Chamfer().stroke(Antique.gilt.opacity((available ? 0.85 : 0.28) * shelf.prefs.borderOpacity),lineWidth:1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).keyboardShortcut("r",modifiers:[])
        .accessibilityLabel((name.clean ?? "旁白") + (available ? "，重播配音" : "，台词回看"))
        .accessibilityIdentifier(available ? "replay" : "speaker-history")
        .position(x:rect.midX,y:rect.midY)
    }

    private func edgeButton(_ id: ReaderMargins.Action, _ square: CGRect) -> some View {
        let running = id == .auto && shelf.pace != .manual
        let label = id == .rate ? shelf.prefs.rateLabel : (running ? "暂停" : (id == .dialogue && shelf.dialogueHidden ? "显字" : id.caption))
        let speech = shelf.line?.primary(in: shelf.prefs.subtitles) ?? ""
        return Button {
            switch id {
            case .save: shelf.showSlots(writing:true)
            case .load: shelf.showSlots(writing:false)
            case .hide: shelf.toggleHidden()
            case .export: shelf.exportOriginal()
            case .auto:
                if running { shelf.stopPace() } else { shelf.toggleAutomatic() }
            case .history: shelf.show(.history)
            case .menu: shelf.show(.menu)
            case .turn: shelf.advance()
            case .dialogue: shelf.toggleDialogue()
            case .previous: shelf.previousPage()
            case .rate: shelf.cycleSpeed()
            }
        } label: {
            HStack(spacing: 3) {
                if id == .previous && square.width > 56 {
                    Image(systemName: "arrowtriangle.left.fill").font(.system(size: 8))
                }
                Text(label)
                if id == .turn && square.width > 56 {
                    Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8))
                }
            }
        }
        .buttonStyle(BorderKeyStyle(skin: skin, key: id.key, size: square.size,
                                    active: running || (id == .dialogue && shelf.dialogueHidden), gold: id == .turn || id == .previous))
        .disabled((id == .export && shelf.exporting) || (id == .previous && !shelf.canGoBack))
        .accessibilityIdentifier(id.identifier)
        .opacity(shelf.prefs.buttonsOpacity)
        .accessibilityLabel(id == .turn ? "下页，" + speech : (id == .rate ? "语音与自动播放倍速" : label))
        .accessibilityValue(id == .rate ? shelf.rateDescription : "")
        .position(x: square.midX, y: square.midY)
    }
}
