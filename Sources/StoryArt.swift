import Foundation

struct ArtLayer: Decodable, Equatable, Hashable, Sendable {
    let path: String
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    var tests: [FlagTest]?
    var valid: Bool {
        guard (tests?.count ?? 0) <= 16, (tests ?? []).allSatisfy(\.valid),
              [x,y,width,height].compactMap({ $0 }).allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }),
              (width ?? 1) > 0, (height ?? 1) > 0 else { return false }
        return true
    }
}

struct FrameSequence: Decodable, Sendable, Equatable {
    struct Step: Decodable, Sendable, Equatable {
        let layers: [ArtLayer]
        let milliseconds: Int
    }
    let flag: Int?
    let steps: [Step]
    /// Do not infer an animation from a countdown, still or other timed insert.
    var animation: Bool?
    var valid: Bool {
        !steps.isEmpty && steps.count <= 64 && steps.allSatisfy {
            (40...12000).contains($0.milliseconds) && (1...24).contains($0.layers.count)
                && $0.layers.allSatisfy(\.valid)
        }
    }
}

/// Original timed overlays run before the caption. Some titles store a copy
/// of the underlying artwork in every step. The prefix must be consumed once.
struct InsertPlan: Decodable, Equatable, Sendable {
    let numbered: Int
    let tp: Bool
    let prefix: Int
    var previousID: String?
    var sourceTimed: Bool?

    func shade(for step:Int) -> UInt8 { sourceTimed != true && step < numbered ? 128 : 0 }

    func valid(for sequence:FrameSequence) -> Bool {
        guard sourceTimed != true || (!tp && prefix == 0 && previousID == nil),
              (0...64).contains(numbered), (0...23).contains(prefix),
              numbered+(tp ? 1:0)==sequence.steps.count,
              prefix==0 || previousID != nil, let first=sequence.steps.first else { return false }
        let artwork=first.layers.prefix(prefix)
        return sequence.steps.allSatisfy {
            $0.layers.count>prefix && $0.layers.prefix(prefix).elementsEqual(artwork)
        }
    }

    func frame(_ sequence:FrameSequence, base:FrameSpec, flags:[Int:Int],
               step:Int?, shade:UInt8) -> FrameSpec {
        guard base.screenColor==nil, sequence.flag.map({ flags[$0,default:0]==1 }) ?? true else { return base }
        var extra=[ArtLayer]()
        if let step, sequence.steps.indices.contains(step) {
            extra=FrameSpec.resolve(Array(sequence.steps[step].layers.dropFirst(prefix)),flags:flags)
        }
        return base.overlay(extra,shade:shade)
    }
}

struct ArtVariant: Decodable, Equatable {
    let flag: Int
    let value: Int
    var clear: Bool?
    var screenColor: Int?
    let bg: String?
    let layers: [ArtLayer]?
}

struct FrameSpec: Hashable, Sendable {
    let bg: String?
    let layers: [ArtLayer]
    private(set) var screenColor: Int? = nil
    // Index in the final draw order, including an optional background.
    private(set) var shadeBefore: Int? = nil
    private(set) var shadeOpacity: UInt8 = 127

    func overlay(_ extra:[ArtLayer], shade:UInt8) -> FrameSpec {
        guard screenColor==nil else { return self }
        var result = FrameSpec(base:bg,art:layers + extra)
        if shade != 0 {
            result.shadeBefore=layers.count + (bg == nil ? 0 : 1)
            result.shadeOpacity=shade
        }
        return result
    }

    func detail(_ step: PicturePlate.Detail, flags: [Int:Int]) -> FrameSpec? {
        guard screenColor == nil else { return nil }
        var overlay: [ArtLayer] = []
        for var layer in step.layers where (layer.tests ?? []).allSatisfy({ $0.passes(flags) }) {
            layer.tests = nil
            overlay.append(layer)
        }
        guard !overlay.isEmpty else { return nil }
        return self.overlay(overlay,shade:step.dim == true ? 127 : 0)
    }

    init(background: String) {
        bg = background
        layers = []
    }

    init(opaque rgb: Int) {
        screenColor = rgb
        bg = nil
        layers = []
    }

    init(base: String?, art: [ArtLayer]) {
        bg = base
        layers = art
    }

    init(_ line: Dialogue?, flags: [Int: Int], step: Int? = nil) {
        // Screen fades are authoritative even between two lines with the
        // same underlying background. Never expose an obscured image to
        // thumbnails, history, Photos or speculative texture loading.
        let alternate = line?.variant.flatMap { flags[$0.flag, default:0] == $0.value ? $0 : nil }
        if let opaque = line?.screenColor ?? alternate?.screenColor {
            screenColor = opaque
            bg = nil
            layers = []
            return
        }
        bg = alternate?.clear == true ? nil : (alternate?.bg ?? line?.bg)
        var list = alternate?.layers ?? line?.stageTable?.resolve(flags) ?? line?.layers ?? []
        if let step, let insert = line?.insert, insert.steps.indices.contains(step),
           insert.flag.map({flags[$0, default:0] == 1}) ?? true {
            list += insert.steps[step].layers
        }
        layers = Self.resolve(list, flags:flags)
    }

    /// Resolve only at script boundaries. Equivalent pictures share one cache key.
    static func resolve(_ list: [ArtLayer], flags: [Int:Int]) -> [ArtLayer] {
        guard list.contains(where:{ $0.tests != nil }) else { return list }
        return list.compactMap { layer in
            guard let tests = layer.tests else { return layer }
            guard tests.allSatisfy({ $0.passes(flags) }) else { return nil }
            var item = layer
            item.tests = nil
            return item
        }
    }
}

/// The source numbers pictures within each card. Keep the uncollected
/// pages in the ordinal space, but never build a frame from their contents.
struct GalleryPage: Sendable {
    struct Cell: Sendable {
        let position: Int
        let pages: Range<Int>
        let parts: [Range<Int>]
        let collected: Int
        let first: Int?
        let thumbnail: String?
    }
    let cells: [Cell]
    let frames: [FrameSpec]
    let available: Set<Int>
    let starts: [Int]
    let sequences: [Int:[FrameSpec]]
    let registerDriven: Bool

    init?(_ group: ControlAtlas.PictureGroup, catalogue: [PicturePlate],
          flags: [Int:Int], collected: Set<String>, unavailable: String?) {
        guard let progress=group.progress else { return nil }
        var cards = [Cell](), values = [FrameSpec](), opened = Set<Int>()
        registerDriven = unavailable == nil
        let fullAccess=collected.contains(GalleryLedger.fullAccess)
        let closed=unavailable.map { FrameSpec(background:$0) } ?? FrameSpec(opaque:0)
        var scenes=[Int:[FrameSpec]]()
        for card in progress {
            if Task.isCancelled { return nil }
            let base=values.count
            var first: Int?
            var earned=0
            var thumbnail: String?
            var parts=[Range<Int>]()
            for part in card.groups {
                parts.append(values.count..<(values.count+part.indices.count))
                let registered=collected.contains(part.marker)
                if registered { earned += part.indices.count }
                let found=fullAccess || registered
                var offsets=[Int:Int]()
                if let spans=part.steps, spans.count != part.indices.count { return nil }
                for (position,i) in part.indices.enumerated() {
                    guard catalogue.indices.contains(i) else { return nil }
                    if found {
                        let page=values.count
                        if first == nil { first=page }
                        opened.insert(page)
                        let base=catalogue[i].frame(flags:flags)
                        values.append(base)
                        if let sequence=catalogue[i].details {
                            let offset=offsets[i,default:0]
                            let length=part.steps?[position] ?? sequence.count
                            guard length>=0, length<=sequence.count-offset else { return nil }
                            let steps=sequence[offset..<(offset+length)].compactMap { base.detail($0,flags:flags) }
                            if !steps.isEmpty { scenes[page]=steps }
                            if part.steps != nil { offsets[i]=offset+length }
                        }
                    } else { values.append(closed) }
                    if thumbnail == nil && (found || unavailable != nil) { thumbnail=catalogue[i].bg }
                }
            }
            cards.append(Cell(position:card.position,pages:base..<values.count,parts:parts,
                              collected:earned,first:first,thumbnail:thumbnail))
        }
        cells=cards.sorted { $0.position < $1.position }
        starts=cells.compactMap(\.first)
        frames=values
        sequences=scenes
        available=opened
    }

    func cell(_ page: Int) -> Cell? { cells.first { $0.pages.contains(page) } }

    func jump(_ number: String, from page: Int) -> Int? {
        guard let cell=cell(page) else { return nil }
        guard let n=StageLayout.decimalPage(number,limit:18) else { return nil }
        if registerDriven {
            guard (1...cell.pages.count).contains(n) else { return nil }
            let target=cell.pages.lowerBound + n - 1
            return available.contains(target) ? target : nil
        }
        return cell.pages.lowerBound + min(max(n,1),cell.pages.count) - 1
    }

    func next(_ current: PlateNavigation.Cursor, step: Int, skip: Bool) -> PlateNavigation.Cursor? {
        let i=current.page
        guard step == 1 || step == -1, let n=cells.firstIndex(where: { $0.pages.contains(i) })
        else { return nil }
        if registerDriven {
            guard available.contains(i) else { return nil }
            if skip {
                var next=n+step
                while cells.indices.contains(next) {
                    if let first=cells[next].first { return .init(page:first,detail:0) }
                    next+=step
                }
                return nil
            }
        }
        if skip {
            // Prev/Next group stay inside the selected card, skipping every
            // variation of the current group and any uncollected groups.
            guard let part=cells[n].parts.first(where:{ $0.contains(i) }) else { return nil }
            var k=step<0 ? part.lowerBound-1 : part.upperBound
            while cells[n].pages.contains(k) {
                if available.contains(k) { return .init(page:k,detail:0) }
                k+=step
            }
            return nil
        }
        let depth = sequences[i]?.count ?? 0
        guard (0...depth).contains(current.detail) else { return nil }
        if (0...depth).contains(current.detail+step) { return .init(page:i,detail:current.detail+step) }
        var k=i+step
        while cells[n].pages.contains(k) {
            if available.contains(k) {
                return .init(page:k,detail:0)
            }
            k+=step
        }
        // Original next/previous search reverses at a card edge. This also
        // closes the final insert and recovers a manually selected locked page.
        if current.detail > 0 { return .init(page:i,detail:0) }
        guard !available.contains(i) else { return nil }
        let range = cells[n].pages
        let fallback = step > 0 ? range.last(where:available.contains) : range.first(where:available.contains)
        return fallback.map { .init(page:$0,detail:0) }
    }
}

/// Gallery navigation is stable even when a picture has many face layers.
enum PlateNavigation {
    struct Cursor: Equatable, Sendable {
        let page: Int
        let detail: Int  // zero selects the base illustration
    }

    /// Keep overlays associated with the resolved composition, not a page
    /// number that can disappear when conditional art is deduplicated.
    static func sequences(_ catalogue: [PicturePlate], flags: [Int:Int]) -> [FrameSpec:[FrameSpec]] {
        var result = [FrameSpec:[FrameSpec]]()
        for plate in catalogue {
            if Task.isCancelled { return [:] }
            guard let steps = plate.details else { continue }
            let base = plate.frame(flags:flags)
            let sequence = steps.compactMap { base.detail($0, flags:flags) }
            if !sequence.isEmpty, result[base] == nil { result[base] = sequence }
        }
        return result
    }

    static func advance(in values: [FrameSpec], details: [FrameSpec:[FrameSpec]],
                        from cursor: Cursor, step: Int, skip: Bool, cardStarts: [Int] = []) -> Cursor? {
        guard values.indices.contains(cursor.page), step == -1 || step == 1 else { return nil }
        let count = details[values[cursor.page]]?.count ?? 0
        guard (0...count).contains(cursor.detail) else { return nil }
        if !skip, (0...count).contains(cursor.detail+step) {
            return Cursor(page:cursor.page,detail:cursor.detail+step)
        }
        if skip, !cardStarts.isEmpty {
            guard let group=cardStarts.lastIndex(where:{ $0 <= cursor.page }),
                  cardStarts.indices.contains(group+step),
                  values.indices.contains(cardStarts[group+step]) else { return nil }
            return Cursor(page:cardStarts[group+step],detail:0)
        }
        guard let page = next(in:values,from:cursor.page,step:step,skipExpressions:skip) else { return nil }
        let last = step < 0 && !skip ? details[values[page]]?.count ?? 0 : 0
        return Cursor(page:page,detail:last)
    }

    /// A source index is a table of shortcuts. Selecting a group keeps the
    /// full-resolution frame and the complete sequence of its variations.
    static func shortcuts(_ frames: [FrameSpec], thumbnails: [String:String]) -> [Int] {
        guard !thumbnails.isEmpty else { return [] }
        var seen = Set<String>()
        return frames.indices.filter { n in
            guard let path = frames[n].bg, thumbnails[path] != nil else { return false }
            return seen.insert(path).inserted
        }
    }

    /// The source title card can cover several backgrounds. Resolve the
    /// grouping after applying the flags, so a hidden variant cannot shift
    /// every subsequent title by one.
    static func sourceAlbum(_ group: ControlAtlas.PictureGroup, in catalogue: [PicturePlate],
                            flags: [Int:Int]) -> (frames:[FrameSpec], starts:[Int]) {
        var frames = [FrameSpec]()
        var starts = [Int]()
        for card in group.cards {
            if Task.isCancelled { return ([],[]) }
            var seen = Set<FrameSpec>()
            let first = frames.count
            for i in card where catalogue.indices.contains(i) {
                let picture=catalogue[i].frame(flags:flags)
                if picture.bg == nil && picture.layers.isEmpty { continue }
                if seen.insert(picture).inserted { frames.append(picture) }
            }
            if frames.count > first { starts.append(first) }
        }
        return (frames,starts)
    }

    static func next(in values:[FrameSpec], from page:Int, step:Int, skipExpressions:Bool) -> Int? {
        guard values.indices.contains(page), step == -1 || step == 1 else { return nil }
        let base = values[page].bg ?? values[page].layers.first?.path
        var target = page + step
        while values.indices.contains(target) {
            guard skipExpressions, let base else { return target }
            let candidate = values[target].bg ?? values[target].layers.first?.path
            if candidate != base { return target }
            target += step
        }
        return nil
    }
}

extension Dialogue {
    /// Preserve only the flags which actually affect this picture. A gallery
    /// entry must never inherit a later route's outfit or story state.
    var artFlags: [Int] {
        if variant == nil && insert == nil && layers?.contains(where: { $0.tests != nil }) != true { return [] }
        var keys = Set<Int>()
        if let variant { keys.insert(variant.flag) }
        for layer in (layers ?? []) + (variant?.layers ?? []) {
            for test in layer.tests ?? [] { keys.insert(test.flag) }
        }
        if let insert {
            if let flag = insert.flag { keys.insert(flag) }
            for step in insert.steps {
                for layer in step.layers {
                    for test in layer.tests ?? [] { keys.insert(test.flag) }
                }
            }
        }
        return keys.sorted()
    }
    func frameRecord(flags: [Int:Int]) -> String? {
        let keys: [Int]
        if let stageTable {
            guard screenColor == nil else { return nil }
            if let variant, variant.screenColor != nil, flags[variant.flag,default:0]==variant.value { return nil }
            keys = stageTable.pictureKeys(flags,staticKeys:artFlags)
        } else {
            keys = artFlags
        }
        guard !keys.isEmpty else { return nil }
        let fields = keys.map { "\($0)=\(flags[$0,default:0])" }.joined(separator:",")
        return fields + ":" + id
    }
}

/// Existing saves predate the collection ledger. Recover only provable
/// groups once. A later replay can add to the transcript without earning art.
enum GalleryLedger {
    static let migrated = "@picture-history.1"
    // A local presentation flag. Its namespace never overlaps @picture.*
    // or @recall.*. Profiles without it keep all prior registrations.
    static let fullAccess = "@picture-view.all.1"

    static func recover(_ index: StoryIndex, read: Set<String>, history: Set<String>,
                        saved: Set<String>) -> Set<String> {
        guard let events=index.story.theme?.controls?.pictureMarks, !events.isEmpty,
              !saved.contains(migrated) else { return [] }
        var result: Set<String> = [migrated]
        guard !read.isEmpty else { return result }
        let marks = FrameHistory(history,index:index)
        for (key,event) in events where read.contains(key) {
            if event.flag == nil || event.regular == event.matching {
                if let badge=event.marker(flags:[:]) { result.insert(badge) }
            } else if let flag=event.flag {
                for state in marks.states(for:key) where state[flag] != nil {
                    if let badge=event.marker(flags:state) { result.insert(badge) }
                }
            }
        }
        return result
    }
}

struct FrameHistory {
    private var data: [String:[[Int:Int]]] = [:]
    init(_ records: Set<String>, index: StoryIndex) {
        for item in records.sorted() {
            let fields = item.split(separator:":",maxSplits:1)
            guard fields.count == 2 else { continue }
            let id = String(fields[1])
            guard let row = index.line(id) else { continue }
            if let variant = row.variant, fields[0]=="alt" || fields[0]=="base" {
                let value = fields[0]=="alt" ? variant.value : (variant.value == 0 ? 1 : 0)
                data[id, default:[]].append([variant.flag:value])
                continue
            }
            var flags: [Int:Int] = [:]
            for term in fields[0].split(separator:",") {
                let pair = term.split(separator:"=",maxSplits:1)
                if pair.count==2, let key = Int(pair[0]), let value = Int(pair[1]) {
                    flags[key]=value
                }
            }
            if let stage = row.stageTable, !flags.allSatisfy({ stage.accepts($0.key,value:$0.value) }) {
                continue
            }
            if !flags.isEmpty { data[id,default:[]].append(flags) }
        }
    }
    func states(for id: String) -> [[Int:Int]] { data[id] ?? [[:]] }
}
