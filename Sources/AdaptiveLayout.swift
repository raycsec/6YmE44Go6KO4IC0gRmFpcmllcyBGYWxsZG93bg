/// Points are in the safe area. Original image coordinates are always 1280 x 720.
/// Hit targets are independent of the artwork displayed inside them.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum ReaderPanel: String, Identifiable {
    case library, bookmarks, settings, history, speakers, menu, works, chronicle, manage, gallery, music, credits
    var id: String { rawValue }
}

/// Remember how each panel was reached. A direct action, such as loading a
/// save or rewinding to a line, replaces the route and closes all panels.
struct ReaderPanels {
    private var stack: [ReaderPanel] = []
    var current: ReaderPanel? { stack.last }
    var containsMenu: Bool { stack.contains(.menu) }
    mutating func open(_ destination: ReaderPanel) {
        if let index = stack.firstIndex(of:destination) {
            stack.removeSubrange((index + 1)..<stack.endIndex)
        } else {
            stack.append(destination)
        }
    }
    mutating func back() { _ = stack.popLast() }
    mutating func dismiss() { stack.removeAll(keepingCapacity:true) }
}

/// A protected Home swipe can still reach the game recognizer. Also guard
/// the physical short edges when iPadOS hosts a rotated landscape view in
/// a tall window. Ordinary taps are unaffected.
struct SwipeRegion {
    let viewport: CGSize
    let frame: CGRect
    init(_ frame: CGRect, in viewport: CGSize) {
        self.frame = frame
        self.viewport = viewport
    }

    func accepts(_ local: CGPoint) -> Bool {
        let x = frame.minX + local.x
        let y = frame.minY + local.y
        let inset = min(20, viewport.height * 0.045)
        return x >= inset && x <= viewport.width - inset && y <= viewport.height - inset && y >= 0
    }
}

/// Text stays in spoken order. A column fills from its top edge, then the
/// next column starts on the right, even when the rail is on the left.
struct SubtitleColumnGrid {
    let columns: Int
    let cells: Int
    let pitch: CGFloat
    let advance: CGFloat

    init(size: CGSize, point: CGFloat) {
        let font = max(1, point)
        columns = max(1, Int((size.width - 2) / (font * 1.09)))
        // Keep leftover space on the right. A single column stays at the same
        // left inset as a full page, including when the rail changes sides.
        pitch = min(font * 1.09, max(1, size.width - 2) / CGFloat(columns))
        advance = ceil(font * 1.065)
        cells = max(1, Int((size.height - 19) / advance))
    }

    func center(column: Int, row: Int) -> CGPoint {
        CGPoint(x: 1 + (CGFloat(column) + 0.5) * pitch,
                y: 2 + (CGFloat(row) + 0.5) * advance)
    }

    static func breakBefore(_ end: Int, start: Int, in text: [Character]) -> Int {
        guard end < text.count, text[end] != "\n" else { return end }
        var boundary = end
        while boundary - start > 1 {
            let next = text[boundary], previous = text[boundary - 1]
            let splitDash = next == "—" && previous == "—"
            let opener = "「『（《【〔([“‘〈".contains(previous)
            let closer = "，。？！；：、」』）》】〕…!?,.:;)]”’〉".contains(next)
            if !splitDash && !opener && !closer { break }
            boundary -= 1
        }
        return boundary
    }
}

/// Index the horizontal subtitle rows from one stable baseline. On tablets
/// a short page begins at the top of the lower margin. The optional overlay
/// keeps its original vertical centering.
struct SubtitleRowGrid {
    let rows: Int
    private let height: CGFloat
    private let pitch: CGFloat
    private let padding: CGFloat
    init(height: CGFloat, lineHeight: CGFloat) {
        self.height = max(1, height)
        pitch = min(max(1, height), max(1, lineHeight + 1))
        rows = max(1, Int(max(1, height) / pitch))
        padding = min(4, max(0, (height - CGFloat(rows) * pitch) / 2))
    }
    func center(_ index: Int, count: Int, alignTop: Bool) -> CGFloat {
        let inset = alignTop ? padding : max(0, (height - CGFloat(count) * pitch) / 2)
        return inset + (CGFloat(index) + 0.5) * pitch
    }
}

struct StageLayout {
  let size: CGSize
  var width: CGFloat { size.width }
  var height: CGFloat { size.height }
  var scale: CGFloat { width / 1280 }
  var phone: Bool { height < 503 }
  var titleColumns: Int { phone ? 2 : 1 }
  var titleWidth: CGFloat { width * (phone ? 0.565 : 0.544) }
  var titleTop: CGFloat { height * 0.459 }
  var titleRow: CGFloat { max(44, min(phone ? 70 : 82, (height * 0.526) / CGFloat(phone ? 3 : 6))) }
  var titleY: CGFloat { min(titleTop, max(0, height - titleRow * CGFloat(phone ? 3 : 6) - 2)) }
  var titleButtonWidth: CGFloat {
    (titleWidth - CGFloat(titleColumns - 1) * 4) / CGFloat(titleColumns)
  }
  var dockRows: Int { 3 }
  var dockColumns: Int { 3 }
  var dockWidth: CGFloat { max(0.19375 * width, CGFloat(dockColumns * 54)) }
  var dockHeight: CGFloat { max(CGFloat(dockRows * 44), height * 0.218) }
  var dockRow: CGFloat { dockHeight / CGFloat(dockRows) }
  var dialogueWidth: CGFloat { width - dockWidth - max(8, width * 0.04375) - 5 }
  var slotHeight: CGFloat { 104 * scale }
  var slotWidth: CGFloat { 424 * scale }
  var slotHeader: CGFloat { 76 * scale }
  var needsTallGrid: Bool { slotHeight < 52 || slotHeader < 44 }

  init(_ size: CGSize, aspect: CGFloat = 16.0/9.0) {
    let width = max(1, min(size.width, size.height * aspect))
    self.size = CGSize(width: width, height: width / aspect)
  }

  static let perPage = 18
  static let maxPage = (Int.max - perPage) / perPage
  static func displayIndex(_ text:String, last:Int) -> Int? {
    let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !value.isEmpty, value.count <= 20, value.allSatisfy({ $0.wholeNumberValue != nil }),
          let page = Int(value.compactMap { $0.wholeNumberValue }.map(String.init).joined()),
          page > 0, page-1 <= last else { return nil }
    return page-1
  }

  static func slot(_ page: Int, _ cell: Int) -> Int? {
    guard page >= 0, page <= maxPage, cell >= 0, cell < perPage else { return nil }
    let n = page * perPage + cell + 1
    return n
  }
}

/// Title regions are provided by the individual work. Small displays group
/// controls into pairs, preserving a hit box even below the artwork's scale.
struct CoverGrid {
  let columns: Int
  let x, y, width, buttonWidth, row, captionY: CGFloat
  init(_ layout: StageLayout, profile: CoverProfile?, entries: Int) {
    guard let p = profile, p.valid else {
      columns=layout.titleColumns
      x=layout.width*0.034375
      y=layout.titleY
      width=layout.titleWidth
      row=layout.titleRow
      buttonWidth=layout.titleButtonWidth
      captionY=layout.height*0.43
      return
    }
    let count = min(8,max(1,entries))
    let origin = CGFloat(p.top)*layout.height
    let free = max(1,layout.height-origin-3)
    columns = min(3,max(layout.phone ? 2 : 1, Int(ceil(CGFloat(count) / max(1,floor(free/44))))))
    let rows = CGFloat((count+columns-1)/columns)
    width = CGFloat(p.width)*layout.width
    x = CGFloat(p.left)*layout.width
    row = max(44,min(layout.phone ? 68 : layout.height/11.2,free/rows))
    y = max(0,min(origin,layout.height-row*rows-3))
    captionY = min(y-max(10,0.022*layout.height), CGFloat(p.caption)*layout.height)
    buttonWidth = (width-CGFloat(columns-1)*4)/CGFloat(columns)
  }
}

