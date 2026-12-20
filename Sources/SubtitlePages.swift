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
        let cells = max(1, Int((size.height - 13) / advance))
        var rows: [Row] = []
        func add(_ string: String, secondary: Bool) {
            let chars = Array(string)
            var start = 0
            let width = max(1, size.width - 27)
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

    var body: some View {
        if let line = shelf.line {
            let token = shelf.page
            let layout = SubtitlePages(line: line, style: shelf.prefs, size: size,
                                       vertical: vertical, compact: compact)
            let lengths = layout.lengths
            let page = shelf.subpage.clamped(to: 0...(layout.pages.count-1))
            let lines = layout.pages[page]
            ZStack(alignment: .bottomTrailing) {
                Canvas { context, _ in
                    for (rowIndex, row) in lines.enumerated() {
                        let tint = row.secondary ? Antique.ivory : Color.white
                        if vertical {
                            let x = size.width - (CGFloat(rowIndex) + 0.5) * layout.cross
                            for (i, char) in row.text.enumerated() {
                                let glyph = SubtitlePages.punctuation[char] ?? String(char)
                                let text = Text(glyph).font(.system(size: layout.point, design: .serif))
                                    .foregroundColor(tint)
                                let y = (CGFloat(i) + 0.5) * layout.step + 1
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
                if lengths.count > 1 {
                    Text("\(page+1)/\(lengths.count)").font(.system(size: 10).monospacedDigit())
                        .foregroundColor(Antique.gilt)
                        .padding(.horizontal, 1)
                        .background(Antique.night.opacity(0.72))
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onTapGesture { shelf.show(.history) }
            .gesture(DragGesture(minimumDistance: 20).onEnded { event in
                if abs(event.translation.height) > 24 {
                    shelf.browseText(event.translation.height < 0 ? 1 : -1)
                }
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(lines.map(\.text).joined())
            .accessibilityHint("轻点查看全屏台词")
            .accessibilityIdentifier("history")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { shelf.show(.history) }
            .onAppear { shelf.trackTextPages(lengths, for: token) }
            .onChange(of: lengths) { new in shelf.trackTextPages(new, for: token) }
            .onChange(of: token) { new in shelf.trackTextPages(lengths, for: new) }
        }
    }
}
