import SwiftUI
import UIKit

extension Preferences {
    func dialogueTypeface(_ size: CGFloat) -> UIFont {
        let weight: UIFont.Weight = bold ? .bold : .regular
        let base = UIFont.systemFont(ofSize:size,weight:weight)
        if font == .song, let song=UIFont(name:bold ? "SongtiSC-Bold":"SongtiSC-Regular",size:size) {
            return song
        }
        let design:UIFontDescriptor.SystemDesign
        switch font {
        case .hei: return base
        case .song: design = .serif
        case .rounded: design = .rounded
        }
        return base.fontDescriptor.withDesign(design).map { UIFont(descriptor:$0,size:size) } ?? base
    }
}

/// Static text plates never move with their texture. Split into visible rows or columns,
/// accounting for paired punctuation, combined emoji and author-specified line breaks.
struct SubtitlePages {
    struct Row {
        let text: String
        let secondary: Bool
    }

    let pages: [[Row]]
    let point: CGFloat
    let grid: SubtitleColumnGrid
    let horizontal: SubtitleRowGrid
    let vertical: Bool
    let size: CGSize

    var lengths: [Int] { pages.map { $0.reduce(0) { $0 + $1.text.count } } }

    init(line: Dialogue, style: Preferences, size: CGSize, vertical: Bool, compact: Bool) {
        self.size = size
        self.vertical = vertical
        let pts = max(15, min(32, CGFloat(style.textSize) * (compact ? 0.88 : 1)))
        point = pts
        let font = style.dialogueTypeface(pts)
        let grid = SubtitleColumnGrid(size:size,point:pts)
        self.grid = grid
        let horizontal = SubtitleRowGrid(height:size.height, lineHeight:font.lineHeight)
        self.horizontal = horizontal
        let limit = vertical ? grid.columns : horizontal.rows
        let cells = grid.cells
        var rows: [Row] = []
        func add(_ string: String, secondary: Bool) {
            let chars = Array(string)
            var start = 0
            let width = max(1, size.width - 54)
            while start < chars.count {
                var end = start
                var total: CGFloat = 0
                while end < chars.count && chars[end] != "\n" {
                    if vertical {
                        if end - start == cells { break }
                    } else {
                        let glyph = String(chars[end]) as NSString
                        let next = glyph.size(withAttributes: [.font: font]).width
                        if total + next > width && end > start { break }
                        total += next
                    }
                    end += 1
                }
                if vertical {
                    end = SubtitleColumnGrid.breakBefore(end, start:start, in:chars)
                } else if end < chars.count && chars[end] != "\n" && end - start > 1 {
                    while end - start > 1 &&
                        ("，。？！；：、」』）》】〕…!?,.:;)]".contains(chars[end]) ||
                         "「『（《【〔([".contains(chars[end-1])) {
                        end -= 1
                    }
                }
                rows.append(Row(text: String(chars[start..<end]), secondary: secondary))
                start = end
                if start < chars.count && chars[start] == "\n" { start += 1 }
            }
        }
        add(line.primary(in: style.subtitles), secondary: false)
        if let other = line.secondary(in: style.subtitles) { add(other, secondary: true) }
        var result = [[Row]]()
        for i in stride(from: 0, to: rows.count, by: limit) {
            result.append(Array(rows[i..<min(rows.count, i + limit)]))
        }
        pages = result.isEmpty ? [[]] : result
    }

    static let punctuation: [Character: String] = [
        "「":"﹁", "」":"﹂", "『":"﹃", "』":"﹄", "（":"︵", "）":"︶",
        "【":"︻", "】":"︼", "《":"︽", "》":"︾", "…":"︙", "—":"︱",
        "，":"︐", "。":"︒", "、":"︑", "：":"︓", "！":"︕", "？":"︖",
    ]
}

@MainActor
struct TextPlate: View {
    @EnvironmentObject private var shelf: Shelf
    let size: CGSize
    let vertical: Bool
    let compact: Bool
    let identifier: String
    var alignTop = false
    var swipeRegion: SwipeRegion? = nil
    private struct PageAssignment: Equatable {
        let token: UUID
        let lengths: [Int]
    }

    @GestureState private var displacement: CGFloat = 0
    @State private var shown = Int.max
    private struct Reveal: Equatable {
        let token:UUID
        let page:Int
        let interval:Double
        let skip:Bool
        let count:Int
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let line = shelf.line {
            let token = shelf.page
            let layout = SubtitlePages(line: line, style: shelf.prefs, size: size,
                                       vertical: vertical, compact: compact)
            let metrics = PageAssignment(token:token,lengths:layout.lengths)
            let page = shelf.subpage.clamped(to: 0...(layout.pages.count-1))
            let reveal=Reveal(token:token,page:page,interval:shelf.prefs.typeDelay/shelf.prefs.playbackRate,
                              skip:shelf.revealNow || shelf.pace == .skip || reduceMotion || shelf.prefs.reducedMotion,
                              count:layout.lengths[page])
            content(layout, page: page)
                .task(id:reveal) { await revealCharacters(reveal) }
                .onAppear { shelf.trackTextPages(metrics.lengths, for: metrics.token) }
                .onChange(of: metrics) { new in shelf.trackTextPages(new.lengths, for: new.token) }
        }
    }

    private func revealCharacters(_ data:Reveal) async {
        if data.skip || data.interval <= 0 || data.count<=1 {
            shown=Int.max
            shelf.setRevealDeadline(0,token:data.token,part:data.page)
            return
        }
        let now=ProcessInfo.processInfo.systemUptime
        let seconds=data.interval/1000
        shelf.setRevealDeadline(seconds*Double(data.count-1),token:data.token,part:data.page)
        // Coalesce characters below one redraw interval. Stop scheduling work as
        // soon as the line is visible, including on fast taps and interruptions.
        while !Task.isCancelled {
            let elapsed=max(0,ProcessInfo.processInfo.systemUptime-now)
            let amount=min(data.count,1+Int(elapsed/seconds))
            shown=amount
            if amount == data.count { return }
            let wait=max(1.0/60.0,Double(amount)*seconds-elapsed)
            do { try await Task.sleep(nanoseconds:UInt64(wait*1_000_000_000)) } catch { return }
        }
    }

    private func content(_ layout: SubtitlePages, page: Int) -> some View {
        let count = layout.pages.count
        let value = count > 1 ? "第\(page+1)页，共\(count)页" : ""
        let words = layout.pages[page].map(\.text).joined()
        return stack(layout, page:page)
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onTapGesture { shelf.show(.history) }
            .gesture(slide(page, count:count))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(words))
            .accessibilityHint("轻点查看全屏台词")
            .accessibilityIdentifier(identifier)
            .accessibilityValue(Text(value))
            .accessibilityAction(named:Text("上页")) { shelf.previousPage() }
            .accessibilityAction(named:Text("下页")) { shelf.advance() }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { shelf.show(.history) }
    }

    private func slide(_ page: Int, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($displacement) { event, current, _ in
                guard swipeRegion?.accepts(event.startLocation) != false else { return }
                let dy: CGFloat = event.translation.height
                guard abs(dy) > abs(event.translation.width) else { return }
                if dy < 0 && page+1 >= count { return }
                if dy > 0 && page == 0 { return }
                current = max(-size.height,min(size.height,dy))
            }
            .onEnded { event in
                guard swipeRegion?.accepts(event.startLocation) != false else { return }
                let dy: CGFloat = event.translation.height
                let dx = event.translation.width
                if shelf.prefs.swipes && abs(dx) >= 32 && abs(dx) > abs(dy) * 1.35 {
                    if dx < 0 { shelf.advance() } else { shelf.previousPage() }
                } else if abs(dy) > abs(dx) && abs(dy) >= min(28,size.height * 0.28) {
                    shelf.browseText(dy < 0 ? 1 : -1)
                }
            }
    }

    private func stack(_ layout: SubtitlePages, page: Int) -> some View {
        let count = layout.pages.count
        let visible = Array(max(0,page-1)...min(count-1,page+1))
        let motion = !reduceMotion && !shelf.prefs.reducedMotion
        let shift: CGFloat = motion ? displacement : 0
        let animation: Animation? = motion ? .easeOut(duration:0.14) : nil
        return ZStack(alignment:.bottomTrailing) {
            ZStack {
                ForEach(visible, id: \.self) { i in
                    let y: CGFloat = CGFloat(i - page) * size.height + shift
                    glyphs(layout, lines:layout.pages[i],visibleCount:i==page ? shown : Int.max)
                        .frame(width:size.width,height:size.height)
                        .offset(y: y)
                }
            }
            .frame(width:size.width,height:size.height)
            .clipped()
            .animation(animation, value:page)
            if count > 1 { indicator(page, count:count) }
        }
    }

    private func indicator(_ page: Int, count: Int) -> some View {
        let back = page > 0 ? "↓ " : ""
        let more = page < count-1 ? " ↑" : ""
        return Text("\(back)\(page+1)/\(count)\(more)")
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundColor(Antique.gilt)
            .padding(.horizontal, 2)
            .background(Antique.night.opacity(0.84))
            .allowsHitTesting(false)
    }

    private func glyphs(_ layout: SubtitlePages, lines: [SubtitlePages.Row], visibleCount:Int) -> some View {
        let font=Font(shelf.prefs.dialogueTypeface(layout.point))
        return Canvas { context, _ in
            var remaining=visibleCount
            for (rowIndex, row) in lines.enumerated() {
                if remaining==0 { break }
                let visible=String(row.text.prefix(remaining))
                remaining -= visible.count
                let tint = row.secondary ? Antique.ivory : Color.white
                if vertical {
                    for (i, char) in visible.enumerated() {
                        let glyph = SubtitlePages.punctuation[char] ?? String(char)
                        let text = Text(glyph).font(font)
                            .foregroundColor(tint)
                        let center = layout.grid.center(column:rowIndex, row:i)
                        context.draw(text, at:center, anchor:.center)
                    }
                } else {
                    let y = layout.horizontal.center(rowIndex, count:lines.count, alignTop:alignTop)
                    let text = Text(visible).font(font).foregroundColor(tint)
                    context.draw(text, at: CGPoint(x: 1, y: y), anchor: .leading)
                }
            }
        }
        .shadow(color: .black, radius: 0.65, x: 0.8, y: 1)
    }
}
