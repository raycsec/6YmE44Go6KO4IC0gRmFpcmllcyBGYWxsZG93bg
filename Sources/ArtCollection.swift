import SwiftUI

/// Every control captures its current revision. A delayed second Back, or a
/// Next delivered after returning to this page, cannot close another layer.
struct ArtCursor {
    enum Command { case open(Int), move(Int), back }
    private(set) var position:Int?
    private(set) var lastPage:String?
    private(set) var revision:UInt64=0
    private(set) var closed=false

    static func sections(_ keys:[String]) -> [String] {
        keys.sorted { $0.compare($1,options:[.numeric,.literal]) == .orderedAscending }
    }

    /// Returns true exactly once, when leaving the catalogue itself.
    mutating func apply(_ command:Command, in pages:[String], revision ticket:UInt64) -> Bool {
        guard !closed, ticket==revision else { return false }
        switch command {
        case .open(let offset):
            guard position==nil,pages.indices.contains(offset) else { return false }
            position=offset
            lastPage=pages[offset]
        case .move(let step):
            guard let position,pages.indices.contains(position), step == -1 || step == 1,
                  pages.indices.contains(position+step) else { return false }
            self.position=position+step
            lastPage=pages[position+step]
        case .back:
            if position == nil { closed=true } else { position=nil }
        }
        revision &+= 1
        return closed
    }
}

/// Only the active book contributes pages. The collection stores stable keys,
/// never decoded images, and resolves both variants through IllustratedPage.
@MainActor
struct ArtCollection: View {
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin
    let close: () -> Void
    @EnvironmentObject private var pads:ReaderGamepads
    @State private var cursor=ArtCursor()
    private var language: SubtitleLanguage { shelf.prefs.subtitles }

    var body: some View {
        let pages=skin.illustratedPages
        let revision=cursor.revision
        let visit=MenuSheet.Visit(shelf)
        let perform:(ArtCursor.Command)->Void = { action in
            guard visit.active(shelf,panel:.manage) else { return }
            if cursor.apply(action,in:pages,revision:revision) { close() }
        }
        return Group {
            if let position=cursor.position, pages.indices.contains(position) {
                let page = pages[position]
                IllustratedPage(skin: skin, key: page, identifier: "art-edition",
                                label: title(page), manual: true, retainEdition:true, controlCount: 4) {
                    EmptyView()
                } controls: { vertical, showingText in
                    if showingText {
                        Text("\(position + 1) / \(pages.count)")
                            .font(Antique.type(15)).monospacedDigit().foregroundColor(Antique.ivory)
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .accessibilityLabel(Text(title(page)))
                    }
                    Button(language.ui("上页", "前へ")) { perform(.move(-1)) }
                        .disabled(position == 0).accessibilityIdentifier("art-previous")
                    Button(language.ui("下页", "次へ")) { perform(.move(1)) }
                        .disabled(position + 1 == pages.count).accessibilityIdentifier("art-next")
                    Button(language.ui("目录", "一覧")) { perform(.back) }
                        .accessibilityIdentifier("art-index")
                }
                .accessibilityAction(.escape) {
                    if !pads.cancelTopPrompt() { perform(.back) }
                }
            } else {
                index(pages,perform:perform)
            }
        }
        .modifier(LocalMenuKeys(panel: .manage, enabled: !cursor.closed, pages: cursor.position != nil) { button in
            guard shelf.panel == .manage else { return }
            switch button {
            case .back: perform(.back)
            case .left: perform(.move(-1))
            case .right: perform(.move(1))
            default: break
            }
        })
    }

    private func index(_ pages: [String],perform:@escaping (ArtCursor.Command)->Void) -> some View {
        let lastPage=cursor.lastPage
        return GeometryReader { box in
            let space=CollectionSpace(box.size)
            let header=HStack(spacing:space.compact ? 4:12) {
                if space.compact && language == .both {
                    VStack(spacing:0) {
                        GoldScript(text:"原图与底图",size:14)
                        GoldScript(text:"原画と背景",size:14)
                    }
                    .accessibilityElement(children:.combine)
                } else {
                    GoldScript(text:language.ui("原图与底图", "原画と背景"),size:space.compact ? 15:19)
                }
                Spacer(minLength:0)
                Button(language.ui("返回", "戻る")) { perform(.back) }
                    .buttonStyle(FileButtonStyle(skin:skin,multiline:language == .both))
                    .frame(width:space.compact ? space.returnWidth:92)
                    .readerShortcut(.cancel).accessibilityIdentifier("art-done")
            }
            .frame(height:44)
            ScrollViewReader { reader in
                let grid = LazyVGrid(columns: [GridItem(.adaptive(minimum: space.column, maximum: 258), spacing: 8)],
                          spacing: 8) {
                    ForEach(pages.indices, id: \.self) { offset in
                        let page = pages[offset]
                        Button(title(page)) { perform(.open(offset)) }
                        .buttonStyle(FileButtonStyle(skin: skin, selected: lastPage == page, multiline: language == .both))
                        .accessibilityAddTraits(lastPage == page ? .isSelected : [])
                        .accessibilityIdentifier("art-entry-" + page)
                        .id(page)
                    }
                }
                .padding(.vertical, space.tight ? 0:2)
                VStack(spacing:space.gap) {
                    if !space.scrollTogether { header }
                    ScrollView {
                        if space.scrollTogether { header }
                        grid
                    }
                }
                .onAppear {
                    if let lastPage, pages.contains(lastPage) {
                        reader.scrollTo(lastPage, anchor: .center)
                    }
                }
            }
            .padding(.horizontal,space.side)
            .padding(.vertical,space.inset)
        }
        .background(StoneBackdrop(skin: skin))
        .modifier(Beveled(metallic: true))
        .accessibilityAction(.escape) { perform(.back) }
    }

    private func title(_ page: String) -> String {
        let number = Int(String(page.reversed().prefix(while: \.isNumber).reversed())) ?? 1
        switch page {
        case "title": return language.ui("标题画面", "タイトル画面")
        case "tracks": return language.ui("音乐鉴赏", "音楽鑑賞")
        case "staffMenuBase": return language.ui("留言目录", "スタッフの部屋")
        case "extras": return language.ui("附加内容", "おまけ")
        case "album": return language.ui("图鉴", "CG 鑑賞")
        case "library": return language.ui("回想目录", "回想一覧")
        case "historyFrame": return language.ui("台词回看", "バックログ")
        case "galleryPending": return language.ui("未收录提示", "未回収のお知らせ")
        case "slots": return language.ui("存档画面", "セーブ画面")
        case "slotsLoad": return language.ui("读档画面", "ロード画面")
        case "settings1": return language.ui("声音设置", "音声設定")
        case "settings2": return language.ui("文字与演出设置", "文字・演出設定")
        case "settings3": return language.ui("其他设置", "その他の設定")
        case "inheritSave": return language.ui("存档继承", "セーブの引き継ぎ")
        case "standing_stageBase": return language.ui("立绘位置", "立ち絵の位置")
        case "standing_poseBase": return language.ui("立绘姿势", "ポーズ選択")
        case "standing_backgroundBase": return language.ui("立绘背景", "背景選択")
        case "standing_expressionBase": return language.ui("立绘表情", "表情選択")
        case _ where page.hasPrefix("launch"):
            return language.ui("启动选择 \(number < Int.max ? number + 1:number)", "起動選択 \(number < Int.max ? number + 1:number)")
        case "aboutSheet": return language.ui("作品信息", "作品情報")
        case "deskHelp": return language.ui("操作说明", "操作説明")
        case "guideSheet": return language.ui("说明书", "説明書")
        case "chronicleTips": return language.ui("攻略提示", "攻略ヒント")
        case _ where page.hasPrefix("splash"):
            return language.ui("开场 \(number)", "起動 \(number)")
        case _ where page.hasPrefix("staffMenuPage_"):
            if skin.staffMenu?.items.first(where: { $0.page == page })?.kind == .hint {
                return language.ui("操作提示", "操作のヒント")
            }
            return language.ui("制作组留言 \(number < Int.max ? number + 1:number)", "スタッフ便り \(number < Int.max ? number + 1:number)")
        case _ where page.hasPrefix("staff") || page.hasPrefix("credit"):
            return language.ui("制作人员 \(number)", "スタッフ \(number)")
        case _ where page.hasPrefix("speedSample"):
            return language.ui("文字示例 \(number)", "文字見本 \(number)")
        default: return skin.name(page, language.ui("图版 \(number)", "図版 \(number)"))
        }
    }

}

/// The manager and the art index occupy the actual safe window, unlike
/// settings which has a larger two-axis canvas. Keep Back pinned whenever
/// the list has room for a full touch target plus drag tolerance.
/// At 104pt, a centred row stays entirely exposed at ±8pt offset.
struct CollectionSpace {
    let size:CGSize
    init(_ size:CGSize) { self.size=size }
    var compact:Bool { size.width<360 }
    var scrollTogether:Bool { size.height<96 }
    var tight:Bool { size.height<118 }
    var side:CGFloat { min(12,max(0,(size.width-144)/2)) }
    var inset:CGFloat { min(12,max(0,(size.height-110)/2)) }
    var gap:CGFloat { min(6,max(0,size.height-104)) }
    var returnWidth:CGFloat { min(80,max(48,size.width*0.32)) }
    var commandWidth:CGFloat { min(100,max(44,size.width-returnWidth-8)) }
    var column:CGFloat { max(44,min(144,size.width-2*side)) }
    var cardWidth:CGFloat { compact ? max(44,size.width-8):min(640,size.width*0.86) }
    var cardInset:CGFloat { compact ? 6:15 }
}
