import SwiftUI

private struct MediaViewportKey:EnvironmentKey {
    static let defaultValue=MediaViewport.standard
}

extension EnvironmentValues {
    var mediaViewport:MediaViewport {
        get { self[MediaViewportKey.self] }
        set { self[MediaViewportKey.self]=newValue }
    }
}

private struct MediaLayerKey:PreferenceKey {
    static var defaultValue:Bool { false }
    static func reduce(value:inout Bool,nextValue:()->Bool) {
        let active=nextValue()
        value=value || active
    }
}

extension View {
    /// Opt in at the actual viewer, including one presented over a normal menu.
    func mediaViewportLayer(active:Bool) -> some View {
        preference(key:MediaLayerKey.self,value:active)
    }
}

/// Preserve scroll, zoom and playback identity as a nested viewer requests
/// the full media surface. Closing it restores only this host's normal area.
@MainActor
struct MediaViewportHost<Content:View>:View {
    let normal:CGRect
    let expanded:CGRect
    let viewport:MediaViewport
    @ViewBuilder let content:(CGSize,Bool)->Content
    @State private var requested=false

    var body:some View {
        let area=requested ? expanded : normal
        content(area.size,requested)
            .frame(width:area.width,height:area.height)
            .clipped()
            .environment(\.mediaViewport,requested ? viewport : .standard)
            .onPreferenceChange(MediaLayerKey.self) { requested=$0 }
            .position(x:area.midX,y:area.midY)
    }
}

private struct MediaRailSpace:EnvironmentKey {
    static let defaultValue=CGSize(width:44,height:44)
}

extension EnvironmentValues {
    var mediaRailSpace:CGSize {
        get { self[MediaRailSpace.self] }
        set { self[MediaRailSpace.self]=newValue }
    }
}

/// The unused space around a full-size image is a recovery target when its
/// rails are hidden. Keep it behind the picture so it cannot swallow a zoom,
/// a retry, a horizontal drag or a press on any visible control.
@MainActor
struct MediaRecovery:View {
    @EnvironmentObject private var shelf:Shelf
    let restore:() -> Void
    var body:some View {
        let language=shelf.prefs.subtitles
        Button(action:restore) {
            Color.clear.contentShape(Rectangle())
        }
        .readerInteractiveStyle(.plain)
        .accessibilityLabel(Text(language.ui("显示操作栏","操作を表示")))
        .accessibilityIdentifier("media-restore-controls")
        .accessibilityAction(.escape,restore)
    }
}

/// In hidden portrait previews the picture itself restores the tools.
/// If the spare space can also fit a 44-point edge, keep one uninterrupted
/// target there. Do not reduce the picture or move a visible toolbar.
private struct PortraitMargin {
    let scene:CGRect
    let activation:UnitPoint

    init?(_ fitted:CGRect, in size:CGSize) {
        guard size.width>=44, size.height>=44, !fitted.isEmpty else { return nil }
        let dx=size.width-fitted.width, dy=size.height-fitted.height
        var frame=fitted
        if dx>=44 {
            if size.width-frame.maxX<44 { frame.origin.x=max(0,dx-45) }
            activation=UnitPoint(x:(1+frame.maxX/size.width)*0.5,y:0.5)
        } else if dy>=44 {
            if size.height-frame.maxY<44 { frame.origin.y=max(0,dy-45) }
            activation=UnitPoint(x:0.5,y:(1+frame.maxY/size.height)*0.5)
        } else { return nil }
        scene=frame
    }
}

/// A single layout pass owns both artwork bounds and input bounds. Controls
/// never depend on the intrinsic pixel size or the zoom state of the image.
@MainActor
struct MediaStage<Picture: View, First: View, Second: View>: View {
    let skin: ClassicSkin
    var source: CGSize = CanvasSpec.standard.size
    var visible = true
    let firstCount: Int
    let secondCount: Int
    @Environment(\.mediaViewport) private var mediaViewport
    var portraitControls=false
    @ScaledMetric(relativeTo:.body) var portraitPoint:CGFloat = 16
    var recovery:MediaRecovery?=nil
    var obscured=false
    @ViewBuilder let picture: () -> Picture
    @ViewBuilder let leading: (_ vertical: Bool) -> First
    @ViewBuilder let trailing: (_ vertical: Bool) -> Second

    var body: some View {
        GeometryReader { proxy in
            let dock=MediaDock(proxy.size,source:source,visible:visible,
                               firstCount:firstCount,secondCount:secondCount,
                               portraitPoint:portraitControls ? portraitPoint:nil,viewport:mediaViewport)
            let fitted=dock.scene
            let edge = !visible && !obscured && portraitControls && recovery != nil && !mediaViewport.expanded
                ? PortraitMargin(fitted,in:proxy.size) : nil
            let scene=edge?.scene ?? fitted
            ZStack(alignment:.topLeading) {
                StoneBackdrop(skin:skin)
                    .overlay(LinearGradient(colors:[.black.opacity(0.54),.clear,.black.opacity(0.54)],
                                            startPoint:.leading,endPoint:.trailing))
                    .allowsHitTesting(false).accessibilityHidden(true)
                if !visible, !obscured, let recovery {
                    if let edge {
                        recovery.frame(width:proxy.size.width,height:proxy.size.height)
                            .accessibilityActivationPoint(edge.activation)
                    } else {
                        recovery.frame(width:proxy.size.width,height:proxy.size.height)
                    }
                }
                picture()
                    .frame(width:scene.width,height:scene.height)
                    .background(Color.black)
                    .clipped()
                    .contentShape(Rectangle())
                    .background { Rectangle().stroke(Antique.gilt.opacity(0.52),lineWidth:2)
                        .allowsHitTesting(false).accessibilityHidden(true).opacity(visible ? 1 : 0) }
                    .position(x:scene.midX,y:scene.midY)
                    .allowsHitTesting(!obscured)
                    .accessibilityHidden(obscured)
                // A hidden or covered ScrollView can keep its native buttons
                // in the accessibility tree. Leave the image and zoom alive,
                // but remove both command rails until they own input again.
                if visible && !obscured {
                    if dock.joined {
                        rail(dock.first,dock.vertical,dock.portraitRail) {
                            leading(dock.vertical)
                            trailing(dock.vertical)
                        }
                    } else {
                        rail(dock.first,dock.vertical,dock.portraitRail) { leading(dock.vertical) }
                        rail(dock.second,dock.vertical,dock.portraitRail) { trailing(dock.vertical) }
                    }
                }
            }
            .frame(width:proxy.size.width,height:proxy.size.height)
            .clipped()
            .volumeRegion(picture:scene,reserved:[dock.first,dock.second,dock.caption],
                          hidden:!visible || obscured)
        }
        .mediaViewportLayer(active:!obscured)
    }

    @ViewBuilder
    private func rail<Items: View>(_ slot:CGRect, _ vertical:Bool,_ rail:MediaDock.PortraitRail?,
                                   @ViewBuilder items:() -> Items) -> some View {
        let endInset:CGFloat=rail == nil ? 2:0
        Group {
            // PortraitRail.fit already sized all three buttons for this
            // orientation. A nested scroll view would only defer their taps.
            if rail != nil {
                if vertical {
                    VStack(spacing:4) { items() }
                } else {
                    HStack(spacing:4) { items() }
                }
            } else if vertical {
                ScrollView(.vertical,showsIndicators:false) {
                    VStack(spacing:4) { items() }
                        .frame(width:max(44,slot.width-4))
                        .frame(minHeight:max(0,slot.height-2*endInset),alignment:.center)
                        .padding(.horizontal,min(2,max(0,(slot.width-44)/2))).padding(.vertical,endInset)
                }
            } else {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:4) { items() }
                        .frame(minWidth:max(0,slot.width-2*endInset),minHeight:max(44,slot.height-4))
                        .padding(.vertical,min(2,max(0,(slot.height-44)/2))).padding(.horizontal,endInset)
                }
            }
        }
        .scrollBounceBehaviorIfAvailable()
        .environment(\.mediaRailSpace,CGSize(width:max(1,slot.width-4),height:max(1,slot.height-4)))
        .buttonStyle(FileButtonStyle(skin:skin,multiline:rail == nil,
                                     portraitPoint:rail?.point,portraitCell:rail?.cell))
        .frame(width:slot.width,height:slot.height)
        .background(StoneBackdrop(skin:skin))
        .clipped().contentShape(Rectangle())
        .position(x:slot.midX,y:slot.midY)
    }
}

private extension View {
    @ViewBuilder func scrollBounceBehaviorIfAvailable() -> some View {
        if #available(iOS 16.4, *) { scrollBounceBehavior(.basedOnSize) }
        else { self }
    }
}

/// A full frame from a save or an insert. Only the frame spec is retained.
/// The PNG is composited from the original sources, never from a thumbnail.
@MainActor
struct FrameViewer:View {
    @EnvironmentObject private var shelf:Shelf
    let skin:ClassicSkin
    let frame:FrameSpec
    let canvas:CanvasSpec
    let title:String
    let identifier:String
    let close:() -> Void
    @State private var chrome=true
    @State private var text=true
    @State private var delivered:GalleryImage.Load?
    @State private var photoSurface=PhotoSurface()

    var body:some View {
        let language=shelf.prefs.subtitles
        let target=GalleryImage.Load(frame,canvas:canvas,shelf:shelf)
        let ready=delivered==target && target.permitsAction(shelf)
        let surface=photoSurface, visit=MenuSheet.Visit(shelf), parent=shelf.panel
        let shown=chrome
        let restore:() -> Void = {
            guard !shown, !chrome, surface === photoSurface, visit.active(shelf,panel:parent) else { return }
            chrome=true
        }
        MediaStage(skin:skin,source:canvas.size,visible:chrome,firstCount:3,secondCount:text ? 2:1,
                   recovery:MediaRecovery { restore() }) {
            GalleryImage(specification:frame,thumbnail:false,sourceCanvas:canvas,delivered:$delivered,
                         inspection:.init(identifier:identifier,label:title,tap:{
                            guard chrome == shown, surface === photoSurface else { return }
                            chrome.toggle()
                         }),
                         revealControls:chrome ? nil : restore)
                .contentShape(Rectangle())
                .accessibilityElement(children:.contain)
                .accessibilityIdentifier(identifier+"-picture")
                .accessibilityAction {
                    guard ready, surface === photoSurface, visit.active(shelf,panel:parent),
                          delivered==target, target.permitsAction(shelf) else { return }
                    chrome.toggle()
                }
        } leading: { _ in
            Button(language.ui("存图","保存")) {
                guard surface === photoSurface, visit.active(shelf,panel:parent) else { return }
                guard chrome, !shelf.exporting else { return }
                guard delivered==target, target.permitsAction(shelf),target==GalleryImage.Load(frame,canvas:canvas,shelf:shelf) else { return }
                shelf.exportOriginal(frame,sourceCanvas:canvas,surface:photoSurface)
            }
            .disabled(shelf.exporting || delivered != target || !target.permitsAction(shelf))
            .readerShortcut(.letter("p"))
            .accessibilityIdentifier(identifier+"-export")
            .onDisappear { photoSurface.retire(); photoSurface=PhotoSurface() }
            Button(text ? language.ui("隐字","文字非表示") : language.ui("显字","文字表示")) { text.toggle() }
                .accessibilityIdentifier(identifier+"-text")
            Button(language.ui("隐藏","全非表示")) { chrome=false }
                .accessibilityHint(Text(language.ui("轻点画面恢复","タップで戻す")))
                .accessibilityIdentifier(identifier+"-hide")
        } trailing: { _ in
            if text {
                Text(title).font(Antique.type(16)).foregroundColor(Antique.ivory)
                    .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.62)
                    .frame(minHeight:44)
                    .accessibilityIdentifier(identifier+"-label")
            }
            Button(language.ui("返回","戻る"),action:close).accessibilityIdentifier(identifier+"-close")
        }
        .onChange(of:target) { _ in photoSurface.retire(); photoSurface=PhotoSurface() }
        .onChange(of:delivered) { image in if image != target { photoSurface.retire(); photoSurface=PhotoSurface() } }
        .onDisappear { photoSurface.retire() }
        .accessibilityElement(children:.contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { if chrome { close() } else { restore() } }
        .modifier(ReaderBackPrompt(enabled:!chrome) { restore() })
    }
}
