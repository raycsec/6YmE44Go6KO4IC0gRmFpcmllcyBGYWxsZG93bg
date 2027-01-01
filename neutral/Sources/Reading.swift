import SwiftUI
import UIKit

/// The standard reader has a minimum 44-point picture and an independent
/// 44-point text interaction below its metadata. On a very short window the
/// two surfaces sit alongside each other instead of occluding either target.
struct ReadingBands {
    let bar, captionHeight, bottom, side:CGFloat
    let scene:CGRect
    let edgePadding:CGFloat
    var cardHeight:CGFloat { max(0,captionHeight-bottom) }
    var scrollTogether:Bool { cardHeight < 88 }
    var dividerInset:CGFloat { cardHeight < 89 ? 0:1 }

    init(_ size:CGSize, desired:CGFloat, stacked:Bool, hidden:Bool, concealed:Bool) {
        let w=size.width, h=size.height
        bar=hidden ? 0:(h<190 ? 44:52)
        bottom=stacked || h<190 ? 0:(h<460 ? 5:15)
        let available=max(1,h-bar)
        let visible = !hidden && !concealed
        // 144 = 3 targets of 44, two 3pt gaps and the two 3pt margins.
        // Prefer the side-by-side arrangement when a 16:9 image can
        // retain a full 44pt height. If two 44pt rows cannot fit even
        // without metadata, keep one column for the scene and scroll
        // the metadata with the transcript.
        let controls:CGFloat=144
        let artWidth:CGFloat=ceil(44.0*16/9)
        if visible && available<133 && (w>=controls+artWidth || (available<88 && w>=88)) {
            // In a one-row card the controls can scroll. Keep the 44pt
            // artwork height wherever an 80pt transcript still fits.
            side=max(44,min(artWidth,w-80),min(w-controls,max(126,w*0.42)))
            captionHeight=available
            scene=CGRect(x:0,y:bar,width:side,height:available)
        } else {
            side=0
            captionHeight=visible ? min(desired,max(0,available-44)):0
            scene=CGRect(x:0,y:bar,width:w,height:available-captionHeight)
        }
        edgePadding=stacked ? 0 : (h<460 ? min(8,max(0,(w-side-controls)/2)):23)
    }
}

/// Place each interactive surface in its own rectangle. The scene and
/// toolbar no longer need window-sized positioning or spacer containers.
private struct ReadingRegions: Layout {
    struct Region: LayoutValueKey {
        static let defaultValue: CGRect = .zero
    }
    let size: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for item in subviews {
            let region=item[Region.self]
            let origin=CGPoint(x:bounds.minX+region.minX,y:bounds.minY+region.minY)
            item.place(at:origin,anchor:.topLeading,proposal:ProposedViewSize(region.size))
        }
    }
}

// A button may finish its gesture after a sheet, an automatic turn or a
// workspace switch. Bind the command when we create the button, not when
// it fires. An audio interruption may require a *new* tap to resume.
@MainActor
extension Shelf {
    func readerCommand(paceSensitive: Bool = false,
                       _ perform: @escaping @MainActor (Shelf) -> Void) -> () -> Void {
        let owner = paceSensitive ? physicalInputChangedAt : inputChangedAt
        let sheet = sheetVisit, artwork = artworkVisit, turn = page
        let decision = stopped
        return { [weak self] in
            guard let self, engine != nil, page == turn, stopped == decision,
                  (paceSensitive ? physicalInputChangedAt : inputChangedAt) == owner,
                  sheetVisit == sheet, artworkVisit == artwork, panel == nil,
                  foreground, !hidden, !loading, !exitCommitted, !resumePrompt,
                  !selectFile, !transferring, alert == nil, progress == nil else { return }
            perform(self)
        }
    }
}

@MainActor
struct ReadingView: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let split = h > w * 0.84 && h >= 490
            let compact = h < 460
            let dual = shelf.prefs.subtitles == .both
            let desk = deskHeight(w, h, split, dual)
            let dock = shelf.stopped && !shelf.hidden ? DecisionDock(Playfield(geo.size,canvas:shelf.canvas)) : nil
            let bands=ReadingBands(geo.size,desired:desk,stacked:split,hidden:shelf.hidden,concealed:shelf.textConcealed)
            let scene=dock?.scene ?? bands.scene
            ReadingRegions(size:geo.size) {
                PictureStage(swipeRegion:SwipeRegion(scene,in:geo.size))
                    .accessibilityAction(named: uiLanguage.ui("历史记录"),
                                         shelf.readerCommand { $0.show(.history) })
                    .frame(width:scene.width,height:scene.height)
                    .contentShape(Rectangle())
                    .clipped()
                    .accessibilityHidden(dock != nil)
                    .layoutValue(key:ReadingRegions.Region.self,value:scene)
                if !shelf.hidden && !shelf.stopped {
                    ReaderTools(width:w,height:bands.bar)
                        .frame(width:w,height:bands.bar)
                        .reserveVolumeArea(shelf.panel == nil)
                        .background {
                            LinearGradient(colors: [Steel.ink.opacity(0.86), Steel.ink.opacity(split ? 0.94 : 0.48)],
                                           startPoint: .top, endPoint: .bottom)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                        .layoutValue(key:ReadingRegions.Region.self,value:CGRect(x:0,y:0,width:w,height:bands.bar))
                    if !shelf.textConcealed {
                        let card=CGRect(x:bands.side,y:h-bands.captionHeight,width:w-bands.side,height:bands.captionHeight)
                        DialogueCard(stacked:split,compact:compact,narrow:card.width<420 || card.height<112,
                                     bands:bands)
                            .frame(maxWidth: split ? .infinity : 1050)
                            .padding(.horizontal,bands.edgePadding)
                            .padding(.bottom,bands.bottom)
                            .frame(width:card.width,height:card.height)
                            .reserveVolumeArea(shelf.panel == nil)
                            .accessibilityElement(children:.contain)
                            .layoutValue(key:ReadingRegions.Region.self,value:card)
                    }
                } else if let controls = dock?.controls {
                    DecisionsView()
                        .frame(width:controls.width,height:controls.height)
                        .clipped()
                        .layoutValue(key:ReadingRegions.Region.self,value:controls)
                }
            }
            .background { Steel.ink.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true) }
            .frame(width: w, height: h)
        }
        .onDisappear { if shelf.pace == .skip { shelf.stopPace() } }
        #if DEBUG && targetEnvironment(simulator)
        .modifier(CaptionWindowProbe())
        #endif
    }

    private func deskHeight(_ width: CGFloat, _ height: CGFloat, _ stacked: Bool, _ dual: Bool) -> CGFloat {
        let font = CGFloat(shelf.prefs.textSize)
        if stacked {
            if shelf.line?.bg?.clean == nil && (shelf.line?.layers ?? []).isEmpty {
                // The vector setting can occupy the extra height without cropping any supplied art.
                return (height * (dual ? 0.48 : 0.41)).clamped(to: min(225, height * 0.46) ... 460)
            }
            let space = height - 52 - width * 9 / 16
            return space.clamped(to: height * 0.36 ... height * 0.62)
        }
        let lines: CGFloat = dual ? 4.8 : 3.6
        let wanted = (font + 6) * lines + (height < 460 ? 51 : 88)
        return wanted.clamped(to: min(122, height * 0.51) ... max(123, height * 0.49))
    }
}

/// Only the command group scrolls. The scene and the subtitle surface keep
/// their own hit regions, and each control remains an accessibility element.
@MainActor
struct CommandScroll<Content: View>: View {
    @Environment(\.interfaceLanguage) private var uiLanguage
    let height: CGFloat
    let identifier: String
    let content: Content

    init(height: CGFloat, identifier: String, @ViewBuilder content: () -> Content) {
        self.height = height
        self.identifier = identifier
        self.content = content()
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators:true) { content }
            .frame(height:height)
            .accessibilityElement(children:.contain)
            .accessibilityLabel(uiLanguage.ui("阅读工具栏"))
            .accessibilityHint(uiLanguage.ui("上下滑动查看更多按钮"))
            .accessibilityIdentifier(identifier)
    }
}

@MainActor
private struct ReaderTools: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    let width: CGFloat
    let height: CGFloat
    @EnvironmentObject private var pads: ReaderGamepads

    private func openTool(_ target:ReaderPanel) -> () -> Void {
        shelf.readerCommand { [pads] current in
            guard !current.stopped, !pads.hasPrompt else { return }
            current.show(target)
        }
    }

    var body: some View {
        if StageLayout.toolbarNeedsScroll(width) {
            let columns = Array(repeating: GridItem(.flexible(minimum:44), spacing:0),
                                count:StageLayout.toolbarColumns(width))
            CommandScroll(height:height, identifier:"reader-tools-scroll") {
                LazyVGrid(columns:columns, spacing:0) { buttons }
                    .padding(.horizontal,5)
            }
        } else {
            HStack(spacing:0) { buttons }.padding(.horizontal,5)
        }
    }

    @ViewBuilder private var buttons: some View {
            Button(action:openTool(.library)) {
                if StageLayout.toolbarNeedsScroll(width) {
                    Image(systemName:"list.bullet").frame(width:44,height:44).contentShape(Rectangle())
                } else {
                  VStack(alignment: .leading, spacing: 3) {
                    let place = shelf.line?.place?.clean ?? shelf.scene?.title(in: shelf.prefs.subtitles)
                    Text(place ?? uiLanguage.compactUI("章节"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Steel.ivory).lineLimit(1).minimumScaleFactor(0.7)
                    if let reader = shelf.engine, let scene = reader.scene {
                        Text("\(reader.currentRow + 1) / \(scene.lines.count)")
                            .font(.system(size: 10, design: .monospaced)).foregroundColor(Steel.gold)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.leading, 12)
                .contentShape(Rectangle())
                }
            }
            .readerInteractiveStyle(.plain)
            .accessibilityLabel(uiLanguage.ui("选择章节"))
            if width >= 520 || StageLayout.toolbarNeedsScroll(width) {
                ToolButton(icon: "bookmark", label: uiLanguage.ui("存档和读取"), action: openTool(.bookmarks))
            }
            ToolButton(icon: "clock.arrow.circlepath", label: uiLanguage.ui("历史记录"), action: openTool(.history))
            ToolButton(icon: shelf.pace == .automatic ? "pause.fill" : "play.fill",
                       label: shelf.pace == .automatic ? uiLanguage.ui("暂停自动阅读") : uiLanguage.ui("自动阅读"),
                       active: shelf.pace == .automatic,
                       action: shelf.readerCommand(paceSensitive:true) { $0.toggleAutomatic() })
                .modifier(AutomaticMeter(enabled:true,iconOnly:true))
            ToolButton(icon: "eye.slash", label: uiLanguage.ui("隐藏对话框")) { [visit=ReaderImageVisit(shelf)] in
                visit.hide(shelf)
            }
            #if DEBUG && targetEnvironment(simulator)
            .accessibilityIdentifier("nav-window-hide")
            #endif
            ToolButton(icon: "line.3.horizontal", label: uiLanguage.ui("菜单"), action:openTool(.menu))
                .accessibilityIdentifier("reader-menu")
    }
}


#if DEBUG && targetEnvironment(simulator)
@MainActor private enum CaptionCounter {
    static let active:Bool = {
        let args=ProcessInfo.processInfo.arguments
        return args.contains("-SessionCheck") && args.contains("-GenericNavigation") &&
               (args.contains("-ProbeReaderEntry") || args.contains("-TallSecondLine"))
    }()
    static var values=Array(repeating:0,count:7)
    static func bump(_ index:Int) {
        if active { values[index]=min(255,values[index]+1) }
    }
}
#endif

/// The text, its full tap area and its VoiceOver element share one UIButton.
/// Fit short lines directly in the card. Only an overflowing transcript
/// owns a scroll view, which cancels the button as soon as scrolling begins.
@MainActor
private final class ReadingLineHost: UIView {
    private final class Overflow: UIScrollView {
        override func touchesShouldCancel(in view: UIView) -> Bool {
            view is Action || super.touchesShouldCancel(in:view)
        }
    }

    final class Action: UIButton {

    #if DEBUG && targetEnvironment(simulator)
    // Only the isolated generic chapter test requests this value. Keep
    // the real label, native actions, routing, geometry and AX traits.
    private let sampleEntry=CaptionCounter.active
    private var measuringEntry=false
    override var accessibilityValue:String? {
      get {
        guard sampleEntry, accessibilityIdentifier=="next-line", Thread.isMainThread, !measuringEntry
        else { return super.accessibilityValue }
        measuringEntry=true
        defer { measuringEntry=false }
        return captionSample()
      }
      set { super.accessibilityValue=newValue }
    }


    private func captionSample() -> String {
        let hit=entryBits()
        var ax=0
        if isAccessibilityElement { ax |= 1 }
        if accessibilityTraits.contains(.button) { ax |= 2 }
        let area=accessibilityFrame
        if !area.isNull && !area.isEmpty && !area.isInfinite {
            ax |= 4
            if area.contains(accessibilityActivationPoint) { ax |= 8 }
        }
        if advance != nil { ax |= 16 }
        var item:UIView?=superview
        while let v=item {
            if v.isAccessibilityElement { ax |= 32 }
            if v.accessibilityElementsHidden { ax |= 64 }
            if v.accessibilityViewIsModal { ax |= 128 }
            item=v.superview
        }
        return "nav-cap-" + ([hit,ax]+CaptionCounter.values).map {String($0)}.joined(separator:",")
    }
    private func entryBits() -> Int {
      var mask=131072
      guard let base=window, !bounds.isEmpty, !bounds.isInfinite,
            bounds.midX.isFinite, bounds.midY.isFinite else { return mask }
      mask |= 1
      if isEnabled { mask |= 2 }
      if isUserInteractionEnabled { mask |= 4 }
      guard let parent=superview else { return mask }
      let visible=parent.convert(parent.bounds,to:self).intersection(bounds)
      guard !visible.isEmpty,!visible.isNull else { return mask }
      let center=CGPoint(x:visible.midX,y:visible.midY)
      if point(inside:center,with:nil) { mask |= 8 }
      let p=convert(center,to:base)
      guard p.x.isFinite,p.y.isFinite else { return mask }
      var firstScroll:UIScrollView?
      var item:UIView?=self
      while let v=item {
        if v.isHidden { mask |= 16 }
        if v.alpha<=0.01 { mask |= 32 }
        if v !== self && !v.isUserInteractionEnabled { mask |= 64 }
        let sample=v.convert(p,from:base)
        if !v.bounds.contains(sample) {
          mask |= 128
          if v.clipsToBounds { mask |= 8192 }
        }
        if v !== self && !v.point(inside:sample,with:nil) { mask |= 256 }
        if firstScroll==nil,let scroll=v as? UIScrollView {
          firstScroll=scroll
          mask |= 512
          if scroll.bounds.contains(sample) { mask |= 1024 }
          if scroll.isTracking || scroll.isDragging || scroll.isDecelerating { mask |= 2048 }
        }
        if v === base { break }
        item=v.superview
      }
      if base.bounds.contains(p) { mask |= 4096 }
      if let actual=base.hitTest(p,with:nil) {
        let target:Int
        if actual === self { target=1 }
        else if actual.isDescendant(of:self) { target=2 }
        else if actual === firstScroll { target=3 }
        else if isDescendant(of:actual) { target=4 }
        else if actual is UIControl { target=5 }
        else { target=6 }
        mask |= target << 14
      }
      return mask
    }
    #endif

        var advance: (() -> Void)?
        private var contact: CGPoint?

        // A short line has no pan recognizer. Do not turn on a drag that
        // ends over this wide button, even if it returns to the start point.
        override func touchesBegan(_ touches:Set<UITouch>, with event:UIEvent?) {
            #if DEBUG && targetEnvironment(simulator)
            CaptionCounter.bump(0)
            #endif
            contact=touches.first?.location(in:nil)
            super.touchesBegan(touches,with:event)
        }

        private func stillTapping(_ touches:Set<UITouch>, _ event:UIEvent?) -> Bool {
            guard let contact, let point=touches.first?.location(in:nil) else { return false }
            if hypot(point.x-contact.x,point.y-contact.y) <= 12 { return true }
            touchesCancelled(touches,with:event)
            return false
        }

        override func touchesMoved(_ touches:Set<UITouch>, with event:UIEvent?) {
            if stillTapping(touches,event) { super.touchesMoved(touches,with:event) }
        }

        override func touchesEnded(_ touches:Set<UITouch>, with event:UIEvent?) {
            defer { contact=nil }
            #if DEBUG && targetEnvironment(simulator)
            CaptionCounter.bump(1)
            #endif
            if stillTapping(touches,event) { super.touchesEnded(touches,with:event) }
        }

        override func touchesCancelled(_ touches:Set<UITouch>, with event:UIEvent?) {
            contact=nil
            #if DEBUG && targetEnvironment(simulator)
            CaptionCounter.bump(2)
            #endif
            super.touchesCancelled(touches,with:event)
        }

        override var isHighlighted: Bool {
            didSet {
                guard isHighlighted != oldValue else { return }
                backgroundColor = isHighlighted ? UIColor.white.withAlphaComponent(0.10) : .clear
            }
        }

        override var accessibilityFrame: CGRect {
            get {
                guard let viewport=superview as? UIScrollView, window != nil else {
                    return super.accessibilityFrame
                }
                let shown = viewport.convert(viewport.bounds, to: self).intersection(bounds)
                guard !shown.isNull, !shown.isEmpty else { return .zero }
                return UIAccessibility.convertToScreenCoordinates(shown, in:self)
            }
            set { super.accessibilityFrame = newValue }
        }

        // Use the visible part of a long caption, even at its last line.
        override var accessibilityActivationPoint: CGPoint {
            get {
                let visible=accessibilityFrame
                guard !visible.isEmpty else { return super.accessibilityActivationPoint }
                return CGPoint(x:visible.midX,y:visible.midY)
            }
            set { super.accessibilityActivationPoint=newValue }
        }

        @objc func turn() {
            guard isEnabled, window != nil else { return }
            #if DEBUG && targetEnvironment(simulator)
            CaptionCounter.bump(3)
            #endif
            advance?()
        }
    }

    let action = Action(frame:.zero)

    // A sheet may leave the underlying card onscreen. Retain its layout,
    // but withdraw both the native accessibility element and its action.
    func exposeLine(_ exposed:Bool, enabled:Bool, advance:(() -> Void)?) {
        accessibilityElementsHidden = !exposed
        isUserInteractionEnabled = exposed
        // Keep the rendered transcript in place while its sheet owns input.
        // Publish the native control and its text only for the visible page.
        action.isUserInteractionEnabled = exposed
        action.accessibilityElementsHidden = !exposed
        action.accessibilityIdentifier = exposed ? "next-line" : nil
        action.accessibilityLabel = exposed ? format?.primary : nil
        action.accessibilityValue = exposed ? format?.secondary : nil
        action.isAccessibilityElement = exposed
        action.isEnabled = exposed && enabled
        action.advance = exposed && enabled ? advance : nil
    }

    private var words: (UIView & UIContentView)?
    private var format: Format?
    private var overflow: Overflow?
    private var measured: CGSize?

    struct Format: Equatable {
        let page: UUID
        let primary: String
        let secondary: String?
        let font: String
        let point: CGFloat
        let compact: Bool
        let size: DynamicTypeSize
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let words, bounds.width>0, bounds.height>0 else { return }
        let width=bounds.width
        if measured?.width != width {
            let natural=words.systemLayoutSizeFitting(
                CGSize(width:width,height:0), withHorizontalFittingPriority:.required,
                verticalFittingPriority:.fittingSizeLevel)
            measured=CGSize(width:width,height:ceil(natural.height))
        }
        guard let measured else { return }
        let height=max(44,measured.height)
        if height>bounds.height {
            let scroll:Overflow
            if let overflow { scroll=overflow }
            else {
                scroll=Overflow(frame:bounds)
                scroll.contentInsetAdjustmentBehavior = .never
                scroll.scrollsToTop=false
                scroll.canCancelContentTouches=true
                scroll.delaysContentTouches=false
                scroll.showsHorizontalScrollIndicator=false
                scroll.backgroundColor = .clear
                addSubview(scroll)
                scroll.addSubview(action)
                overflow=scroll
            }
            scroll.frame=bounds
            action.frame=CGRect(x:0,y:0,width:width,height:height)
            scroll.contentSize=action.bounds.size
        } else {
            if let scroll=overflow {
                addSubview(action)
                scroll.removeFromSuperview()
                overflow=nil
            }
            action.frame=bounds
        }
        words.frame=CGRect(origin:.zero,size:measured)
    }

    func render<V: View>(_ content: V, format key: Format) {
        guard format != key else { return }
        format=key
        measured=nil
        setNeedsLayout()
        let config=UIHostingConfiguration { content }.margins(.all,0)
        if let words {
            words.configuration=config
            words.invalidateIntrinsicContentSize()
            return
        }
        let label=config.makeContentView()
        words=label
        clipsToBounds=true
        isAccessibilityElement=false
        backgroundColor = .clear
        action.isPointerInteractionEnabled=true
        action.addTarget(action,action:#selector(Action.turn),for:.primaryActionTriggered)
        label.isUserInteractionEnabled=false
        label.accessibilityElementsHidden=true
        label.backgroundColor = .clear
        addSubview(action)
        action.addSubview(label)
    }
}

@MainActor
private struct ReadingLine<V: View>: UIViewRepresentable {
    let content: V
    let format: ReadingLineHost.Format
    let advance: () -> Void
    let covered: Bool
    @Environment(\.isEnabled) private var enabled

    func makeUIView(context: Context) -> ReadingLineHost {
        ReadingLineHost(frame:.zero)
    }

    func updateUIView(_ view: ReadingLineHost, context: Context) {
        view.render(content,format:format)
        view.exposeLine(!covered,enabled:enabled,advance:advance)
    }

    static func dismantleUIView(_ view: ReadingLineHost, coordinator: ()) {
        view.exposeLine(false,enabled:false,advance:nil)
    }
}

@MainActor
private struct DialogueCard: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    let stacked: Bool
    let compact: Bool
    let narrow: Bool
    let bands: ReadingBands
    @Environment(\.dynamicTypeSize) private var typeSize
    private var covered: Bool {
        shelf.panel != nil || shelf.progress != nil || shelf.selectFile
    }

    var body: some View {
        let radius: CGFloat = stacked ? 0 : (compact ? 11 : 16)
        VStack(alignment: .leading, spacing: 0) {
            if let line = shelf.line {
                let advance=advanceAction(line)
                if bands.scrollTogether {
                    // The first visible surface is always the dialogue, even
                    // if a single 44pt row is all the height we have.
                    ScrollView(.vertical,showsIndicators:true) {
                        VStack(spacing:0) {
                            page(line,minimum:44,advance:advance)
                            ScrollView(.horizontal,showsIndicators:true) {
                                metadata(line,advance:advance)
                                    .fixedSize(horizontal:true,vertical:true)
                            }
                            .frame(minHeight:44)
                        }
                    }
                    .id(shelf.page)
                } else {
                    metadata(line,advance:advance)
                    let font=shelf.prefs.dialogueTypeface(CGFloat(shelf.prefs.textSize))
                    ReadingLine(content:transcript(line).lineLimit(nil).fixedSize(horizontal:false,vertical:true),
                                format:.init(page:shelf.page,
                                             primary:line.primary(in:uiLanguage).clean ?? uiLanguage.ui("下一句"),
                                             secondary:line.secondary(in:uiLanguage),
                                             font:font.fontName,point:font.pointSize,compact:compact,size:typeSize),
                                advance:advance,
                                covered:covered)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .id(shelf.page)
                        .id(shelf.inputChangedAt)
                }
                if stacked { footer(advance:advance) }
            }
        }
        .padding(.top,bands.dividerInset)
        // Keep the mask and border off the interactive UIKit subtree.
        .background {
            let outline=RoundedRectangle(cornerRadius:radius,style:.continuous)
            outline.fill(Steel.ink.opacity(stacked ? 1 : shelf.prefs.opacity))
                .overlay(alignment:.top) {
                    Rectangle()
                        .fill(LinearGradient(colors:[Steel.scarlet,Steel.gold.opacity(0.50),.clear],
                                             startPoint:.leading,endPoint:.trailing))
                        .frame(height:1)
                }
                .clipShape(outline)
                .overlay(outline.strokeBorder(stacked ? Color.clear : Steel.line,lineWidth:0.8))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func page(_ line:Dialogue,minimum:CGFloat,advance:@escaping () -> Void) -> some View {
        let button = Button(action:advance) {
            transcript(line)
                .lineLimit(nil)
                .fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,minHeight:max(44,minimum),alignment:.topLeading)
                .contentShape(Rectangle())
        }
        .readerInteractiveStyle(.plain)
        .accessibilityLabel(Text(verbatim:line.primary(in:uiLanguage).clean ?? uiLanguage.ui("下一句")))
        .accessibilityValue(Text(verbatim:line.secondary(in:uiLanguage) ?? ""))
        .accessibilityIdentifier(covered ? "" : "next-line")
        .accessibilityHidden(covered)
        .allowsHitTesting(!covered)
        .id(shelf.inputChangedAt)
        if #available(iOS 17.0, *) {
            button.contentShape(.accessibility,Rectangle())
        } else {
            // The full-width label supplies the rectangular hit area on iOS 16.
            button
        }
    }

    // A release from a previous line or a dismissed sheet must not
    // acknowledge a new line, reveal a hidden card, or skip a decision.
    private func advanceAction(_ line: Dialogue) -> () -> Void {
        let visit=MenuSheet.Visit(shelf)
        let boundary=shelf.inputChangedAt
        let id=line.id
        return { [weak shelf] in
            guard let shelf, visit.active(shelf,panel:nil), boundary == shelf.inputChangedAt,
                  !shelf.loading, !shelf.selectFile, shelf.progress==nil,
                  shelf.line?.id == id, !shelf.stopped, !shelf.hidden, !shelf.textConcealed else { return }
            #if DEBUG && targetEnvironment(simulator)
            CaptionCounter.bump(4)
            let previousPage=shelf.page
            #endif
            shelf.advance()
            #if DEBUG && targetEnvironment(simulator)
            if previousPage != shelf.page { CaptionCounter.bump(5) }
            if shelf.stopped { CaptionCounter.bump(6) }
            #endif
        }
    }

    @ViewBuilder
    private func footer(advance:@escaping () -> Void) -> some View {
        if let scene = shelf.scene, let reader = shelf.engine {
            HStack(spacing: 12) {
                Text(scene.title(in: shelf.prefs.subtitles))
                    .font(.caption).foregroundColor(Steel.silver).lineLimit(1)
                    .frame(maxWidth: 260, alignment: .leading)
                ProgressView(value: Double(reader.currentRow + 1), total: Double(max(scene.lines.count, 1)))
                    .tint(Steel.gold.opacity(0.8))
                    .accessibilityLabel(uiLanguage.ui("本章进度"))
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .padding(.bottom, 5)
        }
        HStack(spacing: 5) {
            ToolButton(icon: "bookmark", label: uiLanguage.ui("存档和读取"), action:shelf.readerCommand { $0.show(.bookmarks) })
            ToolButton(icon: "textformat.size", label: uiLanguage.ui("阅读设置"), action:shelf.readerCommand { $0.show(.settings) })
            if shelf.index?.hasJapanese == true {
                Menu {
                    Button(action: shelf.readerCommand { $0.bind(\.followsDefaultLanguage).wrappedValue = true }) {
                        Label(uiLanguage.ui("跟随默认游戏语言"),
                              systemImage: shelf.prefs.followsDefaultLanguage ? "checkmark" : "globe")
                    }.accessibilityIdentifier("reading-default-language")
                    ForEach(SubtitleLanguage.allCases) { language in
                        Button(action: shelf.readerCommand { $0.bind(\.subtitles).wrappedValue = language }) {
                            if !shelf.prefs.followsDefaultLanguage && shelf.prefs.subtitles == language {
                                Label(uiLanguage.ui(language.label), systemImage: "checkmark")
                            } else {
                                Text(uiLanguage.ui(language.label))
                            }
                        }.accessibilityIdentifier("reading-language-" + language.rawValue)
                    }
                } label: {
                    Image(systemName: "character.book.closed")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(Steel.ivory)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }.accessibilityLabel(uiLanguage.ui("切换字幕语言"))
                .readerFocusAdjust { direction in
                    let choices: [SubtitleLanguage?] = [nil] + SubtitleLanguage.allCases.map { Optional($0) }
                    let selected = shelf.prefs.followsDefaultLanguage ? nil : Optional(shelf.prefs.subtitles)
                    let offset = choices.firstIndex(of: selected) ?? 0
                    let next = choices[(offset + (direction > 0 ? 1 : -1) + choices.count) % choices.count]
                    shelf.readerCommand { active in
                        if let next { active.bind(\.subtitles).wrappedValue = next }
                        else { active.bind(\.followsDefaultLanguage).wrappedValue = true }
                    }()
                }
            }
            if shelf.index?.speakers.isEmpty == false {
                ToolButton(icon: "waveform", label: uiLanguage.ui("角色配音"), action:shelf.readerCommand { $0.show(.speakers) })
            }
            Spacer()
            Button(action:advance) {
                HStack(spacing: 7) {
                    Text(uiLanguage.ui("下一句")).font(.callout)
                    Image(systemName: "chevron.right").font(.footnote)
                }
                .foregroundColor(Steel.ivory).padding(.horizontal, 14)
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .readerInteractiveStyle(.plain)
        }
        .padding(.horizontal, 9).padding(.bottom, 5)
    }

    private func metadata(_ line: Dialogue,advance:@escaping () -> Void) -> some View {
        let replayPage = shelf.page, replayOwner = shelf.inputChangedAt
        let speaker = line.speaker(in: shelf.prefs.subtitles)
        let scrolling=narrow || typeSize > .large
        func status(_ text:String)->String {
            scrolling ? text.replacingOccurrences(of:"\n",with:" / "):text
        }
        let information=HStack(spacing:9) {
            Rectangle().fill(Steel.scarlet).frame(width: 3, height: compact ? 13 : 17)
            Text(status(speaker.isEmpty ? uiLanguage.ui("旁白") : speaker))
                .font(.system(size: compact ? 15 : 18, weight: .semibold, design: .serif))
                .foregroundColor(Steel.gold)
                .lineLimit(!scrolling && speaker.isEmpty && uiLanguage == .both ? 2:1).minimumScaleFactor(0.72)
            if shelf.pace != .manual {
                Eyebrow(text:status(shelf.pace == .automatic ? uiLanguage.ui("自动") : uiLanguage.ui("快进")))
            }
            if !scrolling { Spacer(minLength:3) }
            if let voice = line.voice, !voice.isEmpty {
                if shelf.spokenID == line.id, shelf.playback?.requested == .zh, shelf.playback?.language == .ja {
                    Text(status(uiLanguage.ui("中文缺失 · 日语"))).font(.caption2).foregroundColor(Steel.gold)
                } else if let language = shelf.playback?.language, shelf.spokenID == line.id {
                    Text(status(uiLanguage.ui(language.label))).font(.caption2).foregroundColor(Steel.silver)
                } else if shelf.spokenID == line.id, shelf.playback == nil {
                    Text(status(shelf.prefs.volume == 0 ? uiLanguage.ui("静音") : uiLanguage.ui("缺少语音"))).font(.caption2).foregroundColor(Steel.silver)
                }
            }
        }
        return HStack(spacing:scrolling ? 3:9) {
            if scrolling && !bands.scrollTogether {
                ScrollView(.horizontal,showsIndicators:false) {
                    information.fixedSize(horizontal:true,vertical:false)
                        .lineLimit(1).minimumScaleFactor(0.72)
                        .frame(minHeight:44,maxHeight:44)
                        .accessibilityElement(children:.combine)
                }
                .frame(minWidth:44,maxWidth:.infinity).frame(height:44)
                .accessibilityIdentifier("reader-status")
            } else if bands.scrollTogether {
                information.accessibilityElement(children:.combine)
                    .accessibilityIdentifier("reader-status")
            } else { information }
            if let voice = line.voice, !voice.isEmpty {
                ToolButton(icon: "speaker.wave.2", label: uiLanguage.ui("重播语音")) {
                    guard replayPage == shelf.page, replayOwner == shelf.inputChangedAt, shelf.panel == nil else { return }
                    shelf.replay()
                }
            } else {
                if shelf.replayCue != nil {
                    // The final speaker is known after the asynchronous lookup.
                    let voiceTitle = uiLanguage.ui("重播最近配音")
                    ToolButton(icon: "gobackward", label: voiceTitle) {
                        guard replayPage == shelf.page, replayOwner == shelf.inputChangedAt, shelf.panel == nil else { return }
                        shelf.replay()
                    }
                        .accessibilityIdentifier("replay-recent")
                }
                if !stacked {
                    ToolButton(icon: "chevron.forward", label: uiLanguage.ui("下一句")) { advance() }
                }
            }
        }
        .frame(minHeight: 44)
        .padding(.leading, compact ? (scrolling ? 3:15) : (scrolling ? 3:22))
        .padding(.trailing, scrolling ? 3:9)
    }

    private func transcript(_ line: Dialogue) -> some View {
        let first = line.primary(in: shelf.prefs.subtitles)
        let secondary = line.secondary(in: shelf.prefs.subtitles)
        let point = CGFloat(shelf.prefs.textSize)
        return VStack(alignment: .leading, spacing: 10) {
            Text(first.isEmpty ? "⋯" : first)
                .font(Font(shelf.prefs.dialogueTypeface(point)))
                .foregroundColor(Steel.ivory)
                .lineSpacing(compact ? 3.5 : 7)
                .readingGuide(line,language:shelf.prefs.subtitles,
                              font:shelf.prefs.dialogueTypeface(point),tint:Steel.ivory,spacing:compact ? 3.5:7)
                .fixedSize(horizontal: false, vertical: true)
            if let secondary {
                Text(secondary)
                    .font(Font(shelf.prefs.dialogueTypeface(max(14,point * 0.80))))
                    .foregroundColor(Steel.silver)
                    .lineSpacing(4)
                    .readingGuide(line,language:shelf.prefs.subtitles,secondary:true,
                                  font:shelf.prefs.dialogueTypeface(max(14,point*0.80)),tint:Steel.silver,spacing:4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, compact ? 15 : 22)
        .padding(.bottom, compact ? 8 : 14)
    }
}

/// The second line is a translation, independent of the presence of ruby.
/// readingGuide replaces only the annotated row and never appends a duplicate.
@MainActor
struct DecisionPrompt: View {
    @EnvironmentObject private var shelf: Shelf
    let primaryTint: Color
    let secondaryTint: Color

    var body: some View {
        if let line = shelf.line, let prompt = line.primary(in:shelf.prefs.subtitles).clean {
            let point = CGFloat(shelf.prefs.textSize)
            let face = shelf.prefs.dialogueTypeface(point)
            VStack(spacing: 5) {
                Text(prompt).font(Font(face)).foregroundColor(primaryTint)
                    .lineSpacing(3)
                    .readingGuide(line,language:shelf.prefs.subtitles,font:face,tint:primaryTint,spacing:3)
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel(Text(verbatim:prompt))
                    .accessibilityIdentifier("choice-prompt-primary")
                if let second = line.secondary(in:shelf.prefs.subtitles) {
                    let small = shelf.prefs.dialogueTypeface(max(14,point * 0.80))
                    Text(second).font(Font(small)).foregroundColor(secondaryTint)
                        .lineSpacing(3)
                        .readingGuide(line,language:shelf.prefs.subtitles,secondary:true,
                                      font:small,tint:secondaryTint,spacing:3)
                        .accessibilityElement(children:.ignore)
                        .accessibilityLabel(Text(verbatim:second))
                        .accessibilityIdentifier("choice-prompt-secondary")
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal:false,vertical:true)
            .accessibilityElement(children:.contain)
        }
    }
}

/// Focus is independent from the game's "already chosen" decoration.
@MainActor
struct FocusedOption: ViewModifier {
    @EnvironmentObject private var shelf:Shelf
    let row:Int
    func body(content:Content) -> some View {
        let token=shelf.choicePresentation
        let active=shelf.choiceFocus == row
        return content
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius:5)
                        .inset(by:2)
                        .stroke(Color(red:1,green:0.83,blue:0.42),lineWidth:3)
                        .shadow(color:.black.opacity(0.82),radius:2)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityAddTraits(active ? .isSelected : [])
            .onHover {
                guard shelf.choicePresentation == token else { return }
                shelf.pointToChoice(row,active:$0,page:token.page)
            }
            .id("option-\(row)")
    }
}

@MainActor
struct ChoiceScrolling: ViewModifier {
    @EnvironmentObject private var shelf:Shelf
    let viewport: CGSize
    func body(content:Content) -> some View {
        ScrollViewReader { proxy in
            // A different prompt starts at the top, even when it has exactly
            // the same rows. Reopening a hidden prompt restores explicit
            // keyboard/gamepad focus without snapping to a hovering pointer.
            content.id(shelf.page)
                .onAppear { revealFocus(proxy) }
                .onChange(of:viewport) { _ in revealFocus(proxy) }
                .onChange(of:shelf.keyboardChoice) { _ in revealFocus(proxy) }
        }
    }
    private func revealFocus(_ proxy:ScrollViewProxy) {
        if let selected = shelf.keyboardChoice { proxy.scrollTo("option-\(selected)") }
    }
}

/// A released button, a VoiceOver command or a hidden margin tap may arrive
/// after another input has restored the page. Do not toggle the next page.
@MainActor
struct ReaderImageVisit {
    private let page:UUID
    private let input,artwork:UInt64

    init(_ shelf:Shelf) {
        page=shelf.page
        input=shelf.inputChangedAt
        artwork=shelf.artworkVisit
    }
    func active(_ shelf:Shelf,hidden:Bool) -> Bool {
        shelf.page==page && shelf.inputChangedAt==input && shelf.artworkVisit==artwork &&
        shelf.hidden==hidden && shelf.panel==nil && shelf.engine != nil &&
        shelf.acceptsGamepadInput && !shelf.exitCommitted
    }
    func hide(_ shelf:Shelf) {
        guard active(shelf,hidden:false) else { return }
        shelf.toggleHidden()
    }
    func save(_ shelf:Shelf) {
        guard active(shelf,hidden:false) else { return }
        shelf.exportOriginal()
    }
}

@MainActor
private struct DecisionsView: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    private var pictureActions:some View {
        HStack {
            ValueButton(title:uiLanguage.ui("隐字"),icon:"eye.slash") { [visit=ReaderImageVisit(shelf)] in
                visit.hide(shelf)
            }
                .accessibilityIdentifier("choice-hide")
            ValueButton(title:uiLanguage.ui("存图"),icon:"photo") { [visit=ReaderImageVisit(shelf)] in
                visit.save(shelf)
            }
                .disabled(shelf.exporting).accessibilityIdentifier("choice-export")
        }
    }

    var body: some View {
        ZStack {
            Steel.ink.opacity(0.72)
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 12) {
                        if let engine = shelf.engine, engine.awaitingChoice {
                            pictureActions
                            Eyebrow(text: uiLanguage.ui("分支选择")).padding(.bottom, 2)
                            DecisionPrompt(primaryTint:Steel.ivory,secondaryTint:Steel.silver)
                                .padding(.bottom, 9)
                            let presentation=shelf.choicePresentation
                            ForEach(engine.choices.indices, id: \.self) { n in
                                let marked = engine.index.hasLocalizedChoices &&
                                    engine.highlight(n,history:shelf.choiceHistory,preferences:shelf.prefs)
                                RowAction(title: engine.choices[n].label(in:shelf.prefs.subtitles),
                                          icon: "\(n + 1).circle", primary:marked) {
                                    if shelf.consumeChoice(n,from:presentation) { shelf.haptic() }
                                }
                                .accessibilityValue(marked ? uiLanguage.ui("已选过") : "")
                                .accessibilityIdentifier("choice-\(n)")
                                .modifier(FocusedOption(row:n))
                            }
                            HStack {
                                ValueButton(title: uiLanguage.ui("存档"), icon: "bookmark", action:shelf.readerCommand { $0.show(.bookmarks) })
                                ValueButton(title: uiLanguage.ui("菜单"), icon: "line.3.horizontal", action:shelf.readerCommand { $0.show(.menu) })
                            }
                        } else {
                            // Audio interruption retires the old touch but does not cover the end card.
                            let page=shelf.page, owner=shelf.inputChangedAt, artwork=shelf.artworkVisit
                            let ownsEnding = {
                                shelf.page==page && shelf.inputChangedAt==owner && shelf.artworkVisit==artwork &&
                                shelf.foreground && !shelf.loading && !shelf.selectFile && !shelf.transferring &&
                                shelf.alert==nil && shelf.progress==nil && !shelf.resumePrompt && !shelf.exitCommitted &&
                                shelf.panel==nil && !shelf.hidden && shelf.stopped &&
                                shelf.engine?.finished==true && shelf.engine?.awaitingChoice==false
                            }
                            pictureActions
                            Crest().frame(width: 64, height: 64)
                            Eyebrow(text: uiLanguage.ui("本段结束"))
                            Text(shelf.scene?.endingTitle(in: shelf.prefs.subtitles) ?? uiLanguage.ui("章节目录"))
                                .font(.title2.weight(.medium)).foregroundColor(Steel.ivory)
                                .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                                .accessibilityIdentifier("ending-scene-title")
                            RowAction(title: uiLanguage.ui("章节目录"), icon: "list.bullet", primary: true) {
                                guard ownsEnding() else { return }
                                shelf.show(.library)
                            }
                                .accessibilityIdentifier("ending-directory")
                                .modifier(FocusedOption(row:0))
                            HStack {
                                ValueButton(title: uiLanguage.ui("历史记录"), icon: "clock") {
                                    guard ownsEnding() else { return }
                                    shelf.show(.history)
                                }
                                    .accessibilityIdentifier("ending-history")
                                    .modifier(FocusedOption(row:1))
                                ValueButton(title: uiLanguage.ui("返回标题"), icon: "house") {
                                    guard ownsEnding() else { return }
                                    shelf.returnHome()
                                }
                                    .accessibilityIdentifier("ending-title")
                                    .modifier(FocusedOption(row:2))
                            }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .accessibilityElement(children:.contain)
                .accessibilityIdentifier("decision-scroll")
                .modifier(ChoiceScrolling(viewport:geo.size))
            }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Change the proposal, never scale the content. The 48pt test key is
/// a sibling outside the reader. It cannot intercept a game control.
private enum CaptionProposal {
    static func constrained(_ size: CGSize, _ mode: Int) -> CGSize {
        guard mode > 0 else { return size }
        let room=max(0,floor(size.width)-56)
        let limit=floor(size.height)
        switch mode {
        case 1:
            let edge=min(490,room,limit)
            return CGSize(width:edge,height:edge)
        case 2:return CGSize(width:min(320,room),height:min(160,limit))
        case 3:return CGSize(width:min(224,room),height:min(132,limit))
        default:
            let wide=min(room,720)
            return CGSize(width:wide,height:min(limit,160,floor(wide/4)))
        }
    }
}

@MainActor private struct CaptionWindowProbe: ViewModifier {
    @State private var step=0
    private var allowed:Bool {
        let args=ProcessInfo.processInfo.arguments
        return ["-SessionCheck","-GenericNavigation","-TallSecondLine","-CaptionWindows"].allSatisfy { args.contains($0) }
    }

    @ViewBuilder func body(content:Content) -> some View {
        if allowed {
            GeometryReader { geo in
                let box=CaptionProposal.constrained(geo.size,step)
                HStack(spacing:8) {
                    content.frame(width:box.width,height:box.height)
                    if step>0 {
                        Button {
                            if step<4 { step+=1 }
                        } label: {
                            Text(verbatim:String(step)).frame(width:48,height:48).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("nav-window-size")
                        .accessibilityValue(Text(verbatim:"\(step),\(Int(box.width)),\(Int(box.height))"))
                    }
                }
                .frame(width:geo.size.width,height:geo.size.height)
            }
            .onReceive(NotificationCenter.default.publisher(for:UIDevice.orientationDidChangeNotification)) { _ in
                switch UIDevice.current.orientation {
                case .landscapeRight: if step==0 { step=1 }
                case .landscapeLeft: step=0
                default: break
                }
            }
        } else {
            content
        }
    }
}
#endif
