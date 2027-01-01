import SwiftUI
import UIKit

@MainActor
struct ReadingGuide: View {
  let skin: ClassicSkin
  let layout: StageLayout
  let close: () -> Void
  @State private var original = false
  @EnvironmentObject private var shelf:Shelf
  private func back() {
    if original { original=false } else { close() }
  }
  var body: some View {
    let language=shelf.prefs.subtitles
    ZStack {
      Color.black.opacity(0.8).contentShape(Rectangle()).onTapGesture(perform:close)
        .accessibilityHidden(true)
      if original {
        IllustratedPage(skin:skin,key:"guideSheet",identifier:"guide",
                        label:language.ui("原版手册","マニュアル"),manual:true,controlCount:2) {
          EmptyView()
        } controls: { _,_ in
          Button(language.ui("触控说明","操作説明"),action:back)
            .accessibilityIdentifier("guide-switch")
          Button(language.ui("返回标题","タイトルへ"),action:close).accessibilityIdentifier("guide-close")
        }
      } else {
        let stack = layout.width < 240
        let scrollHeader = stack || layout.height < 144
        let flow = stack ? AnyLayout(VStackLayout(spacing:4)) : AnyLayout(HStackLayout())
        let header = flow {
          if layout.width >= 440 {
            GoldScript(text:language.ui("操作说明","操作説明"),size:layout.phone ? 18:22,spacing:3)
          }
          if !stack { Spacer(minLength:0) }
          if skin.hasGuideSheet {
            Button(language.ui("原版手册","マニュアル")) { original=true }
              .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
              .frame(width:stack ? nil : (layout.width<360 ? 88:(layout.phone ? 110:138)))
              .accessibilityIdentifier("guide-switch")
          }
          Button(language.ui("返回","戻る"),action:close)
            .buttonStyle(FileButtonStyle(skin:skin,multiline:true)).frame(width:stack ? nil : (layout.width<360 ? 70:105))
            .accessibilityIdentifier("guide-close")
        }.padding(.horizontal,stack ? 4:12).background(BrassBackdrop(skin:skin))
        VStack(spacing:0) {
          if scrollHeader {
            // Keep the buttons and the last line reachable in one vertical viewport.
            ScrollView {
              VStack(spacing:0) {
                header
                instructions
              }
            }
          } else {
            header
            ScrollView { instructions }
          }
        }
        .frame(width:min(820,layout.width*0.87),height:layout.height*0.9)
        .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
      }
    }
      .accessibilityElement(children:.contain)
      .accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { back() }
      .modifier(ReaderBackPrompt(cancel:back))
      .id(original)
  }

  private var instructions: some View {
    VStack(alignment:.leading,spacing:14) {
      ForEach(skin.guide.indices, id: \.self) { index in
        let item = skin.guide[index]
        VStack(alignment:.leading,spacing:6) {
          GoldScript(text:item.title,size:layout.phone ? 18:23)
          Text(item.body).font(Antique.type(layout.phone ? 16:20)).foregroundColor(.white)
            .lineSpacing(4).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading)
        if index+1 < skin.guide.count { Divider().overlay(Antique.gilt.opacity(0.35)) }
      }
    }.padding(layout.width<180 ? 8:16)
  }
}

@MainActor
struct OriginalKeySheet: View {
  @EnvironmentObject private var shelf:Shelf
  let skin:ClassicSkin
  let layout:StageLayout

  var body:some View {
    let language=shelf.prefs.subtitles
    let visit=MenuSheet.Visit(shelf), boundary=shelf.inputChangedAt
    let active={
      visit.active(shelf,panel:.deskHelp) && boundary==shelf.inputChangedAt &&
        !shelf.loading && !shelf.selectFile && shelf.progress==nil
    }
    let title=language.ui("原版按键","キー操作")
    IllustratedPage(skin:skin,key:"deskHelp",identifier:"original-help",label:title,
                    manual:true,viewerIdentifier:"desktop",controlCount:3) {
      EmptyView()
    } controls: { _,showing in
      if showing { GoldScript(text:title,size:18).accessibilityIdentifier("original-help-label") }
      Button(language.ui("透明度","透明度")) { if active() { shelf.show(.appearance) } }
        .buttonStyle(SourceButtonStyle(skin:skin,key:"readerOpacity",family:.operation))
        .accessibilityIdentifier("original-help-opacity")
      Button(language.ui("返回帮助","ヘルプへ")) { if active() { shelf.closePanel() } }
        .accessibilityIdentifier("original-help-back")
    }
    .frame(width:layout.width,height:layout.height)
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { if active() { shelf.closePanel() } }
  }
}

@MainActor
struct ManualViewer: UIViewControllerRepresentable {
  @Environment(\.interfaceLanguage) private var uiLanguage
  let image: UIImage
  var identifier = "guide"
  var caption = "原版操作手册"
  var initialMagnification:CGFloat=1
  var openingText:[CGRect]=[]
  var readingZoom:(tap:CGFloat,limit:CGFloat)?=nil
  var lettering:AnyView?
  var singleTap:(() -> Void)?
  var bookmark:Canvas.Bookmark?
  var restoreControls:(() -> Void)? = nil

  final class Canvas: UIScrollView, UIScrollViewDelegate {
    // A switch between delivered gallery files can unmount this canvas while
    // the next header is read. Keep normalized focus, never a retained image.
    final class Bookmark {
      fileprivate weak var owner:Canvas?
      fileprivate var focus:PlateFocus?
    }
    var bookmark:Bookmark? {
      didSet {
        guard oldValue !== bookmark else { return }
        spread=nil
        guard let bookmark else { return }
        bookmark.owner=self
        pendingFocus=bookmark.focus
      }
    }
    let sheet = UIImageView()
    #if DEBUG && targetEnvironment(simulator)
    // Disposable neutral atlas only. Mirror observed state, never issue a gesture.
    // Counters are cumulative. They include UIKit callbacks that run before
    // the test observer receives .began on the same native pinch recognizer.
    private var asked136=0,will136=0,scale136=0,end136=0
    private var pf310=[Int](repeating:0,count:10)
    private func scaled310(_ n:CGFloat)->Int {
      n.isFinite ? Int((min(99,max(0,n))*100).rounded()):0
    }
    private func sample310()->String {
      var values=pf310
      if minimumZoomScale>0 { values[9]=scaled310(zoomScale/minimumZoomScale) }
      return values.map { String(min(9999,max(0,$0))) }.joined(separator:",")
    }
    private func refresh310() {
      guard let current=accessibilityValue,current.hasPrefix("gesture-"),
            let marker=current.lastIndex(of:"|") else { return }
      let next=String(current[...marker])+sample310()
      if next != current { accessibilityValue=next }
    }
    private func begin310(_ g:UIPinchGestureRecognizer,_ began:Bool) {
      if began { pf310=[Int](repeating:0,count:10) }
      if g.state == .ended {
        pf310[0]=scaled310(g.scale)
        pf310[7]=1
        if spread==nil { pf310[4] |= 2 }
        if (spread?.samples ?? 0)<2 { pf310[4] |= 4 }
        if !(g.scale>1.1) { pf310[4] |= 8 }
      } else if g.state == .cancelled || g.state == .failed {
        pf310[4] |= 128
      } else if g.numberOfTouches != 2 { pf310[4] |= 16 }
    }
    private func ended310(_ view:UIView?,_ scale:CGFloat) {
      pf310[1]=scaled310(scale/minimumZoomScale)
      if spread?.sawZooming==true { pf310[5] |= 1 }
      if view === sheet { pf310[5] |= 2 }
      if scale==minimumZoomScale { pf310[5] |= 4 }
      if zoomScale==minimumZoomScale { pf310[5] |= 8 }
      if spread != nil { pf310[5] |= 16 }
      pf310[8]=pf310[7]==0 ? 1:(pf310[7]<3 ? 2:3)
    }
    private func finish310() {
      pf310[7]=3
      if isZooming { pf310[6] |= 1 }
      if isTracking { pf310[6] |= 2 }
      if isZoomBouncing { pf310[6] |= 4 }
      if isDragging || isDecelerating { pf310[6] |= 8 }
      if fitting || pendingFocus != nil || transition != nil { pf310[6] |= 16 }
      if let trace=spread {
        if viewport != bounds.size || bounds != trace.frame { pf310[6] |= 32 }
        if minimumZoomScale != trace.fit || zoomScale != trace.fit || maximumZoomScale != trace.limit {
          pf310[6] |= 64
        }
      }
    }

    private var seen136=0
    private func observe136(_ sender:UIPinchGestureRecognizer) {
      if sender.state == .began { seen136=0 }
      if isZooming {seen136 |= 1}
      if isZoomBouncing {seen136 |= 2}
      if isTracking {seen136 |= 4}
      if isDragging {seen136 |= 8}
      if isDecelerating {seen136 |= 16}
      if fitting {seen136 |= 32}
      if sender.numberOfTouches==2 {seen136 |= 64}
      if transition != nil {seen136 |= 128}
      if pendingFocus != nil {seen136 |= 256}
    }
    private func canvas136() -> String {
      var flags=0,axis=0
      if delegate === self {flags |= 1}
      if isScrollEnabled {flags |= 2}
      if sheet.superview === self {flags |= 4}
      if pinchGestureRecognizer?.view === self {flags |= 8}
      if pinchGestureRecognizer?.isEnabled==true {flags |= 16}
      if sheet.image != nil {flags |= 32}
      if bounds.size==viewport {flags |= 64}
      if maximumZoomScale>minimumZoomScale {flags |= 128}
      if panGestureRecognizer.isEnabled {flags |= 256}
      if isMultipleTouchEnabled {flags |= 512}
      if let window {
        let a=convert(CGPoint.zero,to:window),b=convert(CGPoint(x:1,y:0),to:window)
        if abs(b.x-a.x)>abs(b.y-a.y) {axis=b.x>a.x ? 1:2}
        else if b.y != a.y {axis=b.y>a.y ? 3:4}
      }
      let lo=Int((1000*min(9.999,max(0,minimumZoomScale))).rounded())
      let current=Int((1000*min(9.999,max(0,zoomScale))).rounded())
      return [asked136,will136,scale136,end136,seen136,flags,axis,lo,current]
        .map {String(min(9999,max(0,$0)))}.joined(separator:",")
    }

    private var starts=0,ends=0,cancels=0,peak=0
    private var spreadOrigin:CGFloat=0
    private var maxDistance=0, maxGesture=0, samples=0, actualScale=0
    private var sizeChanges=0, callbacks=0
    private func measure(_ sender:UIPinchGestureRecognizer) {
      if sender.state == .began {
        maxDistance=0; maxGesture=0; samples=0; actualScale=0
        callbacks=0; sizeChanges=0; spreadOrigin=0
      }
      if sender.numberOfTouches==2,let window {
        let a=sender.location(ofTouch:0,in:window)
        let b=sender.location(ofTouch:1,in:window)
        let span=hypot(a.x-b.x,a.y-b.y)
        if span.isFinite,span>0 {
          if spreadOrigin<=0 { spreadOrigin=span }
          maxDistance=max(maxDistance,Int((100*min(99,span/spreadOrigin)).rounded()))
          samples+=1
        }
      }
      if sender.scale.isFinite {
        maxGesture=max(maxGesture,Int((100*min(99,sender.scale)).rounded()))
      }
    }
    @objc func observePinch(_ pinch:UIPinchGestureRecognizer) {
      measure(pinch)
      observe136(pinch)
      switch pinch.state {
      case .began: starts+=1;peak=0
      case .ended: ends+=1
      case .cancelled,.failed: cancels+=1
      default: break
      }
      observeCanvas()
    }
    private func settleProbe() {
      DispatchQueue.main.async { [weak self] in self?.observeCanvas() }
    }
    private func observeCanvas() {
      guard let key=sheet.accessibilityIdentifier,
            ["saved-frame-sheet","settings-insert-sheet","desktop-sheet"].contains(key),
            let value=sheet.accessibilityValue?.split(separator:"|").first,value.hasSuffix("%"),
            bounds.width>0,bounds.height>0,minimumZoomScale>0,zoomScale.isFinite else {return}
      let pos=PlateFocus(viewport:bounds.size,content:contentSize,offset:contentOffset,
                         scale:zoomScale,minimum:minimumZoomScale)
      if starts>ends+cancels { peak=max(peak,Int((100*pos.zoom).rounded())) }
      let flags=(isZooming ? 1:0)+(isDragging ? 2:0)+(isDecelerating ? 4:0)
      let fields=[Int((10000*pos.center.x).rounded()),Int((10000*pos.center.y).rounded()),
                  starts,ends,cancels,peak,flags,pinchGestureRecognizer?.isEnabled==true ? 1:0]
      sheet.accessibilityValue=String(value)+"|"+fields.map {String($0)}.joined(separator:",")
      do {
        actualScale=max(actualScale,Int((100*min(99,zoomScale/minimumZoomScale)).rounded()))
        let limits=Int((100*min(99,maximumZoomScale/minimumZoomScale)).rounded())
        let numbers=[samples,maxDistance,maxGesture,callbacks,sizeChanges,actualScale,limits]
        accessibilityValue="gesture-"+numbers.map { String(min(9999,max(0,$0))) }.joined(separator:",")+"|"+canvas136()+"|"+sample310()
      }
    }
    #endif
    private var viewport:CGSize = .zero
    private var pendingFocus:PlateFocus?
    // UIKit can clamp contentOffset before layoutSubviews sees the new size.
    // Remember the last matching viewport and content, even without a bookmark.
    private var lastFocus:PlateFocus?
    private var transition:(id:UUID,focus:PlateFocus)?
    private var fitting=false
    var initialMagnification:CGFloat=1
    var openingText:[CGRect]=[]
    var readingZoom:(tap:CGFloat,limit:CGFloat)? {
      didSet {
        // A language or visibility change must not move a zoomed-in sheet.
        guard viewport != .zero, !fitting,
              oldValue?.limit != readingZoom?.limit else { return }
        maximumZoomScale=max(1,minimumZoomScale*6,zoomScale,readingZoom?.limit ?? 0)
      }
    }

    private func capture() -> PlateFocus? {
      guard viewport != .zero, sheet.image != nil else { return nil }
      return PlateFocus(viewport:viewport,content:contentSize,offset:contentOffset,
                        scale:zoomScale,minimum:minimumZoomScale)
    }

    func display(_ image:UIImage) {
      guard sheet.image !== image else { return }
      spread=nil
      if sheet.image?.size == image.size {
        sheet.image=image
        return
      }
      if let focus=transition?.focus ?? lastFocus ?? capture() { pendingFocus=focus }
      lastFocus=nil
      transition=nil
      // Set an identity transform before changing the view's frame.
      fitting=true
      minimumZoomScale=min(1,minimumZoomScale)
      maximumZoomScale=max(1,maximumZoomScale)
      zoomScale=1
      sheet.image=image
      sheet.frame=CGRect(origin:.zero,size:image.size)
      contentSize=image.size
      viewport = .zero
      fitting=false
      setNeedsLayout()
    }

    override func layoutSubviews() {
      let changed = !fitting && (bounds.size != viewport || pendingFocus != nil) &&
        bounds.width>0 && bounds.height>0
      let focus=changed ? (pendingFocus ?? transition?.focus ?? lastFocus ?? capture()) : nil
      super.layoutSubviews()
      guard changed, let source=sheet.image?.size,source.width>0,source.height>0 else { return }
      fitting=true
      defer { fitting=false; remember() }
      #if DEBUG && targetEnvironment(simulator)
      if starts>0 {sizeChanges+=1}
      #endif
      viewport=bounds.size
      pendingFocus=nil
      let fit=min(viewport.width/source.width,viewport.height/source.height)
      let zoom=focus?.zoom ?? initialMagnification
      let start=focus == nil && zoom>1 ? (readingZoom?.tap ?? 0):0
      let limit=max(1,fit*max(6,zoom),readingZoom?.limit ?? 0)
      maximumZoomScale=max(limit,minimumZoomScale)
      minimumZoomScale=fit
      maximumZoomScale=limit
      zoomScale=min(limit,max(start,fit*max(1,zoom)))
      centerSheet()
      let neutral=PlateFocus(viewport:.zero,content:.zero,offset:.zero,scale:1,minimum:1)
      var origin=(focus ?? neutral).offset(viewport:viewport,content:contentSize)
      // Some credit sheets have only a heading above the default crop.
      // Choose an entry point once, preserving every user bookmark and reset.
      if focus == nil, initialMagnification>1, let first=openingText.first,
         contentSize.width>0, contentSize.height>0 {
        let w=contentSize.width,h=contentSize.height
        let visible=CGRect(x:origin.x/w,y:origin.y/h,width:viewport.width/w,height:viewport.height/h)
        if !openingText.contains(where:{ !visible.intersection($0).isEmpty }) {
          let target=CGPoint(x:first.midX*w-viewport.width/2,
                             y:first.minY*h-max(0,(viewport.height-first.height*h)/2))
          origin=PlateFocus(viewport:viewport,content:contentSize,offset:target,
                            scale:zoomScale,minimum:minimumZoomScale).offset(viewport:viewport,content:contentSize)
        }
      }
      setContentOffset(origin,animated:false)
    }

    // Preserve the original normalized centre across intermediate sizes and
    // 180-degree transitions whose final bounds can equal the starting bounds.
    func beginTransition() -> UUID? {
      spread=nil
      guard !fitting,!isTracking,!isZooming,
            let focus=transition?.focus ?? pendingFocus ?? lastFocus ?? capture(),
            focus.zoom>1.01 else { return nil }
      let id=UUID()
      transition=(id,focus)
      return id
    }
    func finishTransition(_ id:UUID) {
      guard let held=transition,held.id==id else { return }
      transition=nil
      guard sheet.image != nil,!isTracking,!isZooming else { return }
      pendingFocus=held.focus
      setNeedsLayout()
      layoutIfNeeded()
    }
    func scrollViewWillBeginDragging(_ scrollView:UIScrollView) { transition=nil; spread=nil }
    func scrollViewWillBeginZooming(_ scrollView:UIScrollView, with view:UIView?) {
      #if DEBUG && targetEnvironment(simulator)
      will136+=1
      #endif
      if !fitting { transition=nil }
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
      #if DEBUG && targetEnvironment(simulator)
      asked136+=1
      #endif
      return sheet
    }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
      #if DEBUG && targetEnvironment(simulator)
      scale136+=1
      if spread != nil { pf310[4] |= 64 }
      if starts>0 {callbacks+=1}
      #endif
      centerSheet(); remember()
    }
    func scrollViewDidEndZooming(_ scrollView:UIScrollView, with view:UIView?, atScale scale:CGFloat) {
      // Bounce-back and the end of an animated reset can settle on a
      // different scale from the last pinch callback.
      #if DEBUG && targetEnvironment(simulator)
      end136+=1
      ended310(view,scale)
      defer { refresh310() }
      settleProbe()
      #endif
      centerSheet(ending:view,at:scale)
      remember()
    }
    #if DEBUG && targetEnvironment(simulator)
    func scrollViewDidScroll(_ scrollView:UIScrollView) { remember(); observeCanvas() }
    func scrollViewDidEndDecelerating(_ scrollView:UIScrollView) { settleProbe() }
    func scrollViewDidEndDragging(_ scrollView:UIScrollView, willDecelerate decelerate:Bool) { settleProbe() }
    #else
    func scrollViewDidScroll(_ scrollView:UIScrollView) { remember() }
    #endif
    private func remember() {
      guard !fitting,pendingFocus==nil,viewport==bounds.size,
            let value=transition?.focus ?? capture() else { return }
      if let trace=spread,bounds != trace.frame { spread=nil }
      lastFocus=value
      if let bookmark,bookmark.owner===self { bookmark.focus=value }
    }

    private func centerSheet(ending view:UIView?=nil,at scale:CGFloat?=nil) {
      // UIKit can report a complete pinch without a single zoom update.
      // Only a matching end at fit can keep a pending spread. Layout and
      // didZoom call without a view and always cancel it, even after a reset.
      if let trace=spread, !trace.sawZooming || view !== sheet || fitting ||
          scale != trace.fit || zoomScale != trace.fit { spread=nil }
      let x = max(0,(bounds.width-contentSize.width)/2)
      let y = max(0,(bounds.height-contentSize.height)/2)
      let inset=UIEdgeInsets(top:y,left:x,bottom:y,right:x)
      if contentInset != inset { contentInset=inset }
      if minimumZoomScale > 0 {
        let magnification = Int((zoomScale/minimumZoomScale*100).rounded())
        sheet.accessibilityValue = "\(magnification)%"
        #if DEBUG && targetEnvironment(simulator)
        observeCanvas()
        #endif
      }
    }

    // A spread may finish on the native recognizer without moving the sheet.
    // Never compete with a native zoom or pan, even if it settles back at fit.
    private struct Spread {
      let id=UUID()
      let image,window,recognizer:ObjectIdentifier
      let frame:CGRect
      let fit,limit,initialSpan:CGFloat
      var factor:CGFloat=1
      var samples=0
      var sawZooming=false
      var focus=CGPoint.zero
      var anchor=CGPoint.zero
    }
    private var spread:Spread?

    @objc func recordSpread(_ gesture:UIPinchGestureRecognizer) {
      let began=gesture.state == .began
      #if DEBUG && targetEnvironment(simulator)
      begin310(gesture,began)
      defer { if gesture.state == .ended { refresh310() } }
      #endif
      if began { spread=nil }
      else if isZooming { spread?.sawZooming=true }
      guard gesture === pinchGestureRecognizer,gesture.isEnabled,gesture.view === self,
            delegate === self,isScrollEnabled,!isDragging,!isDecelerating,!isZoomBouncing,
            !fitting,pendingFocus==nil,transition==nil,let window,let image=sheet.image,
            viewport==bounds.size,!bounds.isEmpty,minimumZoomScale>0,zoomScale==minimumZoomScale,
            maximumZoomScale>minimumZoomScale,gesture.scale.isFinite
      else {
        #if DEBUG && targetEnvironment(simulator)
        pf310[4] |= 1
        #endif
        spread=nil;return
      }
      if gesture.state == .ended {
        guard var trace=spread,trace.samples>=2,gesture.scale>1.1 else { spread=nil;return }
        trace.factor=min(trace.factor,gesture.scale)
        #if DEBUG && targetEnvironment(simulator)
        pf310[7]=2
        pf310[3]=scaled310(trace.factor)
        #endif
        spread=trace
        let id=trace.id
        DispatchQueue.main.async { [weak self] in self?.finishSpread(id) }
        return
      }
      guard (began || gesture.state == .changed),gesture.numberOfTouches==2 else {
        spread=nil;return
      }
      let p=gesture.location(ofTouch:0,in:window),q=gesture.location(ofTouch:1,in:window)
      let distance=hypot(p.x-q.x,p.y-q.y)
      guard distance.isFinite,distance>0 else { spread=nil;return }
      if began {
        spread=Spread(image:ObjectIdentifier(image),window:ObjectIdentifier(window),
                      recognizer:ObjectIdentifier(gesture),frame:bounds,
                      fit:zoomScale,limit:maximumZoomScale,initialSpan:distance,sawZooming:isZooming)
      } else if var trace=spread {
        let point=gesture.location(in:self),focus=gesture.location(in:sheet)
        guard bounds==trace.frame,bounds.contains(point),sheet.bounds.contains(focus) else {
          #if DEBUG && targetEnvironment(simulator)
          pf310[4] |= 32
          #endif
          spread=nil;return
        }
        trace.factor=min(gesture.scale,distance/trace.initialSpan)
        trace.samples=trace.factor>1.1 ? trace.samples+1:0
        #if DEBUG && targetEnvironment(simulator)
        pf310[2]=min(255,trace.samples)
        pf310[3]=scaled310(trace.factor)
        #endif
        trace.focus=focus
        trace.anchor=CGPoint(x:point.x-bounds.minX,y:point.y-bounds.minY)
        spread=trace
      }
    }

    private func finishSpread(_ id:UUID) {
      #if DEBUG && targetEnvironment(simulator)
      finish310()
      defer { refresh310() }
      #endif
      guard let trace=spread,trace.id==id else { return }
      #if DEBUG && targetEnvironment(simulator)
      pf310[7]=4
      #endif
      spread=nil
      guard let window,let image=sheet.image,ObjectIdentifier(image)==trace.image,
            ObjectIdentifier(window)==trace.window,window.windowScene?.activationState == .foregroundActive,
            let gesture=pinchGestureRecognizer,ObjectIdentifier(gesture)==trace.recognizer,
            gesture.isEnabled,gesture.view === self,delegate === self,isScrollEnabled,
            !isZooming,!isZoomBouncing,!isTracking,!isDragging,!isDecelerating,!fitting,
            transition==nil,pendingFocus==nil,viewport==bounds.size,bounds==trace.frame,
            zoomScale==trace.fit,minimumZoomScale==trace.fit,maximumZoomScale==trace.limit,
            bookmark==nil || bookmark?.owner === self else { return }
      let point=CGPoint(x:bounds.minX+trace.anchor.x,y:bounds.minY+trace.anchor.y)
      #if DEBUG && targetEnvironment(simulator)
      pf310[7]=5
      #endif
      guard let hit=window.hitTest(convert(point,to:window),with:nil),
            hit === self || hit.isDescendant(of:self) else { return }
      #if DEBUG && targetEnvironment(simulator)
      pf310[7]=6
      #endif
      let scale=min(trace.limit,trace.fit*trace.factor)
      let size=CGSize(width:bounds.width/scale,height:bounds.height/scale)
      let origin=CGPoint(x:trace.focus.x-trace.anchor.x/scale,y:trace.focus.y-trace.anchor.y/scale)
      let focus=PlateFocus(viewport:size,content:sheet.bounds.size,offset:origin,scale:scale,minimum:trace.fit)
      zoom(to:CGRect(origin:focus.offset(viewport:size,content:sheet.bounds.size),size:size),animated:false)
      #if DEBUG && targetEnvironment(simulator)
      pf310[7]=7
      #endif
    }

    var singleTap:(() -> Void)?
    @objc func activate(_ tap:UITapGestureRecognizer) {
      guard !isZooming && !isDragging else { return }
      singleTap?()
    }
    @objc func toggleZoom(_ tap: UITapGestureRecognizer) {
      spread=nil
      transition=nil
      if zoomScale > minimumZoomScale * 1.01 {
        setZoomScale(minimumZoomScale,animated:!UIAccessibility.isReduceMotionEnabled)
      } else {
        let focus = tap.location(in:sheet)
        let factor = min(maximumZoomScale,max(minimumZoomScale*3,readingZoom?.tap ?? 0))
        let w = bounds.width/factor, h = bounds.height/factor
        zoom(to:CGRect(x:focus.x-w/2,y:focus.y-h/2,width:w,height:h),
             animated:!UIAccessibility.isReduceMotionEnabled)
      }
    }
  }

  /// Keep one zoom transform for the original, cleaned plate and language
  /// layer. A label belongs to the sheet, never to the scroll viewport.
  final class Host:UIViewController {
    let canvas=Canvas(frame:.zero)
    private var labels:UIHostingController<AnyView>?
    override func loadView() { view=canvas }

    override func viewWillTransition(to size:CGSize, with coordinator:UIViewControllerTransitionCoordinator) {
      let id=canvas.beginTransition()
      super.viewWillTransition(to:size,with:coordinator)
      guard let id else { return }
      let registered=coordinator.animate(alongsideTransition:nil) { [weak self] _ in
        self?.canvas.finishTransition(id)
      }
      if !registered { canvas.finishTransition(id) }
    }

    private func removeLabels() {
      guard let labels else { return }
      labels.willMove(toParent:nil)
      labels.view.removeFromSuperview()
      labels.removeFromParent()
      self.labels=nil
    }

    func retire() {
      canvas.delegate=nil
      canvas.singleTap=nil
      canvas.sheet.accessibilityCustomActions=nil
      // A new inspector can already own this focus on a fast page change.
      if let bookmark=canvas.bookmark, bookmark.owner === canvas { bookmark.owner=nil }
      canvas.bookmark=nil
      canvas.sheet.image=nil
      removeLabels()
    }

    func display(_ image:UIImage, caption:String, lettering:AnyView?) {
      canvas.display(image)
      canvas.sheet.accessibilityLabel=caption
      guard let lettering else {
        removeLabels()
        return
      }
      if let labels {
        labels.rootView=AnyView(lettering.ignoresSafeArea())
        labels.view.frame=canvas.sheet.bounds
      } else {
        let layer=UIHostingController(rootView:AnyView(lettering.ignoresSafeArea()))
        addChild(layer)
        layer.view.backgroundColor = .clear
        layer.view.isUserInteractionEnabled=false
        layer.view.frame=canvas.sheet.bounds
        layer.view.autoresizingMask=[.flexibleWidth,.flexibleHeight]
        canvas.sheet.addSubview(layer.view)
        layer.didMove(toParent:self)
        labels=layer
      }
    }
  }

  static func dismantleUIViewController(_ host:Host, coordinator:()) {
    host.retire()
  }

  func makeUIViewController(context:Context) -> Host {
    let host=Host()
    let canvas=host.canvas
    canvas.bookmark=bookmark
    canvas.initialMagnification=initialMagnification
    canvas.openingText=openingText
    canvas.readingZoom=readingZoom
    canvas.accessibilityIdentifier = identifier + "-original"
    canvas.contentInsetAdjustmentBehavior = .never
    canvas.isMultipleTouchEnabled = true
    canvas.sheet.isAccessibilityElement = true
    canvas.sheet.accessibilityIdentifier = identifier + "-sheet"
    canvas.sheet.accessibilityLabel = uiLanguage.ui(caption)
    canvas.sheet.accessibilityHint = uiLanguage.ui("双指缩放，放大后可拖动查看")
    canvas.addSubview(canvas.sheet)
    canvas.delegate = canvas
    // Install the native zoom recognizer before wiring tap dependencies.
    // The actual per-image limits are recomputed by the first layout.
    canvas.sheet.isUserInteractionEnabled=true
    canvas.sheet.isMultipleTouchEnabled=true
    canvas.maximumZoomScale=6
    canvas.pinchGestureRecognizer?.isEnabled=true
    #if DEBUG && targetEnvironment(simulator)
    canvas.pinchGestureRecognizer?.addTarget(canvas,action:#selector(Canvas.observePinch(_:)))
    #endif
    let tap = UITapGestureRecognizer(target:canvas,action:#selector(Canvas.toggleZoom(_:)))
    tap.numberOfTapsRequired = 2
    if let pinch=canvas.pinchGestureRecognizer { tap.require(toFail:pinch) }
    canvas.addGestureRecognizer(tap)
    if singleTap != nil {
      let single=UITapGestureRecognizer(target:canvas,action:#selector(Canvas.activate(_:)))
      single.require(toFail:tap)
      single.require(toFail:canvas.panGestureRecognizer)
      if let pinch=canvas.pinchGestureRecognizer { single.require(toFail:pinch) }
      canvas.addGestureRecognizer(single)
    }
    if UIDevice.current.userInterfaceIdiom == .pad {
      canvas.pinchGestureRecognizer?.addTarget(canvas,action:#selector(Canvas.recordSpread(_:)))
    }
    return host
  }

  func updateUIViewController(_ host:Host,context:Context) {
    host.canvas.bookmark=bookmark
    host.canvas.singleTap=singleTap
    host.canvas.readingZoom=readingZoom
    host.display(image,caption:uiLanguage.ui(caption),lettering:lettering)
    host.canvas.sheet.accessibilityHint=uiLanguage.ui("双指缩放，放大后可拖动查看")
    // At full bleed there is no exposed letterbox to select in VoiceOver.
    // Present the same command on the zoomable image, without a hit overlay.
    if let restoreControls {
      let title=uiLanguage.ui("显示操作栏","操作を表示")
      host.canvas.sheet.accessibilityCustomActions=[
        UIAccessibilityCustomAction(name:title) { _ in restoreControls(); return true }
      ]
    } else {
      host.canvas.sheet.accessibilityCustomActions=nil
    }
  }
}

@MainActor
private struct PortraitSave: View {
  @EnvironmentObject private var shelf: Shelf
  @State private var photoSurface=PhotoSurface()
  @Binding var delivered: GalleryImage.Load?
  /// While SwiftUI retires the old view, its button can still hold a good
  /// image receipt. Check that the owner is still displaying this preview.
  let canSave: () -> Bool
  let selection: () -> FrameSpec

  var body: some View {
    let target=GalleryImage.Load(selection(),canvas:nil,shelf:shelf)
    let surface=photoSurface, visit=MenuSheet.Visit(shelf), parent=shelf.panel
    Button(shelf.prefs.subtitles.ui("存图","保存")) {
      // Resolve the selection again in case a gesture changed the pose before
      // SwiftUI invalidated this button. A previous render cannot authorize it.
      guard surface === photoSurface, visit.active(shelf,panel:parent), canSave() else { return }
      let frame=selection()
      guard !shelf.exporting, delivered==target, target.permitsAction(shelf),
            target==GalleryImage.Load(frame,canvas:nil,shelf:shelf) else { return }
      shelf.exportOriginal(frame,surface:photoSurface)
    }
    .disabled(!canSave() || shelf.exporting || delivered != target || !target.permitsAction(shelf))
    .onChange(of:target) { _ in photoSurface.retire(); photoSurface=PhotoSurface() }
    .onChange(of:delivered) { image in if image != target { photoSurface.retire(); photoSurface=PhotoSurface() } }
    .onDisappear { photoSurface.retire(); photoSurface=PhotoSurface() }
  }
}

/// The catalogue stores each variant as a complete pose. Match only one
/// unambiguous pair in this actor's own pose list, retaining every other tag.
private struct PortraitVariant: Identifiable {
  let id: String
  let title: String
  let enabled: Bool
  let target: Int
  func name(_ language: SubtitleLanguage) -> String {
    switch id {
    case "hair": return language.ui(title, "体毛")
    case "accessory": return language.ui(title, "装飾品")
    default: return title
    }
  }

  func caption(_ language: SubtitleLanguage, compact: Bool) -> String {
    language.paired { lang in
      if compact { return name(lang) + (enabled ? " ✓" : " —") }
      return name(lang) + " · " + (enabled ? lang.ui("开","オン") : lang.ui("关","オフ"))
    }
  }

  static func choices(poses: [PortraitSet.Piece], current: Int) -> [PortraitVariant] {
    guard poses.indices.contains(current), poses.count > 1 else { return [] }
    let tags = poses.map { $0.name.split(separator: "·", omittingEmptySubsequences: false) }
    let keys: [(String, Substring)] = [("hair", "体毛"), ("accessory", "饰物")]
    return keys.compactMap { id, title in
      let base = tags[current].filter { $0 != title }
      guard !base.isEmpty, !base.contains(where: \.isEmpty) else { return nil }
      var off: Int?
      var on: Int?
      for i in tags.indices {
        if tags[i] == base {
          guard off == nil else { return nil }
          off = i
        } else if tags[i].count == base.count + 1, tags[i].filter({ $0 != title }) == base {
          guard on == nil else { return nil }
          on = i
        }
      }
      guard let off, let on, current == off || current == on, poses[off].path != poses[on].path else { return nil }
      return PortraitVariant(id: id, title: String(title), enabled: current == on,
                             target: current == on ? off : on)
    }
  }
}

/// Reserve the same space for all four pickers even before an actor is chosen.
/// Swapping a pose must not shift the adjacent actions underneath a finger.
struct PortraitPanelFit {
  let titleHeight, gap, inset: CGFloat
  let inlineFields, pinned, wideHeader, narrow, paired: Bool
  init(_ size: CGSize, phone: Bool) {
    let h = size.height
    let normalTitle: CGFloat = phone ? 29 : 50
    // Six 44 pt controls, four 19 pt captions, six gaps, plus both insets.
    let roomy = h >= normalTitle + 340 + 30 + 12
    titleHeight = roomy ? normalTitle : 24
    gap = roomy ? 5 : 2
    inset = roomy ? 6 : 2
    wideHeader = size.width >= 292 && !roomy
    narrow = size.width < 146
    // In a square window the stage leaves about 157 pt below the picture.
    // 2 × 141 pt fields, 4 pt between columns and 5 pt outer insets.
    paired = size.width >= 296 && h >= 156 && h < 278
    inlineFields = paired ? h < 204 : (size.width >= 184 && h < (wideHeader ? 354 : 380))
    // Keep an entire row accessible above the footer. A smaller viewport
    // scrolls the complete panel instead of clipping its only navigation.
    pinned = h >= 138 && size.width >= 146
  }

  static func toolRows(_ height: CGFloat) -> CGFloat {
    // Stop on a complete 44 pt row rather than showing the rim of the
    // following button. Smaller windows retain a scrollable viewport.
    guard height >= 44 else { return max(1,height) }
    return floor((height + 4) / 48) * 48 - 4
  }
}

/// The authored three-slot composition is independent of the editor's bounds.
@MainActor
struct PortraitRoom: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  typealias Field = PortraitBoard.Field
  @EnvironmentObject private var shelf: Shelf
  @Environment(\.mediaViewport) private var mediaViewport
  let skin: ClassicSkin
  let layout: StageLayout
  let close: () -> Void
  @State private var stage = PortraitBoard()
  @EnvironmentObject private var pads: ReaderGamepads
  @State private var revision:UInt64=0
  @State private var picker: Field?
  @State private var hidden = false
  @State private var guided = false
  @State private var delivered:GalleryImage.Load?

  private var actor: PortraitSet? {
    guard let i = stage.current.actor, skin.cast.indices.contains(i) else { return nil }
    return skin.cast[i]
  }
  private var frame: FrameSpec {
    stage.frame(cast:skin.cast,backdrops:skin.backdrops,canvas:shelf.canvas,shift:skin.standingShift)
  }
  // Selecting an empty slot may leave the exact same image on screen.
  // Retire the previous controls before changing state, including A → B → A.
  private func claimAction() -> () -> Bool {
    let owner=MenuSheet.Visit(shelf), ticket=revision
    return {
      guard revision == ticket, owner.active(shelf,panel:.chronicle) else { return false }
      pads.revokePending()
      revision &+= 1
      return true
    }
  }

  private func anchored(_ action: @escaping () -> Void) -> () -> Void {
    let claim=claimAction()
    return { if claim() { action() } }
  }

  private func count(_ field: Field) -> Int {
    switch field {
    case .actor: return skin.cast.count
    case .pose: return actor?.poses.count ?? 0
    case .face: return actor?.faces.count ?? 0
    case .background: return skin.backdrops.count
    }
  }
  private func label(_ field: Field, _ i: Int) -> String {
    guard (0..<count(field)).contains(i) else { return uiLanguage.ui("未放置") }
    switch field {
    case .actor: return skin.cast[i].name
    case .pose: return actor?.poses[i].name ?? ""
    case .face: return actor?.faces[i].name ?? ""
    case .background: return skin.backdropLabels[i]
    }
  }
  private func preview(_ field: Field, _ i: Int) -> String? {
    guard (0..<count(field)).contains(i) else { return nil }
    switch field {
    case .actor: return skin.cast[i].facePreview(0,pose:0)
    case .face: return actor?.facePreview(i,pose:stage.current.pose)
    case .background: return skin.backdropIndex[skin.backdrops[i]]
    case .pose: return actor?.poses[i].preview
    }
  }

  private func move(_ field: Field, _ delta: Int) {
    let n=count(field)
    stage.move(field,count:n,by:delta)
  }
  private func dismiss() {
    if picker != nil { picker=nil }
    else if hidden { hidden=false }
    else { close() }
  }

  var body: some View {
    let space=PortraitWorkarea(layout.size,source:shelf.canvas.size,hidden:hidden || guided,
                               viewport:mediaViewport)
    let restore=anchored { hidden=false }
    let goBack=anchored(dismiss)
    let claimDrag=claimAction()
    ZStack {
      StoneBackdrop(skin:skin)
      if hidden && !guided && picker == nil { MediaRecovery(restore:restore) }
      GalleryImage(specification:frame,thumbnail:false,delivered:$delivered,
                   input:.init(identifier:"portrait-stage",label:uiLanguage.ui("立绘鉴赏"),activate:anchored {
                     hidden.toggle()
                   },drag:{ delta in
                     guard !guided, picker == nil, claimDrag() else { return }
                     if abs(delta.width)>abs(delta.height) {
                       move(.actor,delta.width < 0 ? 1 : -1)
                     } else {
                       move(.face,delta.height<0 ? 1 : -1)
                     }
                   }),revealControls:hidden ? restore : nil,ownsAction:{ key in
                     !guided && picker==nil && key.specification==frame
                   })
        .accessibilityHint(Text(hidden ? uiLanguage.ui("轻点画面恢复","タップで戻す") :
            uiLanguage.ui("轻点隐藏操作栏，左右换人物，上下换表情","タップで操作を隠す、左右で人物、上下で表情を変更")))
        .frame(width:space.scene.width,height:space.scene.height).clipped()
        .background(Color.black)
        .position(x:space.scene.midX,y:space.scene.midY)
        .allowsHitTesting(!guided && picker == nil).accessibilityHidden(guided || picker != nil)
      if !hidden && !guided {
        Group {
          tools(in:space.tools.size).frame(width:space.tools.width,height:space.tools.height)
            .clipped().position(x:space.tools.midX,y:space.tools.midY)
          panel(in:space.options.size).frame(width:space.options.width,height:space.options.height)
            .clipped().position(x:space.options.midX,y:space.options.midY)
        }
        .allowsHitTesting(picker == nil)
        .accessibilityHidden(picker != nil)
      }
      if let picker { chooser(picker) }
      if guided, let atlas=skin.controls, atlas.standing?.isEmpty==false {
        GuidedPortrait(skin:skin,layout:layout,atlas:atlas,close:anchored { guided=false })
      }
    }
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { if !guided { goBack() } }
    .modifier(LocalMenuKeys(panel:.chronicle,enabled:!guided) { _ in goBack() })
    .volumeRegion(picture:space.scene,reserved:[space.tools,space.options],
                  hidden:hidden || picker != nil,active:!guided)
    .mediaViewportLayer(active:!guided && picker == nil)
    .readerFocusLayer()
    .onAppear { stage.centreFront = skin.centreFront }
    .onDisappear { revision &+= 1 }
  }

  private func tools(in size:CGSize) -> some View {
    let columns=size.width>=144 || (size.width>=100 && size.height<278) ? 2 : 1
    let compact=(size.width - 8 - CGFloat(columns-1)*4) / CGFloat(columns) < 76
    // The 146pt compact rail must hold three full 44pt tap rows, including spacing.
    let inset:CGFloat=size.height<=160 ? 2:6
    let tracks=Array(repeating:GridItem(.flexible(minimum:44),spacing:4),count:columns)
    return ScrollView(showsIndicators:false) {
      LazyVGrid(columns:tracks,spacing:4) {
      Button(uiLanguage.ui("返回"), action:anchored(close)).accessibilityIdentifier("portrait-close")
      Button(uiLanguage.ui("隐字","非表示"),action:anchored { hidden=true })
        .accessibilityHint(Text(uiLanguage.ui("轻点画面恢复","タップで戻す")))
        .accessibilityIdentifier("portrait-hide")
      PortraitSave(delivered:$delivered,canSave:{ [ticket=revision] in
        ticket == revision && !hidden && !guided && picker == nil
      }) { frame }
        .accessibilityIdentifier("portrait-export")
      if skin.controls?.standing?.isEmpty == false {
        Button(uiLanguage.ui("分步布置"),action:anchored { guided=true })
          .buttonStyle(FileButtonStyle(skin:skin,portraitPoint:compact ? 11:16))
          .accessibilityIdentifier("portrait-setup")
      }
      if let actor {
        ForEach(PortraitVariant.choices(poses: actor.poses, current: stage.current.pose)) { option in
          Button(option.caption(uiLanguage,compact:compact),action:anchored {
            stage.choose(.pose, option.target)
          })
          .buttonStyle(FileButtonStyle(skin:skin,selected:option.enabled,portraitPoint:compact ? 13:16))
          .accessibilityIdentifier("portrait-variant-" + option.id)
          .accessibilityLabel(option.name(uiLanguage))
          .accessibilityValue(option.enabled ? uiLanguage.ui("开","オン") : uiLanguage.ui("关","オフ"))
          .accessibilityAddTraits(option.enabled ? .isSelected : [])
        }
      }
      }
    }
    .buttonStyle(FileButtonStyle(skin: skin))
    .frame(height:PortraitPanelFit.toolRows(size.height-2*inset))
    .padding(.horizontal,size.width < 52 ? 2:4).padding(.vertical,inset)
    .frame(maxHeight:.infinity,alignment:.top)
  }

  @ViewBuilder
  private func panel(in size: CGSize) -> some View {
    let fit = PortraitPanelFit(size, phone:layout.phone)
    Group {
      if fit.paired {
        pairedPanel(size,fit)
      } else {
        scrollingPanel(size,fit)
      }
    }
    .padding(.horizontal,5).padding(.bottom,fit.inset)
    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
    .background(StoneBackdrop(skin:skin,opacity:0.965))
    .modifier(Beveled(metallic:true))
  }

  private func pairedPanel(_ size:CGSize, _ fit:PortraitPanelFit) -> some View {
    let cell=(size.width-14)/2
    let labels:CGFloat=fit.inlineFields ? 0 : 38
    let title=min(24,size.height-142-labels)
    let gap=min(8,(size.height-title-136-labels)/3)
    return VStack(spacing:gap) {
      GoldScript(text:uiLanguage.ui("立绘鉴赏"),size:min(18,title*0.78),spacing:1)
        .frame(height:title)
      HStack(spacing:4) {
        positions(fit).frame(width:136)
        panelActions(fit)
      }
      HStack(spacing:4) {
        control(.actor,fit).frame(width:cell)
        control(.pose,fit).frame(width:cell)
      }
      HStack(spacing:4) {
        control(.face,fit).frame(width:cell)
        control(.background,fit).frame(width:cell)
      }
    }
    .padding(.top,fit.inset)
    .accessibilityElement(children:.contain)
    .accessibilityIdentifier("portrait-options")
  }

  private func scrollingPanel(_ size:CGSize, _ fit:PortraitPanelFit) -> some View {
    let smallTitle=uiLanguage == .both && fit.narrow
    let headingSize:CGFloat=smallTitle ? 14 : (fit.titleHeight > 32 ? 26:19)
    let header = fit.wideHeader ? AnyLayout(HStackLayout(spacing:4)) : AnyLayout(VStackLayout(spacing:fit.gap))
    return VStack(spacing:fit.gap) {
      ScrollView {
        VStack(spacing:fit.gap) {
          header {
            GoldScript(text:uiLanguage.ui("立绘鉴赏"),size:headingSize,
                       spacing:smallTitle ? 0 : (uiLanguage == .both ? 1:4))
              .frame(height:fit.titleHeight)
              .frame(maxWidth:fit.wideHeader ? size.width - 150 : .infinity)
            positions(fit)
          }
          ForEach(Field.allCases) { field in control(field,fit) }
          if !fit.pinned { panelActions(fit) }
        }.padding(.top,fit.inset)
      }
      .accessibilityIdentifier("portrait-options")
      if fit.pinned { panelActions(fit) }
    }
  }

  private func positions(_ fit:PortraitPanelFit) -> some View {
    let row = fit.narrow ? AnyLayout(VStackLayout(spacing:2)) : AnyLayout(HStackLayout(spacing:2))
    return row {
      ForEach(0..<3,id: \.self) { slot in
        let place = ["左",uiLanguage.ui("中","中央"),"右"][slot]
        let occupied = stage.slots[slot].actor != nil
        Button(action:anchored { stage.active=slot }) {
          HStack(spacing:2) {
            Text(place)
            if occupied { Text("◆").font(Antique.type(10)).accessibilityHidden(true) }
          }
        }
        .buttonStyle(SlateButtonStyle(active:stage.active == slot))
        .accessibilityIdentifier("portrait-position-\(slot)")
        .accessibilityLabel(place)
        .accessibilityValue(occupied ? uiLanguage.ui("已放置","配置済み") : uiLanguage.ui("未放置"))
        .accessibilityAddTraits(stage.active == slot ? .isSelected : [])
      }
    }
  }

  private func panelActions(_ fit:PortraitPanelFit) -> some View {
    let row = fit.narrow ? AnyLayout(VStackLayout(spacing:2)) : AnyLayout(HStackLayout(spacing:2))
    let order=stage.centreFront ? uiLanguage.ui("中位在前") : uiLanguage.ui("中位在后")
    return row {
      Button(uiLanguage.ui("清空"),action:anchored { stage.choose(.actor,-1) }).disabled(!stage.visible)
        .accessibilityIdentifier("portrait-clear")
      Button(order,action:anchored { stage.centreFront.toggle() })
        .accessibilityLabel(order)
        .accessibilityIdentifier("portrait-order")
    }.buttonStyle(SlateButtonStyle(pointSize:15))
  }

  private func control(_ field: Field,_ fit:PortraitPanelFit) -> some View {
    let n=count(field), selected=stage.index(field)
    let title=uiLanguage.ui(field.title)
    let caption=GoldScript.caption(title)
    let number="\(n > 0 ? selected+1 : 0) / \(n)"
    let compact=fit.inlineFields
    let row = fit.narrow ? AnyLayout(VStackLayout(spacing:1)) : AnyLayout(HStackLayout(spacing:1))
    return VStack(spacing:0) {
      if !compact {
        HStack(spacing:3) {
          Text(fit.narrow ? field.title : caption).lineLimit(1).minimumScaleFactor(0.68)
          Spacer(minLength:0)
          Text(number).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        }
        .font(Antique.type(layout.phone || fit.titleHeight <= 24 ? 13:16)).foregroundColor(Antique.ivory)
        .padding(.horizontal,fit.narrow ? 2:6).frame(height:19).background(Antique.night.opacity(0.84))
      }
      row {
        Button("〈",action:anchored { move(field,-1) })
          .accessibilityLabel(uiLanguage.ui("上一项" + field.title, "前の" + SubtitleLanguage.ja.ui(field.title))).accessibilityIdentifier(field.id+"-previous")
          .buttonStyle(SlateButtonStyle()).frame(width:44).disabled(n<2 && selected>=0)
        Button(action:anchored {
          if count(field)>0 { picker=field }
        }) {
          VStack(spacing:1) {
            if compact {
              // The four short field names are conventional in both languages.
              // Keep their unabbreviated, localized labels available to VoiceOver.
              Text(field.title + " " + number).font(Antique.type(12)).monospacedDigit()
                .foregroundColor(Antique.gilt).lineLimit(1).minimumScaleFactor(0.68)
            }
            Text(label(field,selected)).lineLimit(compact && !fit.paired ? 1:2).minimumScaleFactor(0.72)
              .font(Antique.type(fit.paired && compact ? 12 : (layout.phone || compact ? 15:18)))
              .foregroundColor(.white)
          }
          .frame(maxWidth:.infinity).frame(height:44).contentShape(Rectangle())
        }.readerInteractiveStyle(.plain).accessibilityIdentifier(field.id+"-list")
          .accessibilityLabel(title).accessibilityValue(label(field,selected) + " " + number)
        Button("〉",action:anchored { move(field,1) })
          .accessibilityLabel(uiLanguage.ui("下一项" + field.title, "次の" + SubtitleLanguage.ja.ui(field.title))).accessibilityIdentifier(field.id+"-next")
          .buttonStyle(SlateButtonStyle()).frame(width:44).disabled(n<2 && selected>=0)
      }
    }.disabled(n==0).opacity(n==0 ? 0.6 : 1)
  }

  private func chooser(_ field: Field) -> some View {
    let cancel=anchored { picker=nil }
    return ZStack {
      Color.black.opacity(0.76).contentShape(Rectangle()).onTapGesture(perform:cancel)
      VStack(spacing:4) {
        HStack {
          GoldScript(text:uiLanguage.ui("选择"+field.title, SubtitleLanguage.ja.ui(field.title)+"を選択"),size:21,spacing:3)
          Spacer()
          Button(uiLanguage.ui("返回"),action:cancel)
            .buttonStyle(FileButtonStyle(skin:skin)).frame(width:96)
        }
        ScrollViewReader { proxy in
          ScrollView {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:layout.phone ? 159:201),spacing:6)],spacing:4) {
              ForEach(0..<count(field),id: \.self) { i in
                Button(action:anchored {
                  guard picker==field, i<count(field) else { return }
                  stage.choose(field,i)
                  picker=nil
                }) {
                  HStack(spacing:5) {
                    if let path = preview(field,i) {
                      PickerImage(path:path)
                        .frame(width:field == .background ? 76 : 52, height:52)
                        .accessibilityHidden(true)
                    }
                    Text(label(field,i)).lineLimit(2).multilineTextAlignment(.leading)
                      .frame(maxWidth:.infinity,alignment:preview(field,i) == nil ? .center : .leading)
                  }.padding(.horizontal,4)
                }
                .buttonStyle(SlateButtonStyle(active:i==stage.index(field),
                                              height:field == .pose ? 48 : 68, pointSize: layout.phone ? 15 : 17))
                .accessibilityLabel(label(field,i))
                .accessibilityIdentifier(field.id+"-item-\(i)").id(i)
              }
            }
          }.onAppear {
            if stage.index(field)>0 { proxy.scrollTo(stage.index(field),anchor:.center) }
          }
        }
      }
      .padding(.horizontal,12).padding(.vertical,6)
      .frame(width:layout.width*0.86,height:layout.height*0.91)
      .background(StoneBackdrop(skin:skin))
      .modifier(Beveled(metallic:true))
    }.accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
      .readerFocusLayer()
  }
}

/// Keep one complete tap row in a short window. The group strip can move
/// into the header. Back and the artwork shortcut stay outside the scroller.
struct PortraitGridFit {
  let size:CGSize
  let choosingPose:Bool
  var inline:Bool { size.width < 355 || size.height < 198 || (choosingPose && size.height < 272) }
  var margin:CGFloat { size.height < 150 || size.width < 254 ? 3 : 7 }
  // Below 99 pt the 46 pt header, two 3 pt insets and the 3 pt gap
  // leave less than one full 44 pt tile. Keep the horizontal insets.
  var verticalMargin:CGFloat { size.height < 99 ? 0 : margin }
  var headerHeight:CGFloat { size.height < 99 ? 44 : 46 }
  var gap:CGFloat { size.height < 91 ? max(0,size.height - 88) : (size.height < 150 ? 3 : 5) }
  var backWidth:CGFloat { size.width < 254 ? 52 : (size.width < 525 || inline ? 64 : 90) }
  var gridHeight:CGFloat {
    let strips:CGFloat = choosingPose && !inline ? 2 : 1
    return max(44, floor(size.height - verticalMargin * 2 - strips * (headerHeight + gap)))
  }
  var toolLimit:CGFloat {
    // A compact art button occupies 44 points. The two gaps use ten.
    inline ? max(44, floor(size.width - margin * 2 - backWidth - 54)) : 108
  }
  var beside:Bool { gridHeight < 90 }
  var previewHeight:CGFloat { max(30,min(44,gridHeight - 8)) }
  func tileHeight(ideal:CGFloat, lines:Int) -> CGFloat {
    if beside { return previewHeight }
    return min(ideal,max(12,gridHeight - (lines > 1 ? 52 : 34)))
  }
}

/// Only the width inside both arrows belongs to the scroll grid.
enum PortraitChoiceGrid {
  static func count(width:CGFloat, faces:Bool) -> Int {
    // Two 3 pt insets, 4 pt column gaps. Leave room beyond the 44 pt
    // interactive minimum for thumbnails, a caption, and edge rounding.
    let limit=faces ? 7:5
    guard width.isFinite, width>0 else { return 1 }
    return max(1,Int(min(CGFloat(limit),max(0,width-2)/60)))
  }
}

/// Menu sheets and stage layers are separate. A thumbnail uses the exact
/// original button region; the composition never contains menu pixels.
@MainActor
struct IndexedPortraitRoom: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  @EnvironmentObject private var pads: ReaderGamepads
  let skin: ClassicSkin
  let layout: StageLayout
  let atlas: PortraitAtlas
  let close: () -> Void
  @State private var tour = PortraitTour()
  @State private var edition=RoomEdition()
  private var field:String {
    switch tour.step {
    case .home: return "standing_stageBase"
    case .pose: return "standing_poseBase"
    case .reserved, .expression: return "standing_expressionBase"
    case .background: return "standing_backgroundBase"
    case .preview: return ""
    }
  }
  @State private var delivered:GalleryImage.Load?
  @State private var hidden = false
  @State private var normal: UIImage?
  @State private var selected: UIImage?
  @State private var loaded: Int?

  private var option: ScriptSetting? {
    shelf.index?.story.catalogueSwitches.first { $0.flag == atlas.displayFlag }
  }
  private var alternate: Bool { option.map { shelf.flagBinding($0).wrappedValue } ?? false }
  private var sheet: Int? { tour.sheet(atlas,alternate:alternate) }
  private var frame: FrameSpec {
    tour.frame(atlas,backdrops:skin.backdrops,canvas:shelf.canvas,
               shift:skin.standingShift,alternate:alternate)
  }
  private var heading: String {
    switch tour.step {
    case .home: return uiLanguage.ui("立绘鉴赏")
    case .pose: return [uiLanguage.ui("左侧"),uiLanguage.ui("中间"),uiLanguage.ui("右侧")][tour.active] + " · " + atlas.groups[tour.draft.group].name
    case .expression: return uiLanguage.ui("选择表情")
    case .reserved: return uiLanguage.ui("原稿保留")
    case .background: return uiLanguage.ui("选择背景")
    case .preview: return uiLanguage.ui("预览")
    }
  }
  /// Groups, pages and preview controls reuse their indices. An input begun
  /// before a transition must never act on the next grid, even after Back.
  private func anchored(_ action: @escaping () -> Void) -> () -> Void {
    let visit = MenuSheet.Visit(shelf)
    let revision = edition.revision
    return {
      guard !edition.opened, edition.revision == revision,
            visit.active(shelf,panel:.chronicle) else { return }
      pads.revokePending()
      edition.invalidate()
      action()
    }
  }

  private func dismiss() {
    if hidden { hidden = false }
    else if tour.step == .home { close() }
    else { tour.back() }
  }
  private func prepare(_ id: Int?) async {
    guard !Task.isCancelled, sheet == id else { return }
    loaded = nil
    normal = nil
    selected = nil
    guard let id else { return }
    let first = await skin.portraitSheet(id,selected:false)
    guard !Task.isCancelled, sheet == id else { return }
    normal = first
    loaded = id
    let active = await skin.portraitSheet(id,selected:true)
    guard !Task.isCancelled, sheet == id else { return }
    selected = active
  }

  var body: some View {
    let goBack = anchored(dismiss)
    let previous = anchored { tour.turn(-1,in:atlas) }
    let next = anchored { tour.turn(1,in:atlas) }
    ZStack {
      Color.black
      if tour.step == .preview {
        display
      } else {
        VStack(spacing:fit.gap) {
          header
          if !fit.inline && tour.step == .pose { actors }
          ScrollView(.vertical,showsIndicators:false) {
            choices
          // Supplemental pages have no sheet. Give each a separate scroll position.
          }.accessibilityIdentifier("portrait-grid").id(sheet ?? -(tour.page + 1)).frame(maxHeight:.infinity)
        }
        .padding(.horizontal,fit.margin).padding(.vertical,fit.verticalMargin)
        .background(StoneBackdrop(skin:skin,opacity:0.98))
        .modifier(Beveled(metallic:true))
      }
    }
    .frame(width:layout.width,height:layout.height)
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape, goBack)
    .modifier(LocalMenuKeys(panel:.chronicle,enabled:!edition.opened,pages:tour.pageCount(atlas)>1) { key in
      guard !edition.opened else { return }
      switch key {
      case .back: goBack()
      case .left: previous()
      case .right: next()
      default: break
      }
    })
    .task(id:sheet) { await prepare(sheet) }
    .roomArtwork(skin,$edition)
    .readerFocusLayer()
    .onChange(of:tour.step) { _ in edition.invalidate() }
    .onChange(of:tour.page) { _ in edition.invalidate() }
    .onChange(of:tour.active) { _ in edition.invalidate() }
    .onChange(of:tour.draft) { _ in edition.invalidate() }
    .onDisappear { edition.invalidate() }
  }

  private var display: some View {
    let language=shelf.prefs.subtitles
    let restore = anchored { hidden=false }
    return MediaStage(skin:skin,source:shelf.canvas.size,visible:!hidden,firstCount:2,secondCount:1,portraitControls:true,
                      recovery:MediaRecovery(restore:restore)) {
      GalleryImage(specification:frame,thumbnail:false,delivered:$delivered,
                    input:.init(identifier:"portrait-stage",label:language.ui("预览","プレビュー"),
                                activate:anchored { hidden.toggle() }),
                   revealControls:hidden ? restore : nil,ownsAction:{ key in
                     tour.step == .preview && !edition.opened && key.specification==frame
                   })
        .accessibilityHint(Text(hidden ? language.ui("轻点画面恢复","タップで戻す") :
            language.ui("轻点隐藏操作栏","タップで操作を隠す")))
    } leading: { _ in
      Button(language.ui("隐字","非表示"),action:anchored { hidden=true })
        .accessibilityHint(Text(language.ui("轻点画面恢复","タップで戻す")))
        .accessibilityIdentifier("portrait-hide")
      PortraitSave(delivered:$delivered,canSave:{ [revision=edition.revision] in
        tour.step == .preview && !hidden && !edition.opened && edition.revision == revision
      }) { frame }
        .accessibilityIdentifier("portrait-export")
    } trailing: { _ in
      Button(language.ui("返回","戻る"),action:anchored(dismiss)).accessibilityIdentifier("portrait-preview-close")
    }
  }

  private var fit:PortraitGridFit {
    PortraitGridFit(size:layout.size,choosingPose:tour.step == .pose)
  }

  private var headingLabel: some View {
    GoldScript(text:heading,size:layout.phone ? 17 : 22,spacing:2)
      .lineLimit(1).minimumScaleFactor(0.7)
  }

  private var header: some View {
    HStack(spacing:5) {
      if !fit.inline {
        headingLabel
          .frame(maxWidth:layout.width < 525 ? 96 : .infinity,alignment:.leading)
      }
      if fit.inline || layout.width < 525 {
        ScrollView(.horizontal,showsIndicators:true) {
          HStack(spacing:5) {
            if fit.inline && layout.width >= 525 { headingLabel }
            if fit.inline && tour.step == .pose { actorButtons }
            pagingTools
            if fit.inline && layout.width < 525 { headingLabel }
          }.fixedSize(horizontal:true,vertical:false)
        }
        .accessibilityIdentifier(fit.inline && tour.step == .pose ? "portrait-groups" : "portrait-paging")
        .frame(maxWidth:.infinity).frame(height:fit.headerHeight)
        .id(tour.step)
      } else { pagingTools }
      RoomArtButton(skin:skin,key:field,selection:$edition,compact:fit.inline || layout.width < 730)
      Button(shelf.prefs.subtitles.ui("返回","戻る"),action:anchored(dismiss))
        .buttonStyle(FileButtonStyle(skin:skin,multiline:true)).frame(width:fit.backWidth,height:44)
        .accessibilityIdentifier(tour.step == .home ? "portrait-close" : "portrait-back")
    }.frame(height:fit.headerHeight)
  }

  @ViewBuilder private var pagingTools: some View {
      if tour.step == .expression, tour.currentPose(atlas).extraCount > 0 {
        Button(uiLanguage.ui("原稿保留"),action:anchored { tour.openSupplement(atlas) })
          .buttonStyle(SlateButtonStyle(pointSize:15)).frame(width:min(94,fit.toolLimit))
          .accessibilityIdentifier("portrait-reserved")
      }
      if tour.pageCount(atlas) > 1 {
        Button("〈",action:anchored { tour.turn(-1,in:atlas) })
          .accessibilityLabel(uiLanguage.ui("上一页")).accessibilityIdentifier("portrait-previous")
          .buttonStyle(SlateButtonStyle()).frame(width:48)
        Text("\(tour.page+1) / \(tour.pageCount(atlas))")
          .monospacedDigit().foregroundColor(Antique.ivory)
        Button("〉",action:anchored { tour.turn(1,in:atlas) })
          .accessibilityLabel(uiLanguage.ui("下一页")).accessibilityIdentifier("portrait-next")
          .buttonStyle(SlateButtonStyle()).frame(width:48)
      }
      if tour.step == .pose {
        Button(uiLanguage.ui("清空"),action:anchored { tour.clear() })
          .disabled(tour.slots[tour.active] == nil)
          .buttonStyle(SlateButtonStyle()).frame(width:min(74,fit.toolLimit))
          .accessibilityIdentifier("portrait-clear")
      }
  }

  private var actors: some View {
    ScrollView(.horizontal,showsIndicators:true) {
      HStack(spacing:4) { actorButtons }
    }.accessibilityIdentifier("portrait-groups").frame(height:46)
  }

  @ViewBuilder private var actorButtons: some View {
    Button(tour.draft.mode == 0 ? uiLanguage.ui("姿态 A") : uiLanguage.ui("姿态 B"),action:anchored { tour.toggleVariant() })
      .buttonStyle(SlateButtonStyle(active:tour.draft.mode == 1)).frame(width:min(84,fit.toolLimit))
      .accessibilityIdentifier("portrait-variant")
    if let option {
      let value = shelf.flagBinding(option)
      Button(uiLanguage.ui(option.label),action:anchored { value.wrappedValue.toggle() })
        .buttonStyle(SlateButtonStyle(active:value.wrappedValue)).frame(width:min(100,fit.toolLimit))
        .accessibilityValue(value.wrappedValue ? uiLanguage.ui("开") : uiLanguage.ui("关"))
        .accessibilityIdentifier("portrait-option")
    }
    ForEach(atlas.groups.indices,id:\.self) { n in
      Button(atlas.groups[n].name,action:anchored { tour.selectGroup(n,in:atlas) })
        .buttonStyle(SlateButtonStyle(active:tour.draft.group == n)).frame(width:min(108,fit.toolLimit))
        .accessibilityAddTraits(tour.draft.group == n ? .isSelected : [])
        .accessibilityIdentifier("portrait-actor-\(n)")
    }
  }

  @ViewBuilder private var choices: some View {
    if tour.step == .home {
      VStack(spacing:6) {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:fit.beside ? 1 : 3),spacing:6) {
          ForEach(0..<3,id:\.self) { slot in tile(slot) }
        }
        HStack(spacing:6) {
          tile(3)
          if tour.background != nil { tile(4) }
        }
      }
    } else if tour.step == .reserved {
      LazyVGrid(columns:[GridItem(.adaptive(minimum:layout.phone ? 144 : 202),spacing:6)],spacing:6) {
        ForEach(tour.entries(atlas,backdrops:skin.backdrops.count),id:\.self) { item in
          reserveTile(item)
        }
      }
    } else {
      let width:CGFloat = fit.beside ? 144 : (tour.step == .background ? 142 : (tour.step == .expression ? 83 : 98))
      LazyVGrid(columns:[GridItem(.adaptive(minimum:width),spacing:5)],spacing:6) {
        ForEach(tour.entries(atlas,backdrops:skin.backdrops.count),id:\.self) { i in tile(i) }
      }
    }
  }
  private func caption(_ i:Int) -> String {
    switch tour.step {
    case .home:
      if i < 3 {
        let side = ["左侧","中间","右侧"][i]
        if let position = tour.slots[i] {
          return uiLanguage.compactUI(side) + " · " + atlas.groups[position.group].name
        }
        return uiLanguage.ui(side)
      }
      return i == 3 ? "背景" : uiLanguage.ui("组合预览")
    case .pose: return uiLanguage.ui("姿势 \(i+1)", "ポーズ \(i+1)")
    case .expression: return "表情 \(i+1)"
    case .background: return skin.backdropLabels[i]
    case .reserved:
      let declared = tour.currentPose(atlas).retained?.count ?? 0
      return i < declared ? uiLanguage.ui("原版鉴赏声明 \(i+1)", "原作の鑑賞モード収録分 \(i+1)") : uiLanguage.ui("原稿独立组合 \(i-declared+1)", "原画の独立した組み合わせ \(i-declared+1)")
    case .preview: return ""
    }
  }
  private func isChosen(_ i:Int) -> Bool {
    switch tour.step {
    case .home: return i < 3 ? tour.slots[i] != nil : (i == 3 && tour.background != nil)
    case .background: return tour.background == i
    case .pose, .expression, .reserved:
      guard let current = tour.slots[tour.active],
            current.group == tour.draft.group, current.mode == tour.draft.mode else { return false }
      if tour.step == .pose { return current.pose == i }
      if tour.step == .reserved { return current.pose == tour.draft.pose && current.supplement == i }
      return current.pose == tour.draft.pose && current.supplement == nil && current.face == i
    case .preview: return false
    }
  }
  @ViewBuilder private func reserveTile(_ i:Int) -> some View {
    if let original = tour.supplementalFrame(atlas,item:i,alternate:alternate) {
      Button(action:anchored {
        tour.choose(i,in:atlas,backdrops:skin.backdrops.count)
      }) {
        let row = fit.beside ? AnyLayout(HStackLayout(spacing:4)) : AnyLayout(VStackLayout(spacing:3))
        row {
          GalleryImage(specification:original,thumbnail:true).aspectRatio(16.0/9,contentMode:.fit)
            .frame(maxHeight:fit.beside ? fit.previewHeight : max(30,fit.gridHeight-55))
          Text(caption(i)).font(Antique.type(15)).multilineTextAlignment(.center)
            .lineLimit(2).minimumScaleFactor(0.75)
            .foregroundColor(isChosen(i) ? Antique.gilt : Antique.ivory)
        }
        .padding(4).frame(maxWidth:.infinity,minHeight:44)
        .background(Antique.night.opacity(0.83))
        .overlay(Rectangle().stroke(Antique.gilt.opacity(isChosen(i) ? 1 : 0.32)))
        .contentShape(Rectangle())
      }
      .readerInteractiveStyle(.plain)
      .accessibilityAddTraits(isChosen(i) ? .isSelected : [])
      .accessibilityLabel(caption(i))
      .accessibilityIdentifier("portrait-preserved-\(i)")
    }
  }
  private func tile(_ i:Int) -> some View {
    let item = caption(i)
    let region = tour.rect(i)
    let ideal:CGFloat = tour.step == .pose ? (layout.phone ? 122 : 180)
        : (tour.step == .home ? (layout.phone ? 77 : 120) : (layout.phone ? 68 : 97))
    let lines = item.contains("\n") || tour.step == .home ? 2 : 1
    let height=fit.tileHeight(ideal:ideal,lines:lines)
    let ready = sheet != nil && loaded == sheet
    let choose = anchored {
      tour.choose(i,in:atlas,backdrops:skin.backdrops.count)
    }
    return Button(action:choose) {
      Text(item).font(Antique.type(layout.phone ? 14:17)).multilineTextAlignment(.center)
        .lineLimit(lines).minimumScaleFactor(0.7)
    }
    .buttonStyle(PortraitSheetStyle(normal:ready ? normal : nil, active:ready ? selected : nil,
                                   region:region, chosen:isChosen(i), height:height, beside:fit.beside))
    .contentShape(Rectangle())
    .accessibilityElement(children:.ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { choose() }
    .accessibilityAddTraits(isChosen(i) ? .isSelected : [])
    .accessibilityLabel(item)
    .accessibilityIdentifier("portrait-\(tour.step)-\(i)")
  }
}

private struct PortraitSheetStyle: ReaderControlArt {
  let normal: UIImage?
  let active: UIImage?
  let region: CGRect?
  let chosen: Bool
  let height: CGFloat
  let beside: Bool
  func paint(configuration: ButtonStyleConfiguration) -> some View {
    let highlighted = configuration.isPressed || chosen
    let bitmap = (highlighted ? (active ?? normal) : normal)?.cgImage
    let row = beside ? AnyLayout(HStackLayout(spacing:4)) : AnyLayout(VStackLayout(spacing:2))
    return row {
      Group {
        if let region, let bitmap, CGRect(x:0,y:0,width:bitmap.width,height:bitmap.height).contains(region),
           let sample = bitmap.cropping(to:region) {
          Image(uiImage:UIImage(cgImage:sample)).resizable().scaledToFit()
        } else {
          Color.clear
        }
      }.frame(maxWidth:beside ? height : .infinity).frame(height:height)
        .allowsHitTesting(false).accessibilityHidden(true)
      configuration.label.frame(maxWidth:.infinity,minHeight:24)
        .foregroundColor(highlighted ? Antique.gilt : Antique.ivory)
    }
    .padding(3).frame(maxWidth:.infinity,minHeight:44)
    .background(Antique.night.opacity(highlighted ? 0.95 : 0.67))
    .overlay(Rectangle().stroke(Antique.gilt.opacity(highlighted ? 1 : 0.32),
                                lineWidth:highlighted ? 2 : 1)
                .allowsHitTesting(false).accessibilityHidden(true))
    .contentShape(Rectangle())
  }
}

/// The original multi-step picker is available alongside direct editing.
/// A cancelled setup never overwrites the player's current composition.
@MainActor
private struct GuidedPortrait: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  @EnvironmentObject private var shelf: Shelf
  @EnvironmentObject private var pads: ReaderGamepads
  let skin: ClassicSkin
  let layout: StageLayout
  let atlas: ControlAtlas
  let close: () -> Void
  @State private var draft: PortraitSetup
  @State private var edition=RoomEdition()
  @State private var choosing = false
  @State private var displaying = false
  @State private var resultBar = true
  @State private var delivered:GalleryImage.Load?
  @State private var group = 0
  @State private var large = false
  @State private var hair = true
  @State private var page = 0

  init(skin: ClassicSkin,layout: StageLayout,atlas: ControlAtlas,close: @escaping () -> Void) {
    self.skin=skin
    self.layout=layout
    self.atlas=atlas
    self.close=close
    _draft=State(initialValue:PortraitSetup(centreFront:skin.centreFront))
  }
  private var phase: Int { draft.step.rawValue }
  private var header: String { [uiLanguage.ui("选择姿态"),uiLanguage.ui("选择表情"),uiLanguage.ui("选择背景"),uiLanguage.ui("确认布置")][phase] }
  private var category: String { ["pose","expression","background","background"][phase] }
  private var field: String { choosing ? "standing_\(category)Base" : "standing_stageBase" }
  private var groups: [ControlAtlas.Selection] { atlas.standing ?? [] }
  private var preview: FrameSpec {
    draft.stage.frame(cast:skin.cast,backdrops:skin.backdrops,canvas:shelf.canvas,shift:skin.standingShift)
  }
  private func selectSlot(_ i: Int) {
    draft.edit(i)
    page=0
    choosing=true
  }
  // Retire the current action before SwiftUI can deliver a second event.
  private func anchored(_ action: @escaping () -> Void) -> () -> Void {
    let visit=MenuSheet.Visit(shelf), revision=edition.revision
    let at=phase, picking=choosing, showing=displaying, visible=resultBar
    return {
      guard !edition.opened, edition.revision==revision, phase==at,
            picking==choosing, showing==displaying, visible==resultBar,
            visit.active(shelf,panel:.chronicle) else { return }
      pads.revokePending()
      edition.invalidate()
      action()
    }
  }
  private func back() {
    if displaying && !resultBar { resultBar=true }
    else if displaying { displaying=false }
    else if choosing { choosing=false }
    else if draft.step == .pose { close() }
    else { draft.back() }
  }
  var body: some View {
    let goBack=anchored(back)
    return ZStack {
      if displaying {
        let language=shelf.prefs.subtitles
        let restore=anchored { resultBar=true }
        MediaStage(skin:skin,source:shelf.canvas.size,visible:resultBar,firstCount:2,secondCount:1,portraitControls:true,
                   recovery:MediaRecovery(restore:restore)) {
          GalleryImage(specification:preview,thumbnail:false,delivered:$delivered,
                       input:.init(identifier:"portrait-result",label:language.ui("布置结果","配置結果"),
                                   activate:anchored { resultBar.toggle() }),
                       revealControls:resultBar ? nil : restore,ownsAction:{ key in
                         displaying && !edition.opened && key.specification==preview
                       })
            .accessibilityHint(Text(resultBar ? language.ui("轻点隐藏操作栏","タップで操作を隠す") :
                language.ui("轻点画面恢复","タップで戻す")))
        } leading: { _ in
          PortraitSave(delivered:$delivered,canSave:{ [revision=edition.revision] in
            displaying && resultBar && !edition.opened && edition.revision == revision
          }) { preview }
            .accessibilityIdentifier("portrait-result-export")
          Button(language.ui("隐字","非表示"),action:anchored { resultBar=false })
            .accessibilityHint(Text(language.ui("轻点画面恢复","タップで戻す")))
            .accessibilityIdentifier("portrait-result-hide")
        } trailing: { _ in
          Button(language.ui("返回","戻る"),action:goBack)
            .accessibilityIdentifier("portrait-result-close")
        }
      } else {
        OriginalBackground(skin:skin,key:field)
        Color.black.opacity(0.27).allowsHitTesting(false)
        VStack(spacing:4) {
          HStack(spacing:5) {
            GoldScript(text:header,size:layout.phone ? 17:21,spacing:2)
              .frame(minWidth:68)
            Spacer(minLength:0)
            if choosing && draft.step == .pose {
              ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:5) {
                  poseControls
                }.fixedSize(horizontal:true,vertical:false)
              }.frame(height:44)
            }
            RoomArtButton(skin:skin,key:field,selection:$edition,compact:layout.width < 730)
            Button(choosing ? uiLanguage.ui("返回"):uiLanguage.ui("退出"),action:anchored {
              if choosing { choosing=false } else { close() }
            }).buttonStyle(FileButtonStyle(skin:skin)).frame(width:72)
              .accessibilityIdentifier("setup-close")
          }.padding(.horizontal,7).background(StoneBackdrop(skin:skin))
          if choosing {
            choices
          } else {
            slots
            controls.id(phase)
          }
        }.padding(6)
      }
    }
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape,goBack)
    .modifier(LocalMenuKeys(panel:.chronicle,enabled:!edition.opened) { _ in goBack() })
    .roomArtwork(skin,$edition)
    .readerFocusLayer()
    .onChange(of:field) { _ in edition.invalidate() }
    .onChange(of:displaying) { _ in edition.invalidate() }
    .onDisappear { edition.invalidate() }
  }

  @ViewBuilder private var poseControls:some View {
    toggle("standing_type_"+(large ? "large":"normal"),large ? uiLanguage.ui("近景"):uiLanguage.ui("普通"),large,anchored {
      large.toggle()
      page=0
    })
    if atlas.standingHair?.isEmpty == false {
      toggle("standing_hair_"+(hair ? "on":"off"),hair ? uiLanguage.ui("体毛开"):uiLanguage.ui("体毛关"),hair,anchored {
        hair.toggle()
      })
    }
    toggle("standing_clear",uiLanguage.ui("清空"),false,anchored {
      draft.setPose(nil)
      choosing=false
    })
  }
  private func toggle(_ key:String,_ title:String,_ selected:Bool,_ action:@escaping ()->Void) -> some View {
    ArtFilter(skin:skin,slot:key,label:title,selected:selected,action:action)
      .accessibilityIdentifier(key)
  }

  @ViewBuilder private var slots: some View {
    if draft.step == .confirm {
      GalleryImage(specification:preview,thumbnail:true)
        .aspectRatio(shelf.canvas.aspect,contentMode:.fit)
        .modifier(Beveled(metallic:true))
    } else if draft.step == .background {
      Button(action:anchored { choosing=true; page=0 }) {
        ZStack {
          if draft.hasBackground {
            GalleryImage(specification:FrameSpec(background:skin.backdrops[draft.stage.setting]),thumbnail:true)
          } else {
            ControlStamp(skin:skin,slot:"standing_background")
          }
          Text(draft.hasBackground ? uiLanguage.ui("更换背景"):uiLanguage.ui("选择背景"))
            .padding(6).background(Color.black.opacity(0.77)).foregroundColor(.white)
        }
        .frame(minWidth:44,maxWidth:.infinity,minHeight:44,maxHeight:.infinity)
        .aspectRatio(shelf.canvas.aspect,contentMode:.fit).modifier(Beveled(metallic:true))
        .contentShape(Rectangle())
      }.buttonStyle(OriginalPress()).accessibilityIdentifier("setup-background")
    } else {
      HStack(spacing:5) {
        ForEach(0..<3, id: \.self) { i in position(i) }
      }.frame(maxHeight:.infinity)
    }
  }
  private func positionCaption(_ slot:Int,name:String?) -> String {
    let side=["左侧","中间","右侧"][slot]
    if let name { return uiLanguage.compactUI(side)+" · "+name }
    return uiLanguage.paired { $0.ui(side)+" · "+$0.ui("空位") }
  }

  private func position(_ slot:Int) -> some View {
    let pos=draft.stage.slots[slot], side=["left","center","right"][slot]
    let person=pos.actor.map { skin.cast[$0] }
    let valid=draft.step == .pose || person != nil
    return Button(action:anchored {
      guard valid else { return }
      selectSlot(slot)
    }) {
      VStack(spacing:2) {
        ZStack {
          ControlStamp(skin:skin,slot:"standing_preview_\(side)")
          if let person {
            GalleryImage(specification:person.frame(background:nil,pose:pos.pose,
                         face:draft.faceSelected(slot) ? pos.face:-1),thumbnail:true,clear:true)
          }
          ControlStamp(skin:skin,slot:"standing_\(category)_\(side)")
        }.aspectRatio(shelf.canvas.aspect,contentMode:.fit)
        Text(verbatim:positionCaption(slot,name:person?.name))
          .font(Antique.type(15)).foregroundColor(Antique.ivory)
          .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
        if draft.step == .expression, let person {
          Text(draft.faceSelected(slot) ? person.faces[pos.face].name:uiLanguage.ui("选择表情"))
            .font(Antique.type(14)).foregroundColor(Antique.gilt)
        }
      }.padding(4).frame(maxWidth:.infinity,minHeight:56)
        .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:valid))
        .contentShape(Rectangle())
    }.buttonStyle(OriginalPress()).disabled(!valid).opacity(valid ? 1:0.48)
     .accessibilityIdentifier("setup-position-\(slot)")
  }

  private var controls: some View {
    HStack(spacing:8) {
      if phase>0 { toggle("standing_back_\(phase-1)",uiLanguage.ui("上一步"),false,anchored { draft.back() }) }
      Spacer(minLength:2)
      if phase<3 {
        ControlStamp(skin:skin,slot:"standing_step_\(phase)").frame(width:80,height:55)
        Spacer(minLength:2)
        toggle("standing_next_\(phase)",uiLanguage.ui("下一步"),draft.ready,anchored { draft.next() })
          .disabled(!draft.ready)
      } else {
        Button(action:anchored {
          resultBar=true
          displaying=true
        }) {
          HStack(spacing:6) {
            ControlStamp(skin:skin,slot:"standing_confirm").frame(maxWidth:310,maxHeight:44)
            Text(uiLanguage.ui("查看立绘")).foregroundColor(Antique.ivory).fixedSize()
          }.padding(.horizontal,10).frame(minHeight:44)
            .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
        }.buttonStyle(OriginalPress()).accessibilityIdentifier("setup-confirm")
      }
    }.frame(height:56)
  }

  private func poses(_ number:Int) -> [ControlAtlas.Position] {
    guard groups.indices.contains(number) else { return [] }
    let group=groups[number]
    let base=large ? group.large:group.normal
    guard hair, let pairs=atlas.standingHair else { return base }
    return base.map { pose in
      guard let match=pairs.first(where:{ $0.actorIndex==pose.actorIndex && $0.poseIndex==pose.poseIndex })
      else { return pose }
      return ControlAtlas.Position(actorIndex:pose.actorIndex,poseIndex:match.hairPoseIndex)
    }
  }
  private func groupName(_ i: Int) -> String {
    guard let pos=groups[i].normal.first ?? groups[i].large.first else { return uiLanguage.ui("第 \(i+1) 组", "グループ \(i+1)") }
    let name=skin.cast[pos.actorIndex].name
    return name.components(separatedBy:" · ").first ?? name
  }
  private var filters: some View {
    ScrollView(.horizontal,showsIndicators:false) {
      HStack(spacing:4) {
        ForEach(groups.indices, id: \.self) { i in
          let key=atlas.key("standingGroup_\(i)",with:shelf.controlFlags)
          ArtFilter(skin:skin,slot:key,label:groupName(i),selected:i==group,action:anchored {
            group=i
            page=0
          }).accessibilityIdentifier("setup-group-\(i)")
        }
      }
    }.frame(height:45)
  }
  private var pages: [[Int]] {
    if draft.step == .background { return atlas.standingBackgrounds ?? [] }
    let values: [Int]
    let strideLength: Int
    if draft.step == .pose {
      values=Array(poses(group).indices)
      strideLength=atlas.posePageSize ?? 10
    } else if let person=draft.stage.current.actor {
      values=atlas.standingExpressions?[person] ?? Array(skin.cast[person].faces.indices)
      strideLength=atlas.expressionPageSize ?? 28
    } else { return [] }
    return stride(from:0,to:values.count,by:strideLength).map { start in
      Array(values[start..<min(values.count,start+strideLength)])
    }
  }

  private func arrow(_ delta:Int,last:Int) -> some View {
    let slot="standing_\(category)"+(delta<0 ? "Left":"Right")
    return Button(action:anchored {
      guard pages.indices.contains(page+delta) else { return }
      page+=delta
    }) {
      ControlStamp(skin:skin,slot:slot)
        .frame(width:44).frame(maxHeight:.infinity)
        .background(Color.black.opacity(0.45)).contentShape(Rectangle())
    }.buttonStyle(OriginalPress()).accessibilityLabel(delta<0 ? uiLanguage.ui("上一页"):uiLanguage.ui("下一页"))
      .accessibilityIdentifier(slot).disabled(!(0...last).contains(page+delta))
      .opacity((0...last).contains(page+delta) ? 1:0.38)
  }
  private var choices: some View {
    let lists=pages
    let options=poses(group)
    return VStack(spacing:3) {
      if draft.step == .pose { filters }
      HStack(spacing:4) {
        arrow(-1,last:max(0,lists.count-1))
        GeometryReader { area in
          let columns=PortraitChoiceGrid.count(width:area.size.width,faces:draft.step == .expression)
          ScrollView {
            if lists.indices.contains(page) {
              LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:44),spacing:4),
                                       count:columns),spacing:5) {
                ForEach(lists[page], id: \.self) { item in
                  choice(item,poses:options)
                }
              }
              .padding(.horizontal,min(3,max(0,(area.size.width-44)/2)))
              .padding(.vertical,3)
            }
          }.id("\(phase)/\(group)/\(large)/\(page)")
        }
        arrow(1,last:max(0,lists.count-1))
      }
      Text("\(min(page+1,lists.count)) / \(lists.count)").monospacedDigit()
        .foregroundColor(Antique.ivory).padding(.horizontal,12)
        .background(StoneBackdrop(skin:skin))
    }
  }

  @ViewBuilder private func choice(_ index:Int,poses:[ControlAtlas.Position]) -> some View {
    if draft.step == .pose, poses.indices.contains(index) {
      let position=poses[index]
      let actor=skin.cast[position.actorIndex]
      let piece=actor.poses[position.poseIndex]
      tile(preview:nil,frame:actor.frame(background:nil,pose:position.poseIndex,face:0),label:piece.name) {
        draft.setPose(position)
        choosing=false
      }
    } else if draft.step == .expression, let id=draft.stage.current.actor {
      let actor=skin.cast[id]
      let pose=draft.stage.current.pose
      tile(preview:actor.facePreview(index,pose:pose),frame:actor.frame(background:nil,pose:pose,face:index),
           label:actor.faces[index].name) {
        draft.setFace(index)
        choosing=false
      }
    } else if draft.step == .background {
      let file=skin.backdrops[index]
      tile(preview:skin.backdropIndex[file],frame:FrameSpec(background:file),label:skin.backdropLabels[index]) {
        draft.setBackground(index)
        choosing=false
      }
    }
  }
  private func tile(preview:String?,frame:FrameSpec,label:String,action:@escaping ()->Void) -> some View {
    let select=anchored(action)
    return Button(action:select) {
      VStack(spacing:2) {
        GalleryImage(specification:frame,thumbnail:true,preview:preview)
          .aspectRatio(draft.step == .expression ? 1:shelf.canvas.aspect,contentMode:.fit)
          .frame(minHeight:40)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        Text(label).lineLimit(1).minimumScaleFactor(0.65)
          .font(Antique.type(layout.phone ? 13:16)).foregroundColor(Antique.ivory)
      }
      .padding(3)
      .frame(minWidth:44,maxWidth:.infinity,minHeight:55)
      .background(StoneBackdrop(skin:skin))
      .modifier(Beveled(metallic:true))
      .contentShape(Rectangle())
    }
    .buttonStyle(OriginalPress())
    .accessibilityElement(children:.ignore)
    .accessibilityLabel(Text(verbatim:label))
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { select() }
  }
}
