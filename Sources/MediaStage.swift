import SwiftUI

/// A single layout pass owns both artwork bounds and input bounds. Controls
/// never depend on the intrinsic pixel size or the zoom state of the image.
@MainActor
struct MediaStage<Picture: View, First: View, Second: View>: View {
    let skin: ClassicSkin
    var source: CGSize = CanvasSpec.standard.size
    var visible = true
    let firstCount: Int
    let secondCount: Int
    @ViewBuilder let picture: () -> Picture
    @ViewBuilder let leading: (_ vertical: Bool) -> First
    @ViewBuilder let trailing: (_ vertical: Bool) -> Second

    var body: some View {
        GeometryReader { proxy in
            let dock=MediaDock(proxy.size,source:source,visible:true,
                               firstCount:firstCount,secondCount:secondCount)
            let original=source.width>0 && source.height>0 ? source : CanvasSpec.standard.size
            let scene=visible ? dock.scene : CanvasSpec.fit(original,into:CGRect(origin:.zero,size:proxy.size))
            ZStack(alignment:.topLeading) {
                StoneBackdrop(skin:skin)
                    .overlay(LinearGradient(colors:[.black.opacity(0.54),.clear,.black.opacity(0.54)],
                                            startPoint:.leading,endPoint:.trailing))
                    .allowsHitTesting(false).accessibilityHidden(true)
                picture()
                    .frame(width:scene.width,height:scene.height)
                    .background(Color.black)
                    .clipped()
                    .contentShape(Rectangle())
                    .background { Rectangle().stroke(Antique.gilt.opacity(0.52),lineWidth:2)
                        .allowsHitTesting(false).accessibilityHidden(true).opacity(visible ? 1 : 0) }
                    .position(x:scene.midX,y:scene.midY)
                Group {
                    if dock.joined {
                        rail(dock.first,dock.vertical) {
                            leading(dock.vertical)
                            trailing(dock.vertical)
                        }
                    } else {
                        rail(dock.first,dock.vertical) { leading(dock.vertical) }
                        rail(dock.second,dock.vertical) { trailing(dock.vertical) }
                    }
                }
                .opacity(visible ? 1 : 0)
                .allowsHitTesting(visible)
                .accessibilityHidden(!visible)
            }
            .frame(width:proxy.size.width,height:proxy.size.height)
            .clipped()
            .volumeRegion(picture:scene,reserved:[dock.first,dock.second,dock.caption],
                          hidden:!visible)
        }
    }

    @ViewBuilder
    private func rail<Items: View>(_ slot:CGRect, _ vertical:Bool,
                                   @ViewBuilder items:() -> Items) -> some View {
        Group {
            if vertical {
                ScrollView(.vertical,showsIndicators:false) {
                    VStack(spacing:4) { items() }
                        .frame(width:max(44,slot.width-4))
                        .frame(minHeight:max(0,slot.height-4),alignment:.center)
                        .padding(.horizontal,min(2,max(0,(slot.width-44)/2))).padding(.vertical,2)
                }
            } else {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:4) { items() }
                        .frame(minWidth:max(0,slot.width-4),minHeight:max(44,slot.height-4))
                        .padding(.vertical,min(2,max(0,(slot.height-44)/2))).padding(.horizontal,2)
                }
            }
        }
        .scrollBounceBehaviorIfAvailable()
        .buttonStyle(FileButtonStyle(skin:skin,multiline:true))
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
