import SwiftUI

private struct CoverEntry: Identifiable {
    let id: String
    let label: String
    let english: String
}

@MainActor
struct ClassicCover: View {
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin

    private var entries: [CoverEntry] {
        var items: [CoverEntry] = []
        if let cursor = shelf.slots[0]?.cursor, !cursor.ended, cursor.unavailable != true {
            items.append(CoverEntry(id: "resume", label: "继续阅读", english: "Continue"))
        }
        items.append(CoverEntry(id: "new", label: "开始游戏", english: "New Game"))
        if shelf.index?.additionalPC != nil {
            items.append(CoverEntry(id: "extra", label: "追加篇章", english: "Extra Story"))
        }
        items.append(CoverEntry(id: "load", label: "读取存档", english: "Load Game"))
        items.append(CoverEntry(id: "chapters", label: "章节回想", english: "Chapters"))
        items.append(CoverEntry(id: "settings", label: "环境设定", english: "Config"))
        return items
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                StoneBackdrop(skin: skin).ignoresSafeArea()
                if geo.size.width > geo.size.height * 1.08 {
                    landscape(geo.size)
                } else {
                    portrait(geo.size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    @ViewBuilder
    private func background(_ size: CGSize) -> some View {
        if let title = skin.title {
            Image(uiImage: title).resizable().scaledToFit()
                .frame(width: size.width, height: size.height)
                .accessibilityLabel(shelf.index?.story.title ?? "标题画面")
        } else {
            ZStack(alignment: .topLeading) {
                NightSky()
                VStack(spacing: 3) {
                    GoldScript(text: shelf.index?.story.title ?? "Fairies", size: size.height * 0.17,
                               spacing: size.width * 0.012)
                    GoldScript(text: shelf.index?.story.subtitle ?? "Fairies",
                               size: max(13, size.height * 0.044), spacing: 2, roman: true)
                }
                .frame(width: size.width * 0.55, height: size.height * 0.4)
                .padding(.leading, size.width * 0.025)
            }.frame(width: size.width, height: size.height)
        }
    }

    private func landscape(_ size: CGSize) -> some View {
        let scale = min(size.width / 1280, size.height / 720)
        let art = CGSize(width: 1280 * scale, height: 720 * scale)
        let capacity = Int((art.height * 0.62) / 44)
        let visible = Array(entries.prefix(max(2, capacity)))
        let row = max(44, min(68, scale * 64))
        let total = CGFloat(visible.count) * row
        let y = max(0, min(scale * 320, art.height - total - 10 * scale))
        return ZStack(alignment: .topLeading) {
            background(art)
            selections(visible, height: row)
                .frame(width: 696 * scale)
                .offset(x: 44 * scale, y: y)
            actionsMenu
                .frame(width: 102, height: 44)
                .offset(x: max(0, art.width - 115), y: max(0, art.height - 52))
        }
        .frame(width: art.width, height: art.height)
        .clipped()
    }

    private func portrait(_ size: CGSize) -> some View {
        let art = CGSize(width: size.width, height: size.width * 9 / 16)
        let count = CGFloat(max(entries.count, 1))
        let row = ((size.height - art.height - 115) / count).clamped(to: 49 ... 69)
        return ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                background(art)
                Antique.gold.frame(height: 2)
                Spacer(minLength: 18)
                selections(entries, height: row)
                    .frame(maxWidth: min(680, size.width * 0.94))
                Spacer(minLength: 17)
                if !shelf.isDemo {
                    HStack(spacing: 5) {
                        Button(skin.name("import", "导入资源")) { shelf.requestImport() }
                            .buttonStyle(SlateButtonStyle())
                            .accessibilityIdentifier("update-pack")
                        if shelf.paths?.catalog.works.isEmpty == false {
                            Button(skin.name("works", "切换作品")) { shelf.show(.works) }
                                .buttonStyle(SlateButtonStyle())
                        }
                        Button("重新载入") { Task { await shelf.reload() } }
                            .buttonStyle(SlateButtonStyle())
                    }
                    .frame(maxWidth: 550)
                    .padding(.horizontal, 14)
                }
                if let index = shelf.index {
                    Text("\(index.availableCount) 章　·　\(index.positions.count) 句")
                        .font(.footnote.monospacedDigit()).foregroundColor(Antique.ivory.opacity(0.84))
                        .padding(.vertical, 13)
                }
            }.frame(minHeight: size.height)
        }
    }

    private var actionsMenu: some View {
        Menu {
            ForEach(entries) { item in
                Button(skin.name(item.id, item.label)) { activate(item.id) }
            }
            if !shelf.isDemo {
                Divider()
                Button(skin.name("import", "导入资源")) { shelf.requestImport() }
                if shelf.paths?.catalog.works.isEmpty == false {
                    Button(skin.name("works", "切换作品")) { shelf.show(.works) }
                }
                Button("重新载入") { Task { await shelf.reload() } }
            }
        } label: {
            Label("菜单", systemImage: "line.3.horizontal")
                .font(Antique.type(15)).foregroundColor(Antique.ivory)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(Antique.night.opacity(0.85))
                .modifier(Beveled(metallic: true))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    private func selections(_ items: [CoverEntry], height: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                Button { activate(item.id) } label: {
                    VStack(spacing: 0) {
                        GoldScript(text: skin.name(item.id, item.label), size: min(31, height * 0.46),
                                   spacing: min(13, height * 0.17))
                        GoldScript(text: item.english, size: max(10, height * 0.22), spacing: 0.9, roman: true)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(StripStyle(skin: skin, height: height))
                .accessibilityLabel(skin.name(item.id, item.label))
                .accessibilityIdentifier(item.id == "new" ? "start" : item.id)
            }
        }
    }

    private func activate(_ id: String) {
        shelf.haptic()
        switch id {
        case "resume": shelf.load(0)
        case "new": shelf.start()
        case "extra": if let pc = shelf.index?.additionalPC { shelf.start(pc) }
        case "load": shelf.showSlots(writing: false)
        case "chapters": shelf.show(.library)
        case "settings": shelf.show(.settings)
        default: break
        }
    }
}

private struct StripStyle: ButtonStyle {
    let skin: ClassicSkin
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(height: height * 0.875)
            .background(texture)
            .overlay(alignment: .top) { Color.white.opacity(0.50).frame(height: 0.7) }
            .overlay(alignment: .bottom) { Color.black.opacity(0.74).frame(height: 1) }
            .brightness(configuration.isPressed ? 0.16 : 0)
            .frame(height: height)
            .contentShape(Rectangle())
    }

    private var texture: some View {
        ZStack {
            let colors = [Color.cyan.opacity(0.55), Color.white.opacity(0.28),
                          Color.black.opacity(0.71), Color.black.opacity(0.51), Color.blue.opacity(0.33)]
            LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            if let first = skin.stripLeft, let last = skin.stripRight {
                HStack(spacing: 0) {
                    Image(uiImage: first).resizable()
                    Image(uiImage: last).resizable()
                }
                .opacity(0.77)
            } else {
                HStack(spacing: 0) {
                    Rectangle().fill(Color.cyan.opacity(0.65)).frame(width: 4)
                    Rectangle().fill(Color.white.opacity(0.90)).frame(width: 2)
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.53)).frame(width: 1)
                    Rectangle().fill(Color.cyan.opacity(0.35)).frame(width: 7)
                }
            }
        }
    }
}
