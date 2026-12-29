import SwiftUI

/// Splitting the groups by *available room* keeps title/launch controls out
/// of the original pixels. Scrolling is local to a group, never the picture.
@MainActor
struct ArtworkMenu<Picture:View, Leading:View, Trailing:View>: View {
    @EnvironmentObject private var shelf:Shelf
    let skin:ClassicSkin
    let source:CGSize
    let counts:(Int,Int)
    let hidden:Bool
    var panel:ReaderPanel?=nil
    @ViewBuilder let picture:() -> Picture
    @ViewBuilder let leading:(CGSize) -> Leading
    @ViewBuilder let trailing:(CGSize) -> Trailing

    var body:some View {
        GeometryReader { window in
            let plan=MenuWorkarea(window.size,source:source,counts:counts,
                                  bilingual:shelf.prefs.subtitles == .both,hidden:hidden)
            ZStack(alignment:.topLeading) {
                StoneBackdrop(skin:skin)
                    .overlay(Color.black.opacity(0.48))
                    .allowsHitTesting(false).accessibilityHidden(true)
                picture()
                    .frame(width:plan.scene.width,height:plan.scene.height)
                    .background(Color.black)
                    .clipped()
                    .background {
                        Rectangle().stroke(Antique.gilt.opacity(hidden ? 0 : 0.68),lineWidth:2)
                    }
                    .position(x:plan.scene.midX,y:plan.scene.midY)
                // A hidden rail must not retain focus or a tappable accessibility node.
                if !hidden {
                    if plan.second.count==0 {
                        group(plan.first,tag:"a") {
                            leading(plan.first.cell)
                            trailing(plan.first.cell)
                        }
                    } else {
                        group(plan.first,tag:"a") { leading(plan.first.cell) }
                        group(plan.second,tag:"b") { trailing(plan.second.cell) }
                    }
                }
            }
            .frame(width:window.size.width,height:window.size.height)
            .clipped()
            .volumeRegion(picture:plan.scene,reserved:[plan.first.slot,plan.second.slot],hidden:hidden,
                          active:shelf.panel == panel && !shelf.resumePrompt)
        }
    }

    private func group<Items:View>(_ rail:MenuWorkarea.Rail,tag:String,
                                   @ViewBuilder items:() -> Items) -> some View {
        let slot=rail.slot
        return Group {
            if rail.scrolls {
                ScrollView(rail.vertical ? .vertical : .horizontal,showsIndicators:true) {
                    stack(rail,items:items)
                }.accessibilityIdentifier("am137-"+tag+(rail.vertical ? "v":"h"))
            } else {
                // A fitting rail has no scrolling ancestor. The entire cell
                // remains tappable immediately after a size/orientation change.
                stack(rail,items:items)
            }
        }
        .frame(width:slot.width,height:slot.height)
        .clipped().contentShape(Rectangle())
        .position(x:slot.midX,y:slot.midY)
    }

    @ViewBuilder private func stack<Items:View>(_ rail:MenuWorkarea.Rail,
                                              @ViewBuilder items:() -> Items) -> some View {
        let slot=rail.slot
        if rail.vertical {
            VStack(spacing:4) { items() }
                .padding(.horizontal,min(2,max(0,(slot.width-44)/2))).padding(.vertical,2)
                .frame(width:slot.width).frame(minHeight:slot.height)
        } else {
            HStack(spacing:4) { items() }
                .padding(.vertical,min(2,max(0,(slot.height-44)/2))).padding(.horizontal,2)
                .frame(height:slot.height).frame(minWidth:slot.width)
        }
    }
}

/// Which pixels a menu displays and saves. Hiding the rails never changes
/// the persisted lettering choice. Explicit comparison always wins.
struct ArtworkSelection: Equatable {
    enum Edition: Equatable {
        case original(String)
        case printed(String)
        case plain(String)
        var key:String {
            switch self {
            case .original(let k),.printed(let k),.plain(let k): return k
            }
        }
    }
    var original=false
    var textHidden=false
    var hidden=false
    var attempt=0
    private(set) var revision:UInt64=0

    mutating func change(_ change:(inout ArtworkSelection)->Void) {
        change(&self)
        revision &+= 1
    }
    func edition(key:String,plate:String?,plain:String?,nativeText:Bool)->Edition {
        guard let plate,!original else { return .original(key) }
        if textHidden || hidden { return .plain(plain ?? plate) }
        return nativeText ? .original(key) : .printed(plate)
    }
}

/// A load owns its source, decoded plate and optional decor-free background.
/// Never allow a page change to leave a save button bound to the last sheet.
struct MenuSheet {
    /// Image gestures and toolbar actions must still belong to the same menu visit.
    struct Visit:Equatable {
        let origin:Shelf.PhotoOrigin
        let sheet:UInt64
        let input:UInt64
        let alert:UInt64
        let language:SubtitleLanguage

        @MainActor init(_ shelf:Shelf) {
            origin=shelf.photoOrigin(nil)
            sheet=shelf.sheetVisit
            input=shelf.choicePresentation.generation
            alert=shelf.alertVisit
            language=shelf.prefs.subtitles
        }
        @MainActor func active(_ shelf:Shelf,panel:ReaderPanel?)->Bool {
            self==Visit(shelf) && shelf.foreground && shelf.alert==nil && !shelf.exitCommitted &&
            shelf.panel==panel && !shelf.resumePrompt
        }
    }

    struct Request:Hashable {
        let owner:ObjectIdentifier
        let key:String
        let attempt:Int
        let artworkVisit:UInt64
    }

    let request:Request
    let source:UIImage
    let page:PictureText?
    let plate:UIImage?
    let plain:UIImage?
    let plainKey:String?

    static func load(_ request:Request,skin:ClassicSkin) async -> MenuSheet? {
        let key=request.key
        guard request.owner==ObjectIdentifier(skin),let source=await skin.instructionImage(key),
              !Task.isCancelled else { return nil }
        guard let page=skin.pictureText[key] else {
            return MenuSheet(request:request,source:source,page:nil,plate:nil,plain:nil,plainKey:nil)
        }
        let design=CGSize(width:CGFloat(page.width),height:CGFloat(page.height))
        guard skin.distinctPlate(page.background,for:key),
              let plate=await skin.instructionImage(page.background),!Task.isCancelled,
              PlateAlignment.matches(plate.size,design),PlateAlignment.matches(source.size,design)
        else { return nil }
        if let plainKey=skin.plainVariant(page.background) {
            guard let plain=await skin.plainImage(plainKey,plate:page.background,source:key,design:design)
            else { return nil }
            return MenuSheet(request:request,source:source,page:page,plate:plate,plain:plain,plainKey:plainKey)
        }
        return MenuSheet(request:request,source:source,page:page,plate:plate,plain:nil,plainKey:nil)
    }

    func edition(_ choice:ArtworkSelection,_ language:SubtitleLanguage)->ArtworkSelection.Edition {
        choice.edition(key:request.key,plate:page?.background,plain:plainKey,
                       nativeText:language == .ja && page?.originalJapanese == true)
    }

    @MainActor @ViewBuilder
    func picture(_ choice:ArtworkSelection,_ language:SubtitleLanguage) -> some View {
        switch edition(choice,language) {
        case .original:
            Image(uiImage:source).resizable().scaledToFit()
        case .plain:
            if let background=plain ?? plate { Image(uiImage:background).resizable().scaledToFit() }
        case .printed:
            if let plate,let page {
                ZStack {
                    Image(uiImage:plate).resizable().scaledToFit()
                    PictureMarkup(page:page,language:language,source:source)
                }
            }
        }
    }
}

@MainActor
struct MenuPicture:View {
    @EnvironmentObject private var shelf:Shelf
    let skin:ClassicSkin
    let key:String
    let prefix:String
    let label:String
    @Binding var choice:ArtworkSelection
    @Binding var sheet:MenuSheet?
    @Binding var failure:MenuSheet.Request?
    @State private var amOnce=false
    @State private var amHold=false
    @State private var amSuspended:MenuSheet.Request?=nil
    private var amValue:String {
        let mode:String
        if let item=sheet,item.request==request {
            switch item.edition(choice,language) {
            case .plain(let name): mode="plain."+name
            case .original(let name): mode="raw."+name
            case .printed(let name): mode="print."+name
            }
        } else if amHold && amSuspended==request && sheet==nil && failure==nil {
            mode="wait"
        } else { mode="transition" }
        let flags=[choice.original,choice.textHidden,choice.hidden].map { $0 ? "1":"0" }.joined()
        return key+":"+mode+":"+flags
    }
    var panel:ReaderPanel?=nil
    private var request:MenuSheet.Request {
        .init(owner:ObjectIdentifier(skin),key:key,attempt:choice.attempt,artworkVisit:shelf.artworkVisit)
    }
    private var language:SubtitleLanguage { shelf.prefs.subtitles }
    var body:some View {
        let target=request
        let activate=toggle(target)
        return ZStack {
            Antique.night
            if let sheet,sheet.request==target {
                sheet.picture(choice,language)
            } else if failure==target {
                Text(language.ui("画面读取失败，点按重试","読み込み失敗。タップで再試行"))
                    .font(Antique.type(16)).foregroundColor(Antique.ivory)
            } else { ProgressView().tint(Antique.gilt) }
        }
        .contentShape(Rectangle()).onTapGesture {
            let before=choice
            let release=amHold && !choice.hidden && amSuspended==target
            activate()
            if release && before==choice {amHold=false}
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(choice.hidden ? language.ui("显示操作栏","操作を表示") : label))
        .accessibilityIdentifier(prefix+"-picture")
        .accessibilityValue(Text(verbatim:amValue))
        .onChange(of:choice.hidden) { hidden in
            if hidden && !amOnce {
                amOnce=true
                amHold=true
                shelf.revisitArtwork()
            }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { activate() }
        .task(id:target) {
            guard !Task.isCancelled,request==target,sheet?.request != target else { return }
            failure=nil
            sheet=nil
            if amHold {
                amSuspended=target
                while amHold && !Task.isCancelled && request==target {
                    try? await Task.sleep(nanoseconds:30_000_000)
                }
                guard !Task.isCancelled, request==target else { return }
                amSuspended=nil
            }
            let next=await MenuSheet.load(target,skin:skin)
            guard !Task.isCancelled,request==target else { return }
            if let next { sheet=next }
            else {
                failure=target
                choice.change { $0.hidden=false }
            }
        }
    }
    private func toggle(_ target:MenuSheet.Request) -> () -> Void {
        let retry=failure==target
        guard retry || choice.hidden || sheet?.request==target else { return {} }
        let snapshot=choice
        let visit=MenuSheet.Visit(shelf)
        return {
            guard visit.active(shelf,panel:panel), request==target, choice==snapshot,
                  retry==(failure==target) else { return }
            if choice.hidden { choice.change { $0.hidden=false } }
            else if retry { choice.change { $0.attempt &+= 1 } }
            else if sheet?.request==target { choice.change { $0.hidden.toggle() } }
        }
    }
}

@MainActor
struct ArtworkTools: View {
    @EnvironmentObject private var shelf:Shelf
    @State private var photoSurface=PhotoSurface()
    let skin:ClassicSkin
    let key:String
    let prefix:String
    let size:CGSize
    @Binding var choice:ArtworkSelection
    @Binding var sheet:MenuSheet?
    @Binding var failure:MenuSheet.Request?
    var panel:ReaderPanel?=nil
    private var language:SubtitleLanguage { shelf.prefs.subtitles }
    private var request:MenuSheet.Request {
        .init(owner:ObjectIdentifier(skin),key:key,attempt:choice.attempt,artworkVisit:shelf.artworkVisit)
    }
    private var current:MenuSheet? { sheet?.request==request ? sheet:nil }

    private typealias Visit=(menu:MenuSheet.Visit,surface:PhotoSurface)
    private var visit:Visit { (MenuSheet.Visit(shelf),photoSurface) }
    private func active(_ captured:Visit)->Bool {
        captured.surface === photoSurface && captured.menu.active(shelf,panel:panel)
    }
    private func live(_ target:MenuSheet.Request,_ snapshot:ArtworkSelection,_ captured:Visit)->Bool {
        active(captured) && !choice.hidden && choice==snapshot &&
        target==request && sheet?.request==target
    }

    private func save(_ target:MenuSheet.Request,_ snapshot:ArtworkSelection,_ captured:Visit) {
        guard !shelf.exporting,live(target,snapshot,captured),let sheet=current else { return }
        let selected=captured.menu.language
        switch sheet.edition(snapshot,selected) {
        case .printed:
            guard let page=sheet.page,let plate=sheet.plate else { return }
            shelf.saveEdition(page,plate:plate,source:sheet.source,language:selected,from:skin,surface:photoSurface)
        case .plain(let id),.original(let id):
            shelf.savePicture(id,from:skin,surface:photoSurface)
        }
    }

    var body:some View {
        let target=request
        let snapshot=choice
        let captured=visit
        let compare=skin.pictureText[key] != nil
        let enabled=current != nil && active(captured) && !choice.hidden
        let toggle={
            guard live(target,snapshot,captured),current?.page != nil else { return }
            choice.change { $0.original.toggle() }
        }
        if failure==target {
            Button(language.ui("重试","再試行")) {
                if active(captured), !choice.hidden, failure==target, target==request, choice==snapshot { choice.change { $0.attempt &+= 1 } }
            }
            .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
            .frame(width:size.width,height:size.height)
            .accessibilityIdentifier(prefix+"-retry")
        } else {
            Button(choice.original ? language.ui("存原图","原図保存") :
                   (choice.textHidden ? language.ui("存底图","背景保存") : language.ui("存图","保存"))) {
                save(target,snapshot,captured)
            }
            .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
            .frame(width:size.width,height:size.height)
            .disabled(!enabled || shelf.exporting)
            .readerShortcut(.letter("p"))
            .accessibilityIdentifier(prefix+"-export")
            .onChange(of:request) { _ in photoSurface.retire() }
            .onChange(of:choice) { _ in photoSurface.retire() }
            .onChange(of:language) { _ in photoSurface.retire() }
            .onDisappear { photoSurface.retire(); photoSurface=PhotoSurface() }
        }
        if compare {
            Button(choice.original ? language.ui("返回适配","戻す") : language.ui("原图","原図"),action:toggle)
                .buttonStyle(FileButtonStyle(skin:skin,selected:choice.original,multiline:true))
                .frame(width:size.width,height:size.height)
                .disabled(!enabled)
                .readerShortcut(.letter("o"))
                .accessibilityIdentifier(prefix+"-source")
                .modifier(ArtworkCompareKey(enabled:enabled && !choice.hidden,page:key,source:choice.original,toggle:toggle))
            Button(choice.textHidden ? language.ui("显字","文字表示") : language.ui("隐字","文字非表示")) {
                guard live(target,snapshot,captured),!choice.original else { return }
                choice.change { $0.textHidden.toggle() }
            }
            .buttonStyle(FileButtonStyle(skin:skin,selected:choice.textHidden,multiline:true))
            .frame(width:size.width,height:size.height)
            .disabled(!enabled || choice.original)
            .accessibilityIdentifier(prefix+"-text")
        }
        Button(language.ui("隐藏","全非表示")) {
            guard live(target,snapshot,captured) else { return }
            choice.change { $0.hidden=true }
        }
        .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
        .frame(width:size.width,height:size.height)
        .disabled(!enabled)
        .accessibilityIdentifier(prefix+"-hide")
        .accessibilityHint(Text(language.ui("轻点画面恢复","タップで戻す")))
    }
}

/// A menu whose controls belong to the margins of an illustration. Keep the
/// state with its owner so returning from a nested page preserves the choice.
@MainActor
struct IllustratedMenu<Leading:View,Trailing:View>:View {
    @EnvironmentObject private var shelf:Shelf
    let skin:ClassicSkin
    let panel:ReaderPanel
    let key:String
    let prefix:String
    let label:String
    let counts:(Int,Int)
    @Binding var choice:ArtworkSelection
    @State private var sheet:MenuSheet?
    @State private var failure:MenuSheet.Request?
    @ViewBuilder let leading:(CGSize)->Leading
    @ViewBuilder let trailing:(CGSize)->Trailing

    private func back() {
        if choice.hidden { choice.change { $0.hidden=false } }
        else if choice.original { choice.change { $0.original=false } }
    }
    var body:some View {
        let tools=skin.pictureText[key] == nil ? 2:4
        let visit=MenuSheet.Visit(shelf), revision=choice.revision, artwork=shelf.artworkVisit
        let ownsEdition={
            visit.active(shelf,panel:panel) && choice.revision==revision && artwork==shelf.artworkVisit
        }
        return ArtworkMenu(skin:skin,source:sheet?.source.size ?? CanvasSpec.standard.size,
                           counts:(counts.0,counts.1+tools),hidden:choice.hidden,panel:panel) {
            MenuPicture(skin:skin,key:key,prefix:prefix,label:label,choice:$choice,
                        sheet:$sheet,failure:$failure,panel:panel)
        } leading: { cell in
            leading(cell)
        } trailing: { cell in
            trailing(cell)
            ArtworkTools(skin:skin,key:key,prefix:prefix,size:cell,choice:$choice,
                         sheet:$sheet,failure:$failure,panel:panel)
        }
        .modifier(ReaderBackPrompt(enabled:choice.hidden,modalReturn:true,allowsBack:ownsEdition) { back() })
        .modifier(ReaderBackPrompt(enabled:choice.original && !choice.hidden,modalReturn:true,allowsBack:ownsEdition) { back() })
    }
}

/// The underlying panel stays mounted. One visit owns its close action, even
/// when the same artwork is reopened before a keyboard event is delivered.
struct RoomEdition {
    private(set) var key:String?
    private(set) var revision:UInt64=0
    var opened:Bool { key != nil }

    @discardableResult
    mutating func open(_ key:String, at revision:UInt64) -> Bool {
        guard !opened, !key.isEmpty, self.revision == revision else { return false }
        self.key=key
        self.revision &+= 1
        return true
    }
    mutating func close(at revision:UInt64) {
        guard opened, self.revision == revision else { return }
        invalidate()
    }
    mutating func invalidate() { key=nil; revision &+= 1 }
}

@MainActor
struct RoomArtButton:View {
    @EnvironmentObject private var shelf:Shelf
    let skin:ClassicSkin
    let key:String
    @Binding var selection:RoomEdition
    var compact=false
    var prepare:()->Void = {}

    var body:some View {
        if let text=skin.pictureText[key],skin.contains(key),skin.contains(text.background) {
            let visit=selection.revision
            let parent=shelf.panel
            let presentation=MenuSheet.Visit(shelf)
            let language=shelf.prefs.subtitles
            Button {
                guard presentation.active(shelf,panel:parent) else { return }
                if selection.open(key,at:visit) { prepare() }
            } label: {
                if compact { Image(systemName:"photo.on.rectangle") }
                else { Text(language.ui("底图","背景")) }
            }
            .buttonStyle(FileButtonStyle(skin:skin))
            .frame(width:compact ? 44:72,height:44)
            .accessibilityIdentifier("room-art-open-"+key)
            .accessibilityLabel(Text(language.ui("查看底图","背景を見る")))
            .accessibilityHint(Text(language.ui("可切换原图、隐藏文字或存图","原図への切り替え、文字の非表示、画像の保存ができます")))
        }
    }
}

@MainActor
private struct RoomArtViewer:ViewModifier {
    @EnvironmentObject private var shelf:Shelf
    @EnvironmentObject private var pads:ReaderGamepads
    let skin:ClassicSkin
    @Binding var selection:RoomEdition

    func body(content:Content) -> some View {
        let visit=selection.revision
        let parent=shelf.panel
        let presentation=MenuSheet.Visit(shelf)
        let ownsVisit={
            selection.revision == visit && presentation.active(shelf,panel:parent)
        }
        content
            .disabled(selection.opened)
            .allowsHitTesting(!selection.opened)
            .accessibilityHidden(selection.opened)
            .opacity(selection.opened ? 0:1)
            .overlay {
                if let key=selection.key {
                    IllustratedPage(skin:skin,key:key,identifier:"room-art",
                                    label:shelf.prefs.subtitles.ui("底图","背景"),manual:true,controlCount:1) {
                        EmptyView()
                    } controls: { _,_ in
                        Button(shelf.prefs.subtitles.ui("返回","戻る")) {
                            if ownsVisit() { selection.close(at:visit) }
                        }
                            .accessibilityIdentifier("room-art-back")
                    }
                    .background(Color.black)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) {
                        guard ownsVisit() else { return }
                        if !pads.cancelTopPrompt() { selection.close(at:visit) }
                    }
                    .modifier(ReaderBackPrompt(modalReturn:true,allowsBack:ownsVisit) {
                        if ownsVisit() { selection.close(at:visit) }
                    })
                    .id(visit)
                }
            }
            .onDisappear { selection.invalidate() }
            .onChange(of:ObjectIdentifier(skin)) { _ in selection.invalidate() }
    }
}

extension View {
    @MainActor func roomArtwork(_ skin:ClassicSkin, _ selection:Binding<RoomEdition>) -> some View {
        modifier(RoomArtViewer(skin:skin,selection:selection))
    }
}

