import SwiftUI

@MainActor
struct ReadingGuide: View {
  let skin: ClassicSkin
  let layout: StageLayout
  let close: () -> Void
  var body: some View {
    ZStack {
      Color.black.opacity(0.8).contentShape(Rectangle()).onTapGesture(perform:close)
      VStack(spacing:0) {
        HStack {
          GoldScript(text:"操作说明",size:22,spacing:5)
          Spacer()
          Button("返回",action:close)
            .buttonStyle(FileButtonStyle(skin:skin)).frame(width:105)
            .accessibilityIdentifier("guide-close")
        }.padding(.horizontal,12).background(BrassBackdrop(skin:skin))
        ScrollView {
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
          }.padding(16)
        }
      }
      .frame(width:min(820,layout.width*0.87),height:layout.height*0.9)
      .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
    }.accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { close() }
  }
}

/// One set describes compatible base images and expressions for one pose
/// family. A change of set resets both indices, including on compact displays.
@MainActor
struct PortraitRoom: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let close: () -> Void
  @State private var selected = 0
  @State private var outfit = 0
  @State private var expression = 0
  @State private var setting = 0
  @State private var hidden = false
  private var actor: PortraitSet { skin.cast[selected] }
  private var frame: FrameSpec {
    let place = skin.backdrops.indices.contains(setting) ? skin.backdrops[setting] : nil
    return actor.frame(background:place,pose:outfit,face:expression)
  }

  private func move(_ key: Binding<Int>, count: Int, by delta: Int) {
    guard count > 0 else { return }
    key.wrappedValue = (key.wrappedValue + delta + count) % count
  }

  var body: some View {
    ZStack {
      Color.black
      GalleryImage(specification:frame,thumbnail:false)
        .frame(width:layout.width,height:layout.height)
        .contentShape(Rectangle())
        .onTapGesture { hidden.toggle() }
        .gesture(DragGesture(minimumDistance:36).onEnded { gesture in
          let d = gesture.translation
          if abs(d.width)>abs(d.height) {
            move($selected,count:skin.cast.count,by:d.width < 0 ? 1 : -1)
            outfit=0; expression=0
          } else {
            move($expression,count:actor.faces.count,by:d.height<0 ? 1 : -1)
          }
        })
        .accessibilityIdentifier("portrait-stage")
      if !hidden {
        HStack(spacing:0) {
          panel.frame(width:max(176,min(268,layout.width*0.274)),height:layout.height)
            .background(StoneBackdrop(skin:skin,opacity:0.965))
            .modifier(Beveled(metallic:true))
          Spacer()
          VStack(spacing:4) {
            Button("返回",action:close).accessibilityIdentifier("portrait-close")
            Button("隐藏") { hidden = true }.accessibilityIdentifier("portrait-hide")
            Button("存图") { shelf.exportOriginal(frame) }.disabled(shelf.exporting)
              .accessibilityIdentifier("portrait-export")
            Spacer()
          }.buttonStyle(FileButtonStyle(skin:skin)).frame(width:81).padding(6)
        }
      }
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { if hidden { hidden = false } else { close() } }
  }

  private var panel: some View {
    ScrollView(showsIndicators:false) {
      VStack(spacing:6) {
        GoldScript(text:"立绘鉴赏",size:layout.phone ? 19:26,spacing:4)
          .frame(height:layout.phone ? 32:54)
        control("人物",actor.name,"actor",$selected,skin.cast.count) {
          outfit=0; expression=0
        }
        control("服装",actor.poses[outfit].name,"pose",$outfit,actor.poses.count)
        if actor.faces.indices.contains(expression) {
          control("表情",actor.faces[expression].name,"face",$expression,actor.faces.count)
        }
        if !skin.backdrops.isEmpty {
          control("背景","第 \(setting+1) 幅","background",$setting,skin.backdrops.count)
        }
      }.padding(.horizontal,5).padding(.vertical,8)
    }
  }

  private func control(_ caption: String, _ name: String, _ key: String, _ selection: Binding<Int>,
                       _ count: Int, changed: @escaping ()->Void = {}) -> some View {
    VStack(spacing:0) {
      HStack {
        Text(caption)
        Spacer()
        Text("\(selection.wrappedValue+1) / \(count)").monospacedDigit()
      }
      .font(Antique.type(layout.phone ? 13:16)).foregroundColor(Antique.ivory)
      .padding(.horizontal,8).frame(height:20).background(Antique.night.opacity(0.84))
      HStack(spacing:1) {
        Button("〈") { move(selection,count:count,by:-1); changed() }
          .accessibilityLabel("上一项" + caption).accessibilityIdentifier(key+"-previous")
          .frame(width:44)
        Text(name).lineLimit(2).minimumScaleFactor(0.72).font(Antique.type(layout.phone ? 15:18))
          .foregroundColor(.white).frame(maxWidth:.infinity,minHeight:44)
        Button("〉") { move(selection,count:count,by:1); changed() }
          .accessibilityLabel("下一项" + caption).accessibilityIdentifier(key+"-next")
          .frame(width:44)
      }.buttonStyle(SlateButtonStyle()).disabled(count<2)
    }
  }
}
