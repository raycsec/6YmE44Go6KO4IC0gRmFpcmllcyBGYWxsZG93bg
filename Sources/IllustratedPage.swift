import SwiftUI

/// Printing the picture and drawing the interface have separate lifetimes.
/// The export captures the selected key before any automatic page turn.
@MainActor
extension Shelf {
    func savePicture(_ key:String, from skin:ClassicSkin) {
        guard !exporting, classic === skin, skin.contains(key) else { return }
        guard PhotoAdmission.begin() else { showNote("另一个窗口正在保存图片，请稍后再试。"); return }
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
                guard classic === skin else { return }
                haptic()
                showNote("已存入相册 · \(size.width) × \(size.height) PNG")
            } catch { if classic === skin { showNote(error.localizedDescription) } }
        }
    }
}

/// Text belongs to artwork only when authored explicitly (credits, manuals,
/// titles). UI buttons and navigation always live in the two separate rails.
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
        let isDark=line.ink == .black || line.ink == .navy
        return Text(verbatim:text)
            .font(font(line,size))
            .foregroundStyle(ink(line.ink))
            .shadow(color:line.ink == .glow ? .red : .clear,radius:size*0.095)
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
        }
        return LinearGradient(colors:colors,startPoint:.top,endPoint:.bottom)
    }
}

enum PictureReadiness:Equatable { case loading, displayed, failed }

@MainActor
struct IllustratedPage<Overlay: View, Controls: View>: View {
    @EnvironmentObject private var shelf:Shelf
    let skin:ClassicSkin
    let key:String
    let identifier:String
    var label:String = ""
    var opacity:Double = 1
    var manual=false
    var advance:(() -> Void)?
    var swipe:((Int) -> Void)?
    var readiness:(String,PictureReadiness) -> Void = { _,_ in }
    let controlCount:Int
    @ViewBuilder let overlay:() -> Overlay
    @ViewBuilder let controls:(_ vertical:Bool, _ showingText:Bool) -> Controls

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
    private var original:Bool { exposed && (print?.originalLogo == true || (language == .ja && print?.originalJapanese == true)) }
    private var background:String { print?.background ?? key }
    private var current:Sheet? { sheet?.request == request ? sheet : nil }

    private func read(_ ticket:Request) async {
        guard ticket==request, !Task.isCancelled else { return }
        // SwiftUI keeps state when the view value changes. An old task
        // still sees its own key, even after A → B → A navigation.
        readGeneration &+= 1
        let generation=readGeneration
        if current != nil { readiness(key,.displayed); return }
        readiness(key,.loading)
        failure=nil
        sheet=nil
        let art=print
        let needOriginal=art?.originalJapanese == true || art?.originalLogo == true || art?.logoHeight != nil
        let clean=await skin.instructionImage(background)
        guard !Task.isCancelled, generation==readGeneration, ticket==request else { return }
        let source:UIImage?
        if needOriginal, clean != nil {
            source=await skin.instructionImage(key)
        } else { source=nil }
        guard !Task.isCancelled, generation==readGeneration, ticket==request else { return }
        guard let clean, !needOriginal || source != nil else {
            failure=ticket
            chrome=true
            readiness(key,.failed)
            return
        }
        sheet=Sheet(request:ticket,plate:clean,original:source)
        readiness(key,.displayed)
    }

    var body:some View {
        MediaStage(skin:skin,source:current?.plate.size ?? CanvasSpec.standard.size,
                   visible:chrome,firstCount:3,secondCount:controlCount) {
            picture
                .opacity(failed ? 1 : opacity)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !chrome { chrome=true }
                    else if failed { retry &+= 1 }
                    else if let advance, current != nil { advance() }
                    else if !manual { chrome=false }
                }
                .accessibilityIdentifier(identifier+"-picture")
        } leading: { vertical in
            if failed {
                Button(language.ui("重试","再試行")) { retry &+= 1 }
                    .accessibilityIdentifier(identifier+"-retry")
            } else {
                Button(language.ui("存图","保存")) { shelf.savePicture(background,from:skin) }
                    .disabled(shelf.exporting || current == nil || !skin.contains(background))
                    .accessibilityIdentifier(identifier+"-export")
            }
            Button(noText ? language.ui("显字","文字表示") : language.ui("隐字","文字非表示")) {
                noText.toggle()
            }
            .disabled(current == nil)
            .accessibilityIdentifier(identifier+"-text")
            Button(language.ui("隐藏","全非表示")) { chrome=false }
                .accessibilityHint(Text(language.ui("轻点画面恢复","タップで戻す")))
                .accessibilityIdentifier(identifier+"-hide")
        } trailing: { vertical in controls(vertical,exposed) }
        .task(id:request) { await read(request) }
        .onDisappear { readGeneration &+= 1 }
    }

    @ViewBuilder private var picture:some View {
        if let current {
            let image=original ? (current.original ?? current.plate) : current.plate
            if manual {
                ManualViewer(image:image,identifier:identifier,caption:label,
                             lettering:exposed ? AnyView(lettering(current)) : nil)
                    .id(key)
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
            if let print,!original {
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
            if exposed { lettering(page) }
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
