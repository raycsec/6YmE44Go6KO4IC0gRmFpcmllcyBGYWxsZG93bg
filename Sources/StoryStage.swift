import Foundation

/// One complete visual state between captions. It carries no audio, text,
/// save address or side effects, so it cannot advance the script.
struct StageFrame: Decodable, Sendable, Equatable {
    let bg: String?
    let layers: [ArtLayer]?

    var valid: Bool {
        guard bg != nil || layers?.isEmpty == false,
              bg.map(MediaPaths.validGraphic) != false,
              (layers?.count ?? 0) <= 100 else { return false }
        return (layers ?? []).allSatisfy { $0.valid && MediaPaths.validGraphic($0.path) }
    }

    func resolve(_ flags: [Int:Int]) -> FrameSpec {
        FrameSpec(base:bg, art:FrameSpec.resolve(layers ?? [], flags:flags))
    }
}

/// Original display commands between two visible pages. A conditional list of
/// stable predecessor IDs is preserved across edits that move program counters.
struct StageCommand: Decodable, Sendable, Equatable {
    enum Kind: String, Decodable, Sendable {
        case color, blackout, fadeIn, flash, quake, fade, hold
    }
    let kind: Kind
    var color: Int?
    var stepMS: Int?
    var holdMS: Int?
    var pulseInMS: Int?
    var pulseOutMS: Int?
    var count: Int?
    var from: [String]?
    var flag: Int?
    var value: Int?
    var useTarget: Bool?
    var direct: Bool?
    var catalog: Bool?
    var bridge: Bool?
    var frame: StageFrame?
    /// Optional, relative to the start of an outgoing replay command.
    var stopScoreMS: Int?

    var valid: Bool {
        guard (0...0xffffff).contains(color ?? 0), (1...250).contains(stepMS ?? 20),
              (0...10000).contains(holdMS ?? 0), (0...64).contains(count ?? 0),
              (kind == .flash || count == nil),
              (pulseInMS == nil) == (pulseOutMS == nil),
              pulseInMS == nil || (kind == .flash && stepMS == nil && count == nil &&
                  (1...10000).contains(pulseInMS ?? 0) && (1...10000).contains(pulseOutMS ?? 0) && holdMS != nil),
              (flag == nil) == (value == nil),
              !(direct == true && from != nil),
              bridge != true || from != nil,
              stopScoreMS == nil || (0...max(0,duration)).contains(stopScoreMS ?? -1),
              frame == nil || ((kind == .fade || kind == .fadeIn) && useTarget != true && frame?.valid == true),
              kind != .color || color != nil else { return false }
        if let from {
            guard (1...256).contains(from.count), Set(from).count == from.count,
                  from.allSatisfy({ $0.clean != nil && $0.utf8.count <= 256 }) else { return false }
        }
        return duration > 0
    }
    var ramp: Int { 16 * (stepMS ?? 20) }
    var duration: Int {
        switch kind {
        case .color: return 2 * ramp + (holdMS ?? 1000)
        case .blackout: return ramp + (holdMS ?? 100)
        case .fadeIn: return ramp + (holdMS ?? 0)
        case .flash:
            if let pulseInMS, let pulseOutMS { return pulseInMS + (holdMS ?? 0) + pulseOutMS }
            return (holdMS ?? 133) + 2 * (stepMS ?? 34) * (count ?? 0)
        case .hold: return holdMS ?? 0
        case .quake: return holdMS ?? 500
        case .fade: return holdMS ?? 350
        }
    }
    func follows(_ previous: String?, flags: [Int:Int], independent: Bool) -> Bool {
        if let catalog, catalog != independent { return false }
        if let direct, direct != (previous == nil) { return false }
        if let flag, flags[flag,default:0] != value { return false }
        guard let from else { return true }
        guard let previous else { return false }
        return from.contains(previous)
    }
}

/// Events address the current line's validated music and effect keys.
/// No event carries a file path or a program to execute.
struct StageSoundRoute: Decodable, Sendable, Equatable {
    enum Mode: String, Decodable, Sendable { case story, catalog, bridge }
    enum Action: String, Decodable, Sendable {
        case playbgm, stopbgm, playse, stopse
        var music: Bool { self == .playbgm || self == .stopbgm }
    }
    struct Cue: Decodable, Sendable, Equatable {
        let atMS: Int
        let op: Action
        var reducedMS: Int?
    }
    let mode: Mode
    /// Empty means an actual cold entry, never an arbitrary predecessor.
    let from: [String]
    let durationMS: Int
    var reducedDurationMS: Int?
    let cues: [Cue]

    func duration(effects:Bool) -> Int {
        effects ? durationMS : reducedDurationMS ?? durationMS
    }
    func matches(_ origin:String?) -> Bool {
        guard let origin else { return from.isEmpty }
        return from.contains(origin)
    }

    static func valid(_ routes:[Self], bgm:String?, se:String?) -> Bool {
        guard (1...128).contains(routes.count) else { return false }
        var seen = [Mode:Set<String>]()
        for route in routes {
            let reduced = route.duration(effects:false)
            guard (0...60000).contains(route.durationMS), (0...route.durationMS).contains(reduced),
                  route.from.count <= 512, route.mode != .bridge || !route.from.isEmpty,
                  (1...64).contains(route.cues.count) else { return false }
            if route.from.isEmpty {
                guard seen[route.mode,default:[]].insert("").inserted else { return false }
            }
            for origin in route.from {
                guard origin.clean != nil, origin.utf8.count<=256,
                      seen[route.mode,default:[]].insert(origin).inserted else { return false }
            }
            var last = 0, reducedLast = 0
            for cue in route.cues {
                let cut = cue.reducedMS ?? cue.atMS
                guard cue.atMS >= last, cue.atMS <= route.durationMS,
                      cut >= reducedLast, cut <= min(cue.atMS,reduced),
                      cue.op != .playbgm || bgm?.clean != nil,
                      cue.op != .playse || se?.clean != nil else { return false }
                last = cue.atMS
                reducedLast = cut
            }
        }
        return true
    }
}

/// A short, monotonic timeline for one transition. Advancing consumes each
/// command once, including ordered stop/play pairs at the same time.
struct StageSoundCursor: Sendable {
    typealias Action = StageSoundRoute.Action
    struct Signal: Equatable, Sendable {
        let op: Action
        let key: String?
    }
    /// A register write between two visual instructions. Only the running
    /// reader holds these writes. Bookmarks retain the resolved registers.
    struct Write: Sendable {
        let after: Int
        let signal: Signal
    }
    private var route: StageSoundRoute
    private let signals: [Signal]?
    private let effects: Bool
    private let lead: Int
    private var next = 0
    private(set) var score: String?
    let bgm: String?
    let se: String?

    init(_ route:StageSoundRoute, effects:Bool, delay:Int, previous:String?, bgm:String?, se:String?) {
        self.route = route
        signals = nil
        self.effects = effects
        lead = max(0,min(60000,delay))
        score = previous
        self.bgm = bgm
        self.se = se
    }

    /// Read the same durations and the same disabled effects as the renderer.
    /// Addresses count previous *source* transitions, including removed ones.
    init?(writes:[Write], commands:[StageCommand], effects:Bool, delay:Int, previous:String?) {
        guard (1...64).contains(writes.count), commands.count <= 32 else { return nil }
        var offsets = [0]
        for command in commands {
            let filtered = !effects && (command.kind == .flash || command.kind == .quake)
            offsets.append((offsets.last ?? 0) + (filtered ? 0 : command.duration))
        }
        var cues = [StageSoundRoute.Cue]()
        var last = 0
        for write in writes {
            guard write.after >= last, offsets.indices.contains(write.after) else { return nil }
            cues.append(.init(atMS:offsets[write.after],op:write.signal.op))
            last = write.after
        }
        route = .init(mode:.story,from:[],durationMS:offsets.last ?? 0,cues:cues)
        signals = writes.map(\.signal)
        self.effects = effects
        lead = max(0,min(60000,delay))
        score = previous
        bgm = nil
        se = nil
    }

    var registerDriven: Bool { signals != nil }
    var duration:Int { lead + route.duration(effects:effects) }
    var controlsMusic:Bool { route.cues.contains { $0.op.music } }
    var controlsEffect:Bool { route.cues.contains { !$0.op.music } }
    private func time(_ cue: StageSoundRoute.Cue) -> Int {
        lead + (effects ? cue.atMS : (cue.reducedMS ?? cue.atMS))
    }
    func deadlines(merging visuals:[Int]) -> [Int] {
        var times = Set(visuals)
        for cue in route.cues {
            let t = time(cue)
            if t > 0 && t < duration { times.insert(t) }
        }
        return times.sorted()
    }
    /// Keep the consumed cue index and live score when a settings change
    /// shortens the transition. Commands that land together keep their
    /// original order. The recall delay is already part of the visual clock.
    mutating func removeEffectTime(_ project: (Int) -> Int) {
        guard effects else { return }
        let length = max(0, project(duration) - lead)
        let authored = route.reducedDurationMS == length
        let cues = route.cues.map { cue in
            let mapped = max(0, project(lead + cue.atMS) - lead)
            let at = authored ? (cue.reducedMS ?? cue.atMS) : mapped
            return StageSoundRoute.Cue(atMS:min(at, length), op:cue.op)
        }
        route = StageSoundRoute(mode:route.mode, from:route.from, durationMS:length, cues:cues)
    }

    mutating func drain(through ms:Int, finishing:Bool = false) -> [Signal] {
        var result = [Signal]()
        while next < route.cues.count, time(route.cues[next]) <= ms {
            let action = route.cues[next].op
            let signal = signals?[next] ?? Signal(op:action,key:action.music ? bgm : se)
            if action.music { score = action == .playbgm ? signal.key : nil }
            // Same-tick and overdue starts with no remaining audible interval
            // must not make a click. Keep explicit Stop → Play restarts.
            if registerDriven || (finishing && action == .stopse) {
                let start:Action = action.music ? .playbgm : .playse
                result.removeAll { $0.op == start }
            }
            result.append(signal)
            next += 1
        }
        return result
    }
    mutating func take(through ms:Int) -> [Action] {
        drain(through:ms).map(\.op)
    }
    mutating func finish() -> [Action] {
        drain(through:duration,finishing:true).map(\.op)
    }
}

/// An authored, silent click stop immediately before a caption. The stage
/// and score already match this caption. Effects and speech start separately.
struct PageWait: Decodable, Sendable, Equatable {
    let canSkip: Bool
    let stopEffect: Bool
}

/// Offsets in an imported Japanese script refer to its untrimmed UTF-16
/// representation. Never insert padding or reading text into speech or saves.
struct RubyJa: Decodable, Hashable, Sendable {
    let start: Int
    let length: Int
    let reading: String
}

struct RubyCaption: Hashable, Sendable {
    struct Mark: Hashable, Sendable {
        let characters: Range<Int>
        let reading: String
    }
    let text: String
    let secondary: Bool
    let marks: [Mark]

    init?(source: String, text: String, secondary: Bool, annotations: [RubyJa]) {
        guard !annotations.isEmpty, !text.isEmpty,
              let display = source.range(of:text,options:.literal) else { return nil }
        let origin = display.lowerBound.utf16Offset(in:source)
        let chars = Array(text)
        guard annotations.count <= chars.count else { return nil }
        // Only whole extended graphemes may carry a reading. This also
        // rejects offsets halfway through a surrogate pair or a kana mark.
        var offset = origin
        var byOffset = [origin:0]
        for (i, character) in chars.enumerated() {
            offset += String(character).utf16.count
            byOffset[offset] = i + 1
        }
        var result: [Mark] = []
        var end = origin
        for annotation in annotations.sorted(by:{ $0.start < $1.start }) {
            guard annotation.start >= end, annotation.start < offset,
                  annotation.length > 0, annotation.length <= offset - annotation.start,
                  let lower = byOffset[annotation.start], let upper = byOffset[annotation.start+annotation.length],
                  let reading = annotation.reading.clean, !reading.contains(where: \.isNewline),
                  !chars[lower..<upper].contains(where:\.isNewline),
                  chars[lower..<upper].contains(where:{ !$0.isWhitespace }) else { return nil }
            result.append(Mark(characters:lower..<upper,reading:reading))
            end = annotation.start + annotation.length
        }
        self.text = text
        self.secondary = secondary
        marks = result
    }
}

/// A switchable interface element. Deliberately excluded from FrameSpec and image export.
struct StageIndicator: Decodable, Sendable {
    let flag, x, y, minimum: Int
    let sprites: [String]

    // Persistent register 0 clears the overlay. Register 1 selects artwork
    // 000, which the source issues with a count of 1 just before clearing.
    func visibleKey(for slot:Int) -> String? {
        guard slot > 0, slot <= sprites.count, sprites.indices.contains(minimum) else { return nil }
        let number = max(1,slot-1)
        return number <= minimum+1 ? sprites[slot-1] : nil
    }

    /// Every write starts a fresh cue, including two consecutive equal
    /// numbers. Clearing keeps the very last image on this script edge.
    struct Change: Equatable, Sendable {
        let slot:Int
        let clearing:Bool
        init?(previous:Int, next:Int) {
            let slot = next == 0 ? previous : next
            guard slot > 0 else { return nil }
            self.slot = slot
            clearing = next == 0
        }
    }

    struct Fade: Hashable, Sendable {
        let slot:Int
        let clearing:Bool
        let began:Double
        let duration:Double

        init(_ change:Change, at start:Double, rate:Double) {
            slot = change.slot
            clearing = change.clearing
            began = start
            duration = 0.5 / rate.clamped(to:0.5...2)
        }
        var target:Double { clearing ? 0 : 1 }
        func remaining(at now:Double) -> Double {
            (duration - (now - began)).clamped(to:0...duration)
        }
        func opacity(at now:Double) -> Double {
            let left = remaining(at:now)/duration
            return clearing ? left : 1-left
        }
    }
    var valid: Bool {
        (2...256).contains(sprites.count) && Set(sprites).count == sprites.count &&
        sprites.indices.contains(minimum) && (0...16384).contains(x) && (0...16384).contains(y)
    }
}

/// Data-only animation and sound state. Each authored surface is shared by
/// every line that uses it. Standard saves hold integer slot values only.
final class StageTable: Decodable, Sendable {
    let firstSlot, depthFlag, musicFlag, effectFlag, eventFlag: Int
    let alternateFlag, suppressInsertFlag, insertFlag, motionFlag: Int
    let planes: [[ArtLayer]]
    let layout: [Int]
    let orders: [[Int]]
    let transitions: [StageCommand]
    let scores, sounds: [String]
    let inserts: [Int:[FrameSequence]]
    /// Optional backing plane captured before the next caption can replace it.
    let insertBaseFlag: Int?
    let movies: [String]?
    let suppressMotionFlag: Int?
    let indicator: StageIndicator?

    var valid: Bool {
        // Cache exact byte sequences only during this validation. Canonically
        // equal Swift strings need not have equal byte lengths or file names.
        var accepted = Set<Data>()
        func validPlanePath(_ path: String) -> Bool {
            guard path.utf8.count <= 128 else { return MediaPaths.validGraphic(path) }
            let key = Data(path.utf8)
            if accepted.contains(key) { return true }
            guard MediaPaths.validGraphic(path) else { return false }
            if accepted.count < 8192 { accepted.insert(key) }
            return true
        }
        var flags = [depthFlag,musicFlag,effectFlag,eventFlag,alternateFlag,
                     suppressInsertFlag,insertFlag,motionFlag]
        if let indicator {
            guard indicator.valid else { return false }
            flags.append(indicator.flag)
        }
        if let suppressMotionFlag { flags.append(suppressMotionFlag) }
        if let insertBaseFlag { flags.append(insertBaseFlag) }
        guard (1...32).contains(layout.count), (1...999_999_900).contains(firstSlot),
              Set(flags).count == flags.count,
              flags.allSatisfy({ (1...999_999_999).contains($0) &&
                  !(firstSlot..<(firstSlot + layout.count)).contains($0) }),
              Set(layout) == Set(layout.indices), orders.count <= 128,
              orders.allSatisfy({ $0.count == layout.count && Set($0) == Set(layout) }),
              !planes.isEmpty, planes.count <= 65_536,
              planes.allSatisfy({ (1...32).contains($0.count) &&
                    $0.allSatisfy { $0.valid && validPlanePath($0.path) } }),
              transitions.count <= 4096, transitions.allSatisfy(\.valid),
              scores.count <= 1024, sounds.count <= 8192, (movies?.count ?? 0) <= 1024,
              movies?.allSatisfy(MediaPaths.validFilm) != false,
              inserts.count <= 4096, inserts.allSatisfy({ id, variants in
                  id > 0 && (1...2).contains(variants.count) && variants.allSatisfy(\.valid)
              }) else { return false }
        let allowed = CharacterSet(charactersIn:"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_.")
        return (scores + sounds).allSatisfy { key in
            !key.hasPrefix(".") && (1...160).contains(key.utf8.count)
                && key.unicodeScalars.allSatisfy(allowed.contains)
        }
    }

    func resolve(_ flags: [Int:Int]) -> [ArtLayer] {
        let depth = flags[depthFlag,default:0]
        let order = depth > 0 && depth <= orders.count ? orders[depth-1] : layout
        var layers = [ArtLayer]()
        layers.reserveCapacity(8)
        for slot in order {
            let code = flags[firstSlot+slot, default:0]
            if code > 0 && code <= planes.count {
                for var plane in planes[code-1] {
                    if let tests = plane.tests, !tests.allSatisfy({ $0.passes(flags) }) { continue }
                    plane.tests = nil
                    layers.append(plane)
                }
            }
        }
        return layers
    }

    func cue(_ code: Int) -> StageCommand? {
        code > 0 && code <= transitions.count ? transitions[code-1] : nil
    }

    func accepts(_ key: Int, value: Int) -> Bool {
        if let insertBaseFlag, key == insertBaseFlag { return (0...planes.count).contains(value) }
        if let indicator, key == indicator.flag { return (0...indicator.sprites.count).contains(value) }
        if (firstSlot..<(firstSlot + layout.count)).contains(key) { return (0...planes.count).contains(value) }
        switch key {
        case musicFlag: return (0...scores.count).contains(value)
        case effectFlag: return (-1...sounds.count).contains(value)
        case depthFlag: return (0...orders.count).contains(value)
        case motionFlag: return (0...(movies?.count ?? 0)).contains(value)
        case eventFlag: return cue(value) != nil
        case insertFlag: return value == 0 || inserts[value] != nil
        default: return true
        }
    }

    func baseCount(_ flags: [Int:Int]) -> Int {
        let gid = flags[firstSlot,default:0]
        guard gid > 0 && gid <= planes.count else { return 0 }
        return FrameSpec.resolve(planes[gid-1],flags:flags).count
    }

    func movie(_ flags: [Int:Int]) -> String? {
        let n = flags[motionFlag,default:0]
        guard let movies, n > 0, n <= movies.count else { return nil }
        return movies[n-1]
    }

    func insertion(_ flags: [Int:Int]) -> FrameSequence? {
        guard flags[suppressInsertFlag,default:0] == 0,
              let variants = inserts[flags[insertFlag,default:0]] else { return nil }
        return variants[flags[alternateFlag,default:0] != 0 && variants.count == 2 ? 1 : 0]
    }

    /// Store only nonzero, visible stage registers, plus the tests actually
    /// used by their layers. Omitted registers already default to zero.
    /// No texture, full cursor, audio, transition, movie or HUD is saved.
    func pictureKeys(_ flags: [Int:Int], staticKeys:[Int]) -> [Int] {
        var keys = Set(staticKeys)
        var layers = 0
        for slot in layout {
            let key = firstSlot+slot
            guard let id=flags[key], id>0, id<=planes.count else { continue }
            keys.insert(key)
            layers+=1
            for layer in planes[id-1] {
                guard let tests=layer.tests else { continue }
                for test in tests where flags[test.flag,default:0] != 0 { keys.insert(test.flag) }
            }
        }
        if layers>1, let depth=flags[depthFlag], depth>0, depth<=orders.count,
           orders[depth-1] != layout { keys.insert(depthFlag) }
        if let sequence=insertion(flags), sequence.flag.map({ flags[$0,default:0]==1 }) ?? true {
            keys.insert(insertFlag)
            if let key=insertBaseFlag, let base=flags[key], base != flags[firstSlot] {
                keys.insert(key)
                if base > 0 && base <= planes.count {
                    for layer in planes[base-1] {
                        for test in layer.tests ?? [] where flags[test.flag,default:0] != 0 { keys.insert(test.flag) }
                    }
                }
            }
            if flags[alternateFlag,default:0] != 0,
               inserts[flags[insertFlag,default:0]]?.count == 2 { keys.insert(alternateFlag) }
        }
        return keys.sorted()
    }

    func apply(to line: inout Dialogue, flags: [Int:Int]) {
        let music = flags[musicFlag,default:0], sound = flags[effectFlag,default:0]
        line.bgm = music > 0 && music <= scores.count ? scores[music-1] : nil
        if sound < 0 { line.se = "" }
        else { line.se = sound > 0 && sound <= sounds.count ? sounds[sound-1] : nil }
        if let sequence=insertion(flags) { line.insert=sequence }
    }
}
