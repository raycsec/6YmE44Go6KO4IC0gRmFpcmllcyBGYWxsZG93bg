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

/// The catalogue stores each variant as a complete pose. Match only one
/// unambiguous pair in this actor's own pose list, retaining every other tag.
private struct PortraitVariant: Identifiable {
  let id: String
  let title: String
  let enabled: Bool
  let target: Int

  static func choices(poses: [PortraitSet.Piece], current: Int) -> [PortraitVariant] {
    guard poses.indices.contains(current), poses.count > 1 else { return [] }
    let tags = poses.map { $0.name.split(separator: "·", omittingEmptySubsequences: false) }
    let keys: [(String, Substring)] = [("hair", "体毛"), ("accessory", "饰物")]
    return keys.compactMap { id, title in
      let base = tags[current].filter { $0 != title }
      guard !base.isEmpty, !base.contains(where: \.isEmpty) else { return nil }
      var off: Int?
      var on: Int?
      for i in tags.indices {
        if tags[i] == base {
          guard off == nil else { return nil }
          off = i
        } else if tags[i].count == base.count + 1, tags[i].filter({ $0 != title }) == base {
          guard on == nil else { return nil }
          on = i
        }
      }
      guard let off, let on, current == off || current == on, poses[off].path != poses[on].path else { return nil }
      return PortraitVariant(id: id, title: String(title), enabled: current == on,
                             target: current == on ? off : on)
    }
  }
}

/// Cropping the original 1280-pixel canvas by 320 pixels on each side
/// corresponds to a quarter-width translation. The stage remains fullscreen.
@MainActor
struct PortraitRoom: View {
  typealias Field = PortraitBoard.Field
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let close: () -> Void
  @State private var stage = PortraitBoard()
  @State private var picker: Field?
  @State private var hidden = false

  private var actor: PortraitSet? {
    guard let i = stage.current.actor, skin.cast.indices.contains(i) else { return nil }
    return skin.cast[i]
  }
  private var frame: FrameSpec {
    stage.frame(cast:skin.cast,backdrops:skin.backdrops,canvas:shelf.canvas,shift:skin.standingShift)
  }
  private var panelAtRight: Bool { stage.active == 0 }

  private func count(_ field: Field) -> Int {
    switch field {
    case .actor: return skin.cast.count
    case .pose: return actor?.poses.count ?? 0
    case .face: return actor?.faces.count ?? 0
    case .background: return skin.backdrops.count
    }
  }
  private func label(_ field: Field, _ i: Int) -> String {
    guard (0..<count(field)).contains(i) else { return "未放置" }
    switch field {
    case .actor: return skin.cast[i].name
    case .pose: return actor?.poses[i].name ?? ""
    case .face: return actor?.faces[i].name ?? ""
    case .background: return skin.backdropLabels[i]
    }
  }
  private func preview(_ field: Field, _ i: Int) -> String? {
    guard (0..<count(field)).contains(i) else { return nil }
    switch field {
    case .actor: return skin.cast[i].faces.first?.preview
    case .face: return actor?.faces[i].preview
    case .background: return skin.backdropIndex[skin.backdrops[i]]
    case .pose: return actor?.poses[i].preview
    }
  }

  private func move(_ field: Field, _ delta: Int) {
    let n=count(field)
    stage.move(field,count:n,by:delta)
  }
  private func dismiss() {
    if picker != nil { picker=nil }
    else if hidden { hidden=false }
    else { close() }
  }

  var body: some View {
    ZStack {
      Color.black
      GalleryImage(specification:frame,thumbnail:false)
        .frame(width:layout.width,height:layout.height)
        .contentShape(Rectangle())
        .onTapGesture { if picker != nil { picker=nil } else { hidden.toggle() } }
        .gesture(DragGesture(minimumDistance:36).onEnded { gesture in
          guard picker == nil else { return }
          let d = gesture.translation
          if abs(d.width)>abs(d.height) {
            move(.actor,d.width < 0 ? 1 : -1)
          } else {
            move(.face,d.height<0 ? 1 : -1)
          }
        })
        .accessibilityIdentifier("portrait-stage")
      if !hidden {
        HStack(spacing:0) {
          if panelAtRight { tools } else { panel }
          Spacer()
          if panelAtRight { panel } else { tools }
        }
        .allowsHitTesting(picker == nil)
        .accessibilityHidden(picker != nil)
      }
      if let picker { chooser(picker) }
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { dismiss() }
    .onAppear { stage.centreFront = skin.centreFront }
  }

  private var tools: some View {
    VStack(spacing: 5) {
      Button("返回", action: close).accessibilityIdentifier("portrait-close")
      Button("隐藏") { hidden = true }.accessibilityIdentifier("portrait-hide")
      Button("存图") { shelf.exportOriginal(frame) }.disabled(shelf.exporting)
        .accessibilityIdentifier("portrait-export")
      if let actor {
        ForEach(PortraitVariant.choices(poses: actor.poses, current: stage.current.pose)) { option in
          Button(option.title + (option.enabled ? " · 开" : " · 关")) {
            stage.choose(.pose, option.target)
          }
          .buttonStyle(FileButtonStyle(skin: skin, selected: option.enabled))
          .accessibilityIdentifier("portrait-variant-" + option.id)
          .accessibilityLabel(option.title)
          .accessibilityValue(option.enabled ? "开" : "关")
        }
      }
      Spacer(minLength: 0)
    }
    .buttonStyle(FileButtonStyle(skin: skin))
    .frame(width: 81).padding(6)
  }

  private var panel: some View {
    ScrollView(showsIndicators:false) {
      VStack(spacing:5) {
        GoldScript(text:"立绘鉴赏",size:layout.phone ? 19:26,spacing:4)
          .frame(height:layout.phone ? 29:50)
        HStack(spacing:2) {
          ForEach(0..<3,id: \.self) { slot in
            Button {
              stage.active=slot
            } label: {
              Text(["左","中","右"][slot]+(stage.slots[slot].actor != nil ? " ◆" : ""))
            }
            .buttonStyle(SlateButtonStyle(active:stage.active == slot))
            .accessibilityIdentifier("portrait-position-\(slot)")
          }
        }
        ForEach(Field.allCases) { field in
          if field == .actor || count(field) > 0 { control(field) }
        }
        HStack(spacing:2) {
          Button("清空") { stage.choose(.actor,-1) }.disabled(!stage.visible)
            .accessibilityIdentifier("portrait-clear")
          Button(stage.centreFront ? "中位在前" : "中位在后") { stage.centreFront.toggle() }
            .accessibilityIdentifier("portrait-order")
        }.buttonStyle(SlateButtonStyle(pointSize:15))
      }.padding(.horizontal,5).padding(.vertical,6)
    }
    .frame(width:max(183,min(284,layout.width*0.295)),height:layout.height)
    .background(StoneBackdrop(skin:skin,opacity:0.965))
    .modifier(Beveled(metallic:true))
  }

  private func control(_ field: Field) -> some View {
    let n=count(field), selected=stage.index(field)
    return VStack(spacing:0) {
      HStack {
        Text(field.title)
        Spacer()
        Text("\(selected+1) / \(n)").monospacedDigit()
      }
      .font(Antique.type(layout.phone ? 13:16)).foregroundColor(Antique.ivory)
      .padding(.horizontal,8).frame(height:19).background(Antique.night.opacity(0.84))
      HStack(spacing:1) {
        Button("〈") { move(field,-1) }
          .accessibilityLabel("上一项" + field.title).accessibilityIdentifier(field.id+"-previous")
          .buttonStyle(SlateButtonStyle()).frame(width:44).disabled(n<2 && selected>=0)
        Button {
          picker=field
        } label: {
          Text(label(field,selected)).lineLimit(2).minimumScaleFactor(0.72)
            .font(Antique.type(layout.phone ? 15:18)).foregroundColor(.white)
            .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(field.id+"-list")
        Button("〉") { move(field,1) }
          .accessibilityLabel("下一项" + field.title).accessibilityIdentifier(field.id+"-next")
          .buttonStyle(SlateButtonStyle()).frame(width:44).disabled(n<2 && selected>=0)
      }
    }
  }

  private func chooser(_ field: Field) -> some View {
    ZStack {
      Color.black.opacity(0.76).contentShape(Rectangle()).onTapGesture { picker=nil }
      VStack(spacing:4) {
        HStack {
          GoldScript(text:"选择"+field.title,size:21,spacing:3)
          Spacer()
          Button("返回") { picker=nil }
            .buttonStyle(FileButtonStyle(skin:skin)).frame(width:96)
        }
        ScrollViewReader { proxy in
          ScrollView {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:layout.phone ? 159:201),spacing:6)],spacing:4) {
              ForEach(0..<count(field),id: \.self) { i in
                Button {
                  stage.choose(field,i)
                  picker=nil
                } label: {
                  HStack(spacing:5) {
                    if let path = preview(field,i) {
                      PickerImage(path:path)
                        .frame(width:field == .background ? 76 : 52, height:52)
                        .accessibilityHidden(true)
                    }
                    Text(label(field,i)).lineLimit(2).multilineTextAlignment(.leading)
                      .frame(maxWidth:.infinity,alignment:preview(field,i) == nil ? .center : .leading)
                  }.padding(.horizontal,4)
                }
                .buttonStyle(SlateButtonStyle(active:i==stage.index(field),
                                              height:field == .pose ? 48 : 68, pointSize: layout.phone ? 15 : 17))
                .accessibilityLabel(label(field,i))
                .accessibilityIdentifier(field.id+"-item-\(i)").id(i)
              }
            }
          }.onAppear {
            if stage.index(field)>0 { proxy.scrollTo(stage.index(field),anchor:.center) }
          }
        }
      }
      .padding(.horizontal,12).padding(.vertical,6)
      .frame(width:layout.width*0.86,height:layout.height*0.91)
      .background(StoneBackdrop(skin:skin))
      .modifier(Beveled(metallic:true))
    }.accessibilityAddTraits(.isModal)
  }
}
