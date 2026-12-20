import SwiftUI
import UIKit

/// Static text plates never move with their texture. Split into visible rows or columns,
/// accounting for paired punctuation, combined emoji and author-specified line breaks.
struct SubtitlePages {
    struct Row {
        let text: String
        let secondary: Bool
    }

    let pages: [[Row]]
    let point: CGFloat
    let step: CGFloat
    let cross: CGFloat
    let vertical: Bool
    let size: CGSize

    var lengths: [Int] { pages.map { $0.reduce(0) { $0 + $1.text.count } } }

    init(line: Dialogue, style: Preferences, size: CGSize, vertical: Bool, compact: Bool) {
        self.size = size
        self.vertical = vertical
        let pts = max(15, min(32, CGFloat(style.textSize) * (compact ? 0.88 : 1)))
        point = pts
        let font = UIFont.systemFont(ofSize: pts)
        let advance = ceil(pts * 1.065)
        let limit = vertical ? max(1, Int((size.width - 2) / (pts * 1.13))) :
            max(1, Int(size.height / (font.lineHeight + 1)))
        cross = (vertical ? size.width : size.height) / CGFloat(limit)
        step = advance
        let cells = max(1, Int((size.height - 19) / advance))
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
                if end < chars.count && chars[end] != "\n" && end - start > 1 {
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
    @GestureState private var displacement: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let line = shelf.line {
            let token = shelf.page
            let layout = SubtitlePages(line: line, style: shelf.prefs, size: size,
                                       vertical: vertical, compact: compact)
            let lengths = layout.lengths
            let page = shelf.subpage.clamped(to: 0...(layout.pages.count-1))
            let lines = layout.pages[page]
            let under = max(0,page - 1)
            let over = min(layout.pages.count - 1, page + 1)
            let motion = !reduceMotion && !shelf.prefs.reducedMotion
            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    ForEach(under...over, id: \.self) { i in
                        glyphs(layout, lines: layout.pages[i])
                            .frame(width:size.width,height:size.height)
                            .offset(y: CGFloat(i-page)*size.height + (motion ? displacement : 0))
                    }
                }
                .frame(width:size.width,height:size.height)
                .clipped()
                .animation(motion ? .easeOut(duration:0.14) : nil, value:page)
                if lengths.count > 1 {
                    Text((page > 0 ? "↓ " : "") + "\(page+1)/\(lengths.count)" + (page < over ? " ↑" : ""))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundColor(Antique.gilt)
                        .padding(.horizontal, 2)
                        .background(Antique.night.opacity(0.84))
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onTapGesture { shelf.show(.history) }
            .gesture(DragGesture(minimumDistance: 10)
                .updating($displacement) { event, current, _ in
                    let dy = event.translation.height
                    guard abs(dy) > abs(event.translation.width),
                          (dy < 0 && page < over) || (dy > 0 && page > 0) else { return }
                    current = dy.clamped(to: -size.height...size.height)
                }
                .onEnded { event in
                    let dy = event.translation.height
                    if abs(dy) > abs(event.translation.width) && abs(dy) >= min(28,size.height * 0.28) {
                        shelf.browseText(dy < 0 ? 1 : -1)
                    }
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(lines.map(\.text).joined())
            .accessibilityHint("轻点查看全屏台词")
            .accessibilityIdentifier(identifier)
            .accessibilityValue(lengths.count > 1 ? "第\(page+1)页，共\(lengths.count)页" : "")
            .accessibilityAction(named:"上页") { shelf.previousPage() }
            .accessibilityAction(named:"下页") { shelf.advance() }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { shelf.show(.history) }
            .onAppear { shelf.trackTextPages(lengths, for: token) }
            .onChange(of: lengths) { new in shelf.trackTextPages(new, for: token) }
            .onChange(of: token) { new in shelf.trackTextPages(lengths, for: new) }
        }
    }

    private func glyphs(_ layout: SubtitlePages, lines: [SubtitlePages.Row]) -> some View {
        Canvas { context, _ in
            for (rowIndex, row) in lines.enumerated() {
                let tint = row.secondary ? Antique.ivory : Color.white
                if vertical {
                    let x = size.width - (CGFloat(rowIndex) + 0.5) * layout.cross
                    for (i, char) in row.text.enumerated() {
                        let glyph = SubtitlePages.punctuation[char] ?? String(char)
                        let text = Text(glyph).font(.system(size: layout.point, design: .serif))
                            .foregroundColor(tint)
                        let y = (CGFloat(i) + 0.5) * layout.step + 2
                        context.draw(text, at: CGPoint(x: x, y: y), anchor: .center)
                    }
                } else {
                    let offset = (size.height - layout.cross * CGFloat(lines.count)) / 2
                    let y = offset + (CGFloat(rowIndex) + 0.5) * layout.cross
                    let text = Text(row.text).font(.system(size: layout.point)).foregroundColor(tint)
                    context.draw(text, at: CGPoint(x: 1, y: y), anchor: .leading)
                }
            }
        }
        .shadow(color: .black, radius: 0.65, x: 0.8, y: 1)
    }
}
