/// Points are in the safe area. Original image coordinates are always 1280 x 720.
/// Hit targets are independent of the artwork displayed inside them.
import Foundation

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
  var dockRows: Int { height < 475 ? 2 : 3 }
  var dockColumns: Int { dockRows == 2 ? 3 : 2 }
  var dockWidth: CGFloat { max(0.19375 * width, CGFloat(dockColumns * 54)) }
  var dockHeight: CGFloat { max(CGFloat(dockRows * 44), height * 0.218) }
  var dockRow: CGFloat { dockHeight / CGFloat(dockRows) }
  var dialogueWidth: CGFloat { width - dockWidth - max(8, width * 0.04375) - 5 }
  var slotHeight: CGFloat { 104 * scale }
  var slotWidth: CGFloat { 424 * scale }
  var slotHeader: CGFloat { 76 * scale }
  var needsTallGrid: Bool { slotHeight < 52 || slotHeader < 44 }

  init(_ size: CGSize) {
    let width = max(1, min(size.width, size.height * 16 / 9))
    self.size = CGSize(width: width, height: width * 9 / 16)
  }

  /// The page count matches the original 1,000 slots. Last page has ten usable cells.
  static let slots = 1000
  static let perPage = 18
  static let pages = (slots + perPage - 1) / perPage
  static func slot(_ page: Int, _ cell: Int) -> Int? {
    guard page >= 0, page < pages, cell >= 0, cell < perPage else { return nil }
    let n = page * perPage + cell + 1
    return n <= slots ? n : nil
  }
}
