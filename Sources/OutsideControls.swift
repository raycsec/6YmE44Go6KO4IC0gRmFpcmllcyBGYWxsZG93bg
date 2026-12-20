import SwiftUI

private extension ReaderMargins.Action {
    var caption: String {
        ["存档", "读档", "隐藏", "存图", "自动", "回看", "菜单", "下页"][rawValue]
    }
    var key: String {
        ["dock_save", "dock_load", "dock_cut", "dock_picture",
         "dock_auto", "dock_back", "blue", "dock_jump"][rawValue]
    }
    var identifier: String {
        ["classic-save", "classic-load", "hide", "export-png",
         "automatic", "history", "reader-menu", "next-line"][rawValue]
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
            .font(Antique.type(size.width < 58 ? 15 : size.width < 82 ? 16 : 18))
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
            if margins.base.dock == .sides && !margins.sideText {
                ForEach(0..<2, id: \.self) { edge in
                    ZStack {
                        LinearGradient(colors:[.clear,Antique.gilt,.clear], startPoint:.top,endPoint:.bottom)
                            .frame(width:1,height:153)
                        ForEach(-1...1, id: \.self) { mark in
                            Rectangle().fill(mark == 0 ? Antique.night : Antique.bronze)
                                .overlay(Rectangle().stroke(Antique.gilt,lineWidth:1))
                                .frame(width:mark == 0 ? 10 : 5,height:mark == 0 ? 10 : 5)
                                .rotationEffect(.degrees(45)).offset(y:CGFloat(mark)*51)
                        }
                    }
                    .position(x: edge == 0 ? margins.scene.minX * 0.71 :
                                margins.base.screen.width - margins.scene.minX * 0.71,
                              y: margins.base.screen.height * 0.5)
                }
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
                        edgeButton(id, square)
                    }
                }
                if let location = margins.location, let place = shelf.line?.place?.clean {
                    locationTag(place, square:location)
                }
                if let speaker = margins.speaker {
                    nameplate(speaker)
                }
                if let text = margins.text {
                    TextPlate(size: text.size, vertical: margins.sideText, compact: margins.sideText)
                        .overlay(alignment: .top) {
                            if margins.sideText { Antique.gilt.opacity(0.72).frame(height: 0.7) }
                        }
                        .overlay(alignment: .bottom) {
                            if margins.sideText { Antique.gilt.opacity(0.72).frame(height: 0.7) }
                        }
                        .position(x: text.midX, y: text.midY)
                }
            }
        }
        .frame(width: margins.base.screen.width, height: margins.base.screen.height)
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
        return Button {
            if available { shelf.replay() } else { shelf.show(.history) }
        } label: {
            VStack(spacing: 1) {
                Text(name.clean ?? "旁白")
                    .font(Antique.type(margins.sideText ? 15 : 18))
                    .multilineTextAlignment(.center)
                    .lineLimit(2).minimumScaleFactor(0.66)
                if available {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill").font(.system(size: 8))
                        Text(shelf.playback?.language == .ja && shelf.currentVoice == .zh ?
                             "日语原声" : "重播").font(Antique.type(11))
                    }
                }
            }
            .foregroundColor(Antique.gilt)
            .frame(width:rect.width, height:rect.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain).keyboardShortcut("r",modifiers:[])
        .accessibilityIdentifier("replay")
        .position(x:rect.midX,y:rect.midY)
    }

    private func edgeButton(_ id: ReaderMargins.Action, _ square: CGRect) -> some View {
        let running = id == .auto && shelf.pace != .manual
        let label = running ? "暂停" : id.caption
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
            }
        } label: {
            HStack(spacing: 3) {
                Text(label)
                if id == .turn && square.width > 56 {
                    Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8))
                }
            }
        }
        .buttonStyle(BorderKeyStyle(skin: skin, key: id.key, size: square.size,
                                    active: running, gold: id == .turn))
        .disabled(id == .export && shelf.exporting)
        .accessibilityIdentifier(id.identifier)
        .accessibilityLabel(id == .turn ? "下页，" + speech : label)
        .position(x: square.midX, y: square.midY)
    }
}
