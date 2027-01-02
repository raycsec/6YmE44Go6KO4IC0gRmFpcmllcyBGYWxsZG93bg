import SwiftUI

private extension ReaderMargins.Action {
    var thirdSlot: String {
        switch self {
        case .save: return "dock_save"
        case .load: return "dock_load"
        case .auto: return "dock_auto"
        case .history: return "dock_back"
        case .dialogue: return "readerWindow"
        default: return ""
        }
    }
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

struct BorderKeyStyle: ReaderControlArt {
    @Environment(\.interfaceLanguage) private var uiLanguage
    let skin: ClassicSkin
    let key: String
    let size: CGSize
    let active: Bool
    let gold: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @ViewBuilder
    func paint(configuration: ButtonStyleConfiguration) -> some View {
        if skin.third {
            ThirdControlLabel(skin:skin,key:key,pressed:configuration.isPressed,active:active || gold,
                              height:size.height,point:size.width < 69 ? 15:17,label:configuration.label)
                .frame(width:size.width,height:size.height)
        } else { classic(configuration) }
    }
    private func classic(_ configuration: ButtonStyleConfiguration) -> some View {
        let down = configuration.isPressed
        let lit = active || down || gold
        let state = ControlFrame.column(columns:4,enabled:enabled,selected:false,
                                        pressed:down,hover:active || hovered)
        return configuration.label
            .font(Antique.type(size.width < 58 ? 15 : size.width < 82 ? 16 : size.width < 110 ? 18 : 21))
            .lineLimit(uiLanguage == .both ? 2 : 1).multilineTextAlignment(.center)
            .minimumScaleFactor(uiLanguage == .both ? 0.65 : 0.78)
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
            .onHover { hovered = $0 }
    }
}

/// Keep the entire nameplate tappable. Only the texture changes while
/// speaking or pressed, without altering the text or the reserved space.
private struct ThirdNameStyle: ReaderControlArt {
    let skin:ClassicSkin
    let replay:Bool
    let sounding:Bool
    let opacity:Double
    @State private var hover=false
    func paint(configuration:ButtonStyleConfiguration) -> some View {
        let key=replay ? "dock_voice":"dock_back"
        let state=ControlFrame.column(columns:3,enabled:true,selected:sounding,
                                      pressed:configuration.isPressed,hover:hover)
        return configuration.label
            .background {
                ZStack {
                    Antique.deep
                    if skin.thirdFrame(key,state:state) != nil {
                        SourceBezel(skin:skin,key:key,columns:3,column:state)
                        Color.black.opacity(configuration.isPressed ? 0.20:0.46)
                    }
                }.opacity(opacity).clipShape(Chamfer()).allowsHitTesting(false)
            }
            .brightness(configuration.isPressed ? 0.12:0)
            .onHover { hover=$0 }
    }
}

struct OriginalTrim: View {
    let skin: ClassicSkin
    let margins: ReaderMargins
    var body: some View {
        ZStack {
            Antique.night
            if let image = skin.stone {
                StoneTiles(image: image)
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

private extension ReaderMargins {
    /// An edge-to-edge hit ancestor can give the HUD a full-window
    /// proxy. Its decorative meter still belongs inside the safe margins.
    var volumeExclusions:[CGRect] {
        guard base.dock == .sides, base.sensorInset>0 else { return [] }
        let side=CGRect(x:0,y:0,width:base.sensorInset,height:base.screen.height)
        return [side,side.offsetBy(dx:base.screen.width-base.sensorInset,dy:0)]
    }
}

@MainActor
struct OutsideControls: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin
    let margins: ReaderMargins
    @State private var expanded = false
    private var compact:Bool { !shelf.prefs.pinCommandBar && !expanded }

    var body: some View {
        let slots = volumeSlots
        ZStack {
            if shelf.hidden {
                let hits=margins.interactiveGutter
                ForEach(hits.indices, id: \.self) { i in
                    let square = hits[i]
                    Color.clear.frame(width: square.width, height: square.height)
                        .contentShape(Rectangle())
                        .gesture(LongPressGesture(minimumDuration: 0.5).exclusively(before: TapGesture())
                            .onEnded { [visit=ReaderImageVisit(shelf)] value in
                                guard visit.active(shelf,hidden:true) else { return }
                                switch value {
                                case .first: shelf.exportOriginal()
                                case .second: shelf.toggleHidden()
                                }
                            })
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(uiLanguage.ui("显示控制栏，长按存图"))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { [visit=ReaderImageVisit(shelf)] in
                            guard visit.active(shelf,hidden:true) else { return }
                            shelf.toggleHidden()
                        }
                        .accessibilityAction(named: uiLanguage.ui("保存原图")) { [visit=ReaderImageVisit(shelf)] in
                            guard visit.active(shelf,hidden:true) else { return }
                            shelf.exportOriginal()
                        }
                        .position(x: square.midX, y: square.midY)
                }
            } else {
                if let rail=margins.strip {
                    scrollingBar(rail)
                } else {
                    ForEach(ReaderMargins.Action.allCases) { id in
                        if let square=margins.commands[id], enabledSlot(id) { command(id,square) }
                    }
                }
                if let location = margins.location, let place = shelf.line?.place?.clean {
                    locationTag(place, square:location)
                }
                if !shelf.textConcealed, let speaker = margins.speaker {
                    nameplate(speaker)
                }
                if let text = margins.text, !shelf.textConcealed {
                    caption(text,scrolling:false)
                } else if let text = margins.text, shelf.dialogueHidden {
                    Button(uiLanguage.ui("显字")) { [page = shelf.page, owner = shelf.inputChangedAt] in
                        guard page == shelf.page, owner == shelf.inputChangedAt, shelf.panel == nil else { return }
                        shelf.toggleDialogue()
                    }
                        .buttonStyle(BorderKeyStyle(skin:skin, key:skin.third ? "readerWindow":"dock_cut",
                            size: CGSize(width:min(118,text.width), height:min(text.height,62)),
                            active:true, gold:true))
                        .accessibilityIdentifier("restore-dialogue")
                        .position(x:text.midX, y:text.midY)
                }
            }
        }
        .frame(width: margins.base.screen.width, height: margins.base.screen.height)
        .volumeRegion(picture:margins.scene, reserved:slots.visible + margins.volumeExclusions
            + [margins.speaker,margins.text,margins.location,margins.decision,margins.strip?.frame].compactMap { $0 },
            hidden:shelf.hidden,active:shelf.panel == nil,folded:slots.folded)
        .onChange(of:shelf.page) { _ in expanded=false }
        .task(id:expanded) {
            guard expanded else { return }
            do { try await Task.sleep(nanoseconds:6_000_000_000) } catch { return }
            if !Task.isCancelled { expanded=false }
        }
    }


    private func scrollingBar(_ rail:ReadingStrip) -> some View {
        let box=rail.frame
        return ScrollView(rail.vertical ? .vertical : .horizontal,showsIndicators:true) {
            if rail.vertical {
                VStack(spacing:4) { stripItems(rail) }.frame(minHeight:box.height)
            } else {
                HStack(spacing:4) { stripItems(rail) }.frame(minWidth:box.width)
            }
        }
        .frame(width:box.width,height:box.height).clipped().contentShape(Rectangle())
        .position(x:box.midX,y:box.midY)
        .accessibilityIdentifier("reader-scroll-tools")
    }

    @ViewBuilder private func stripItems(_ rail:ReadingStrip) -> some View {
        let w:CGFloat=rail.vertical ? max(44,rail.frame.width-4) : 60
        let h:CGFloat=rail.vertical ? (rail.scrollCaption ? 48 : min(48,rail.frame.height))
                                   : max(44,rail.frame.height-4)
        if rail.scrollCaption && !shelf.textConcealed {
            let speaker=CGRect(x:0,y:0,width:rail.vertical ? w : 86,height:h)
            let words=CGRect(x:0,y:0,width:rail.vertical ? w : max(128,min(430,rail.frame.width-97)),height:h)
            nameplate(speaker).frame(width:speaker.width,height:h)
            caption(words,scrolling:true).frame(width:words.width,height:h)
        }
        ForEach(ReaderMargins.Action.scrolling) { id in
            if enabledSlot(id) {
                command(id,CGRect(x:0,y:0,width:w,height:h)).frame(width:w,height:h)
            }
        }
    }

    // Only absent buttons lend their space. The handle, active pace key
    // and the full scrolling viewport remain protected.
    private var volumeSlots:(visible:[CGRect],folded:[CGRect]) {
        if !compact && !shelf.prefs.controlsConcealed { return (Array(margins.commands.values),[]) }
        var visible=[CGRect](), folded=[CGRect]()
        for (id,box) in margins.commands {
            if enabledSlot(id) { visible.append(box) } else { folded.append(box) }
        }
        return (visible,folded)
    }

    private func enabledSlot(_ id:ReaderMargins.Action) -> Bool {
        if shelf.prefs.controlsConcealed { return id == .menu }
        return !compact || id == .menu || id == .turn || id == .previous || (id == .auto && (shelf.automaticSelected || shelf.pace == .skip))
    }

    @ViewBuilder private func command(_ id:ReaderMargins.Action,_ square:CGRect) -> some View {
        if shelf.prefs.controlsConcealed {
            if id == .menu {
                Button(uiLanguage.ui("调节"), action:shelf.readerCommand { $0.show(.appearance) })
                    .buttonStyle(BorderKeyStyle(skin:skin,key:"blue",size:square.size,
                                                active:false,gold:true))
                    .accessibilityIdentifier("restore-controls")
                    .accessibilityLabel(uiLanguage.ui("调节界面不透明度"))
                    .position(x:square.midX,y:square.midY)
            }
        } else if compact && id == .menu {
            menuHandle(square,opening:false)
        } else if !compact && id == .menu {
            menuHandle(square,opening:true)
        } else if id == .dialogue && shelf.prefs.marginText && !shelf.dialogueHidden {
            marginShortcut(square)
        } else {
            if id == .save, let key = shelf.sceneReturnKey {
                SceneReturnButton()
                    .buttonStyle(BorderKeyStyle(skin:skin,key:key,size:square.size,
                                                active:false,gold:false))
                    .opacity(shelf.prefs.buttonsOpacity)
                    .position(x:square.midX,y:square.midY)
            } else {
                edgeButton(id,square)
            }
        }
    }

    // The wide tablet rail already has a history button. Preserve both
    // its position and the caption's native swipe/activation target.
    private func marginShortcut(_ square: CGRect) -> some View {
        let history = margins.commands[.history] == nil
        let panel: ReaderPanel = history ? .history : .appearance
        let title = history ? uiLanguage.ui("回看", "履歴") : uiLanguage.ui("调节")
        let key = history ? "dock_back" : "readerOpacity"
        let open = shelf.readerCommand { current in
            guard current.prefs.marginText, !current.dialogueHidden, enabledSlot(.dialogue) else { return }
            current.show(panel)
        }
        return Button(title, action:open)
            .buttonStyle(BorderKeyStyle(skin:skin,key:key,size:square.size,active:false,gold:false))
            .accessibilityIdentifier(history ? "reader-history" : "reader-appearance")
            .accessibilityLabel(uiLanguage.ui(history ? "台词回看" : "界面调节"))
            .opacity(shelf.prefs.buttonsOpacity)
            .id(panel)
            .position(x:square.midX,y:square.midY)
    }

    @ViewBuilder private func caption(_ text:CGRect,scrolling:Bool) -> some View {
        let inside=text.insetBy(dx:4,dy:4)
        // Keep the measured glyph box. Borrow only the plate's own padding
        // for the native history button and its swipe coordinate origin.
        let contact=text.insetBy(dx:min(4,max(0,(text.width-44)/2)),
                                 dy:min(4,max(0,(text.height-44)/2)))
        TextPlate(size: inside.size, vertical: margins.sideText, compact: margins.sideText,
                  identifier: margins.commands[.history] == nil ? "history" : "subtitle-text",
                  alignTop:true, swipeRegion:scrolling ? nil : SwipeRegion(contact,in:margins.base.screen),
                  contactSize:contact.size,
                  scrolling:scrolling ? (margins.strip?.vertical == true ? .vertical : .horizontal) : nil)
            .frame(width:text.width,height:text.height)
            .clipped()
            .background {
                ZStack {
                    if skin.third { ThirdDialoguePlate(skin:skin,opacity:shelf.prefs.frameOpacity) }
                    else { Antique.night.opacity(shelf.prefs.frameOpacity * 0.56) }
                    OriginalTextBorder(skin:skin,opacity:shelf.prefs.borderOpacity)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .position(x: text.midX, y: text.midY)
    }

    private func menuHandle(_ rect: CGRect, opening: Bool) -> some View {
        Button(opening ? uiLanguage.ui("菜单") : uiLanguage.ui("展开"),
               action:shelf.readerCommand { current in
            guard opening != compact else { return }
            if opening { current.show(.menu) }
            else { expanded = true }
        })
        .buttonStyle(EdgeCommandStyle(skin:skin,edge:.expand,pinned:shelf.prefs.pinCommandBar,
                                      height:rect.height,point:rect.width < 58 ? 15:17))
        .frame(width:rect.width,height:rect.height)
        .opacity(opening ? shelf.prefs.buttonsOpacity : 1)
        .accessibilityIdentifier(opening ? "reader-menu":"expand-dock")
        .position(x:rect.midX,y:rect.midY)
    }

    private func locationTag(_ place: String, square: CGRect) -> some View {
        Group {
            if margins.sideText && square.height > square.width {
                let text = place.replacingOccurrences(of: " · ", with: " ")
                Text(text.map(String.init).joined(separator:"\n"))
                    .font(Antique.type(13)).lineSpacing(0)
                    .multilineTextAlignment(.center).minimumScaleFactor(0.61)
                    .foregroundColor(Antique.gilt)
            } else if margins.sideText {
                Text(place.replacingOccurrences(of:" · ",with:" "))
                    .font(Antique.type(13)).lineLimit(1).minimumScaleFactor(0.66)
                    .foregroundColor(Antique.gilt)
            } else {
                GoldScript(text:place, size:19, spacing:2)
            }
        }
        .frame(width:square.width, height:square.height)
        .accessibilityLabel(place).allowsHitTesting(false)
        .position(x:square.midX, y:square.midY)
    }

    @ViewBuilder private func nameplate(_ rect: CGRect) -> some View {
        let name = shelf.line?.speaker(in: shelf.prefs.subtitles) ?? ""
        let cue = shelf.replayCue
        let available = cue != nil
        let prior = available && cue?.id != shelf.line?.id
        let replayLabel = uiLanguage.paired { locale in
            let title = shelf.line?.speaker(in:locale).clean ?? locale.ui("旁白")
            let action: String
            if prior {
                let speaker = cue?.speaker(in:locale).clean ?? locale.ui("旁白")
                action = locale.ui("重播最近配音，") + speaker
            } else {
                action = available ? locale.ui("重播配音") : locale.ui("台词回看")
            }
            return title + (locale == .ja ? "、" : "，") + action
        }
        let side = margins.sideText
        let title = name.clean ?? uiLanguage.ui("旁白")
        let nameRows = side || title.contains("\n") ? 2:1
        let actionRows = uiLanguage == .both ? 2:1
        // Row counts cap wrapping and type size. They must not reserve an
        // empty second line above a short name and push replay downwards.
        let row = (rect.height - 2) / CGFloat(nameRows + (available ? actionRows:0))
        let namePoint = min(side ? 15:20, max(10,min(row * 0.88,(rect.width - 6) / 3.8)))
        let actionPoint = min(side ? 15:18, max(10,min(row * 0.88,(rect.width - 6) / 3.8)))
        let replayPage = shelf.page, replayOwner = shelf.inputChangedAt
        let tab=Button {
            guard replayPage == shelf.page, replayOwner == shelf.inputChangedAt, shelf.panel == nil else { return }
            if available { shelf.replay() } else { shelf.show(.history) }
        } label: {
            VStack(spacing: 2) {
                Text(title)
                    .font(Antique.type(namePoint))
                    .multilineTextAlignment(.center)
                    .lineLimit(nameRows).minimumScaleFactor(0.62)
                if available {
                    HStack(spacing: 4) {
                        if rect.width >= 86 {
                            Image(systemName: "play.fill").font(.system(size: side ? 12 : 15))
                        }
                        Text(prior ? uiLanguage.ui("最近配音") : uiLanguage.ui("重播")).font(Antique.type(actionPoint))
                            .multilineTextAlignment(.center).lineLimit(actionRows).minimumScaleFactor(0.62)
                    }
                    .foregroundColor(Antique.ivory)
                }
            }
            .foregroundColor(Antique.gilt)
            .padding(3)
            .frame(width:rect.width,height:rect.height,alignment:.center)
            .background {
                if !skin.third { OriginalNameTab(skin:skin,opacity:shelf.prefs.frameOpacity).clipShape(Chamfer()) }
            }
            .overlay(Chamfer().stroke(Antique.gilt.opacity((available ? 0.85 : 0.28) * shelf.prefs.borderOpacity),lineWidth:1))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(replayLabel)
        .accessibilityIdentifier(available ? "replay" : "speaker-history")
        Group {
            if skin.third {
                tab.buttonStyle(ThirdNameStyle(skin:skin,replay:available,
                    sounding:available && shelf.soundingID==cue?.id,opacity:shelf.prefs.frameOpacity))
            } else { tab.readerInteractiveStyle(.plain) }
        }
        .position(x:rect.midX,y:rect.midY)
    }

    private func edgeButton(_ id: ReaderMargins.Action, _ square: CGRect) -> some View {
        let running = id == .auto && (shelf.automaticSelected || shelf.pace == .skip)
        let label = id == .rate ? shelf.prefs.rateLabel : (running ? uiLanguage.ui("暂停") : (id == .dialogue && shelf.dialogueHidden ? uiLanguage.ui("显字") : uiLanguage.ui(id.caption)))
        let visit=ReaderImageVisit(shelf)
        let command=shelf.readerCommand(paceSensitive:id == .auto) { shelf in
            guard enabledSlot(id) else { return }
            switch id {
            case .save: shelf.showSlots(writing:true)
            case .load: shelf.showSlots(writing:false)
            case .hide: visit.hide(shelf)
            case .export: visit.save(shelf)
            case .auto:
                if running { shelf.pauseReading() } else { shelf.toggleAutomatic() }
            case .history: shelf.show(.history)
            case .menu: shelf.show(.menu)
            case .turn: shelf.advance()
            case .dialogue:
                guard !shelf.prefs.marginText || shelf.dialogueHidden else { return }
                shelf.toggleDialogue()
            case .previous: shelf.previousPage()
            case .rate: shelf.cycleSpeed()
            }
        }
        return Button(action:command) {
            HStack(spacing: 3) {
                if id == .previous && square.width > 56 {
                    Image(systemName: "arrowtriangle.left.fill").font(.system(size: 8))
                }
                if id == .auto { AutomaticMeter.Title(label) }
                else { Text(label) }
                if id == .turn && square.width > 56 {
                    Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8))
                }
            }
        }
        .buttonStyle(BorderKeyStyle(skin: skin, key: skin.third ? id.thirdSlot:id.key, size: square.size,
                                    active: running || (id == .dialogue && shelf.dialogueHidden), gold: id == .turn || id == .previous))
        .disabled((id == .export && shelf.exporting) || (id == .previous && !shelf.canGoBack) ||
                  ((id == .save || id == .load) && shelf.engine?.manualSlotsLocked == true))
        .accessibilityIdentifier(id.identifier)
        .opacity(shelf.prefs.buttonsOpacity)
        .accessibilityLabel(id == .turn ? uiLanguage.readerTurn(shelf.line,concealed:shelf.textConcealed) : (id == .rate ? uiLanguage.ui("语音与自动播放倍速") : label))
        .accessibilityValue(id == .rate ? shelf.rateDescription : "")
        .modifier(AutomaticMeter(enabled:id == .auto))
        .position(x: square.midX, y: square.midY)
    }
}
