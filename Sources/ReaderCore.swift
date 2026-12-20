import Foundation

/// A checkpoint includes the entire branch state at a visible stop, not just the text index.
struct Cursor: Codable, Equatable {
    var pc: Int
    var flags: [Int: Int] = [:]
    var lineID: String?
    var choiceLabels: [String]? = nil
    var ended = false
    var unavailable: Bool? = nil
}

struct Bookmark: Codable {
    let cursor: Cursor
    let trail: [Cursor]
    let timestamp: Date
    let title: String
    let preview: String
}

struct ReaderCore {
    let index: StoryIndex
    private(set) var cursor: Cursor
    private(set) var trail: [Cursor] = []
    private(set) var choices: [Choice] = []

    init(index: StoryIndex) throws {
        self.index = index
        cursor = Cursor(pc: index.firstPC)
        try start(at: index.firstPC)
    }

    var current: Dialogue? { index.line(cursor.lineID) }
    var scene: SceneBook? { index.scene(cursor.lineID) }
    var awaitingChoice: Bool { !choices.isEmpty }
    var finished: Bool { cursor.ended || cursor.unavailable == true }
    var currentRow: Int { cursor.lineID.flatMap { index.positions[$0]?.row } ?? 0 }

    mutating func start(at pc: Int, flags: [Int: Int] = [:]) throws {
        try resolve(Cursor(pc: pc, flags: flags))
        trail.removeAll()
    }

    mutating func start(chapter id: String) throws {
        guard let pc = index.entries[id], let row = index.sceneNumbers[id],
              index.story.scenes[row].included else { throw ReaderError.target(id) }
        try start(at: pc)
    }

    mutating func advance(choice: Int? = nil) throws {
        if finished { return }
        let previous = cursor
        var next = previous
        if awaitingChoice {
            guard let choice, choices.indices.contains(choice) else { throw ReaderError.invalidSelection }
            next.pc = choices[choice].target
        } else {
            guard choice == nil else { throw ReaderError.invalidSelection }
            next.pc += 1
        }
        try resolve(next)
        if previous.lineID != nil, previous.choiceLabels == nil {
            trail.append(previous)
            if trail.count > 120 { trail.removeFirst(trail.count - 120) }
        }
    }

    /// Roll back decisions together with the line, so replaying a branch is deterministic.
    mutating func rewind(to row: Int) throws {
        guard trail.indices.contains(row) else { throw ReaderError.outdated }
        try restoreCursor(trail[row])
        trail.removeSubrange(row...)
    }

    func snapshot() -> Bookmark {
        Bookmark(cursor: cursor, trail: trail, timestamp: Date(), title: scene?.displayTitle ?? "路线选择",
                 preview: current?.zh ?? choices.first?.label ?? "终章")
    }

    mutating func restore(_ save: Bookmark) throws {
        try restoreCursor(save.cursor)
        trail = Array(save.trail.suffix(120))
    }

    private mutating func restoreCursor(_ saved: Cursor) throws {
        let program = index.program
        if program.indices.contains(saved.pc) {
            let op = program[saved.pc]
            if (saved.ended && op.end == true) || (saved.unavailable == true && op.unavailable == true) {
                cursor = saved
                choices = []
                return
            }
            if let labels = saved.choiceLabels, op.choices != nil {
                let options = Self.available(op.choices ?? [], flags: saved.flags)
                if !options.isEmpty && labels == options.map(\.label) {
                    cursor = saved
                    choices = options
                    return
                }
            } else if let key = saved.lineID, op.line == key {
                cursor = saved
                choices = []
                return
            }
        }
        // Text and layout patches can move instruction offsets. Prefer the stable line ID.
        guard let key = saved.lineID, let pc = index.initialPC[key] else { throw ReaderError.outdated }
        try resolve(Cursor(pc: pc, flags: saved.flags))
    }

    static func available(_ items: [Choice], flags: [Int: Int]) -> [Choice] {
        items.filter { choice in (choice.tests ?? []).allSatisfy { $0.passes(flags) } }
    }

    /// Work on a copy. A malformed command cannot partially overwrite the active checkpoint.
    private mutating func resolve(_ start: Cursor) throws {
        var next = start
        next.ended = false
        next.unavailable = nil
        next.choiceLabels = nil
        for _ in 0 ..< 32_768 {
            guard index.program.indices.contains(next.pc) else { throw ReaderError.target(String(next.pc)) }
            let op = index.program[next.pc]
            if let line = op.line {
                next.lineID = line
                cursor = next
                choices = []
                return
            }
            if let options = op.choices {
                let shown = Self.available(options, flags: next.flags)
                guard !shown.isEmpty else { throw ReaderError.operation(next.pc) }
                next.choiceLabels = shown.map(\.label)
                cursor = next
                choices = shown
                return
            }
            if op.end == true || op.unavailable == true {
                next.unavailable = op.unavailable == true
                next.ended = op.unavailable != true
                cursor = next
                choices = []
                return
            }
            if let flag = op.set, let value = op.value {
                next.flags[flag] = value
            } else if let flag = op.add, let value = op.value {
                let (newValue, overflow) = next.flags[flag, default: 0].addingReportingOverflow(value)
                guard !overflow else { throw ReaderError.operation(next.pc) }
                next.flags[flag] = newValue
            } else if let target = op.target {
                if (op.tests ?? []).allSatisfy({ $0.passes(next.flags) }) {
                    next.pc = target
                    continue
                }
            } else {
                throw ReaderError.operation(next.pc)
            }
            next.pc += 1
        }
        throw ReaderError.loop
    }
}
