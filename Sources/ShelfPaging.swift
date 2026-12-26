/// In-memory menu index for one save library. The records remain the source
/// of truth. There is no second file to commit or recover after a crash.
struct ShelfPaging<Record> {
    private(set) var records = [Int: Record]()
    private var counts = [Int: Int]()
    private var occupied = [Int]()
    private var memoPages = Set<Int>()
    private var menu: [Int]?
    private var visiting: (page: Int, menu: [Int])?

    var latestPage: Int { occupied.last ?? 0 }

    /// A quicksave or live autosave never creates a numbered page. Preserve
    /// out-of-range records for recovery without offering an unusable target.
    private static func page(for slot: Int) -> Int? {
        guard slot > 0 else { return nil }
        let page = (slot - 1) / StageLayout.perPage
        return page <= StageLayout.maxPage ? page : nil
    }

    mutating func replace(_ library: [Int: Record]) {
        records = library
        counts.removeAll(keepingCapacity: false)
        for slot in library.keys {
            if let page = Self.page(for: slot) { counts[page, default: 0] += 1 }
        }
        occupied = counts.keys.sorted()
        invalidateMenu()
    }

    mutating func set(_ value: Record?, at slot: Int) {
        if let value {
            // Replacing an existing card, including the live slot on every
            // line, does not change page membership or invalidate the menu.
            guard records.updateValue(value, forKey: slot) == nil,
                  let page = Self.page(for: slot) else { return }
            counts[page, default: 0] += 1
            guard counts[page] == 1 else { return }
            occupied.insert(page, at: Self.lowerBound(page, in: occupied))
        } else {
            guard records.removeValue(forKey: slot) != nil,
                  let page = Self.page(for: slot), let count = counts[page] else { return }
            if count > 1 {
                counts[page] = count - 1
                return
            }
            counts[page] = nil
            occupied.remove(at: Self.lowerBound(page, in: occupied))
        }
        invalidateMenu()
    }

    mutating func setMemoPages(_ pages: some Sequence<Int>) {
        let valid = Set(pages.filter { (0...StageLayout.maxPage).contains($0) })
        guard memoPages != valid else { return }
        memoPages = valid
        invalidateMenu()
    }

    /// The first page, one new page and the current page always stay
    /// reachable. An empty page visited by the reader disappears on leaving
    /// it unless a memo or an existing save still keeps it in the menu.
    mutating func pages(current: Int) -> [Int] {
        let next = min(StageLayout.maxPage, latestPage + 1)
        let current = min(StageLayout.maxPage, max(0, current))
        if let visiting, visiting.page == current { return visiting.menu }
        var result: [Int]
        if let menu {
            result = menu
        } else {
            result = memoPages.isEmpty ? occupied : memoPages.union(occupied).sorted()
            Self.include(0, in: &result)
            Self.include(next, in: &result)
            menu = result
        }
        if current != 0 && current != next && counts[current] == nil && !memoPages.contains(current) {
            Self.include(current, in: &result)
            visiting = (current, result)
        }
        return result
    }

    private mutating func invalidateMenu() {
        menu = nil
        visiting = nil
    }

    private static func include(_ page: Int, in pages: inout [Int]) {
        let index = lowerBound(page, in: pages)
        if index == pages.count || pages[index] != page { pages.insert(page, at: index) }
    }

    private static func lowerBound(_ page: Int, in pages: [Int]) -> Int {
        var low = 0
        var high = pages.count
        while low < high {
            let mid = low + (high - low) / 2
            if pages[mid] < page { low = mid + 1 }
            else { high = mid }
        }
        return low
    }
}
