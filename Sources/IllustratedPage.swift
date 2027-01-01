import SwiftUI

/// Printing the picture and drawing the interface have separate lifetimes.
/// The export captures the selected key before any automatic page turn.
@MainActor
extension Shelf {
    func savePicture(_ key:String, from skin:ClassicSkin, surface:PhotoSurface?=nil) {
        guard skin.contains(key) else { return }
        savePrintedPage(from:skin,surface:surface) { try skin.pagePNG(key) }
    }

    /// Freeze the native plate and the language at the tap. Only authored
    /// lettering is rasterized, never the window, zoom view, controls or HUD.
    func saveEdition(_ page:PictureText, plate:UIImage, source:UIImage?,
                     language:SubtitleLanguage, from skin:ClassicSkin, surface:PhotoSurface) {
        guard !exporting, classic === skin,let image=plate.cgImage else { return }
        let authored=CanvasSpec(width:page.width,height:page.height)
        var grid=ExportGrid(authored)
        let protectedSource=page.logoHeight != nil || !(page.signatures ?? []).isEmpty
        guard grid.include(CanvasSpec(width:image.width,height:image.height),in:authored.bounds)
        else { showNote("底图尺寸无效"); return }
        if protectedSource {
            guard let original=source?.cgImage,
                  grid.include(CanvasSpec(width:original.width,height:original.height),in:authored.bounds)
            else { showNote("原图尚未加载，请稍后重试"); return }
        }
        guard let pixels=grid.pixels,RenderBudget.Export().permits(pixels,pixel:8)
        else { showNote("当前内存不足以按原尺寸保存，请稍后重试"); return }
        let recipe=ArtworkPrintRecipe(page:page,language:language,base:image,
                                      source:protectedSource ? source?.cgImage : nil,pixels:pixels)
        savePrintedPage(from:skin,surface:surface,frozen:true) { try await recipe.encode() }
    }

    func saveOriginalPicture(_ path:String, from skin:ClassicSkin, surface:PhotoSurface?=nil) {
        savePrintedPage(from:skin,surface:surface) { try skin.originalPNG(path) }
    }

    private func savePrintedPage(from skin:ClassicSkin, surface:PhotoSurface?, frozen:Bool=false,
                                 encode:@escaping @Sendable () async throws -> Data) {
        guard !exporting, classic === skin, foreground, !exitCommitted, !resumePrompt, alert == nil else { return }
        guard artworkSaveReady() else { return }
        guard PhotoAdmission.begin() else { showNote("另一个窗口正在保存图片，请稍后再试。"); return }
        let origin=photoOrigin(surface)
        exporting=true
        Task {
            defer { exporting=false; PhotoAdmission.finish() }
            do {
                let worker=Task.detached(priority:.userInitiated) { try await encode() }
                let bytes=try await withTaskCancellationHandler(operation:{ try await worker.value },
                                                                 onCancel:{ worker.cancel() })
                guard let size=ExportGrid.pngSize(bytes) else { throw ArtworkError.render }
                try Task.checkCancellation()
                guard classic === skin else { return }
                // Printing owns immutable images captured at the tap. Native
                // originals still have to reopen the selected file by name.
                guard frozen || !pendingArtworkRead else { throw ArtworkError.render }
                try await AlbumWriter.add(bytes)
                guard photoOrigin(surface) == origin, classic === skin else { return }
                showPhotoNote("已存入相册 · \(size.width) × \(size.height) PNG",
                              origin:origin,surface:surface,saved:true)
            } catch { if photoOrigin(surface) == origin, classic === skin { showPhotoNote(error.localizedDescription,origin:origin,surface:surface) } }
        }
    }
}

/// Keep the controller route scoped to the displayed picture. Its owner
/// can change on rotation, on presentation, or on a nested return prompt.
@MainActor
struct ArtworkCompareKey: ViewModifier {
    @EnvironmentObject private var pads: ReaderGamepads
    @EnvironmentObject private var shelf: Shelf
    @State private var ticket=UUID()
    let enabled:Bool
    let page:String
    let source:Bool
    var zoomed=false
    let toggle:() -> Void

    private struct Scope:Equatable {
        var page:String
        var enabled:Bool
        var source:Bool
        var zoomed:Bool
    }
    func body(content:Content) -> some View {
        content
            .task(id:Scope(page:page,enabled:enabled,source:source,zoomed:zoomed)) {
                guard !Task.isCancelled else { return }
                pads.unmountComparison(ticket)
                guard enabled else { return }
                // Nested Back handlers register in onAppear / onChange.
                await Task.yield()
                guard !Task.isCancelled else { return }
                pads.mountComparison(ticket,panel:shelf.panel)
            }
            .onReceive(pads.presses) { event in
                if enabled,event.0 == ticket,event.1 == .history,pads.acceptsComparison(shelf) {
                    toggle()
                }
            }
            .onDisappear { pads.unmountComparison(ticket) }
    }
}

/// Text belongs to artwork only when authored explicitly (credits, manuals,
/// titles). UI buttons and navigation always live in the two separate rails.
private struct DesignRegions:Shape {
    let logoHeight:Int?
    let boxes:[[Int]]
    let width:Int
    let height:Int
    func path(in rect:CGRect) -> Path {
        var path=Path()
        let sx=rect.width/CGFloat(max(width,1)),sy=rect.height/CGFloat(max(height,1))
        if let h=logoHeight {
            path.addRect(CGRect(x:rect.minX,y:rect.minY,width:rect.width,
                                height:rect.height*CGFloat(h)/CGFloat(max(height,1))))
        }
        for box in boxes where box.count==4 {
            path.addRect(CGRect(x:rect.minX+CGFloat(box[0])*sx,y:rect.minY+CGFloat(box[1])*sy,
                                width:CGFloat(box[2])*sx,height:CGFloat(box[3])*sy))
        }
        return path
    }
}

/// Only immutable image references cross the isolation boundary. The user
/// can change page or language while ImageIO writes the previous selection.
private struct ArtworkPrintRecipe: Sendable {
    let page:PictureText
    let language:SubtitleLanguage
    let base:CGImage
    let source:CGImage?
    let pixels:CanvasSpec

    @MainActor
    private func lettering() throws -> CGImage {
        try Task.checkCancellation()
        let size=pixels.size
        let layer=PictureMarkup(page:page,language:language,source:source.map { UIImage(cgImage:$0) })
            .frame(width:size.width,height:size.height)
            .environment(\.displayScale,1)
        let renderer=ImageRenderer(content:layer)
        renderer.proposedSize=ProposedViewSize(size)
        renderer.scale=1
        renderer.isOpaque=false
        guard let image=renderer.cgImage,image.width==pixels.width,image.height==pixels.height
        else { throw ArtworkError.render }
        return image
    }

    func encode() async throws -> Data {
        let type=try await lettering()
        try Task.checkCancellation()
        return try Compositor.printedPNG(base,lettering:type,size:pixels)
    }
}

/// Sharing one view for the display and the offscreen pass keeps signature
/// cutouts, line breaks, shadows and bilingual sizing on the same grid.
struct PictureMarkup:View {
    let page:PictureText
    let language:SubtitleLanguage
    let source:UIImage?
    var body:some View {
        ZStack {
            // The title and signature rectangles may overlap. Composite
            // their source once so translucent artwork keeps its opacity.
            if let source,page.logoHeight != nil || !(page.signatures ?? []).isEmpty {
                Image(uiImage:source).resizable()
                    .mask(DesignRegions(logoHeight:page.logoHeight,boxes:page.signatures ?? [],
                                        width:page.width,height:page.height)
                        .fill(Color.white,style:FillStyle(eoFill:false)))
                    .accessibilityHidden(true)
            }
            PictureLettering(print:page,language:language)
        }.allowsHitTesting(false)
    }
}

/// Store two measurements at plate load, not one scan per view refresh.
/// Both are in the displayed image's coordinates, even for a higher-DPI plate.
private struct PlateType {
    let single:CGFloat
    let dual:CGFloat
    let ceiling:CGFloat
    private(set) var staffBoxes:[CGRect]=[]

    init?(_ page:PictureText?,image:CGSize) {
        guard let page,!page.lines.isEmpty,page.width>0,page.height>0,
              image.width>0,image.height>0,image.width.isFinite,image.height.isFinite else { return nil }
        let sx=image.width/CGFloat(page.width),sy=image.height/CGFloat(page.height)
        let scale=min(sx,sy)
        // In numbered staff plates, a single centred title can need horizontal
        // fitting even though its authored point size fits the row height.
        let prefix="plate_staff"
        let number=page.background.dropFirst(prefix.count)
        let staff=page.originalJapanese == true && page.background.hasPrefix(prefix) &&
            !number.isEmpty && number.allSatisfy(\.isNumber)
        var one=CGFloat.infinity,both=CGFloat.infinity
        for line in page.lines {
            guard line.box.count==4,line.box[3]>0,line.size>0 else { return nil }
            if staff {
                let w=CGFloat(page.width),h=CGFloat(page.height)
                staffBoxes.append(CGRect(x:CGFloat(line.box[0])/w,y:CGFloat(line.box[1])/h,
                                         width:CGFloat(line.box[2])/w,height:CGFloat(line.box[3])/h))
            }
            let size=CGFloat(line.size)*scale
            let height=CGFloat(line.box[3])*sy
            func fitted(_ text:String,_ point:CGFloat) -> CGFloat {
                guard staff, line.ink == .gold, line.centered == true, line.slanted == true else { return point }
                let cells=text.unicodeScalars
                // Budget a full em per ideograph or full-width punctuation.
                // Leave proportional, mixed and multiline text unchanged.
                guard !cells.isEmpty, cells.allSatisfy({
                    (0x4e00...0x9fff).contains($0.value) || (0xff01...0xff60).contains($0.value) ||
                    (0x3000...0x303f).contains($0.value)
                }) else { return point }
                let width=CGFloat(line.box[2])*sx
                return min(point,max(point*0.2,width/CGFloat(cells.count)))
            }
            let primary=fitted(line.zh,size)
            let pair=min(size,height*0.405)
            one=min(one,primary)
            both=min(both,line.zh == line.ja ? primary:min(fitted(line.zh,pair),fitted(line.ja,pair)))
        }
        guard one>0,both>0 else { return nil }
        single=one
        dual=both
        // Bound only the extra reading range. Never reduce the regular pinch range.
        ceiling=min(6/scale,24_576/max(image.width,image.height))
    }

    func zoom(_ language:SubtitleLanguage,points:Double) -> (tap:CGFloat,limit:CGFloat) {
        let height=language == .both ? dual : single
        let requested=CGFloat(min(32,max(16,points)))/height
        return (min(ceiling,requested),min(ceiling,2*requested))
    }
}

private struct PictureLettering:View {
    let print:PictureText
    let language:SubtitleLanguage

    var body:some View {
        GeometryReader { box in
            let x=box.size.width/CGFloat(print.width)
            let y=box.size.height/CGFloat(print.height)
            ForEach(print.lines.indices,id:\.self) { i in
                let line=print.lines[i]
                let width=CGFloat(line.box[2])*x
                let height=CGFloat(line.box[3])*y
                let centered=line.centered == true
                let size=CGFloat(line.size)*min(x,y)
                let dual=language == .both && line.zh != line.ja
                let lettering=VStack(alignment:centered ? .center:.leading,spacing:0) {
                    if dual {
                        row(line,line.zh,min(size,height*0.405),width,height/2)
                        row(line,line.ja,min(size,height*0.405),width,height/2)
                    } else {
                        row(line,language.ui(line.zh,line.ja),size,width,height)
                    }
                }
                .position(x:CGFloat(line.box[0])*x + width/2,
                          y:CGFloat(line.box[1])*y + height/2)
                if print.background=="plate_aboutSheet" && (i==1 || i==2) {
                    lettering.accessibilityElement(children:.combine)
                        .accessibilityIdentifier(i==1 ? "about-name":"about-rights")
                } else { lettering }
            }
        }.allowsHitTesting(false)
    }

    private func row(_ line:PictureText.Line, _ text:String, _ size:CGFloat,
                     _ width:CGFloat, _ height:CGFloat) -> some View {
        let centered=line.centered == true
        let shadow:Color=line.ink == .glow ? .red : (line.ink == .lime ? .purple : .black)
        let halo:Color
        switch line.ink {
        case .glow: halo = .red
        case .magenta: halo=Color(red:0.99,green:0.47,blue:0.53)
        case .rose: halo=Color(red:1,green:0.52,blue:0.83)
        default: halo = .clear
        }
        let isDark=line.ink == .black || line.ink == .navy
        return Text(verbatim:text)
            .font(font(line,size))
            .foregroundStyle(ink(line.ink))
            .shadow(color:halo,radius:size*0.095)
            .shadow(color:isDark ? .clear : shadow,radius:max(0.4,size*0.043),
                    x:size*0.038,y:size*0.05)
            .multilineTextAlignment(centered ? .center:.leading)
            .lineLimit(max(1,text.lazy.filter { $0 == "\n" }.count+1))
            .minimumScaleFactor(0.2)
            .allowsTightening(true)
            .frame(width:width,height:height,alignment:centered ? .center : .leading)
            .clipped()
    }

    private func font(_ run:PictureText.Line,_ size:CGFloat) -> Font {
        let face=run.ink == .gold ? Antique.type(size) : Font.system(size:size,weight:.semibold)
        return run.slanted == true ? face.italic() : face
    }

    private func ink(_ style:PictureText.Ink) -> LinearGradient {
        let colors:[Color]
        switch style {
        case .gold: colors=[Antique.ivory,Color(red:1,green:0.78,blue:0.22),Antique.ivory]
        case .ivory: colors=[Color(red:1,green:0.97,blue:0.68)]
        case .pink: colors=[Color(red:0.99,green:0.73,blue:0.90)]
        case .lime: colors=[Color(red:0.18,green:1,blue:0.18)]
        case .navy: colors=[Antique.night]
        case .black: colors=[.black]
        case .white, .glow: colors=[.white]
        case .magenta: colors=[.white,Color(red:1,green:0.05,blue:0.68),Color(red:0.71,green:0.03,blue:0.39),Antique.ivory]
        case .chartreuse: colors=[.yellow,Color(red:0.73,green:1,blue:0.03),.yellow]
        case .rose: colors=[.white,Color(red:1,green:0.83,blue:0.88),Color(red:1,green:0.33,blue:0.75)]
        }
        return LinearGradient(colors:colors,startPoint:.top,endPoint:.bottom)
    }
}

enum PictureReadiness:Equatable { case loading, displayed, inspecting, failed }

/// Plates and their lettering may use different resolutions. A rasterized
/// thumbnail can be rounded by half a pixel on each axis (356×200 vs 1280×720).
enum PlateAlignment {
    static func matches(_ a:CGSize,_ b:CGSize) -> Bool {
        guard a.width>0,a.height>0,b.width>0,b.height>0 else { return false }
        let first=a.width*b.height,second=a.height*b.width
        guard first.isFinite,second.isFinite else { return false }
        let rounding=0.5*max(a.width+a.height,b.width+b.height)
        return abs(first-second) <= min(rounding,0.01*max(first,second))
    }
}

private struct RailNote:View {
    @Environment(\.mediaRailSpace) private var space
    let vertical:Bool
    let text:String
    let identifier:String

    static func textWidth(in space:CGSize,vertical:Bool) -> CGFloat {
        max(1,min(vertical ? 96:230,space.width)-4)
    }
    var body:some View {
        let width=Self.textWidth(in:space,vertical:vertical)
        let paragraph=Text(verbatim:text)
            .font(Antique.type(width<60 ? 14:16))
            .foregroundColor(Antique.gilt)
            .multilineTextAlignment(.leading)
            .lineLimit(nil)
            .fixedSize(horizontal:false,vertical:true)
            .frame(width:width,alignment:.leading)
            .accessibilityIdentifier(identifier+"-note")
        if vertical {
            // The enclosing vertical rail scrolls the complete paragraph.
            paragraph.padding(.horizontal,2)
        } else {
            // Horizontal rails own horizontal movement. Give long notes their
            // own vertical extent so no line is cut off by the toolbar.
            ScrollView(.vertical,showsIndicators:true) { paragraph }
                .frame(width:width,height:space.height)
                .padding(.horizontal,2)
        }
    }
}

@MainActor
struct IllustratedPage<Overlay: View, Controls: View>: View {
    @EnvironmentObject private var shelf:Shelf
    let skin:ClassicSkin
    let key:String
    let identifier:String
    var label:String = ""
    var opacity:Double = 1
    var manual=false
    var retainEdition=false
    var viewerIdentifier:String?
    var advance:(() -> Void)?
    var swipe:((Int) -> Void)?
    var readiness:(String,PictureReadiness) -> Void = { _,_ in }
    let controlCount:Int
    @ViewBuilder let overlay:() -> Overlay
    @ViewBuilder let controls:(_ vertical:Bool, _ showingText:Bool) -> Controls

    @State private var readingPosition=ManualViewer.Canvas.Bookmark()
    @State private var photoSurface=PhotoSurface()
    @State private var enlarged=false
    @State private var noText=false
    @State private var chrome=true
    private struct Request:Equatable {
        let owner:ObjectIdentifier
        let key:String
        let retry:Int
        let artworkVisit:UInt64
    }

    private struct Sheet {
        let request:Request
        let plate:UIImage
        let original:UIImage?
        var originalOnly=false
        var plain:UIImage?=nil
        var plainKey:String?=nil
        var type:PlateType?=nil
    }

    /// Comparing with a printed page is a transient view of this one sheet.
    /// It never changes the reader's language, hidden-text bit or page index.
    /// For plates without a Japanese overlay or logo the source is decoded
    /// only on demand and released as soon as the comparison is closed.
    private struct Comparison {
        let id=UUID()
        let request:Request
        var image:UIImage?
        var failed=false
    }
    @State private var comparison:Comparison?
    @State private var prefersSource=false
    @State private var sheet:Sheet?
    @State private var failure:Request?
    @State private var retry=0
    @State private var lastRead:Request?
    @State private var readGeneration:UInt64=0
    // A comparison, zoom or hide round-trip can leave every visible value
    // unchanged. Keep action identity independent of the in-flight image task.
    @State private var controlRevision:UInt64=0
    private var request:Request { Request(owner:ObjectIdentifier(skin),key:key,retry:retry,artworkVisit:shelf.artworkVisit) }
    private var failed:Bool { failure == request }
    private var language:SubtitleLanguage { shelf.prefs.subtitles }
    private var print:PictureText? { skin.displayPage(key) }
    private var source:Comparison? { comparison?.request == request ? comparison:nil }
    private var comparing:Bool { source?.failed == false }
    private var sourcePending:Bool { comparing && source?.image == nil }
    private var canCompare:Bool { !flatSheet && (print != nil || key=="aboutSheet") }
    private var exposed:Bool { chrome && !noText && source?.image == nil }
    private var original:Bool {
        exposed && print?.isNativeCover != true && (print?.originalLogo == true ||
            (print?.lines.isEmpty == true && manual) || (language == .ja && print?.originalJapanese == true))
    }
    private var canInspect:Bool {
        !manual && (!flatSheet || (missingPlate && enlarged)) &&
            (print?.lines.isEmpty == false || print?.isNativeCover == true)
    }
    private var missingPlate:Bool { current?.originalOnly == true }
    private var flatSheet:Bool {
        missingPlate || (print == nil && (manual || skin.creditPages.contains(key) || note != nil))
    }
    private var note:PictureNote? { skin.pictureNotes[key] }
    private var originalStaffSheet:Bool {
        manual && key.hasPrefix("staffMenuPage_") && print?.originalJapanese == true && print?.lines.isEmpty == true
    }
    private var plateNotice:String {
        if missingPlate {
            return language.ui("无字底图未就绪，当前显示并保存含原文的原页。可重试底图。",
                               "文字なし画像を読み込めません。原文付きの原図を表示・保存します。再試行できます。")
        }
        if flatSheet {
            return language.ui("此页没有独立无字底图。保存的原页含原文。",
                               "文字なし画像はありません。保存する原図には原文が含まれます。")
        }
        if originalStaffSheet && !comparing {
            return noText ? language.ui("只保存底图。显字可恢复原稿。","背景のみ保存します。文字表示で原稿に戻ります。") :
                language.ui("本页保留手写原稿。隐字后可单独保存底图。","このページは手書きの原稿です。文字を隠すと背景のみ保存できます。")
        }
        if print != nil {
            return comparing ? language.ui("保存原图，保留原有文字。","文字付きの原図を保存します。") :
                language.ui("按当前文字保存，隐字后可单独保存底图。","表示中の文字で保存します。文字を隠すと背景だけを保存できます。")
        }
        return ""
    }
    private var showsToggle:Bool { !flatSheet || note != nil }
    private var exportLabel:String {
        if comparing { return language.ui("存原图","原図保存") }
        if originalStaffSheet && original && !flatSheet { return language.ui("存原页","原図保存") }
        if !flatSheet,print != nil { return noText ? language.ui("存底图","背景保存") : language.ui("存图","画像保存") }
        return flatSheet ? language.ui("存原页","原図保存") : language.ui("存图","保存")
    }
    private var comparisonLabel:String {
        if sourcePending { return language.ui("取消读取","読込中止") }
        if source?.failed == true { return language.ui("重试原图","原図再試行") }
        return comparing ? language.ui("返回适配","戻す") : language.ui("原图","原図")
    }
    private var toggleLabel:String {
        if flatSheet {
            return noText ? language.ui("显示说明","解説表示") : language.ui("隐藏说明","解説非表示")
        }
        return noText ? language.ui("显字","文字表示") : language.ui("隐字","文字非表示")
    }
    private var background:String { print?.background ?? key }
    private var exportKey:String {
        if missingPlate || comparing { return key }
        if !exposed,let plain=current?.plainKey { return plain }
        return background
    }
    private var current:Sheet? { sheet?.request == request ? sheet : nil }
    private var presentation:PictureReadiness { enlarged || comparing ? .inspecting : .displayed }
    private var visibleImage:UIImage? {
        guard let current else { return nil }
        if let image=source?.image { return image }
        if !exposed,let plain=current.plain { return plain }
        return (original ? current.original : nil) ?? current.plate
    }

    /// The same key may have been shown twice, or returned to the same
    /// visible state after opening and dismissing a comparison. Every old
    /// gesture, including the toolbar's non-export actions, belongs to one
    /// displayed sheet and the controls that were actually on screen.
    private struct PageControls:Equatable {
        let page:Request
        let language:SubtitleLanguage
        let origin:Shelf.PhotoOrigin
        let inputGeneration:UInt64
        let alertVisit:UInt64
        let generation:UInt64
        let revision:UInt64
        let source:UUID?
        let ready:Bool
        let pending:Bool
        let chrome:Bool
        let comparing:Bool
        let enlarged:Bool
        let noText:Bool
    }
    private var controlTicket:PageControls {
        PageControls(page:request,language:language,origin:shelf.photoOrigin(nil),
                     inputGeneration:shelf.choicePresentation.generation,alertVisit:shelf.alertVisit,
                     generation:readGeneration,revision:controlRevision,source:source?.id,
                     ready:current != nil,pending:sourcePending,chrome:chrome,
                     comparing:comparing,enlarged:enlarged,noText:noText)
    }
    private func toggleLettering(_ ticket:PageControls) {
        guard ticket==controlTicket,chrome,current != nil,!comparing,showsToggle else { return }
        controlRevision &+= 1
        noText.toggle()
    }
    private func toggleMagnification(_ ticket:PageControls) {
        guard ticket==controlTicket,chrome,current != nil,canInspect else { return }
        controlRevision &+= 1
        enlarged.toggle()
        readiness(key,presentation)
    }
    private func hideControls(_ ticket:PageControls) {
        guard ticket==controlTicket,chrome,current != nil else { return }
        controlRevision &+= 1
        chrome=false
    }
    private func restoreControls(_ ticket:PageControls) {
        guard ticket==controlTicket,!chrome else { return }
        controlRevision &+= 1
        chrome=true
    }
    private func selectedExport(_ ticket:PageControls) -> String? {
        guard ticket==controlTicket,chrome,current != nil,!sourcePending,
              shelf.foreground,!shelf.exitCommitted,!shelf.resumePrompt,shelf.alert == nil else { return nil }
        return exportKey
    }
    private func compare(_ ticket:PageControls) {
        guard ticket==controlTicket,chrome,canCompare,let current else { return }
        controlRevision &+= 1
        if comparing {
            prefersSource=false
            comparison=nil
        } else {
            prefersSource=true
            comparison=Comparison(request:ticket.page,image:current.original ?? (print == nil ? current.plate:nil))
        }
        readiness(key,presentation)
    }

    private func fetchSource(_ id:UUID?) async {
        guard let id,source?.id==id,sourcePending,!Task.isCancelled else { return }
        let generation=readGeneration
        let image=await skin.instructionImage(key)
        guard !Task.isCancelled,generation==readGeneration,source?.id==id,sourcePending else { return }
        // This view intentionally has no lettering. Show the original at its
        // own aspect ratio even when it differs from the localized design.
        if let image { comparison?.image=image }
        else { comparison?.failed=true; readiness(key,presentation) }
    }

    private func read(_ ticket:Request) async {
        guard ticket==request, !Task.isCancelled else { return }
        // A reappearing viewer can resume its comparison before the plate's
        // task runs. Reusing that plate must not invalidate the new fetch.
        if current != nil { readiness(key,presentation); return }
        // SwiftUI keeps state when the view value changes. An old task
        // still sees its own key, even after A → B → A navigation.
        readGeneration &+= 1
        let generation=readGeneration
        // A cancelled task can restart with the same request ID. Keep the
        // viewing mode for any reload of this page, including that restart.
        let rescan=lastRead?.owner==ticket.owner && lastRead?.key==ticket.key
        lastRead=ticket
        comparison=nil
        if !rescan {
            enlarged=false
            if !retainEdition { prefersSource=false }
        }
        readiness(key,.loading)
        failure=nil
        sheet=nil
        let art=print
        let needOriginal=art?.isNativeCover != true && (art?.originalJapanese == true ||
            art?.originalLogo == true || art?.logoHeight != nil || art?.needsMarkupOriginal == true ||
            (manual && art?.lines.isEmpty == true))
        let distinct=art == nil || skin.distinctPlate(background,for:key)
        let clean=distinct ? await skin.instructionImage(background) : nil
        guard !Task.isCancelled, generation==readGeneration, ticket==request else { return }
        let validPlate:Bool
        if let art,let clean {
            let design=CGSize(width:CGFloat(art.width),height:CGFloat(art.height))
            validPlate=PlateAlignment.matches(clean.size,design)
        } else { validPlate=art == nil && clean != nil }
        let plainKey=art == nil ? nil:skin.plainVariant(background)
        let plain:UIImage?
        if validPlate,let clean,let plainKey {
            plain=await skin.plainImage(plainKey,plate:background,source:key,design:clean.size)
            guard !Task.isCancelled,generation==readGeneration,ticket==request else { return }
        } else { plain=nil }
        let ready=validPlate && (plainKey == nil || plain != nil)
        let source:UIImage?
        if art != nil && (needOriginal || !ready) {
            source=await skin.instructionImage(key)
        } else { source=nil }
        guard !Task.isCancelled, generation==readGeneration, ticket==request else { return }
        let aligned=clean.map { page in source.map { PlateAlignment.matches(page.size,$0.size) } ?? !needOriginal } ?? false
        if let clean, ready && aligned {
            sheet=Sheet(request:ticket,plate:clean,original:source,plain:plain,plainKey:plainKey,
                        type:PlateType(art,image:clean.size))
        } else if let source {
            // A missing or mismatched clean sheet must not be exported under
            // the clean label or receive a misplaced translation overlay.
            sheet=Sheet(request:ticket,plate:source,original:source,originalOnly:true)
        } else {
            failure=ticket
            chrome=true
            readiness(key,.failed)
            return
        }
        if (retainEdition || rescan),prefersSource,canCompare,let current {
            comparison=Comparison(request:ticket,image:current.original ?? (print == nil ? current.plate:nil))
        }
        readiness(key,presentation)
    }

    var body:some View {
        let active=readGeneration
        let wanted=request
        let choice=source?.id
        let ticket=controlTicket
        let ownsPage={
            ticket==controlTicket && shelf.foreground && !shelf.exitCommitted &&
            !shelf.resumePrompt && shelf.alert==nil
        }
        let retryPage: () -> Void = {
            guard ownsPage(), failed, active==readGeneration, wanted==request else { return }
            if !chrome { restoreControls(ticket); return }
            retry &+= 1
        }
        let first=2 + (showsToggle ? 1:0) + (canInspect ? 1:0) + (missingPlate ? 1:0) + (canCompare ? 1:0)
        // A standalone return action belongs at the top of the tools. A
        // second rail is still needed for page navigation and side notes.
        let singleRail=controlCount == 1 && note == nil
        MediaStage(skin:skin,source:visibleImage?.size ?? CanvasSpec.standard.size,
                   visible:chrome,firstCount:first + (singleRail ? 1:0),
                   secondCount:singleRail ? 0 : controlCount + (note == nil ? 0:1),
                   recovery:MediaRecovery { restoreControls(ticket) }) {
            if failed {
                // A failed load has no picture. Its full empty viewport is one
                // accessible retry action, distinct from the retry on the rail.
                Button(action:retryPage) {
                    Text(language.ui("页面读取失败，请点重试","読み込みに失敗しました。再試行してください"))
                        .multilineTextAlignment(.center)
                        .foregroundColor(Antique.ivory)
                        .padding(.horizontal,8)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .contentShape(Rectangle())
                }
                .readerInteractiveStyle(.plain)
                .accessibilityIdentifier(identifier+"-picture")
            } else {
                let activate: () -> Void = {
                    guard ticket == controlTicket else { return }
                    if !chrome { restoreControls(ticket); return }
                    guard current != nil else { return }
                    if manual || enlarged || comparing { hideControls(ticket) }
                    else if let advance { advance() }
                    else { hideControls(ticket) }
                }
                picture(ticket)
                    .opacity(enlarged || comparing ? 1 : opacity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if current != nil && (manual || enlarged) { return }
                        activate()
                    }
                    .readerFocusSurface(activate)
                    .accessibilityElement(children:.contain)
                    .accessibilityIdentifier(identifier+"-picture")
            }
        } leading: { vertical in
            if singleRail { controls(vertical,exposed) }
            if failed {
                Button(language.ui("重试","再試行"),action:retryPage)
                    .accessibilityIdentifier(identifier+"-retry")
            } else {
                Button(exportLabel) {
                    guard !shelf.exporting,let exportKey=selectedExport(ticket),skin.contains(exportKey) else { return }
                    if exposed,!missingPlate,let print,let current {
                        if original {
                            shelf.savePicture(key,from:skin,surface:photoSurface)
                        } else if print.isNativeCover {
                            shelf.savePicture(print.background,from:skin,surface:photoSurface)
                        } else {
                            shelf.saveEdition(print,plate:current.plate,
                                              source:print.markupSource(current.original,plain:current.plain),
                                              language:ticket.language,from:skin,surface:photoSurface)
                        }
                    } else {
                        shelf.savePicture(exportKey,from:skin,surface:photoSurface)
                    }
                }
                .disabled(shelf.exporting || current == nil || sourcePending || !skin.contains(exportKey))
                .readerShortcut(.letter("p"))
                .accessibilityHint(Text(plateNotice))
                .accessibilityIdentifier(identifier + (comparing || flatSheet ? "-original-export" : "-export"))
                if canCompare {
                    Button(comparisonLabel) { compare(ticket) }
                        .disabled(current == nil)
                        .readerShortcut(.letter("o"))
                        .accessibilityValue(Text(sourcePending ? language.ui("读取中","読込中") :
                            (comparing ? language.ui("原图","原図"):language.ui("适配","翻訳"))))
                        .accessibilityIdentifier(identifier+"-source")
                }
                if missingPlate {
                    Button(language.ui("重试底图","背景再試行")) {
                        if ticket==controlTicket && missingPlate && active==readGeneration && wanted==request { retry &+= 1 }
                    }
                        .accessibilityHint(Text(plateNotice))
                        .accessibilityIdentifier(identifier+"-retry")
                }
            }
            if showsToggle {
                Button(toggleLabel) { toggleLettering(ticket) }
                .disabled(current == nil || comparing)
                .accessibilityIdentifier(identifier+"-text")
            }
            if canInspect {
                Button(enlarged ? language.ui("原比例","全体へ") : language.ui("放大","拡大")) {
                    toggleMagnification(ticket)
                }
                .disabled(current == nil)
                .accessibilityHint(Text(language.ui("双击或双指缩放，拖动画面查看","ダブルタップ、ピンチ、ドラッグで確認")))
                .accessibilityIdentifier(identifier+"-inspect")
            }
            Button(flatSheet ? language.ui("隐藏操作","操作非表示") : language.ui("隐藏","全非表示")) {
                hideControls(ticket)
            }
                .disabled(current == nil)
                .accessibilityHint(Text(language.ui("轻点画面恢复","タップで戻す")))
                .accessibilityIdentifier(identifier+"-hide")
        } trailing: { vertical in
            if !singleRail { controls(vertical,exposed) }
            if let note, exposed, current != nil {
                RailNote(vertical:vertical,text:note.value(language),identifier:identifier)
            }
        }
        .modifier(ReaderBackPrompt(enabled:enlarged && chrome && !comparing,modalReturn:true,allowsBack:ownsPage) {
            guard ticket==controlTicket,enlarged,chrome,!comparing,wanted==request else { return }
            controlRevision &+= 1
            enlarged=false
            if current != nil { readiness(key,.displayed) }
        })
        .modifier(ReaderBackPrompt(enabled:comparing && chrome,modalReturn:true,allowsBack:ownsPage) {
            guard comparing else { return }
            compare(ticket)
        })
        .modifier(ReaderBackPrompt(enabled:!chrome,modalReturn:true,allowsBack:ownsPage) { restoreControls(ticket) })
        .modifier(ArtworkCompareKey(enabled:chrome && canCompare && current != nil,
                                    page:key,source:comparing,zoomed:enlarged) {
            compare(ticket)
        })
        .task(id:request) { await read(request) }
        .task(id:choice) { await fetchSource(choice) }
        .onChange(of:choice) { _ in photoSurface.retire() }
        .onChange(of:exportKey) { _ in photoSurface.retire() }
        .onChange(of:noText) { _ in photoSurface.retire() }
        .onChange(of:language) { _ in controlRevision &+= 1; photoSurface.retire() }
        .onChange(of:key) { _ in readingPosition=ManualViewer.Canvas.Bookmark() }
        .onChange(of:ObjectIdentifier(skin)) { _ in readingPosition=ManualViewer.Canvas.Bookmark() }
        .onChange(of:enlarged) { enabled in
            if !enabled { readingPosition=ManualViewer.Canvas.Bookmark() }
        }
        .onDisappear { readGeneration &+= 1; photoSurface.retire() }
    }

    @ViewBuilder private func picture(_ ticket:PageControls) -> some View {
        if let current,let image=visibleImage {
            if manual || enlarged {
                ManualViewer(image:image,identifier:viewerIdentifier ?? identifier,
                             caption:flatSheet ? [label,plateNotice].filter { !$0.isEmpty }.joined(separator:" ") : label,
                             initialMagnification:enlarged ? 2.4 : 1,
                             openingText:identifier=="credit" && enlarged && exposed && !original &&
                                !current.originalOnly && language == .both ? (current.type?.staffBoxes ?? []) : [],
                             readingZoom:exposed && !original && !current.originalOnly
                                ? current.type?.zoom(language,points:shelf.prefs.textSize) : nil,
                             lettering:exposed && !current.originalOnly ? AnyView(lettering(current)) : nil,
                              singleTap:{
                                  if ticket.chrome { hideControls(ticket) }
                                  else { restoreControls(ticket) }
                              },bookmark:readingPosition,
                              restoreControls:chrome ? nil : { restoreControls(ticket) })
                    .id(key)
            } else if !chrome {
                imageLayer(image,current)
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel(Text(language.ui("显示操作栏","操作を表示")))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { restoreControls(ticket) }
                    .accessibilityAction(.escape) { restoreControls(ticket) }
            } else {
                imageLayer(image,current)
            }
        } else if !chrome {
            // A full-width page may leave no exposed margin behind the
            // loading indicator. Keep touch and VoiceOver recovery available.
            Button { restoreControls(ticket) } label: {
                ProgressView().tint(Antique.gilt)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                    .contentShape(Rectangle())
            }
            .readerInteractiveStyle(.plain)
            .accessibilityIdentifier("picture-pending-restore")
            .accessibilityLabel(Text(language.ui("显示操作栏","操作を表示")))
        } else {
            ProgressView().tint(Antique.gilt)
        }
    }

    @ViewBuilder private func lettering(_ page:Sheet) -> some View {
        ZStack {
            if let print,!original,!page.originalOnly {
                PictureMarkup(page:print,language:language,source:print.markupSource(page.original,plain:page.plain))
            }
            overlay()
        }.allowsHitTesting(false)
    }

    @ViewBuilder private func imageLayer(_ image:UIImage,_ page:Sheet) -> some View {
        let surface=ZStack {
            Image(uiImage:image).resizable().scaledToFit()
                .accessibilityHidden(!comparing && (label.isEmpty || !exposed))
                .accessibilityLabel(Text(comparing ? language.ui("原图","原図") : label))
            if exposed && !page.originalOnly { lettering(page) }
        }
        if let swipe {
            surface.gesture(DragGesture(minimumDistance:28).onEnded { event in
                let distance=event.translation
                if abs(distance.width)>32 && abs(distance.width)>abs(distance.height) {
                    swipe(distance.width<0 ? 1 : -1)
                }
            })
        } else { surface }
    }
}
