import SwiftUI

@MainActor
struct ClassicFiles: View {
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin
    @State private var replacing: Int?

    private var write: Bool { shelf.engine != nil && shelf.classicWrite }

    var body: some View {
        GeometryReader { geo in
            let columns = max(1, min(3, Int(geo.size.width / 290)))
            let columnWidth = (geo.size.width - CGFloat(8 + 3 * columns)) / CGFloat(columns)
            let height = (columnWidth * 0.259).clamped(to: 82 ... 126)
            ZStack {
                paper.ignoresSafeArea()
                VStack(spacing: 4) {
                    header(compact: geo.size.width < 515)
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: columns),
                                  spacing: 3) {
                            ForEach(1 ... 18, id: \.self) { number in
                                tile(number, height: height)
                            }
                        }
                        .padding(.horizontal, 4).padding(.bottom, 8)
                    }
                }
            }
        }
        .confirmationDialog("覆盖这个存档？", isPresented: Binding(get: { replacing != nil }, set: {
            if !$0 { replacing = nil }
        }), titleVisibility: .visible, presenting: replacing) { slot in
            Button("覆盖存档 \(slot)", role: .destructive) { shelf.save(slot) }
            Button("取消", role: .cancel) { }
        }
    }

    private var paper: some View {
        ZStack {
            Antique.ivory
            if let image = skin.paper { Image(uiImage: image).resizable(resizingMode: .tile) }
        }
    }

    @ViewBuilder
    private func header(compact: Bool) -> some View {
        HStack(spacing: 5) {
            Text(write ? "Save" : "Load")
                .font(.custom("TimesNewRomanPS-BoldItalicMT", fixedSize: compact ? 23 : 30))
                .foregroundColor(Antique.ivory)
                .shadow(color: .black, radius: 0.6, x: 1, y: 1)
                .frame(width: compact ? 70 : 129, height: 38)
                .background(BrassBackdrop(skin: skin))
                .modifier(Beveled(metallic: true))
            if !compact {
                Text(write ? "请选择存档位置" : "请选择要读取的进度")
                    .font(Antique.type(16))
                    .foregroundColor(Antique.ivory).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 7).frame(maxWidth: .infinity, minHeight: 40)
                    .background(Antique.indigo)
                    .modifier(Beveled(metallic: true, inset: true))
            } else { Spacer(minLength: 0) }
            if shelf.engine != nil {
                Button(write ? "切换读取" : "切换存档") { shelf.classicWrite.toggle() }
                    .buttonStyle(SlateButtonStyle()).frame(maxWidth: 100)
            }
            if shelf.slots[0] != nil && !write {
                Button("自动档") { shelf.load(0) }
                    .buttonStyle(SlateButtonStyle()).frame(maxWidth: 87)
                    .accessibilityIdentifier("load-0")
            }
            Button("返回") { shelf.closePanel() }.buttonStyle(SlateButtonStyle()).frame(maxWidth: 82)
                .accessibilityIdentifier("panel-done")
        }
        .padding(.horizontal, 7).padding(.top, 3)
    }

    private func tile(_ slot: Int, height: CGFloat) -> some View {
        let record = shelf.slots[slot]
        let number = String(format: "%02d", slot)
        let instant = record?.timestamp.formatted(.dateTime.month().day().hour().minute()) ?? "　"
        return Button {
            if write {
                if record == nil { shelf.save(slot) }
                else { replacing = slot }
            } else if record != nil { shelf.load(slot) }
        } label: {
            HStack(spacing: 1) {
                ClassicThumbnail(entry: record)
                    .frame(width: height * 1.28)
                    .clipped().modifier(Beveled(metallic: true, inset: true))
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("No. \(number)").font(.system(size: 13, weight: .bold, design: .serif))
                        Spacer(minLength: 1)
                        Text(instant).font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .foregroundColor(.white).shadow(color: .black, radius: 0.7, x: 1, y: 1)
                    .padding(.horizontal, 6).frame(height: 24)
                    .background(BrassBackdrop(skin: skin))
                    .modifier(Beveled(metallic: true))
                    details(record)
                }
            }
            .padding(3).frame(height: height)
            .background(Antique.bronze).modifier(Beveled(metallic: true))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!write && record == nil)
        .accessibilityIdentifier((write ? "save-" : "load-") + String(slot))
    }

    private func details(_ entry: Bookmark?) -> some View {
        let line = shelf.index?.line(entry?.cursor.lineID)
        let title = shelf.index?.scene(entry?.cursor.lineID)?.title(in: shelf.prefs.subtitles)
        return VStack(alignment: .leading, spacing: 3) {
            Text(title ?? entry?.title ?? "空白存档")
                .font(Antique.type(14)).lineLimit(1)
                .foregroundColor(entry == nil ? Antique.highlight.opacity(0.68) : Antique.ivory)
            if let entry {
                Text(line?.primary(in: shelf.prefs.subtitles) ?? entry.preview)
                    .font(.system(size: 12))
                    .lineLimit(2).foregroundColor(.white)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
            ZStack {
                Antique.indigo
                if let image = skin.slate {
                    Image(uiImage: image).resizable()
                }
            }
        )
    }
}

@MainActor
private struct ClassicThumbnail: View {
    @EnvironmentObject private var shelf: Shelf
    let entry: Bookmark?
    @State private var frame: UIImage?

    var body: some View {
        let line = shelf.index?.line(entry?.cursor.lineID)
        let spec = FrameSpec(line, flags: entry?.cursor.flags ?? [:])
        return ZStack {
            Color(red: 0.34, green: 0.40, blue: 0.42)
            if let frame {
                Image(uiImage: frame).resizable().scaledToFit()
            } else if line != nil {
                NightSky(centerMoon: true)
            }
        }
        .task(id: spec) {
            guard let paths = shelf.paths, line != nil else {
                frame = nil
                return
            }
            let image = await Compositor.shared.frame(spec, media: paths, thumbnail: true)
            if !Task.isCancelled { frame = image }
        }
        .accessibilityHidden(true)
    }
}
