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
            let dock=MediaDock(proxy.size,source:source,visible:visible,
                               firstCount:firstCount,secondCount:secondCount)
            ZStack(alignment:.topLeading) {
                StoneBackdrop(skin:skin)
                    .overlay(LinearGradient(colors:[.black.opacity(0.54),.clear,.black.opacity(0.54)],
                                            startPoint:.leading,endPoint:.trailing))
                    .allowsHitTesting(false).accessibilityHidden(true)
                picture()
                    .frame(width:dock.scene.width,height:dock.scene.height)
                    .background(Color.black)
                    .clipped()
                    .contentShape(Rectangle())
                    .background { Rectangle().stroke(Antique.gilt.opacity(0.52),lineWidth:2)
                        .allowsHitTesting(false).accessibilityHidden(true).opacity(visible ? 1 : 0) }
                    .position(x:dock.scene.midX,y:dock.scene.midY)
                if dock.mode != .hidden {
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
            }
            .frame(width:proxy.size.width,height:proxy.size.height)
            .clipped()
            .volumeRegion(picture:dock.scene,reserved:[dock.first,dock.second,dock.caption],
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
                        .frame(minHeight:slot.height-4,alignment:.center)
                        .padding(2)
                }
            } else {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:4) { items() }
                        .frame(minWidth:slot.width-4,minHeight:max(44,slot.height-4))
                        .padding(2)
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
