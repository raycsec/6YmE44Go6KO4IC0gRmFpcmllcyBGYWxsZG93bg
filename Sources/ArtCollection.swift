import SwiftUI

/// Only the active book contributes pages. The collection stores stable keys,
/// never decoded images, and resolves both variants through IllustratedPage.
@MainActor
struct ArtCollection: View {
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin
    let close: () -> Void
    @State private var position: Int?
    @State private var lastPage: String?
    private var language: SubtitleLanguage { shelf.prefs.subtitles }

    var body: some View {
        let pages = skin.pictureText.keys.sorted { a, b in
            a.compare(b, options: [.numeric, .literal]) == .orderedAscending
        }
        Group {
            if let position, pages.indices.contains(position) {
                let page = pages[position]
                IllustratedPage(skin: skin, key: page, identifier: "art-edition",
                                label: title(page), manual: true, controlCount: 4) {
                    EmptyView()
                } controls: { vertical, showingText in
                    if showingText {
                        Text("\(position + 1) / \(pages.count)")
                            .font(Antique.type(15)).monospacedDigit().foregroundColor(Antique.ivory)
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .accessibilityLabel(Text(title(page)))
                    }
                    Button(language.ui("上页", "前へ")) { move(-1, in: pages) }
                        .disabled(position == 0).accessibilityIdentifier("art-previous")
                    Button(language.ui("下页", "次へ")) { move(1, in: pages) }
                        .disabled(position + 1 == pages.count).accessibilityIdentifier("art-next")
                    Button(language.ui("目录", "一覧")) { back() }
                        .accessibilityIdentifier("art-index")
                }
                .accessibilityAction(.escape) { back() }
            } else {
                index(pages)
            }
        }
        .modifier(LocalMenuKeys(panel: .manage, enabled: true, pages: position != nil) { button in
            guard shelf.panel == .manage else { return }
            switch button {
            case .back: back()
            case .left: move(-1, in: pages)
            case .right: move(1, in: pages)
            default: break
            }
        })
    }

    private func index(_ pages: [String]) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                GoldScript(text: language.ui("原图与底图", "原画と背景"), size: 19)
                Spacer(minLength: 0)
                Button(language.ui("返回", "戻る"), action: close)
                    .buttonStyle(FileButtonStyle(skin: skin, multiline: language == .both)).frame(width: 92)
                    .readerShortcut(.cancel).accessibilityIdentifier("art-done")
            }
            .frame(minHeight: 44)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 144, maximum: 258), spacing: 8)],
                              spacing: 8) {
                        ForEach(pages.indices, id: \.self) { offset in
                            let page = pages[offset]
                            Button(title(page)) {
                                lastPage = page
                                position = offset
                            }
                            .buttonStyle(FileButtonStyle(skin: skin, selected: lastPage == page, multiline: language == .both))
                            .accessibilityIdentifier("art-entry-" + page)
                            .id(page)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onAppear {
                    if let lastPage, pages.contains(lastPage) {
                        reader.scrollTo(lastPage, anchor: .center)
                    }
                }
            }
        }
        .padding(12)
        .background(StoneBackdrop(skin: skin))
        .modifier(Beveled(metallic: true))
        .accessibilityAction(.escape) { close() }
    }

    private func title(_ page: String) -> String {
        let number = Int(String(page.reversed().prefix(while: \.isNumber).reversed())) ?? 1
        switch page {
        case "aboutSheet": return language.ui("作品信息", "作品情報")
        case "deskHelp": return language.ui("操作说明", "操作説明")
        case "guideSheet": return language.ui("说明书", "説明書")
        case "chronicleTips": return language.ui("攻略提示", "攻略ヒント")
        case _ where page.hasPrefix("splash"):
            return language.ui("开场", "起動") + " \(number)"
        case _ where page.hasPrefix("staffMenuPage_"):
            return language.ui("制作组留言", "スタッフ便り") + " \(number + 1)"
        case _ where page.hasPrefix("staff") || page.hasPrefix("credit"):
            return language.ui("制作人员", "スタッフ") + " \(number)"
        case _ where page.hasPrefix("speedSample"):
            return language.ui("文字示例", "文字見本") + " \(number)"
        default: return skin.name(page, language.ui("图版", "図版") + " \(number)")
        }
    }

    private func move(_ offset: Int, in pages: [String]) {
        guard let position, pages.indices.contains(position + offset) else { return }
        lastPage = pages[position + offset]
        self.position = position + offset
    }

    private func back() {
        if position == nil { close() } else { position = nil }
    }
}
