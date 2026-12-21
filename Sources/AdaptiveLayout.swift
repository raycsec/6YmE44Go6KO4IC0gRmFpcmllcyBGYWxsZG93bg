/// Points are in the safe area. Original image coordinates are always 1280 x 720.
/// Hit targets are independent of the artwork displayed inside them.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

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

