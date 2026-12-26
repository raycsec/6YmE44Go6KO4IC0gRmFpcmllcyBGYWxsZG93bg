import SwiftUI

/// Printing the picture and drawing the interface have separate lifetimes.
/// The export captures the selected key before any automatic page turn.
@MainActor
extension Shelf {
    func savePicture(_ key:String, from skin:ClassicSkin, surface:PhotoSurface?=nil) {
        guard !exporting, classic === skin, skin.contains(key) else { return }
        guard PhotoAdmission.begin() else { showNote("另一个窗口正在保存图片，请稍后再试。"); return }
        let origin=photoOrigin(surface)
        exporting=true
        Task {
            defer { exporting=false; PhotoAdmission.finish() }
            do {
                let worker=Task.detached(priority:.userInitiated) { try skin.pagePNG(key) }
                let bytes=try await withTaskCancellationHandler(operation:{ try await worker.value },
                                                                 onCancel:{ worker.cancel() })
                guard let size=ExportGrid.pngSize(bytes) else { throw ArtworkError.render }
                try Task.checkCancellation()
                guard classic === skin else { return }
                try await AlbumWriter.add(bytes)
                guard photoOrigin(surface) == origin, classic === skin else { return }
                haptic()
                showNote("已存入相册 · \(size.width) × \(size.height) PNG")
            } catch { if photoOrigin(surface) == origin, classic === skin { showNote(error.localizedDescription) } }
        }
    }
}

/// Text belongs to artwork only when authored explicitly (credits, manuals,
/// titles). UI buttons and navigation always live in the two separate rails.
private struct DesignRegions:Shape {
    let boxes:[[Int]]
    let width:Int
    let height:Int
    func path(in rect:CGRect) -> Path {
        var path=Path()
        let sx=rect.width/CGFloat(max(width,1)),sy=rect.height/CGFloat(max(height,1))
        for box in boxes where box.count==4 {
            path.addRect(CGRect(x:rect.minX+CGFloat(box[0])*sx,y:rect.minY+CGFloat(box[1])*sy,
                                width:CGFloat(box[2])*sx,height:CGFloat(box[3])*sy))
        }
        return path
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
                VStack(alignment:centered ? .center:.leading,spacing:0) {
                    if dual {
                        row(line,line.zh,min(size,height*0.405),width,height/2)
                        row(line,line.ja,min(size,height*0.405),width,height/2)
                    } else {
                        row(line,language.ui(line.zh,line.ja),size,width,height)
                    }
                }
                .position(x:CGFloat(line.box[0])*x + width/2,
                          y:CGFloat(line.box[1])*y + height/2)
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
    var viewerIdentifier:String?
    var advance:(() -> Void)?
    var swipe:((Int) -> Void)?
    var readiness:(String,PictureReadiness) -> Void = { _,_ in }
    let controlCount:Int
    @ViewBuilder let overlay:() -> Overlay
    @ViewBuilder let controls:(_ vertical:Bool, _ showingText:Bool) -> Controls

    @State private var photoSurface=PhotoSurface()
    @State private var enlarged=false
    @State private var noText=false
    @State private var chrome=true
    private struct Request:Equatable {
        let owner:ObjectIdentifier
        let key:String
        let retry:Int
    }

    private struct Sheet {
        let request:Request
        let plate:UIImage
        let original:UIImage?
        var originalOnly=false
    }

    @State private var sheet:Sheet?
    @State private var failure:Request?
    @State private var retry=0
    @State private var readGeneration:UInt64=0
    private var request:Request { Request(owner:ObjectIdentifier(skin),key:key,retry:retry) }
    private var failed:Bool { failure == request }
    private var language:SubtitleLanguage { shelf.prefs.subtitles }
    private var print:PictureText? { skin.pictureText[key] }
    private var exposed:Bool { chrome && !noText }
    private var original:Bool {
        exposed && (print?.originalLogo == true ||
            (print?.lines.isEmpty == true && manual) || (language == .ja && print?.originalJapanese == true))
    }
    private var canInspect:Bool { !manual && !flatSheet && print?.lines.isEmpty == false }
    private var missingPlate:Bool { current?.originalOnly == true }
    private var flatSheet:Bool {
        missingPlate || (print == nil && (manual || skin.creditPages.contains(key) || note != nil))
    }
    private var note:PictureNote? { skin.pictureNotes[key] }
    private var plateNotice:String {
        if missingPlate {
            return language.ui("无字底图未就绪，当前显示并保存含原文的原页。可重试底图。",
                               "文字なし画像を読み込めません。原文付きの原図を表示・保存します。再試行できます。")
        }
        if flatSheet {
            return language.ui("此页没有独立无字底图。保存的原页含原文。",
                               "文字なし画像はありません。保存する原図には原文が含まれます。")
        }
        return ""
    }
    private var showsToggle:Bool { !flatSheet || note != nil }
    private var exportLabel:String {
        flatSheet ? language.ui("存原页","原図保存") : language.ui("存图","保存")
    }
    private var toggleLabel:String {
        if flatSheet {
            return noText ? language.ui("显示说明","解説表示") : language.ui("隐藏说明","解説非表示")
        }
        return noText ? language.ui("显字","文字表示") : language.ui("隐字","文字非表示")
    }
    private var background:String { print?.background ?? key }
    private var exportKey:String { missingPlate ? key : background }
    private var current:Sheet? { sheet?.request == request ? sheet : nil }

    private func read(_ ticket:Request) async {
        guard ticket==request, !Task.isCancelled else { return }
        // SwiftUI keeps state when the view value changes. An old task
        // still sees its own key, even after A → B → A navigation.
        readGeneration &+= 1
        let generation=readGeneration
        if current != nil { readiness(key,enlarged ? .inspecting : .displayed); return }
        enlarged=false
        readiness(key,.loading)
        failure=nil
        sheet=nil
        let art=print
        let needOriginal=art?.originalJapanese == true || art?.originalLogo == true || art?.logoHeight != nil || art?.signatures != nil || (manual && art?.lines.isEmpty == true)
        let distinct=art == nil || skin.distinctPlate(background,for:key)
        let clean=distinct ? await skin.instructionImage(background) : nil
        guard !Task.isCancelled, generation==readGeneration, ticket==request else { return }
        let validPlate:Bool
        if let art,let clean {
            let design=CGSize(width:CGFloat(art.width),height:CGFloat(art.height))
            validPlate=PlateAlignment.matches(clean.size,design)
        } else { validPlate=art == nil && clean != nil }
        let source:UIImage?
        if art != nil && (needOriginal || !validPlate) {
            source=await skin.instructionImage(key)
        } else { source=nil }
        guard !Task.isCancelled, generation==readGeneration, ticket==request else { return }
        let aligned=clean.map { page in source.map { PlateAlignment.matches(page.size,$0.size) } ?? !needOriginal } ?? false
        if let clean, validPlate && aligned {
            sheet=Sheet(request:ticket,plate:clean,original:source)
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
        readiness(key,.displayed)
    }

    var body:some View {
        let active=readGeneration
        let wanted=request
        MediaStage(skin:skin,source:current?.plate.size ?? CanvasSpec.standard.size,
                   visible:chrome,firstCount:2 + (showsToggle ? 1:0) + (canInspect ? 1:0) + (missingPlate ? 1:0),
                   secondCount:controlCount + (note == nil ? 0:1),
                   recovery:MediaRecovery { chrome=true }) {
            picture
                .opacity(failed || enlarged ? 1 : opacity)
                .contentShape(Rectangle())
                .onTapGesture {
                    if current != nil && (manual || enlarged) { return }
                    if !chrome { chrome=true }
                    else if failed && active==readGeneration && wanted==request { retry &+= 1 }
                    else if enlarged { return }
                    else if let advance, current != nil { advance() }
                    else if !manual { chrome=false }
                }
                .accessibilityIdentifier(identifier+"-picture")
        } leading: { vertical in
            if failed {
                Button(language.ui("重试","再試行")) {
                    if failed && active==readGeneration && wanted==request { retry &+= 1 }
                }
                    .accessibilityIdentifier(identifier+"-retry")
            } else {
                Button(exportLabel) {
                    guard chrome, active==readGeneration, wanted==request, current != nil, !shelf.exporting else { return }
                    shelf.savePicture(exportKey,from:skin,surface:photoSurface)
                }
                .disabled(shelf.exporting || current == nil || !skin.contains(exportKey))
                .accessibilityHint(Text(plateNotice))
                .accessibilityIdentifier(identifier + (flatSheet ? "-original-export" : "-export"))
                if missingPlate {
                    Button(language.ui("重试底图","背景再試行")) {
                        if missingPlate && active==readGeneration && wanted==request { retry &+= 1 }
                    }
                        .accessibilityHint(Text(plateNotice))
                        .accessibilityIdentifier(identifier+"-retry")
                }
            }
            if showsToggle {
                Button(toggleLabel) {
                    noText.toggle()
                }
                .disabled(current == nil)
                .accessibilityIdentifier(identifier+"-text")
            }
            if canInspect {
                Button(enlarged ? language.ui("原比例","全体へ") : language.ui("放大","拡大")) {
                    enlarged.toggle()
                    readiness(key,enlarged ? .inspecting : .displayed)
                }
                .disabled(current == nil)
                .accessibilityHint(Text(language.ui("双击或双指缩放，拖动画面查看","ダブルタップ、ピンチ、ドラッグで確認")))
                .accessibilityIdentifier(identifier+"-inspect")
            }
            Button(flatSheet ? language.ui("隐藏操作","操作非表示") : language.ui("隐藏","全非表示")) { chrome=false }
                .accessibilityHint(Text(language.ui("轻点画面恢复","タップで戻す")))
                .accessibilityIdentifier(identifier+"-hide")
        } trailing: { vertical in
            controls(vertical,exposed)
            if let note, exposed, current != nil {
                RailNote(vertical:vertical,text:note.value(language),identifier:identifier)
            }
        }
        .modifier(ReaderBackPrompt(enabled:enlarged && chrome,modalReturn:true) {
            guard enlarged,chrome,wanted==request else { return }
            enlarged=false
            readiness(key,.displayed)
        })
        .modifier(ReaderBackPrompt(enabled:!chrome,modalReturn:true) { chrome=true })
        .task(id:request) { await read(request) }
        .onChange(of:exportKey) { _ in photoSurface.retire() }
        .onDisappear { readGeneration &+= 1; photoSurface.retire() }
    }

    @ViewBuilder private var picture:some View {
        if let current {
            let image=original ? (current.original ?? current.plate) : current.plate
            if manual || enlarged {
                ManualViewer(image:image,identifier:viewerIdentifier ?? identifier,
                             caption:flatSheet ? [label,plateNotice].filter { !$0.isEmpty }.joined(separator:" ") : label,
                             initialMagnification:enlarged ? 2.4 : 1,
                             lettering:exposed && !current.originalOnly ? AnyView(lettering(current)) : nil,
                             singleTap:{ if !chrome { chrome=true } })
                    .id(key)
            } else if !chrome {
                imageLayer(image,current)
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel(Text(language.ui("显示操作栏","操作を表示")))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { chrome=true }
                    .accessibilityAction(.escape) { chrome=true }
            } else {
                imageLayer(image,current)
            }
        } else if failed {
            Text(language.ui("页面读取失败，请点重试","読み込みに失敗しました。再試行してください"))
                .multilineTextAlignment(.center)
                .foregroundColor(Antique.ivory)
        } else {
            ProgressView().tint(Antique.gilt)
        }
    }

    @ViewBuilder private func lettering(_ page:Sheet) -> some View {
        ZStack {
            if let print,!original,!page.originalOnly {
                // Preserve the original logo at its authored crop. Text below it
                // is separate and can be switched without touching the plate.
                if let h=print.logoHeight, let source=page.original {
                    Image(uiImage:source).resizable()
                        .mask(alignment:.top) {
                            GeometryReader { bounds in
                                Color.white.frame(height:bounds.size.height*CGFloat(h)/CGFloat(print.height))
                            }
                        }
                        .accessibilityHidden(true)
                }
                if let boxes=print.signatures,let source=page.original {
                    // Keep artist names in their original lettering, even for
                    // an alias in a script that OCR does not read reliably.
                    Image(uiImage:source).resizable()
                        .mask(DesignRegions(boxes:boxes,width:print.width,height:print.height))
                        .accessibilityHidden(true)
                }
                PictureLettering(print:print,language:language)
            }
            overlay()
        }.allowsHitTesting(false)
    }

    @ViewBuilder private func imageLayer(_ image:UIImage,_ page:Sheet) -> some View {
        let surface=ZStack {
            Image(uiImage:image).resizable().scaledToFit()
                .accessibilityHidden(label.isEmpty || !exposed)
                .accessibilityLabel(Text(label))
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
