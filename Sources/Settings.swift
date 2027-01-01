import SwiftUI
import CoreText
import UIKit
import UIKit.UIGestureRecognizerSubclass

extension ThirdInterface.Visibility {
    func binding(_ flag:Binding<Bool>) -> Binding<Bool> {
        Binding(get:{ self.shown(flag.wrappedValue) },set:{ flag.wrappedValue=self.raw($0) })
    }
}

/// Discover local fonts off the main actor. Check glyphs on each face itself:
/// Core Text's automatic fallback would otherwise make Latin-only fonts look usable.
private actor InstalledDialogueFonts {
    struct Face: Identifiable, Sendable {
        let id: String
        let family: String
    }
    static let shared = InstalledDialogueFonts()
    private var cached: [Face]?

    func list(refresh: Bool = false) -> [Face] {
        if !refresh, let cached { return cached }
        let names = (CTFontManagerCopyAvailablePostScriptNames() as? [String]) ?? []
        let characters = Array("中文阅读对话时间，。".utf16)
        var faces: [String:Face] = [:]
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        for name in names.sorted() where !name.hasPrefix(".") {
            let font = CTFontCreateWithName(name as CFString, 18, nil)
            guard CTFontCopyPostScriptName(font) as String == name,
                  CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count) else { continue }
            let family = CTFontCopyFamilyName(font) as String
            // One regular face per family. The separate bold switch resolves
            // a matching heavy variant through the selected font descriptor.
            if faces[family] == nil || name.hasSuffix("-Regular") || name == family {
                faces[family] = Face(id:name, family:family)
            }
        }
        let result = faces.values.sorted { $0.family.localizedStandardCompare($1.family) == .orderedAscending }
        cached = result
        return result
    }
}

@MainActor
struct LocalFontMenu: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    var skin: ClassicSkin?
    @EnvironmentObject private var shelf: Shelf
    @State private var fonts: [InstalledDialogueFonts.Face] = []
    @State private var ready = false

    private var caption: String {
        guard ready else { return uiLanguage.ui("检测本机字体…") }
        if let name = shelf.prefs.installedFont {
            if let face = fonts.first(where: { $0.id == name }) { return face.family }
            return UIFont(name:name, size:16)?.familyName ?? uiLanguage.paired { $0.ui("沿用") + $0.ui(shelf.prefs.font.label) }
        }
        return fonts.isEmpty ? uiLanguage.ui("未检测到中文字体") : uiLanguage.ui("本机中文字体")
    }

    var open: (() -> Void)?

    var body: some View {
        Group {
            if let open {
                if let skin, skin.third {
                    Button(action:open) { pickerCaption }
                        .buttonStyle(ThirdButtonStyle(skin:skin,key:"settings_0205_0"))
                } else { Button(action:open) { pickerCaption }.readerInteractiveStyle(.plain) }
            } else {
                Menu {
                    if shelf.prefs.installedFont != nil {
                        Button(uiLanguage.paired { $0.ui("恢复") + $0.ui(shelf.prefs.font.label) }) { shelf.bind(\.installedFont).wrappedValue = nil }
                    }
                    ForEach(fonts) { face in
                        Button {
                            shelf.bind(\.installedFont).wrappedValue = face.id
                        } label: {
                            if shelf.prefs.installedFont == face.id {
                                Label(face.family, systemImage:"checkmark")
                            } else { Text(face.family) }
                        }.accessibilityIdentifier("local-font-" + face.id)
                    }
                    Button(uiLanguage.ui("重新检测本机字体")) {
                        Task { await load(refresh:true) }
                    }
                } label: { pickerCaption }
                .readerFocusValues(shelf.bind(\.installedFont), values: [nil] + fonts.map { Optional($0.id) })
            }
        }.disabled(!ready).accessibilityIdentifier("font-installed")
            .accessibilityValue(caption)
            .task { await load(refresh:false) }
    }

    private var pickerCaption: some View {
            HStack(spacing: 6) {
                Image(systemName:"textformat")
                Text(caption).lineLimit(uiLanguage == .both ? 2:1).minimumScaleFactor(0.66)
                    .font(shelf.prefs.installedFont.map { Font.custom($0,size:17) } ?? Antique.type(16))
                    .foregroundColor(skin?.contains("cfgFontBase") == true ? .black:Antique.ivory)
                    .frame(maxWidth:.infinity,minHeight:40,alignment:.leading)
                    .padding(.horizontal,4)
                    .background {
                        if let strip = skin?.image("cfgFontBase") {
                            Image(uiImage:strip).resizable().allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                Spacer(minLength:0)
                if let arrow = skin?.sprite("cfgFont",columns:4,state:ready ? 0:3) {
                    Image(uiImage:arrow).resizable().frame(width:40,height:40).accessibilityHidden(true)
                } else {
                    Image(systemName:"chevron.down")
                }
            }.frame(minHeight:44).foregroundColor(Antique.ivory)
                .contentShape(Rectangle())
    }

    private func load(refresh: Bool) async {
        ready = false
        let list = await InstalledDialogueFonts.shared.list(refresh:refresh)
        guard !Task.isCancelled else { return }
        fonts = list
        ready = true
    }
}

private struct FontListOffset: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Keep fractional travel for the artwork. The spoken range includes
/// partially visible rows. One step always reaches the next row boundary.
private struct FontListPosition {
    let metrics: FaceListMetrics
    let row: CGFloat

    init(_ metrics: FaceListMetrics, offset: CGFloat) {
        self.metrics = metrics
        let raw = offset.isFinite ? offset / 44 : 0
        let bounded = min(CGFloat(metrics.firstLimit),max(0,raw))
        // Ignore floating-point noise when a programmatic scroll settles.
        row = abs(bounded - bounded.rounded()) < 1e-6 ? bounded.rounded() : bounded
    }

    var first: Int { Int(row.rounded(.down)) }
    var last: Int { min(metrics.count,Int(row.rounded(.up)) + metrics.capacity) }
    var thumbY: CGFloat { metrics.travel * row / CGFloat(max(1,metrics.firstLimit)) }
    var next: Int { metrics.clamp(first + 1) }
    var previous: Int { metrics.clamp(Int(row.rounded(.up)) - 1) }

    func step(at y: CGFloat) -> Int? {
        // On a partially scrolled row, step from the adjacent whole row.
        if y < thumbY { return metrics.stepped(Int(row.rounded(.up)),tap:y) }
        if y > thumbY + 44 { return metrics.stepped(first,tap:y) }
        return nil
    }
}

struct FontPanelFit {
    let width: CGFloat
    let compact: Bool
    let short: Bool

    static func visibleLayout(_ size: CGSize) -> StageLayout? {
        // Below two rows plus the toolbar, keep the full pannable editor.
        guard size.width >= 232, size.height >= 132 else { return nil }
        return StageLayout(size,aspect:size.width/size.height)
    }

    init(_ layout: StageLayout) {
        width = min(584,layout.width - (layout.width < 276 ? 2 : 26))
        compact = layout.width < 460
        short = layout.height < 154
    }
}

/// The list scrolls natively. The original scrollbar additionally permits a
/// one-row tap, direct scrubbing and VoiceOver adjustment on the same range.
@MainActor
struct InstalledFontPanel: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin
    let layout: StageLayout
    let active: () -> Bool
    let close: () -> Void
    @State private var faces: [InstalledDialogueFonts.Face] = []
    @State private var listOffset: CGFloat = 0
    @State private var revision = 0
    @State private var ready = false

    var body: some View {
        let fit = FontPanelFit(layout)
        let metrics = FaceListMetrics(count:faces.count,availableHeight:layout.height-76)
        return ZStack {
            Color.black.opacity(0.66).contentShape(Rectangle()).onTapGesture(perform:close)
            VStack(spacing:fit.short ? 0:4) {
                HStack(spacing:5) {
                    if !fit.compact {
                        GoldScript(text:uiLanguage.ui("本机中文字体"),size:17,spacing:1)
                        Spacer(minLength:0)
                    } else if layout.width >= 316 {
                        Text(uiLanguage.ui("字体","フォント")).font(Antique.type(14))
                            .foregroundStyle(Antique.gold).lineLimit(2).minimumScaleFactor(0.72)
                            .multilineTextAlignment(.center).frame(width:46)
                    }
                    Button(uiLanguage.ui("恢复内置")) { select(nil) }
                        .frame(width:fit.compact ? 106:nil)
                        .disabled(shelf.prefs.installedFont == nil)
                        .accessibilityIdentifier("font-default")
                    Button(uiLanguage.ui("重新检测")) { revision += 1 }
                        .disabled(!ready).accessibilityIdentifier("font-refresh")
                    Button(uiLanguage.ui("返回"),action:close).accessibilityIdentifier("font-back")
                }.buttonStyle(FileButtonStyle(skin:skin))
                if !ready {
                    ProgressView().tint(Antique.ivory).frame(height:88)
                        .accessibilityIdentifier("font-loading")
                } else if faces.isEmpty {
                    Text(uiLanguage.ui("未检测到支持中文的本机字体")).foregroundColor(Antique.ivory).frame(height:88)
                        .accessibilityIdentifier("font-empty")
                } else {
                    list(metrics)
                }
            }
            .padding(.horizontal,9).padding(.vertical,fit.short ? 0:9)
            .frame(width:fit.width)
            .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
        }
        .accessibilityElement(children:.contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .readerFocusPanel(shelf.panel).readerFocusLayer()
        .task(id:revision) {
            ready = false
            let found = await InstalledDialogueFonts.shared.list(refresh:revision>0)
            guard !Task.isCancelled else { return }
            faces = found
            listOffset = 0
            ready = true
        }
    }

    private func select(_ name:String?) {
        guard active() else { return }
        shelf.bind(\.installedFont).wrappedValue = name
        close()
    }

    private func list(_ metrics:FaceListMetrics) -> some View {
        ScrollViewReader { reader in
            HStack(spacing:4) {
                scrollingFaces()
                .accessibilityIdentifier("font-list")
                .accessibilityLabel(uiLanguage.ui("本机中文字体"))
                .accessibilityValue(uiLanguage.ui("共 \(metrics.count) 项", "全\(metrics.count)件"))
                .onAppear {
                    if let selection = faces.firstIndex(where:{ $0.id == shelf.prefs.installedFont }) {
                        reader.scrollTo(selection,anchor:.center)
                    }
                }
                if metrics.firstLimit > 0 {
                    thumb(metrics) { row in
                        reader.scrollTo(metrics.clamp(row),anchor:.top)
                    }
                }
            }.frame(height:metrics.viewport)
        }
    }

    @ViewBuilder
    private func scrollingFaces() -> some View {
        let rows = LazyVStack(spacing:0) {
            ForEach(faces.indices,id: \.self) { index in
                row(faces[index]).id(index)
            }
        }
        if #available(iOS 18.0, *) {
            ScrollView(.vertical, showsIndicators:false) { rows }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top
                } action: { _, y in
                    if y.isFinite { listOffset = y }
                }
        } else {
            ScrollView(.vertical, showsIndicators:false) {
                rows.background {
                    GeometryReader { box in
                        Color.clear.preference(key:FontListOffset.self,
                            value:-box.frame(in:.named("installed-font-list")).minY)
                    }
                }
            }
            .coordinateSpace(name:"installed-font-list")
            .onPreferenceChange(FontListOffset.self) { y in
                if y.isFinite { listOffset = y }
            }
        }
    }

    private func row(_ face:InstalledDialogueFonts.Face) -> some View {
        let selected = shelf.prefs.installedFont == face.id
        return Button { select(face.id) } label: {
            HStack(spacing:6) {
                Text(face.family).font(.custom(face.id,size:18)).lineLimit(1)
                Spacer()
                Text(uiLanguage.ui("中文阅读")).font(.custom(face.id,size:17))
                    .lineLimit(uiLanguage == .both ? 2:1).layoutPriority(1)
                Image(systemName:"checkmark").opacity(selected ? 1:0)
            }
            .minimumScaleFactor(0.72)
            .foregroundColor(selected ? Antique.gilt:Antique.ivory)
            .padding(.horizontal,10).frame(height:44)
            .background(selected ? Antique.bronze.opacity(0.68):Color.black.opacity(0.32))
            .overlay(alignment:.bottom) { Antique.gilt.opacity(0.33).frame(height:1) }
            .contentShape(Rectangle())
        }.readerInteractiveStyle(.plain).accessibilityIdentifier("local-font-"+face.id)
            .accessibilityAddTraits(selected ? .isSelected:[])
    }

    private func thumb(_ metrics:FaceListMetrics, jump:@escaping (Int)->Void) -> some View {
        let position = FontListPosition(metrics,offset:listOffset)
        return ZStack(alignment:.top) {
            Color.black.opacity(0.4)
            if let thumb = skin.image("cfgFontThumb") ?? skin.image("slider") {
                Image(uiImage:thumb).resizable().frame(width:44,height:44)
                    .offset(y:position.thumbY)
            } else {
                Antique.gilt.frame(width:9,height:44).offset(y:position.thumbY)
            }
        }
        .frame(width:44,height:metrics.viewport)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:0)
            .onChanged { value in
                if abs(value.translation.height) >= 3 { jump(metrics.first(at:value.location.y)) }
            }
            .onEnded { value in
                if abs(value.translation.height) < 3 {
                    if let target = position.step(at:value.location.y) { jump(target) }
                } else { jump(metrics.first(at:value.location.y)) }
            })
        .accessibilityElement(children:.ignore)
        .accessibilityIdentifier("font-thumb")
        .accessibilityLabel(uiLanguage.ui("字体列表位置"))
        .accessibilityValue(uiLanguage.ui("\(position.first+1) 至 \(position.last)，共 \(metrics.count) 项", "\(position.first+1)～\(position.last)件目、全\(metrics.count)件"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: jump(position.next)
            case .decrement: jump(position.previous)
            @unknown default: break
            }
        }
    }
}

/// A settings visit is a separate undo boundary from the factory defaults.
enum SettingsRestore: String, Identifiable {
    case entry, defaults

    var id: String { rawValue }
    var title: String { self == .entry ? "还原本次改动？" : "恢复默认设定？" }
    var detail: String {
        self == .entry
            ? "所有设置将恢复到本次打开面板时的值。存档不受影响。"
            : "音量、角色音高、触控与字幕等将恢复默认值。存档不受影响。"
    }
    var action: String { self == .entry ? "还原" : "重置" }

    @MainActor func apply(to shelf: Shelf) {
        switch self {
        case .entry: shelf.revertSettings()
        case .defaults: shelf.resetPreferences()
        }
    }
}

/// Direct endpoints use the same binding as a drag. Trigger expensive previews
/// once at release, never for every intermediate step of the slider.
@MainActor
struct SettingSlider: View {
    @Environment(\.interfaceLanguage) private var uiLanguage
    let label: String
    let identifier: String
    @Binding var value: Double
    var bounds: ClosedRange<Double> = 0...1
    var step: Double = 0.01
    var endpoints: Endpoints = .none
    var commit: (() -> Void)?
    var skin: ClassicSkin?

    enum Endpoints { case none, volume, interval }

    private var position: Binding<Double> {
        guard endpoints == .interval else { return $value }
        let axis = IntervalControl(bounds:bounds)
        return Binding(get:{ axis.position(for:value) },set:{ value=axis.milliseconds(at:$0) })
    }

    var body: some View {
        HStack(spacing: 2) {
            if endpoints != .none { endpoint(high: false) }
            // Keep room for travel on both sides of a 24-point artwork thumb.
            control.frame(minWidth: skin != nil && endpoints == .volume ? 80 : 62, minHeight: 44)
                .readerFocusAdjust { direction in
                    let scale = GaugeScale(bounds: bounds, step: step)
                    let proposed = position.wrappedValue + Double(direction) * step
                    let next = scale.value(scale.fraction(proposed))
                    guard next != position.wrappedValue else { return }
                    position.wrappedValue = next
                    commit?()
                }
            if endpoints != .none { endpoint(high: true) }
        }
    }

    // Closing or replacing a settings page can overtake the last drag event.
    // Keep the binding and its release audition on the same visit.
    static func editPermission(_ shelf:Shelf, visible:@escaping ()->Bool) -> ()->Bool {
        let visit=MenuSheet.Visit(shelf), panel=shelf.panel, editor=shelf.editorVisit
        return { shelf.editorVisit==editor && visit.active(shelf,panel:panel) && visible() }
    }

    func whileEditing(_ shelf:Shelf, visible:@escaping ()->Bool = { true }) -> Self {
        let current=Self.editPermission(shelf,visible:visible)
        let source=_value
        var control=self
        control._value=Binding(get:{ source.wrappedValue },set:{ if current() { source.wrappedValue=$0 } })
        if let commit { control.commit = { if current() { commit() } } }
        return control
    }

    @ViewBuilder private var control: some View {
        if let skin, skin.third, let key=ThirdInterface.settingThumb(identifier),
           let thumb=skin.thirdFrame(key,state:0) {
            SourceSlider(label:label,identifier:identifier,position:position,
                         scale:GaugeScale(bounds:bounds,step:step),thumb:thumb,interval:false,commit:commit,
                         pressedThumb:skin.thirdFrame(key,state:1),focusedThumb:skin.thirdFrame(key,state:2))
                .frame(height:44)
                .background {
                    Capsule().fill(Antique.gilt.opacity(0.70)).frame(height:4)
                        .padding(.horizontal,8).allowsHitTesting(false)
                }
        } else if let skin, let part = GaugeArt(identifier),
           let track = part.live ? skin.crop(part.track,64,0,262,24) : skin.image(part.track),
           let thumb = skin.image(part.thumb) {
            // The part before x=64 contains a desktop label. The separate
            // localized heading remains legible at all supported widths.
            SourceSlider(label:label, identifier:identifier, position:position,
                         scale:GaugeScale(bounds:bounds,step:step), thumb:thumb,
                         interval:endpoints == .interval, commit:commit)
                .frame(height:part.track == "trackBar" ? 48 : 44)
                .background {
                    Image(uiImage:track).resizable().frame(height:part.live ? 24 : (part.track == "trackBar" ? 48 : 44))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
        } else {
            SourceSlider(label:label, identifier:identifier, position:position,
                         scale:GaugeScale(bounds:bounds,step:step), thumb:nil,
                         interval:endpoints == .interval, commit:commit,
                         tint:skin == nil ? Steel.scarlet : Antique.gilt)
                .frame(height:44)
        }
    }

    private func endpoint(high: Bool) -> some View {
        let maximum = endpoints == .interval ? !high : high
        let target = maximum ? bounds.upperBound : bounds.lowerBound
        let text = endpoints == .interval ? (high ? uiLanguage.ui("最快") : uiLanguage.ui("最慢")) : (high ? "100%" : "0%")
        return Button {
            value = target
            commit?()
        } label: {
            Text(text).font(.system(size: 13, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.center)
                .lineLimit(uiLanguage == .both ? 2 : 1).minimumScaleFactor(0.8)
                .foregroundColor(Antique.ivory)
                .frame(width: 43, height: 32)
                .background(Antique.bronze.opacity(value == target ? 0.9 : 0.44))
                .modifier(Beveled(metallic: true, inset: value == target))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(GaugeEndStyle(skin:skin,key:GaugeArt(identifier)?.endpoint(high:high),
                                   localized:endpoints == .interval ? (high ? uiLanguage.ui("快"):uiLanguage.ui("慢")) : nil,
                                   selected:value == target))
        .accessibilityLabel(endpointAnnouncement(text))
        .accessibilityIdentifier(identifier + (maximum ? "-max" : "-min"))
    }

    private func endpointAnnouncement(_ suffix:String) -> String {
        guard uiLanguage == .both else { return label + " " + suffix }
        let names=label.components(separatedBy:"\n")
        let parts=suffix.components(separatedBy:"\n")
        guard names.count<=2, parts.count<=2, let zh=names.first, let ja=names.last,
              let first=parts.first, let last=parts.last else { return label + " " + suffix }
        return uiLanguage.ui(zh + " " + first, ja + " " + last)
    }
}

@MainActor
private struct GaugeEndStyle: ReaderControlArt {
    let skin: ClassicSkin?
    let key: String?
    let localized: String?
    let selected: Bool
    @State private var hovered = false

    func paint(configuration: ButtonStyleConfiguration) -> some View {
        let column = configuration.isPressed ? 1 : (selected || hovered ? 2 : 0)
        return Group {
            if let skin, let key, let button = skin.sprite(key,columns:3,state:column) {
                ZStack {
                    if let localized, button.size == CGSize(width:40,height:48),
                       let top = skin.crop(key,column*40,0,40,6),
                       let center = skin.crop(key,column*40,5,40,2),
                       let bottom = skin.crop(key,column*40,42,40,6) {
                        // Keep the active source bevel and replace its desktop glyph.
                        VStack(spacing:0) {
                            Image(uiImage:top).resizable().frame(height:6)
                            Image(uiImage:center).resizable()
                            Image(uiImage:bottom).resizable().frame(height:6)
                        }.frame(width:38,height:44)
                        Text(localized).font(Antique.type(localized.contains("\n") ? 16 : 19)).bold()
                            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.75)
                            .foregroundStyle(configuration.isPressed ? Color.red : Antique.ivory)
                            .shadow(color:.black,radius:0.7,x:1,y:1)
                    } else {
                        Image(uiImage:button).resizable().scaledToFit()
                    }
                }
                .frame(width:44,height:44).contentShape(Rectangle())
                .onHover { hovered = $0 }
            } else {
                configuration.label
            }
        }
    }
}

/// Retains native adjustable controls, keyboard focus and a full-height hit
/// area even for the original narrow thumb. The source groove sits behind it.
@MainActor
private struct SourceSlider: UIViewRepresentable {
    @Environment(\.interfaceLanguage) private var uiLanguage
    let label: String
    let identifier: String
    @Binding var position: Double
    let scale: GaugeScale
    let thumb: UIImage?
    let interval: Bool
    let commit: (() -> Void)?
    var pressedThumb: UIImage?
    var focusedThumb: UIImage?
    var tint: Color = Steel.scarlet

    // Give the UIKit control itself the full row height, not just its wrapper.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Control, context: Context) -> CGSize? {
        guard thumb == nil || identifier.hasPrefix("live-opacity-") else { return nil }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? uiView.intrinsicContentSize.width
        return CGSize(width:max(62,width),height:44)
    }

    func spokenValue(_ offset: Double) -> String {
        if interval {
            let ms = IntervalControl(bounds:scale.bounds).milliseconds(at:offset)
            return uiLanguage.ui("\(Int(ms.rounded())) 毫秒", "\(Int(ms.rounded()))ミリ秒")
        }
        if identifier.hasPrefix("live-opacity-") { return "\(Int((offset*255).rounded())) / 255" }
        if identifier.hasPrefix("inspector-pitch-") || identifier.hasPrefix("tuning-pitch-") {
            return String(format:"%+.1f 半音",offset)
        }
        if identifier == "settings-文字大小" || identifier == "form-text-size" {
            return "\(Int(offset.rounded())) pt"
        }
        if identifier == "settings-播放倍速" || identifier == "form-playback-speed" {
            let percent = Int((offset*100).rounded())
            if percent % 100 == 0 { return "\(percent/100)×" }
            return String(format:percent % 10 == 0 ? "%.1f×" : "%.2f×",offset)
        }
        return "\(Int((offset*100).rounded()))%"
    }

    // Keep a stable travel range from touch-down to touch-up. A highlighted
    // thumb or a live SwiftUI refresh must not move the reference endpoints.
    struct Travel {
        let original: CGPoint
        let lower, upper, offset: CGFloat
        let initial: Float
        let size: CGSize
        init?(at point: CGPoint, size: CGSize, low: CGFloat, high: CGFloat,
              thumb: CGRect, current: Float) {
            guard size.width >= 1, size.height >= 1, point.x.isFinite, point.y.isFinite,
                  low.isFinite, high.isFinite, high > low, current.isFinite else { return nil }
            original = point
            self.size = size
            lower = low
            upper = high
            initial = current
            // Anchor at the actual centre, not the highlighted image's width.
            let delta = point.x - (low + CGFloat(current)*(high-low))
            // Ignore sub-pixel noise from the Float thumb value. Preserving it
            // would round a release on an exact tick down to the previous tick.
            offset = abs(delta) >= 0.25 && abs(delta) <= min(22,max(12,thumb.width/2)) ? delta : 0
        }
        enum Intent { case cancel, wait, horizontal, tap }
        func intent(_ point: CGPoint, engaged: Bool, ending: Bool) -> Intent {
            let dx = abs(point.x-original.x), dy = abs(point.y-original.y)
            guard dx.isFinite, dy.isFinite else { return .cancel }
            if engaged { return .horizontal }
            if max(dx,dy) < 5 { return ending ? .tap : .wait }
            return dx > dy ? .horizontal : .cancel
        }
        func position(_ point: CGPoint, scale: GaugeScale) -> Float? {
            if point.x == original.x && offset != 0 { return initial }
            return scale.tapped(at:Double(point.x-offset),start:Double(lower),end:Double(upper))
        }
    }

    // Recognize only a tap or a horizontal movement. Let the enclosing
    // ScrollView take vertical gestures without publishing a provisional value.
    final class Slide: UIGestureRecognizer {
        private weak var finger: UITouch?
        private var owner: Control? { view as? Control }
        private func abort() {
            owner?.abandoned()
            finger = nil
            if state == .possible { state = .failed }
            else if state == .began || state == .changed { state = .cancelled }
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard finger == nil, touches.count == 1, let touch=touches.first,
                  let owner, owner.start(at:touch.location(in:owner)) else { abort(); return }
            finger = touch
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            sample(touches, ending:false)
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            sample(touches, ending:true)
        }
        private func sample(_ touches: Set<UITouch>, ending: Bool) {
            guard let finger, touches.contains(finger), let owner,
                  let track=owner.travel, owner.bounds.size==track.size,
                  owner.isEnabled, owner.window != nil else { abort(); return }
            let point=finger.location(in:owner)
            switch track.intent(point,engaged:state == .began || state == .changed,ending:ending) {
            case .cancel: abort(); return
            case .wait: return
            case .horizontal:
                if state == .possible { state = .began }
                else if !ending { state = .changed }
                guard state == .began || state == .changed else { abort(); return }
            case .tap: break
            }
            if ending {
                state = .ended
                guard state == .ended else { abort(); return }
                self.finger = nil
            }
            owner.apply(point,final:ending)
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            abort()
        }
        override func reset() {
            if finger != nil { owner?.abandoned() }
            finger = nil
            super.reset()
        }
    }

    final class Control: UISlider {
        var settings: SourceSlider?
        private var pressed: SourceSlider?
        private(set) var travel: Travel?

        private var source: SourceSlider? {
            guard let settings else { return nil }
            guard let pressed else { return settings }
            return pressed.identifier == settings.identifier ? pressed : nil
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            settings != nil && isEnabled && isUserInteractionEnabled && !isHidden &&
                alpha > 0.01 && bounds.contains(point)
        }

        // Preserve the UIKit slider, drawing, VoiceOver and keyboard controls.
        // Keep its thumb's internal decorations out of the touch path.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let target=super.hitTest(point,with:event) else { return nil }
            guard target !== self, target.isDescendant(of:self) else { return target }
            return self.point(inside:point,with:event) ? self : nil
        }

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool { false }

        func start(at point: CGPoint) -> Bool {
            guard let settings, isEnabled, pressed == nil, bounds.contains(point) else { return false }
            let track=trackRect(forBounds:bounds)
            let low=thumbRect(forBounds:bounds,trackRect:track,value:minimumValue).midX
            let high=thumbRect(forBounds:bounds,trackRect:track,value:maximumValue).midX
            let knob=thumbRect(forBounds:bounds,trackRect:track,value:value)
            guard let range=Travel(at:point,size:bounds.size,low:low,high:high,thumb:knob,current:value)
            else { return false }
            pressed=settings
            travel=range
            isHighlighted=true
            return true
        }

        func apply(_ point:CGPoint,final:Bool) {
            guard let current=source, let travel, let fraction=travel.position(point,scale:current.scale)
            else { abandoned(); return }
            value=fraction
            if final { released() }
            else { valueDidChange() }
        }

        func abandoned() {
            travel=nil
            pressed=nil
            isHighlighted=false
            interrupted()
        }

        @objc func valueDidChange() {
            guard let settings=source, isEnabled else { return }
            let snapped = settings.scale.value(value)
            if settings.position != snapped { settings.position = snapped }
            // The editing permission can expire while a finger is still down.
            if let current = self.settings, current.scale.fraction(current.position) != current.scale.fraction(snapped) {
                interrupted()
                return
            }
            accessibilityValue = settings.spokenValue(snapped)
        }

        @objc func released() {
            guard pressed != nil else { return }
            defer {
                abandoned()
            }
            applyValue()
        }

        private func applyValue() {
            guard let settings=source, isEnabled else { return }
            valueDidChange()
            value = settings.scale.fraction(settings.scale.value(value))
            settings.commit?()
        }

        // An interrupted drag keeps the last live value. Never start an
        // audition when a panel is dismissed or scrolling takes the touch.
        func interrupted() {
            guard let settings else { return }
            let current = settings.position
            value = settings.scale.fraction(current)
            accessibilityValue = settings.spokenValue(current)
        }

        private func adjust(_ direction: Double) {
            guard let settings, isEnabled, pressed == nil else { return }
            value = settings.scale.fraction(settings.position + direction * settings.scale.step)
            applyValue()
            interrupted()
        }

        func detach() {
            travel = nil
            pressed = nil
            settings = nil
            isHighlighted = false
        }

        override func accessibilityIncrement() { adjust(1) }
        override func accessibilityDecrement() { adjust(-1) }
    }

    func makeUIView(context: Context) -> Control {
        let slider = Control(frame:.zero)
        slider.semanticContentAttribute = .forceLeftToRight
        slider.setContentHuggingPriority(.defaultLow, for:.horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
        slider.addTarget(slider,action:#selector(Control.valueDidChange),for:.valueChanged)
        let contact = Slide(target:nil,action:nil)
        contact.cancelsTouchesInView = true
        slider.addGestureRecognizer(contact)
        return slider
    }

    func updateUIView(_ slider: Control, context: Context) {
        if slider.settings == nil || slider.settings?.thumb !== thumb || slider.settings?.pressedThumb !== pressedThumb ||
           slider.settings?.focusedThumb !== focusedThumb || slider.settings?.tint != tint {
            slider.minimumTrackTintColor = thumb == nil ? UIColor(tint) : .clear
            slider.maximumTrackTintColor = thumb == nil ? nil : .clear
            let texture = thumb?.withRenderingMode(.alwaysOriginal)
            slider.setThumbImage(texture,for:.normal)
            slider.setThumbImage(pressedThumb?.withRenderingMode(.alwaysOriginal) ?? texture,for:.highlighted)
            slider.setThumbImage(focusedThumb?.withRenderingMode(.alwaysOriginal),for:.focused)
        }
        slider.settings = self
        slider.isEnabled = context.environment.isEnabled
        slider.isAccessibilityElement = true
        slider.accessibilityIdentifier = identifier
        slider.accessibilityLabel = label
        if !slider.isEnabled { slider.abandoned() }
        else if slider.travel == nil { slider.interrupted() }
    }

    static func dismantleUIView(_ slider: Control, coordinator: ()) {
        slider.detach()
    }
}

@MainActor
extension Shelf {
    func voiceLabel(_ identity: String) -> String {
        if let label = index?.referenceClips[identity]?.progressLabel {
            return label.text(in:controlFlags)
        }
        return index?.voiceLabel(identity, in: prefs.subtitles) ?? identity
    }

    func matchesVoiceLabel(_ identity: String, query: String) -> Bool {
        if query.isEmpty || voiceLabel(identity).localizedCaseInsensitiveContains(query) { return true }
        if identity == NarrationCatalog.actor { return false }
        // Do not let the stable key reveal a locked name through search.
        return index?.referenceClips[identity]?.progressLabel == nil &&
            identity.localizedCaseInsensitiveContains(query)
    }

    var canPreviewReference: Bool { editorPanel != nil }

    /// The same source, mixer and recovery path in both settings layouts.
    func previewVoiceLevel() {
        guard canPreviewReference else { return }
        guard prefs.volume > 0 else { stopAudition(); return }
        if let key = index?.story.theme?.voicePreview {
            playSystemVoice(key)
        } else if let actor = currentSpeaker, index?.speakers.contains(actor) == true {
            previewAdjustment(for: actor)
        } else if let clip = index?.channelSamples.first {
            previewChannel(clip)
        } else if let actor = index?.speakers.first {
            previewAdjustment(for: actor)
        }
    }

    /// A zeroed bus should stop the prior audition without reporting a missing file.
    func previewChannel(_ clip: ListeningClip) {
        guard canPreviewReference, let channel = clip.sampleChannel else { return }
        let actor = channel == 0 ? "" : clip.title
        guard prefs.effectiveVolume(actor,channel:channel,reference:true,
                                    independent:index?.story.theme?.mix?.independentChannels == true)>0
        else { stopAudition(); return }
        previewReference(clip)
    }

    /// A mixed role keeps its original sample until the user chooses its
    /// independent recording. The choice never updates playback preferences.
    func tuningSample(for actor:String, language:VoiceLanguage, choice:String?) -> Dialogue? {
        guard actor != NarrationCatalog.actor, let index,
              let designed=index.designedJapaneseSamples[actor] else {
            return previewLine(for:actor,language:language)
        }
        // A selected source may be the current line rather than this actor's
        // first recorded sample. Never use a same-named take from another line.
        if let choice, choice==designed || choice==index.samples[actor] || choice==line?.id,
           let selected=index.line(choice), selected.audioIdentity==actor {
            if let key=selected.voice {
                if language == .ja || index.chineseClips.contains(key) { return selected }
            } else if index.roles.designed(for:selected,project:index.story.projectID,language:language) != nil {
                return selected
            }
        }
        // Some roles have a Chinese-only opening line. Outside that role's
        // current dialogue, use a single paired example for both tuning rows.
        if language == .zh, line?.audioIdentity != actor, index.samples[actor]==designed,
           index.chineseSamples[actor] != designed,
           let pair=index.line(designed), pair.audioIdentity==actor, pair.voice == nil,
           index.roles.designed(for:pair,project:index.story.projectID,language:.ja) != nil,
           index.roles.designed(for:pair,project:index.story.projectID,language:.zh) != nil {
            return pair
        }
        return previewLine(for:actor,language:language)
    }

    func otherJapaneseSample(for actor:String, sample:Dialogue?) -> Dialogue? {
        guard let sample, sample.audioIdentity==actor, let index,
              let designed=index.designedJapaneseSamples[actor] else { return nil }
        // Returning to the original source should restore the current line
        // even when the indexed example is a different take of the same role.
        if let current=line, current.audioIdentity==actor,
           (current.voice == nil) != (sample.voice == nil),
           index.roles.designed(for:current.voice == nil ? current : sample,
               project:index.story.projectID,language:.ja) != nil { return current }
        guard let next=index.line(sample.voice == nil ? index.samples[actor] : designed),
              next.audioIdentity==actor, (next.voice == nil) != (sample.voice == nil),
              index.roles.designed(for:next.voice == nil ? next : sample,
                  project:index.story.projectID,language:.ja) != nil else { return nil }
        return next
    }

    func tuningCaption(for actor:String, choice:String?) -> (id:String,text:String)? {
        if index?.designedJapaneseSamples[actor] != nil,
           !previewing || index?.line(spokenID)?.audioIdentity != actor {
            let language=prefs.speechLanguage(for:actor)
            if let selected=tuningSample(for:actor,language:language,choice:choice) {
                return (selected.id,selected.primary(in:language == .ja ? .ja : .zh))
            }
        }
        return previewCaption(for:actor)
    }

    func tuningLabel(for actor:String, language:VoiceLanguage) -> String {
        language == .ja && index?.designedJapaneseSamples[actor] != nil ? "日语配音" : language.label
    }

    /// Explicit language controls never audition another language. Channel zero
    /// is available only on the shared group control, not through a name lookup.
    func previewAdjustment(for actor: String, language: VoiceLanguage? = nil,
                           japanese: String? = nil, missing:TuningRecording? = nil) {
        guard canPreviewReference else { return }
        guard prefs.volume > 0, prefs.gain(for:actor) > 0 else { stopAudition(); return }
        // Resolve an implicit request before consulting the Japanese-only
        // channel library. The original sample buttons still call it directly.
        let requested=language ?? tuningLanguage(for:actor)
        if requested == .ja, index?.designedJapaneseSamples[actor] == nil,
           let clip=index?.referenceClips[actor] {
            previewChannel(clip)
            return
        }
        guard let selected=tuningSample(for:actor,language:requested,choice:japanese) else { return }
        let absent=missing != nil && TuningRecording(self,sample:selected,language:requested)==missing
        guard canPreview(selected,language:requested,missingTuningTake:absent ? missing?.take : nil) else { return }
        play(selected,preferred:requested)
    }
}

@MainActor
struct SystemSaveSettingsLink: View {
    let permitted: () -> Bool
    @Environment(\.interfaceLanguage) private var uiLanguage
    @Environment(\.openURL) private var openURL
    @State private var request: UUID?
    @State private var unavailable = false

    var body: some View {
        Button(uiLanguage.ui("系统设置","システム設定")) {
            guard permitted(), request == nil else { return }
            guard let url = URL(string:UIApplication.openSettingsURLString) else {
                unavailable=true
                return
            }
            let ticket = UUID()
            request=ticket
            openURL(url) { accepted in
                Task { @MainActor in
                    guard request==ticket else { return }
                    request=nil
                    if !accepted && permitted() { unavailable=true }
                }
            }
        }
        .accessibilityIdentifier("cloud-open-system-settings")
        .accessibilityHint(uiLanguage.ui("调整本作的云存档和外接设备操作", "クラウドセーブと外部機器の操作を設定します"))
        .onDisappear { request=nil; unavailable=false }
        .alert(uiLanguage.ui("无法打开系统设置","設定を開けませんでした"),isPresented:$unavailable) {
            Button(uiLanguage.ui("知道了","閉じる"),role:.cancel) {}
        } message: {
            Text(uiLanguage.ui("请打开系统「设置」，搜索并选择本应用，再调整 iCloud 存档或输入设备。","「設定」でこのアプリを検索し、iCloud セーブまたは入力機器を設定してください。"))
        }
    }
}

extension SubtitleLanguage {
    func backupSettingsLocation(shared: Bool) -> String {
        if shared {
            return ui("在本作首页的「资源管理」中备份存档和设置 iCloud。开关四作共用，存档按作品同步。",
                      "各タイトルの「データ管理」でバックアップと iCloud を設定できます。設定は共通で、セーブは作品ごとに同期します。")
        }
        return ui("请在本作首页的「资源管理」中备份存档和设置 iCloud 同步。",
           "セーブのバックアップと iCloud 同期の設定はタイトル画面の「データ管理」にあります。")
    }
}

/// Report the same defaults that the event dispatcher reads. A missing key
/// means enabled on first installation. Only the system Settings app edits it.
@MainActor
struct SystemInputSummary: View {
    @Environment(\.interfaceLanguage) private var language
    @AppStorage(ReaderInput.keyboardSetting) private var keyboard=true
    @AppStorage(ReaderInput.mouseSetting) private var mouse=true
    @AppStorage(ReaderInput.gamepadSetting) private var gamepad=true

    var body: some View {
        let zh="键盘\(keyboard ? "开":"关")、鼠标\(mouse ? "开":"关")、手柄\(gamepad ? "开":"关")。在系统设置中选择本作即可调整。"
        let ja="キーボード\(keyboard ? "オン":"オフ")、マウス\(mouse ? "オン":"オフ")、コントローラ\(gamepad ? "オン":"オフ")。「設定」でこのアプリを選んで変更できます。"
        Text(verbatim:language.ui(zh,ja))
            .fixedSize(horizontal:false,vertical:true)
            .accessibilityIdentifier("system-input-summary")
    }
}

/// Both settings skins report only pre-recorded audio. An inferred line,
/// a reference clip or a cache entry is never counted as a studio recording.
extension StoryIndex {
    func recordingSummary(_ locale: SubtitleLanguage) -> String {
        var rows: [String] = []
        if !chineseClips.isEmpty { rows.append(locale.notice("原声对白 \(chineseClips.count) 条")) }
        if supplementalVoiceCount > 0 { rows.append(locale.notice("同角色补配 \(supplementalVoiceCount) 条")) }
        if designedVoiceCount > 0 { rows.append(locale.notice("独立声线 \(designedVoiceCount) 条")) }
        if recordedNarrationCount > 0 { rows.append(locale.notice("旁白 \(recordedNarrationCount) 条")) }
        let summary = locale.notice("中文录音共 \(chineseRecordingCount) 条\n") + rows.joined(separator:" · ")
        guard designedJapaneseCount > 0 else { return summary }
        return summary + locale.ui("\n日语独立声线 \(designedJapaneseCount) 条。", "\n日本語の独自ボイス \(designedJapaneseCount) 件。")
    }

    func narratorSummary(_ locale: SubtitleLanguage, prefs: Preferences, tuning: Bool = false) -> String {
        let mode = prefs.narrationMode
        var lines: [String] = []
        if mode == .off {
            let follow = tuning ? locale.ui(NarrationMode.follow.label) : NarrationMode.follow.shortLabel(locale)
            lines.append(locale.ui("旁白已关闭，旁白句不显示「重播」。选择「\(follow)」即可开启。",
                                   "ナレーションはオフです。ナレーションの行には「再生」が表示されません。「\(follow)」を選ぶとオンになります。"))
        }
        if japaneseNarrationSample == nil, recordedNarrationCount > 0 {
            if mode == .ja {
                lines.append(locale.ui("本作没有可用的日语旁白。选择「跟随默认」或「中文」可播放中文旁白。",
                                       "この作品には日本語のナレーションがありません。既定または中国語に切り替えると中国語の音声を再生できます。"))
            } else {
                lines.append(locale.ui("本作旁白仅有中文。跟随默认时播放中文旁白，角色配音不变。",
                                       "この作品のナレーションは中国語のみです。「標準設定に従う」でも中国語で再生し、キャラクターの音声設定は変わりません。"))
            }
        } else if japaneseNarrationSample != nil {
            if !tuning {
                let count = recordedJapaneseNarrationCount > 0 ? "日语旁白录音 \(recordedJapaneseNarrationCount) 条。" : ""
                lines.append(locale.notice(count) + locale.ui("旁白可跟随语音语言或单独设置。")
                    + (EmbeddedSpeech.required ? locale.ui("有日文稿且符合生成条件的旁白，可在本机补配日语。") : ""))
            }
            if mode == .follow, prefs.voice == .ja, recordedNarrationCount > 0 {
                lines.append(locale.ui("跟随默认时，优先播放日语。日语旁白和本机语音都不可用时，才使用同句中文录音。",
                                       "既定では日本語を優先します。日本語音声も端末での読み上げも利用できない場合のみ、同じ行の中国語音声を再生します。"))
            } else if mode == .ja {
                lines.append(locale.ui("已指定日语。没有日语录音且无法在本机合成的句子将保持静音。",
                                       "日本語が指定されています。日本語音声がなく、端末での読み上げも利用できない行は無音になります。"))
            }
        }
        if prefs.volume <= 0 || prefs.gain(for: NarrationCatalog.actor) <= 0 {
            lines.append(locale.ui("请调高配音音量和旁白的角色音量。", "ボイス音量とナレーションのキャラクター別音量を上げてください。"))
        }
        return lines.joined(separator: "\n")
    }
}

@MainActor
extension Shelf {
    var displayedNarrationMode: NarrationMode { prefs.narrationMode }

    func narratorControl(current: @escaping () -> Bool) -> Binding<NarrationMode> {
        Binding(get: { self.displayedNarrationMode }, set: { mode in
            guard current(), self.narrationChoices.contains(mode),
                  self.prefs.narrationMode != mode else { return }
            self.narrationBinding.wrappedValue = mode
        })
    }
}

extension NarrationMode {
    func shortLabel(_ language: SubtitleLanguage) -> String {
        switch self {
        case .follow: return language.ui("跟随默认", "既定")
        case .zh: return language.ui("中文", "中国語")
        case .ja: return language.ui("日语", "日本語")
        case .off: return language.ui("关闭", "オフ")
        }
    }
}

/// A language button must commit even if it currently matches the default.
@MainActor
private struct BookLanguageKey: View {
    let title: String
    let selected: Bool
    let id: String
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            Text(verbatim: title)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.78)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                .foregroundColor(selected ? Steel.gold : Steel.silver)
                .background(selected ? Steel.gold.opacity(0.15) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .readerInteractiveStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor
private struct VoiceLanguageRows: View {
    @EnvironmentObject private var shelf: Shelf
    let current: () -> Bool

    var body: some View {
        let ui = shelf.prefs.subtitles
        let follow = shelf.bind(\.followsDefaultVoice)
        HStack(spacing: 8) {
            Text(ui.ui("默认配音"))
            Spacer(minLength: 0)
            ForEach(VoiceLanguage.allCases) { language in
                BookLanguageKey(title: ui.ui(language.label), selected: shelf.prefs.voice == language,
                                id: "form-voice-language-" + language.rawValue) {
                    if current() { shelf.bind(\.voice).wrappedValue = language }
                }
            }
        }
        ReaderFocusSwitch(ui.ui("跟随默认配音语言", "既定の音声言語に従う"), isOn: Binding(
            get: { follow.wrappedValue }, set: { if current() { follow.wrappedValue = $0 } }
        ))
        .accessibilityIdentifier("form-default-voice")
        .accessibilityHint(ui.ui("使用系统设置中的游戏语言。双语时使用中文配音。",
                                 "システム設定のゲーム言語に従います。二言語表示では中国語音声を使います。"))
        if let index = shelf.index, index.samples[NarrationCatalog.actor] != nil {
            let mode = shelf.narratorControl(current: current)
            Picker(ui.ui("旁白", "ナレーション"), selection: mode) {
                ForEach(shelf.narrationChoices) { item in
                    Text(item.shortLabel(ui)).tag(item)
                }
            }
            .readerFocusValues(mode, values: shelf.narrationChoices)
            .accessibilityIdentifier("form-narrator")
            let summary = ui.paired { index.narratorSummary($0, prefs: shelf.prefs) }
            if !summary.isEmpty {
                Text(verbatim: summary).font(.footnote).foregroundColor(Steel.silver)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("form-narrator-hint")
            }
        }
    }
}

struct PreferencesPanel: View {
    @State private var showingChannels = false
    @Environment(\.scenePhase) private var devicePhase
    @State private var helpDevices = ReaderInput()
    private var inputHelp: ReadingInputHelp {
      ReadingInputHelp(input:helpDevices,language:uiLanguage,dialogue:shelf.readerFeatures.messageWindowKeys == true)
    }
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    @State private var editingInput=false
    @State private var restore: SettingsRestore?
    @State private var restoreID = UUID()

    // The generic alert does not change Shelf.editorVisit. Keep an old drag
    // or release audition from surviving a reset, even after dismissal.
    private func activeControls() -> ()->Bool {
        let ticket=restoreID
        return { ticket==restoreID && restore == nil && !editingInput }
    }

    var body: some View {
        let current=SettingSlider.editPermission(shelf,visible:{ true })
        let promptID=restoreID
        Form {
            reading
            sound
            controls
            Section {
                SystemInputSummary()
                Text(uiLanguage.backupSettingsLocation(shared: false))
                    .fixedSize(horizontal:false,vertical:true)
                    .accessibilityIdentifier("backup-management-guide")
            } header: { Text(uiLanguage.ui("外设与存档", "外部機器とセーブ")) }
            .listRowBackground(Steel.panel)
            if shelf.independentConfirmations {
                Section(uiLanguage.ui("存读档确认")) {
                    ReaderFocusSwitch(uiLanguage.ui("写入新存档"), isOn: shelf.confirmBinding(.save))
                    ReaderFocusSwitch(uiLanguage.ui("读取存档"), isOn: shelf.confirmBinding(.load))
                    ReaderFocusSwitch(uiLanguage.ui("覆盖存档"), isOn: shelf.confirmBinding(.overwrite))
                    ReaderFocusSwitch(uiLanguage.ui("删除存档"), isOn: shelf.confirmBinding(.delete))
                    ReaderFocusSwitch(uiLanguage.ui("快速存档和覆盖"), isOn: shelf.confirmBinding(.save,quick:true))
                    ReaderFocusSwitch(uiLanguage.ui("快速读档"), isOn: shelf.confirmBinding(.load,quick:true))
                }.listRowBackground(Steel.panel)
            }
            if let switches = shelf.index?.story.toggles, !switches.isEmpty {
                Section {
                    ForEach(switches) { option in
                        let raw=shelf.flagBinding(option)
                        if shelf.index?.story.theme?.thirdInterface==true,
                           let display=ThirdInterface.Visibility(option.flag) {
                            ReaderFocusSwitch(uiLanguage.ui(display.title), isOn: display.binding(raw))
                        } else {
                            ReaderFocusSwitch(uiLanguage.ui(option.label), isOn: raw)
                        }
                    }
                } header: { Text(uiLanguage.ui("剧情设置")) }
                footer: { Text(uiLanguage.ui("从头开始或从目录进入章节时生效。读取存档会恢复存档中的设置。")) }
                .listRowBackground(Steel.panel)
            }
            if shelf.editorPanel == .settings {
                Section {
                    Button(uiLanguage.ui("还原本次改动")) {
                        guard current(), restore == nil, shelf.canRevertSettings else { return }
                        restoreID=UUID()
                        restore = .entry
                    }
                        .readerInteractiveStyle(.automatic).disabled(!shelf.canRevertSettings)
                    Button(uiLanguage.ui("恢复默认设定")) {
                        guard current(), restore == nil else { return }
                        restoreID=UUID()
                        restore = .defaults
                    }.readerInteractiveStyle(.automatic)
                }.listRowBackground(Steel.panel)
            }
        }
        .scrollContentBackground(.hidden).background(Steel.ink)
        .fullScreenCover(isPresented:$editingInput,onDismiss:{
            restoreID=UUID()
            helpDevices=ReaderInput()
        }) {
            ReaderInputEditor(language:uiLanguage) { editingInput=false }
                .interactiveDismissDisabled()
        }
        .onAppear { helpDevices = ReaderInput() }
        .onChange(of:devicePhase) { phase in
          if phase == .active { helpDevices = ReaderInput() }
        }
        .alert(item: $restore) { pending in
            Alert(title: Text(uiLanguage.ui(pending.title)), message: Text(uiLanguage.ui(pending.detail)),
                  primaryButton: .default(Text(uiLanguage.ui(pending.action))) {
                      // Native presentation may clear its item before the action.
                      guard current(), promptID == restoreID else { return }
                      restoreID=UUID()
                      pending.apply(to: shelf)
                  },
                  secondaryButton: .cancel(Text(uiLanguage.ui("取消"))) {
                      if promptID == restoreID { restoreID=UUID() }
                  })
        }
    }

    @ViewBuilder
    private var reading: some View {
        Section {
            if shelf.index?.hasJapanese == true {
                let current = SettingSlider.editPermission(shelf, visible: activeControls())
                let follow = shelf.bind(\.followsDefaultLanguage)
                let inheritance = Binding(
                    get: { follow.wrappedValue },
                    set: { if current() { follow.wrappedValue = $0 } }
                )
                ReaderFocusSwitch(uiLanguage.ui("跟随默认游戏语言"), isOn: inheritance)
                    .accessibilityIdentifier("form-default-language")
                let selection = shelf.bind(\.subtitles)
                HStack(spacing: 6) {
                    ForEach(SubtitleLanguage.allCases) { language in
                        BookLanguageKey(title: uiLanguage.ui(language.label), selected: selection.wrappedValue == language,
                                        id: "form-text-language-" + language.rawValue) {
                            if current() { selection.wrappedValue = language }
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(uiLanguage.ui("字幕语言"))
                .accessibilityIdentifier("language-selector")
                if let index = shelf.index, index.sourceCount < index.positions.count {
                    Text(uiLanguage.ui("日文文本覆盖 \(index.sourceCount) / \(index.positions.count) 句。其余台词显示中文。", "日本語テキストは\(index.sourceCount) / \(index.positions.count)行です。残りの台詞は中国語で表示されます。"))
                        .font(.footnote).foregroundColor(Steel.silver)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                LabeledContent(uiLanguage.ui("字幕语言"), value: uiLanguage.ui("简体中文"))
            }
            Picker(uiLanguage.ui("内置字体"), selection:shelf.bind(\.font)) {
                ForEach(DialogueFont.allCases) { Text(uiLanguage.ui($0.label)).tag($0) }
            }
            .readerFocusValues(shelf.bind(\.font), values: DialogueFont.allCases)
            LocalFontMenu()
            ReaderFocusSwitch(uiLanguage.ui("加粗字体"), isOn: shelf.bind(\.bold))
            VStack(alignment: .leading, spacing: 10) {
                Text(uiLanguage.ui("阅读字号  \(Int(shelf.prefs.textSize)) pt", "本文の文字サイズ \(Int(shelf.prefs.textSize)) pt")).font(.callout)
                SettingSlider(label:uiLanguage.ui("阅读字号"),identifier:"form-text-size",
                              value:shelf.bind(\.textSize),bounds:16...32,step:1)
                    .whileEditing(shelf,visible:activeControls())
                Text(uiLanguage.ui("月光穿过林间，落在铠甲上。"))
                    .font(Font(shelf.prefs.dialogueTypeface(shelf.prefs.textSize)))
                    .foregroundColor(Steel.ivory)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Steel.ink.opacity(shelf.prefs.opacity), in: RoundedRectangle(cornerRadius: 8))
            }.padding(.vertical, 6)
            percent("横屏对话框不透明度", \.opacity, range: 0 ... 1)
            Text(uiLanguage.ui("预览显示对白叠在画面上的效果。对白单独排在画面下方时，底板始终不透明。"))
                .font(.footnote).foregroundColor(Steel.silver)
                .accessibilityIdentifier("form-opacity-layout-note")
            VStack(alignment: .leading, spacing: 5) {
                Text(uiLanguage.paired { $0.ui("语音与自动播放倍速  ") + shelf.prefs.rateLabel })
                SettingSlider(label:uiLanguage.ui("语音与自动播放倍速"),identifier:"form-playback-speed",
                              value:shelf.bind(\.speed),bounds:0.5...2,step:0.05)
                    .whileEditing(shelf,visible:activeControls())
            }.font(.callout).padding(.vertical, 4)
        } header: { Text(uiLanguage.ui("文字与阅读")) }
        footer: { Text(uiLanguage.ui("自动阅读会等当前语音结束，并在需要选择时暂停。")) }
        .listRowBackground(Steel.panel)
    }

    @ViewBuilder
    private var sound: some View {
        let current=SettingSlider.editPermission(shelf,visible:activeControls())
        Section {
            SystemSoundControl()
            ModelTrialControl(skin:nil) { current() }
            VoiceLanguageRows(current: current)
            if let index = shelf.index, index.chineseRecordingCount > 0 {
                Text(uiLanguage.paired { index.recordingSummary($0) })
                    .font(.footnote).foregroundColor(Steel.silver)
                    .fixedSize(horizontal:false,vertical:true)
            }
            if shelf.index?.speakers.isEmpty == false {
                NavigationLink(value: ReaderPanels.Editor.speakers) {
                    Label(uiLanguage.ui("角色语言与音调"), systemImage: "waveform")
                }
                .accessibilityIdentifier("settings-voices")
                .readerFocusEditor(.speakers, shelf: shelf)
            }
            auditionControls(current:current)
            percent("配音", \.volume, commit:{ shelf.previewVoiceLevel() })
            percent("背景音乐", \.musicVolume)
            percent("音效", \.effectVolume, commit:{
                if shelf.prefs.effectVolume > 0 { shelf.previewEffect() }
            })
            if let clips = shelf.index?.channelSamples, !clips.isEmpty {
                DisclosureGroup(isExpanded: $showingChannels) {
                    if shelf.index?.story.theme?.mix?.independentChannels != true {
                        percent("女声音量", \.femaleVolume)
                        percent("男声音量", \.maleVolume)
                    }
                    ForEach(clips) { clip in
                        if let channel = clip.sampleChannel { channelRow(clip, channel:channel) }
                    }
                    Text(uiLanguage.ui("同一声道的角色会一起调整。角色音量可在角色调音中独立设置。"))
                        .font(.footnote).foregroundColor(Steel.silver)
                } label: {
                    Text(uiLanguage.ui("原版声道"))
                        .readerFocusToggle($showingChannels)
                }
            }
        } header: { Text(uiLanguage.ui("声音")) }
        footer: { Text(uiLanguage.ui("部分配音由 AI 合成。优先播放导入录音。中文未就绪时，有同句日语原声才会回退，并使用日语音高设置。")) }
        .listRowBackground(Steel.panel)
    }

    private func auditionControls(current:@escaping () -> Bool) -> some View {
        let theme=shelf.index?.story.theme
        return HStack(spacing:6) {
            if theme?.titleBgm != nil {
                ValueButton(title:uiLanguage.ui("试听音乐"),icon:"music.note") {
                    if current() { shelf.previewMusic() }
                }.disabled(shelf.prefs.musicVolume <= 0)
                 .accessibilityIdentifier("form-preview-music")
            }
            if theme?.sampleEffect != nil {
                ValueButton(title:uiLanguage.ui("试听音效"),icon:"speaker.wave.2") {
                    if current() { shelf.previewEffect() }
                }.disabled(shelf.prefs.effectVolume <= 0)
                 .accessibilityIdentifier("form-preview-effect")
            }
            let stopping = shelf.canStopAudition
            ToolButton(icon:stopping ? "stop.fill" : "play.fill",label:uiLanguage.ui(stopping ? "停止试听" : "试听")) {
                guard current(), stopping == shelf.canStopAudition else { return }
                if stopping { shelf.stopAudition() } else { shelf.previewVoiceLevel() }
            }
            .accessibilityIdentifier(stopping ? "form-stop-audition" : "form-audition")
        }
    }

    private func channelRow(_ clip: ListeningClip, channel: Int) -> some View {
        let current=SettingSlider.editPermission(shelf,visible:activeControls())
        let title = channel == 0 ? uiLanguage.ui(clip.title) : shelf.voiceLabel(clip.title)
        let gain = shelf.bind(\.[voiceChannel: channel])
        return VStack(alignment:.leading, spacing:4) {
            HStack {
                Text(title).lineLimit(2)
                Spacer(minLength:4)
                Text("\(Int((gain.wrappedValue * 100).rounded()))%")
                    .monospacedDigit().foregroundColor(Steel.silver)
                Button { if current() { shelf.previewReference(clip) } } label: {
                    Text(uiLanguage.ui("试听")).frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                }
                    .readerInteractiveStyle(.borderless)
                    .accessibilityLabel(uiLanguage.auditionLabel(title))
                    .accessibilityIdentifier("form-reference-play-\(channel)")
            }
            SettingSlider(label:title,identifier:"form-reference-gain-\(channel)",value:gain,
                          endpoints:.volume,commit:{ shelf.previewChannel(clip) })
                .whileEditing(shelf,visible:activeControls())
        }.font(.callout).padding(.vertical,4)
    }

    @ViewBuilder
    private var controls: some View {
        let permission=SettingSlider.editPermission(shelf,visible:activeControls())
        Section {
            Button {
                guard permission() else { return }
                restoreID=UUID()
                editingInput=true
            } label: {
                Label(uiLanguage.ui("操作方式","操作設定"),systemImage:"gamecontroller")
                    .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
            }.readerInteractiveStyle(.automatic).accessibilityIdentifier("form-input-mapping")
            ReaderFocusSwitch(uiLanguage.ui("上滑查阅历史，下滑隐藏文字"), isOn: shelf.bind(\.swipes))
            ReaderFocusSwitch(uiLanguage.ui("双击画面切换自动阅读"), isOn: shelf.bind(\.doubleTapAuto))
            ReaderFocusSwitch(uiLanguage.ui("长按画面快进"), isOn: shelf.bind(\.holdSkip))
            if shelf.readerFeatures.messageStyle != nil {
                ReaderFocusSwitch(uiLanguage.ui("已读台词变色"), isOn: shelf.bind(\.highlightReadText))
            }
            if shelf.index?.hasLocalizedChoices == true {
                ReaderFocusSwitch(uiLanguage.ui("已选分支变色"), isOn: shelf.bind(\.highlightChoices))
            }
            if shelf.readerFeatures.forceSkipUnread == true {
                ReaderFocusSwitch(uiLanguage.ui("按钮快进可跳过未读"), isOn: shelf.bind(\.skipUnread))
                Text(shelf.prefs.holdSkip ? uiLanguage.ui("按住 Control 或长按画面可跳过未读，松开即停。") :
                      uiLanguage.ui("按住 Control 可跳过未读，松开即停。")).font(.footnote)
            } else if shelf.prefs.holdSkip {
                ReaderFocusSwitch(uiLanguage.ui("允许跳过未读台词"), isOn: shelf.bind(\.skipUnread))
            }
            if shelf.readerFeatures.resumeAfterChoice != nil {
                ReaderFocusSwitch(uiLanguage.ui("选择后继续自动"), isOn: shelf.readerBinding(.resumeAutomatic))
                ReaderFocusSwitch(uiLanguage.ui("选择后继续快进"), isOn: shelf.readerBinding(.resumeSkip))
            }
            if shelf.readerFeatures.countdown {
                ReaderFocusSwitch(uiLanguage.ui("倒数提示"), isOn: shelf.readerBinding(.countdown))
                    .accessibilityIdentifier("countdown")
            }
            if shelf.readerFeatures.fades != nil {
                ReaderFocusSwitch(uiLanguage.ui("画面淡入淡出"), isOn: shelf.readerBinding(.fades))
            }
            if shelf.readerFeatures.animations != nil {
                ReaderFocusSwitch(uiLanguage.ui("播放动画（下一段生效）"), isOn: shelf.readerBinding(.animations))
            }
            ReaderFocusSwitch(uiLanguage.ui("轻触反馈"), isOn: shelf.bind(\.haptics))
            ReaderFocusSwitch(uiLanguage.ui("减少动态效果"), isOn: shelf.bind(\.reducedMotion))
        } header: { Text("操作") }
        footer: { Text(inputHelp.readerFooter) }
        .listRowBackground(Steel.panel)
    }

    private func percent(_ source: String, _ key: WritableKeyPath<Preferences, Double>,
                         range: ClosedRange<Double> = 0 ... 1, commit: (() -> Void)? = nil) -> some View {
        let label = uiLanguage.ui(source)
        let binding = shelf.bind(key)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text("\(Int((binding.wrappedValue * 100).rounded()))%")
                    .monospacedDigit().foregroundColor(Steel.silver)
            }
            SettingSlider(label: label, identifier: "form-" + source, value: binding,
                          bounds: range, endpoints: range.lowerBound == 0 ? .volume : .none, commit:commit)
                .whileEditing(shelf,visible:activeControls())
        }
        .font(.callout).padding(.vertical, 4)
    }
}

@MainActor
struct SpeakerPanel: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    @State private var query = ""
    @FocusState private var searching: Bool

    private var names: [String] {
        let current = shelf.currentSpeaker
        var speakers = shelf.index?.speakers ?? []
        if let current, let pos = speakers.firstIndex(of: current) {
            speakers.remove(at: pos)
            speakers.insert(current, at: 0)
        }
        return speakers.filter { shelf.matchesVoiceLabel($0, query:query) }
    }

    var body: some View {
        List {
            // The sheet owns its header. Keep search visible even without a
            // system navigation bar or when no voice matches the filter.
            HStack(spacing:8) {
                Image(systemName:"magnifyingglass").foregroundColor(Steel.silver)
                    .accessibilityHidden(true)
                TextField(uiLanguage.ui("查找角色"),text:$query)
                    .textFieldStyle(.plain).focused($searching)
                    .readerFocusAction { searching = true }
                    .submitLabel(.search).onSubmit { searching=false }
                    .frame(minHeight:44)
                    .accessibilityIdentifier("speaker-search")
                if !query.isEmpty {
                    Button { query="" } label: {
                        Image(systemName:"xmark.circle.fill")
                            .frame(width:44,height:44).contentShape(Rectangle())
                    }
                    .readerInteractiveStyle(.plain)
                    .accessibilityLabel(uiLanguage.ui("清空搜索","検索をクリア"))
                    .accessibilityIdentifier("speaker-search-clear")
                }
            }
            .listRowBackground(Steel.panel)
            Section {
                VoiceLanguageRows(current: SettingSlider.editPermission(shelf, visible: {
                    shelf.editorPath.last == .speakers || (shelf.editorPath.isEmpty && shelf.panel == .speakers)
                }))
            }.listRowBackground(Steel.panel)
            Section {
                ForEach(names, id: \.self) { speaker in
                    NavigationLink(value: ReaderPanels.Editor.voice(speaker)) {
                        HStack(spacing: 10) {
                            Image(systemName: shelf.currentSpeaker == speaker ? "waveform" : "person")
                                .foregroundColor(Steel.gold).frame(width: 24)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(shelf.voiceLabel(speaker)).font(.headline)
                                if shelf.index?.designedJapaneseSamples[speaker] != nil {
                                    Text(shelf.index?.chineseSamples[speaker] == nil
                                        ? uiLanguage.ui("可试听日语","日本語で試聴可能")
                                        : uiLanguage.ui("可试听中日双语","中国語・日本語で試聴可能"))
                                        .font(.caption).foregroundColor(Steel.gold)
                                } else if shelf.index?.chineseSamples[speaker] != nil {
                                    Text(uiLanguage.ui("可试听中文")).font(.caption).foregroundColor(Steel.gold)
                                }
                                let zh = shelf.prefs.pitch(for: speaker, language: .zh)
                                let ja = shelf.prefs.pitch(for: speaker, language: .ja)
                                if zh != 0 || ja != 0 {
                                    Text(uiLanguage.uiFormat("中 %+.1f   日 %+.1f", zh, ja))
                                        .font(.caption.monospacedDigit()).foregroundColor(Steel.silver)
                                }
                            }
                            Spacer(minLength: 4)
                            Text(speaker == NarrationCatalog.actor ? uiLanguage.ui(shelf.displayedNarrationMode.label)
                                 : uiLanguage.ui(shelf.prefs.perSpeaker[speaker].map { shelf.tuningLabel(for:speaker,language:$0) } ?? "跟随默认"))
                                .font(.footnote).foregroundColor(Steel.silver)
                        }.frame(minHeight: 44)
                    }
                    .readerFocusEditor(.voice(speaker), shelf: shelf)
                }
            } footer: {
                Text(uiLanguage.ui("选择角色，分别调整中、日语音高。没有日语原声的角色台词，须有日文稿和匹配的同角色录音才可在本机补配日语。"))
            }.listRowBackground(Steel.panel)
        }
        .accessibilityIdentifier("speaker-list")
        .scrollContentBackground(.hidden).background(Steel.ink)
        .background {
            if searching {
                Color.clear.modifier(ReaderBackPrompt(presentedSheet:true) { searching=false })
            }
        }
    }
}

/// A previously indexed, immutable recording may be absent in a damaged
/// install. Only the visible tuning rows ask for an off-actor check.
struct TuningRecording: Equatable, Sendable {
    let take: String
    let language: VoiceLanguage
    let project: String
    let bundle: URL
    let documents: URL

    @MainActor init?(_ shelf: Shelf, sample: Dialogue?, language: VoiceLanguage) {
        guard let sample, sample.voice == nil, shelf.foreground, let index=shelf.index,
              let paths=shelf.paths, paths.usesFolder, paths.installed.isEmpty,
              let sources=index.voiceSources else { return nil }
        let project=index.story.projectID
        if let key=index.roles.designed(for:sample, project:project, language:language) {
            take=key
        } else {
            guard let binding=index.narration.binding(for:sample, in:project, language:language),
                  binding.recorded else { return nil }
            take=binding.take
        }
        guard sources.reusable(take,in:paths) else { return nil }
        self.language=language
        self.project=project
        bundle=paths.packaged
        documents=paths.documents
    }

    func missing(in paths: MediaPaths?) async -> Self? {
        guard let paths, paths.packaged == bundle, paths.documents == documents,
              paths.usesFolder, paths.installed.isEmpty, !Task.isCancelled else { return nil }
        let found=await Task.detached(priority:.utility) { [take, language] in
            paths.voiceClip(take, language:language) != nil
        }.value
        return found || Task.isCancelled ? nil : self
    }
}

/// Both tuning layouts use one route for explicit playback and committed
/// edits. A stop action must not turn into a replay if the clip just ended.
@MainActor
struct TuningAudition {
    let shelf: Shelf
    let actor: String
    let choice: String?
    let missing: [VoiceLanguage:TuningRecording]
    let current: () -> Bool
    let feedback: Binding<String?>

    var stopping: Bool { shelf.canStopAudition }
    func toggle(stopping: Bool) {
        guard current(), stopping == shelf.canStopAudition else { return }
        if stopping { shelf.stopAudition() }
        else { preview() }
    }

    /// Change the preference before selecting a line. This also covers
    /// hardware picker controls without listening for unrelated file reloads.
    func binding<T: Equatable>(_ value: Binding<T>) -> Binding<T> {
        Binding(get: { value.wrappedValue }, set: { next in
            guard current(), value.wrappedValue != next else { return }
            value.wrappedValue = next
            if actor == NarrationCatalog.actor && shelf.prefs.narrationMode == .off {
                feedback.wrappedValue = nil
                shelf.stopAudition()
            } else { preview() }
        })
    }

    func preview() {
        guard current(), shelf.canPreviewReference else { return }
        let language = shelf.tuningLanguage(for:actor)
        let ui = shelf.prefs.subtitles
        guard shelf.prefs.volume > 0, shelf.prefs.gain(for:actor) > 0 else {
            shelf.stopAudition()
            feedback.wrappedValue = ui.ui("请先调高配音和角色音量。", "ボイスとキャラクターの音量を上げてください。")
            return
        }
        feedback.wrappedValue = nil
        let sample = shelf.tuningSample(for: actor, language: language, choice: choice)
        let probe = TuningRecording(shelf, sample: sample, language: language)
        let absent = missing[language] == probe ? probe?.take : nil
        if let sample, shelf.canPreview(sample, language: language, missingTuningTake: absent) {
            shelf.play(sample, preferred: language)
        } else if language == .ja, let clip = shelf.index?.referenceClips[actor] {
            shelf.previewChannel(clip)
        } else {
            shelf.stopAudition()
            feedback.wrappedValue = ui.ui("当前语言暂无可用样音。", "この言語で試聴できる音声はありません。")
        }
    }
}

@MainActor
struct VoiceInspector: View {
    @State private var tuningFeedback: String?
    @State private var missingTuning: [VoiceLanguage:TuningRecording] = [:]
    @State private var japaneseSample: String?
    @State private var sampleVisit=0
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    let speaker: String

    var body: some View {
        let current=SettingSlider.editPermission(shelf, visible:{ shelf.editorPath.last == .voice(speaker) })
        let visit = sampleVisit
        let audition = TuningAudition(shelf:shelf, actor:speaker, choice:japaneseSample, missing:missingTuning,
                                      current:{ current() && visit == sampleVisit }, feedback:$tuningFeedback)
        let stopping = audition.stopping
        let sample = shelf.tuningCaption(for:speaker, choice:japaneseSample)
        return ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                Eyebrow(text: uiLanguage.ui("角色配音"))
                if speaker == NarrationCatalog.actor {
                    let modeSelection = audition.binding(shelf.narratorControl(current: current))
                    Picker(uiLanguage.ui("旁白语言"), selection: modeSelection) {
                        ForEach(shelf.narrationChoices) { mode in
                            Text(uiLanguage.ui(mode.label)).tag(mode)
                        }
                    }.pickerStyle(.segmented).accessibilityIdentifier("narration-mode")
                    .readerFocusValues(modeSelection, values: shelf.narrationChoices)
                    if let index = shelf.index {
                        let hint = uiLanguage.paired { index.narratorSummary($0, prefs: shelf.prefs, tuning: true) }
                        if !hint.isEmpty {
                            Text(verbatim: hint).font(.footnote).foregroundColor(Steel.silver)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    Picker(uiLanguage.ui("角色配音"), selection: audition.binding(shelf.speakerBinding(speaker))) {
                        Text(uiLanguage.ui("跟随默认")).tag(VoiceLanguage?.none)
                        ForEach(VoiceLanguage.allCases) { language in
                            Text(uiLanguage.ui(shelf.tuningLabel(for:speaker,language:language))).tag(Optional(language))
                        }
                    }.pickerStyle(.segmented)
                    .readerFocusValues(audition.binding(shelf.speakerBinding(speaker)), values: [nil] + VoiceLanguage.allCases.map { Optional($0) })
                }
                HStack(spacing:8) {
                    Text(uiLanguage.ui("角色音量")).font(.headline)
                    Spacer(minLength:0)
                    Text("\(Int((shelf.prefs.gain(for:speaker)*100).rounded()))%")
                        .monospacedDigit().foregroundColor(Steel.gold)
                        .accessibilityIdentifier("inspector-gain-value")
                    ToolButton(icon:stopping ? "stop.fill" : "play.fill",label:uiLanguage.ui(stopping ? "停止试听" : "试听")) {
                        audition.toggle(stopping:stopping)
                    }
                    .accessibilityIdentifier(stopping ? "inspector-stop" : "inspector-preview")
                }
                if let tuningFeedback, !stopping {
                    Text(verbatim:tuningFeedback).font(.footnote).foregroundColor(Steel.gold)
                }
                SettingSlider(label: uiLanguage.ui("角色音量"), identifier: "inspector-gain", value: shelf.gainBinding(speaker),
                              endpoints: .volume, commit: { audition.preview() })
                    .whileEditing(shelf,visible:{ shelf.editorPath.last == .voice(speaker) })
                if shelf.canPreviewReference, let clip = shelf.index?.referenceClips[speaker] {
                    ValueButton(title: uiLanguage.ui("原版样音"), icon: "speaker.wave.2") { if current() { shelf.previewReference(clip) } }
                }
                if let sample {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(text: uiLanguage.ui("试听台词"))
                        Text(sample.text).font(.system(size: 17, design: .serif))
                            .accessibilityIdentifier("tuning-preview-caption")
                            .foregroundColor(Steel.ivory).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                        if shelf.spokenID == sample.id, shelf.previewing {
                            Text(uiLanguage.notice(shelf.historyFeedback)).font(.footnote).foregroundColor(Steel.scarlet)
                                .accessibilityIdentifier("tuning-preview-status")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(15)
                    .modifier(PanelSurface())
                }
                tuning(.zh, sample:shelf.tuningSample(for:speaker, language:.zh, choice:japaneseSample))
                if speaker != NarrationCatalog.actor || shelf.index?.japaneseNarrationSample != nil {
                    tuning(.ja, sample:shelf.tuningSample(for:speaker, language:.ja, choice:japaneseSample))
                }
                Text(uiLanguage.ui("调整范围为 −4 到 +4 半音，步进 0.1 半音。语速保持不变。设置仅影响所选角色和语言，下一次播放时生效。"))
                    .font(.footnote).foregroundColor(Steel.silver)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
        .background(Steel.ink)
    }

    private func tuning(_ language: VoiceLanguage, sample: Dialogue?) -> some View {
        let current=SettingSlider.editPermission(shelf, visible:{ shelf.editorPath.last == .voice(speaker) })
        let setting = shelf.pitchBinding(speaker, language: language)
        let source=sampleVisit
        let probe=TuningRecording(shelf, sample:sample, language:language)
        let canListen = {
            guard current(), source==sampleVisit else { return false }
            guard let probe, missingTuning[language] == probe else { return true }
            return shelf.canPreview(sample,language:language,missingTuningTake:probe.take)
        }
        let exact = shelf.canPreview(sample, language:language,
            missingTuningTake:missingTuning[language] == probe ? probe?.take:nil)
        let preview = { if canListen() { shelf.previewAdjustment(for: speaker, language: language, japanese:japaneseSample) } }
        let voiceTitle: String
        if speaker == NarrationCatalog.actor {
            voiceTitle = language == .ja ? "日语旁白" : "中文旁白"
        } else if language == .ja && sample?.voice?.clean == nil {
            voiceTitle = "日语配音"
        } else {
            voiceTitle = language.label
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(uiLanguage.ui(voiceTitle))
                    .font(.headline).foregroundColor(Steel.ivory)
                Spacer()
                Text(String(format: "%+.1f 半音", setting.wrappedValue))
                    .font(.callout.monospacedDigit()).foregroundColor(Steel.gold)
                    .accessibilityIdentifier("inspector-pitch-" + language.rawValue + "-value")
                ToolButton(icon: "arrow.counterclockwise", label: uiLanguage.ui("重置\(voiceTitle)音高", "声の高さをリセット：\(SubtitleLanguage.ja.ui(voiceTitle))")) {
                    guard current() else { return }
                    setting.wrappedValue = 0
                    preview()
                }
                .accessibilityIdentifier("inspector-pitch-reset-" + language.rawValue)
            }
            HStack(spacing: 0) {
                ToolButton(icon: "minus", label: uiLanguage.ui("降低 0.1 半音")) {
                    guard current() else { return }
                    setting.wrappedValue -= 0.1
                    preview()
                }
                .disabled(setting.wrappedValue <= -4)
                .opacity(setting.wrappedValue <= -4 ? 0.5:1)
                SettingSlider(label: uiLanguage.ui("\(voiceTitle)音高", "\(SubtitleLanguage.ja.ui(voiceTitle))の声の高さ"), identifier: "inspector-pitch-" + language.rawValue,
                              value: setting, bounds: -4...4, step: 0.1,
                              commit: preview)
                    .whileEditing(shelf)
                ToolButton(icon: "plus", label: uiLanguage.ui("升高 0.1 半音")) {
                    guard current() else { return }
                    setting.wrappedValue += 0.1
                    preview()
                }
                .disabled(setting.wrappedValue >= 4)
                .opacity(setting.wrappedValue >= 4 ? 0.5:1)
            }
            if language == .ja, let next=shelf.otherJapaneseSample(for:speaker,sample:sample) {
                let title=next.voice == nil ? uiLanguage.ui("切换到日语独立声线","独自の日本語ボイスに切替")
                    : uiLanguage.ui("切换到日语原声","日本語の原音に切替")
                ValueButton(title:title,icon:"arrow.left.arrow.right") {
                    guard current(), source==sampleVisit else { return }
                    sampleVisit &+= 1
                    shelf.stopAudition()
                    japaneseSample=next.id
                }
                .accessibilityIdentifier("tuning-japanese-source")
            }
            if let sample, exact {
                HStack(spacing: 8) {
                    ValueButton(title: uiLanguage.ui("A 原调"), icon: "play.fill") {
                        guard canListen() else { return }
                        shelf.play(sample, preferred: language, originalPitch: true)
                    }
                    ValueButton(title: uiLanguage.ui("B 调整后"), icon: "waveform", primary: true) {
                        guard canListen() else { return }
                        shelf.play(sample, preferred: language)
                    }
                }
            } else {
                Text(speaker == NarrationCatalog.actor
                     ? (shelf.prefs.narrationMode == .off ? uiLanguage.ui("已关闭旁白。") : uiLanguage.ui("此语言的旁白录音或端侧语音暂不可用。"))
                     : uiLanguage.ui("这句暂时无法试听\(voiceTitle)，可先保存音调设置。", "この台詞の\(SubtitleLanguage.ja.ui(voiceTitle))は現在試聴できません。声の高さは先に保存できます。"))
                    .font(.footnote).foregroundColor(Steel.silver)
            }
        }
        .padding(15).modifier(PanelSurface())
        .task(id:probe) {
            let missing=await probe?.missing(in:shelf.paths)
            if !Task.isCancelled { missingTuning[language]=missing }
        }
    }
}
