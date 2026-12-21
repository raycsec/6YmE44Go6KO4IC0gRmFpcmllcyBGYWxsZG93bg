import SwiftUI

extension ReaderPanel {
    var title: String {
        switch self {
        case .library: return "章节目录"
        case .bookmarks: return "存档与读取"
        case .settings: return "设置"
        case .history: return "历史记录"
        case .speakers: return "角色配音"
        case .menu: return "阅读菜单"
        case .works: return "本机作品"
        case .chronicle: return "年代记"
        case .manage: return "资源管理"
        case .gallery: return "图鉴"
        case .music: return "音乐鉴赏"
        case .credits: return "制作人员"
        }
    }
}

@MainActor
struct ReaderSheet: View {
    @EnvironmentObject private var shelf: Shelf
    let panel: ReaderPanel

    var body: some View {
        NavigationStack {
            destination
                .navigationTitle(panel.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { shelf.closePanel() }
                            .accessibilityIdentifier("panel-done")
                    }
                }
                .toolbarBackground(Steel.ink, for: .navigationBar)
        }
        .tint(Steel.scarlet)
    }

    @ViewBuilder
    private var destination: some View {
        switch panel {
        case .menu: MenuPanel()
        case .bookmarks: BookmarkPanel()
        case .library: ChapterPanel()
        case .history: HistoryPanel()
        case .settings: PreferencesPanel()
        case .speakers: SpeakerPanel()
        case .works: WorkPicker()
        case .chronicle, .manage, .gallery, .music, .credits: EmptyView()
        }
    }
}

@MainActor
private struct WorkPicker: View {
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        List {
            if let paths = shelf.paths {
                Section {
                    ForEach(paths.catalog.works) { item in
                        Button {
                            shelf.selectWork(item.id)
                        } label: {
                            HStack(spacing: 14) {
                                Crest().frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.title).font(.headline).foregroundColor(Steel.ivory)
                                    Text("\(item.chapterCount) 章  ·  \(item.id)")
                                        .font(.caption).foregroundColor(Steel.silver)
                                        .lineLimit(2)
                                }
                                Spacer()
                                if item.id == paths.catalog.selected {
                                    Image(systemName: "checkmark").foregroundColor(Steel.gold)
                                }
                            }.padding(.vertical, 5).contentShape(Rectangle())
                        }
                    }
                    if paths.hasLooseStory {
                        Button {
                            shelf.selectWork(nil)
                        } label: {
                            Label("打开本机 Content 文件夹", systemImage: "folder")
                                .frame(minHeight: 44)
                        }
                    }
                } footer: {
                    Text("每部作品单独保存进度、阅读设置和人声音调。完整资源包只替换相同作品 ID 的内容。")
                }
                .listRowBackground(Steel.panel)
            }
        }.scrollContentBackground(.hidden).background(Steel.ink)
    }
}

@MainActor
private struct MenuPanel: View {
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        List {
            if let scene = shelf.scene {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(text: scene.id.uppercased())
                        Text(scene.title(in: shelf.prefs.subtitles)).font(.title3.weight(.semibold))
                        Text(shelf.line?.zh ?? "").font(.callout).foregroundColor(Steel.silver)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 8)
                }
                .listRowBackground(Steel.panel)
            }
            Section {
                NavigationLink {
                    ChapterPanel().navigationTitle("章节目录")
                } label: { Label("章节目录", systemImage: "list.bullet") }
                NavigationLink {
                    if let skin = shelf.classic {
                        ClassicFiles(skin: skin).navigationTitle("存档与读取")
                    } else {
                        BookmarkPanel().navigationTitle("存档与读取")
                    }
                } label: { Label("存档与读取", systemImage: "bookmark") }
                .accessibilityIdentifier("menu-saves")
                NavigationLink {
                    HistoryPanel().navigationTitle("历史记录")
                } label: { Label("历史记录", systemImage: "clock.arrow.circlepath") }
                if shelf.index?.speakers.isEmpty == false {
                    NavigationLink {
                        SpeakerPanel().navigationTitle("角色配音")
                    } label: { Label("角色配音", systemImage: "waveform") }
                }
                NavigationLink {
                    PreferencesPanel().navigationTitle("设置")
                } label: { Label("设置", systemImage: "slider.horizontal.3") }
                .accessibilityIdentifier("menu-settings")
            }
            .listRowBackground(Steel.panel)
            Section {
                Button {
                    shelf.returnHome()
                } label: {
                    Label("保存进度并返回标题", systemImage: "house")
                }
                .accessibilityIdentifier("return-title")
            }
            .listRowBackground(Steel.panel)
        }
        .scrollContentBackground(.hidden).background(Steel.ink)
    }
}

@MainActor
private struct ChapterPanel: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var search = ""
    @State private var unreadOnly = false
    @State private var pending: SceneBook?

    private var chapters: [SceneBook] {
        guard let index = shelf.index else { return [] }
        return index.story.scenes.filter { scene in
            let matches = search.isEmpty || scene.title.localizedCaseInsensitiveContains(search)
                || scene.id.localizedCaseInsensitiveContains(search)
            return matches && (!unreadOnly || scene.lines.contains { !shelf.visited.contains($0.id) })
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                Text("从目录进入将从本章起点开始，分支条件恢复初始值。要延续原选择，请读取存档。")
                    .font(.footnote).foregroundColor(Steel.silver)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("仅显示未读完的章节", isOn: $unreadOnly)
                    .font(.callout)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 156, maximum: 290), spacing: 10)],
                          alignment: .leading, spacing: 10) {
                    ForEach(chapters) { scene in
                        chapterCard(scene)
                    }
                }
                if chapters.isEmpty {
                    Text("没有匹配的章节").font(.callout).foregroundColor(Steel.silver)
                }
            }.padding(16)
        }
        .background(Steel.ink)
        .searchable(text: $search, prompt: "章节名称或编号")
        .confirmationDialog("从本章重新开始？", isPresented: Binding(get: { pending != nil }, set: {
            if !$0 { pending = nil }
        }), titleVisibility: .visible, presenting: pending) { chapter in
            Button("进入本章") { shelf.beginChapter(chapter) }
            Button("取消", role: .cancel) { }
        } message: { _ in
            Text("自动存档将更新到新的位置，手动存档保留。")
        }
    }

    private func chapterCard(_ scene: SceneBook) -> some View {
        let read = scene.lines.reduce(0) { $0 + (shelf.visited.contains($1.id) ? 1 : 0) }
        let total = scene.lines.count
        let here = scene.id == shelf.scene?.id
        return Button {
            if shelf.engine != nil || shelf.slots[0] != nil { pending = scene }
            else { shelf.beginChapter(scene) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Eyebrow(text: scene.id.uppercased())
                    Spacer()
                    if here {
                        Image(systemName: "book.fill").foregroundColor(Steel.scarlet)
                    } else if read == total && total > 0 {
                        Image(systemName: "checkmark").foregroundColor(Steel.gold)
                    }
                }
                Text(scene.title(in: shelf.prefs.subtitles)).font(.system(size: 15, weight: .medium))
                    .foregroundColor(Steel.ivory)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                ProgressView(value: Double(read), total: Double(max(1, total)))
                    .tint(here ? Steel.scarlet : Steel.gold)
                if scene.included {
                    Text("已读 \(read) / \(total)").font(.caption2.monospacedDigit()).foregroundColor(Steel.silver)
                } else {
                    Text("未收录").font(.caption2).foregroundColor(Steel.gold)
                }
            }
            .padding(13)
            .modifier(PanelSurface(active: here))
        }
        .buttonStyle(.plain)
        .disabled(!scene.included)
        .opacity(scene.included ? 1 : 0.62)
    }
}

@MainActor
private struct BookmarkPanel: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var overwrite: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let automatic = shelf.slots[0] {
                    card(0, entry: automatic)
                }
                Eyebrow(text: "手动存档")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 222), spacing: 10)], spacing: 10) {
                    ForEach(1 ... 12, id: \.self) { number in
                        card(number, entry: shelf.slots[number])
                    }
                }
            }
            .padding(16)
        }
        .background(Steel.ink)
        .confirmationDialog("覆盖这个存档？", isPresented: Binding(get: { overwrite != nil }, set: {
            if !$0 { overwrite = nil }
        }), titleVisibility: .visible, presenting: overwrite) { number in
            Button("覆盖存档 \(number)", role: .destructive) { shelf.save(number) }
            Button("取消", role: .cancel) { }
        }
    }

    private func card(_ number: Int, entry: Bookmark?) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Eyebrow(text: number == 0 ? "自动存档" : String(format: "%02d", number))
                Spacer()
                if let entry {
                    Text(entry.timestamp.formatted(.dateTime.month().day().hour().minute()))
                        .font(.caption2.monospacedDigit()).foregroundColor(Steel.silver)
                }
            }
            Text(entry?.title ?? "空白存档")
                .lineLimit(1).font(.headline)
                .foregroundColor(entry == nil ? Steel.silver : Steel.ivory)
            Text(entry?.preview ?? " ")
                .font(.footnote).foregroundColor(Steel.silver)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
            if entry != nil || shelf.engine != nil {
                HStack {
                    if entry != nil {
                        ValueButton(title: "读取", icon: "play.fill", primary: number == 0) {
                            shelf.load(number)
                        }
                        .accessibilityIdentifier("load-\(number)")
                    }
                    if number != 0 && shelf.engine != nil {
                        ValueButton(title: "保存", icon: "square.and.arrow.down") {
                            if entry == nil { shelf.save(number) }
                            else { overwrite = number }
                        }
                        .accessibilityIdentifier("save-\(number)")
                    }
                }
            }
        }
        .padding(15).modifier(PanelSurface(active: number == 0))
    }
}

@MainActor
private struct HistoryPanel: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var jumping: Int?

    var body: some View {
        let history = shelf.engine?.trail ?? []
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if history.isEmpty && shelf.line == nil {
                        Text("还没有上一句。")
                            .font(.callout).foregroundColor(Steel.silver)
                            .frame(maxWidth: .infinity).padding(24)
                    }
                    ForEach(history.indices, id: \.self) { pos in
                        if history[pos].choiceLabels != nil {
                            Button("回到选项") { jumping = pos }
                        } else if let line = shelf.index?.line(history[pos].lineID) {
                            item(line, at: pos)
                        }
                    }
                    if let line = shelf.line { item(line, at: nil) }
                    Color.clear.frame(height: 1).id("last")
                }
                .padding(16)
            }
            .background(Steel.ink)
            .onAppear { proxy.scrollTo("last", anchor: .bottom) }
        }
        .confirmationDialog("回到这句对话？", isPresented: Binding(get: { jumping != nil }, set: {
            if !$0 { jumping = nil }
        }), titleVisibility: .visible, presenting: jumping) { position in
            Button("确认回到这里") { shelf.rewind(position) }
            Button("取消", role: .cancel) { }
        } message: { _ in
            Text("将恢复到当时的分支状态，之后的阅读历史会从此处重写。")
        }
    }

    private func item(_ line: Dialogue, at pos: Int?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(line.speaker(in: shelf.prefs.subtitles).clean ?? "旁白")
                    .font(.headline).foregroundColor(Steel.gold)
                Spacer()
                if line.voice?.clean != nil {
                    ToolButton(icon: "speaker.wave.2", label: "重听") { shelf.replay(line) }
                }
                if let pos {
                    ToolButton(icon: "arrow.uturn.backward", label: "回到此处") { jumping = pos }
                } else { Text("当前").foregroundColor(Steel.gold) }
            }
            Text(line.primary(in: shelf.prefs.subtitles))
                .font(.system(size: 17, design: .serif)).lineSpacing(4)
                .foregroundColor(Steel.ivory)
            if let secondary = line.secondary(in: shelf.prefs.subtitles) {
                Text(secondary).font(.callout).foregroundColor(Steel.silver)
            }
            if line.id == shelf.spokenID && shelf.previewing, let status = shelf.playbackNote {
                Text(status).font(.caption).foregroundColor(Steel.silver)
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 10)
        .modifier(PanelSurface(active: line.id == shelf.spokenID && shelf.previewing))
    }
}
