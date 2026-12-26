import SwiftUI

/// Printing the picture and drawing the interface have separate lifetimes.
/// The export captures the selected key before any automatic page turn.
@MainActor
extension Shelf {
    func savePicture(_ key:String, from skin:ClassicSkin) {
        guard !exporting, skin.contains(key) else { return }
        exporting=true
        Task {
            defer { exporting=false }
            do {
                let worker=Task.detached(priority:.userInitiated) { try skin.pagePNG(key) }
                let bytes=try await withTaskCancellationHandler(operation:{ try await worker.value },
                                                                 onCancel:{ worker.cancel() })
                guard let size=ExportGrid.pngSize(bytes) else { throw ArtworkError.render }
                try Task.checkCancellation()
                try await AlbumWriter.add(bytes)
                haptic()
                showNote("已存入相册 · \(size.width) × \(size.height) PNG")
            } catch { showNote(error.localizedDescription) }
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
                let text=language.ui(line.zh,line.ja)
                let size=CGFloat(line.size)*min(x,y)
                let shadow:Color=line.ink == .glow ? .red : (line.ink == .lime ? .purple : .black)
                let isDark=line.ink == .black || line.ink == .navy
                Text(text)
                    .font(font(line,size))
                    .foregroundStyle(ink(line.ink))
                    .shadow(color:line.ink == .glow ? .red : .clear,radius:size*0.095)
                    .shadow(color:isDark ? .clear : shadow,radius:max(0.4,size*0.043),
                            x:size*0.038,y:size*0.05)
                    .multilineTextAlignment(centered ? .center:.leading)
                    .minimumScaleFactor(0.36)
                    .allowsTightening(true)
                    .frame(width:width,height:height,alignment:centered ? .center : .leading)
                    .clipped()
                    .position(x:CGFloat(line.box[0])*x + width/2,
                              y:CGFloat(line.box[1])*y + height/2)
            }
        }.allowsHitTesting(false)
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
    let controlCount:Int
    @ViewBuilder let overlay:() -> Overlay
    @ViewBuilder let controls:(_ vertical:Bool, _ showingText:Bool) -> Controls

    @State private var noText=false
    @State private var chrome=true
    @State private var bitmap:UIImage?
    @State private var loaded:String?
    @State private var failed=false
    private var language:SubtitleLanguage { shelf.prefs.subtitles }
    private var print:PictureText? { skin.pictureText[key] }
    private var exposed:Bool { chrome && !noText }
    private var original:Bool { exposed && (print?.originalLogo == true || (language == .ja && print?.originalJapanese == true)) }
    private var background:String { print?.background ?? key }
    private var asset:String { original ? key : background }
    private var current:UIImage? { loaded == asset ? bitmap : nil }

    var body:some View {
        MediaStage(skin:skin,source:current?.size ?? CanvasSpec.standard.size,
                   visible:chrome,firstCount:3,secondCount:controlCount) {
            picture
                .opacity(opacity)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !chrome { chrome=true }
                    else if let advance { advance() }
                    else if !manual { chrome=false }
                }
                .accessibilityIdentifier(identifier+"-picture")
        } leading: { vertical in
            Button(language.ui("存图","保存")) { shelf.savePicture(background,from:skin) }
                .disabled(shelf.exporting || current == nil || !skin.contains(background))
                .accessibilityIdentifier(identifier+"-export")
            Button(noText ? language.ui("显字","文字表示") : language.ui("隐字","文字非表示")) {
                noText.toggle()
            }
            .accessibilityIdentifier(identifier+"-text")
            Button(language.ui("隐藏","全非表示")) { chrome=false }
                .accessibilityHint(Text(language.ui("轻点画面恢复","タップで戻す")))
                .accessibilityIdentifier(identifier+"-hide")
        } trailing: { vertical in controls(vertical,exposed) }
        .task(id:asset) {
            let requested=asset
            guard loaded != requested else { return }
            bitmap=nil
            loaded=nil
            failed=false
            let image=await skin.instructionImage(requested)
            guard !Task.isCancelled, asset == requested else { return }
            bitmap=image
            loaded=requested
            failed=image == nil
        }
    }

    @ViewBuilder private var picture:some View {
        if let image=current {
            if manual && (print == nil || noText) {
                ManualViewer(image:image,identifier:identifier,caption:label)
                    .id(asset)
            } else {
                imageLayer(image)
            }
        } else if failed {
            Text(language.ui("页面读取失败","ページを読み込めません"))
                .foregroundColor(Antique.ivory)
        } else {
            ProgressView().tint(Antique.gilt)
        }
    }

    @ViewBuilder private func imageLayer(_ image:UIImage) -> some View {
        let surface=ZStack {
            Image(uiImage:image).resizable().scaledToFit()
                .accessibilityHidden(label.isEmpty || !exposed)
                .accessibilityLabel(Text(label))
            if exposed {
                if let print,!original { PictureLettering(print:print,language:language) }
                overlay().allowsHitTesting(false)
            }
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
