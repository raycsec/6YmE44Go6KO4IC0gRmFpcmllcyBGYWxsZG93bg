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
                        group(plan.first) {
                            leading(plan.first.cell)
                            trailing(plan.first.cell)
                        }
                    } else {
                        group(plan.first) { leading(plan.first.cell) }
                        group(plan.second) { trailing(plan.second.cell) }
                    }
                }
            }
            .frame(width:window.size.width,height:window.size.height)
            .clipped()
            .volumeRegion(picture:plan.scene,reserved:[plan.first.slot,plan.second.slot],hidden:hidden,
                          active:shelf.panel == nil && !shelf.resumePrompt)
        }
    }

    private func group<Items:View>(_ rail:MenuWorkarea.Rail,
                                   @ViewBuilder items:() -> Items) -> some View {
        let slot=rail.slot
        return ScrollView(rail.vertical ? .vertical : .horizontal,showsIndicators:rail.scrolls) {
            if rail.vertical {
                VStack(spacing:4) { items() }
                    .padding(.horizontal,min(2,max(0,(slot.width-44)/2))).padding(.vertical,2).frame(width:slot.width).frame(minHeight:slot.height)
            } else {
                HStack(spacing:4) { items() }
                    .padding(.vertical,min(2,max(0,(slot.height-44)/2))).padding(.horizontal,2).frame(height:slot.height).frame(minWidth:slot.width)
            }
        }
        .scrollDisabled(!rail.scrolls)
        #if DEBUG && targetEnvironment(simulator)
        .accessibilityIdentifier(rail.vertical ? "test-column" : "test-row")
        #endif
        .frame(width:slot.width,height:slot.height)
        .clipped().contentShape(Rectangle())
        .position(x:slot.midX,y:slot.midY)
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
    let ready:Bool
    @Binding var textHidden:Bool
    @Binding var hidden:Bool
    var retry:(() -> Void)? = nil
    private var language:SubtitleLanguage { shelf.prefs.subtitles }

    var body:some View {
        if let retry {
            Button(language.ui("重试","再試行"),action:retry)
                .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
                .frame(width:size.width,height:size.height)
                .accessibilityIdentifier(prefix+"-retry")
        } else {
            Button(language.ui("存图","保存")) { shelf.savePicture(key,from:skin,surface:photoSurface) }
                .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
                .frame(width:size.width,height:size.height)
                .disabled(!ready || !skin.contains(key) || shelf.exporting)
                .accessibilityIdentifier(prefix+"-export")
                .onChange(of:key) { _ in photoSurface.retire() }
                .onDisappear { photoSurface.retire() }
        }
        Button(textHidden ? language.ui("显字","文字表示") : language.ui("隐字","文字非表示")) {
            textHidden.toggle()
        }
        .buttonStyle(FileButtonStyle(skin:skin,selected:textHidden,multiline:true))
        .frame(width:size.width,height:size.height)
        .disabled(!ready)
        .accessibilityIdentifier(prefix+"-text")
        Button(language.ui("隐藏","全非表示")) { hidden=true }
            .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
            .frame(width:size.width,height:size.height)
            .disabled(!ready)
            .accessibilityIdentifier(prefix+"-hide")
            .accessibilityHint(Text(language.ui("轻点画面恢复","タップで戻す")))
    }
}
