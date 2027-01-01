import Foundation

/// Replays reuse the book's compiled instructions. Only the entry flags and
/// bounded chapter calls differ. No separate script interpreter is involved.
struct RecallItem: Decodable, Identifiable, Sendable {
    let id: String
    let group: String
    let number: Int
    let chapters: [String]
    let flags: [Int:Int]
}
/// Album slots can intentionally address the same chapter. A new grant
/// belongs to the script's actual entry, never its display name or page.
struct RecallLedger: Sendable {
    let modeFlag:Int
    let entries:[Int:String]
    let slots:[String:String]
    let markers:Set<String>

    init(mode:Int, items:[RecallItem], positions:[String:Int], code:[Instruction]) throws {
        var registry=[Int:String]()
        var aliases=[String:String]()
        let signature=[FlagTest(flag:mode,op:"==",value:0)]
        guard !items.isEmpty, !code.contains(where:{ $0.set==mode || $0.add==mode }) else {
            throw ReaderError.operation(0)
        }
        for item in items {
            guard item.chapters.count==1, let chapter=item.chapters.first,
                  let pc=positions[chapter], code.indices.contains(pc), item.flags[mode]==1,
                  code[pc].target != nil, code[pc].tests==signature else { throw ReaderError.target(item.id) }
            let key="@recall."+chapter
            guard registry[pc].map({ $0==key }) ?? true,
                  aliases.updateValue(key,forKey:item.id)==nil else { throw ReaderError.target(item.id) }
            registry[pc]=key
        }
        modeFlag=mode
        entries=registry
        slots=aliases
        markers=Set(registry.values)
    }
}

struct RecallPosition: Codable, Equatable, Sendable {
    let id: String
    var segment = 0
}
struct RecallProgram: Sendable {
    let item: RecallItem
    let ranges: [ClosedRange<Int>]
    var route: ChapterRoute? = nil
    func range(_ position: RecallPosition) -> ClosedRange<Int>? {
        guard position.id == item.id, ranges.indices.contains(position.segment) else { return nil }
        return ranges[position.segment]
    }
}

struct Flow: Decodable {
    let start: Int
    let additional: Int?
    let entries: [String: Int]
    var code: [Instruction]
    var limits: [String:Int]?
    /// An old bookmark may have been saved at a selector now handled by script tests.
    /// These are compiled outside the normal entry, jump and recall address space.
    var legacyMenus: [SavedMenu]?
}

struct SavedMenu: Decodable {
    let stopKey: Int
    let choices: [Choice]
}

/// The legacy wire format has a discriminator in the key, not a "type" field.
/// Decode it once. A live instruction cannot carry two actions, an orphan
/// operand, or a preset on a jump. The VM switches on this closed set.
enum Instruction: Decodable, Sendable {
    case dialogue(String)
    case menu([Choice], preset: String?, stop: Int?)
    case jump(Int, conditions: [FlagTest]?)
    case assign(flag: Int, value: Int)
    case increment(flag: Int, by: Int)
    case finish(Int?)
    case blocked(Int?)

    enum Fault: String, Sendable {
        case shape = "需要一个操作和对应参数"
        case operand = "参数缺失或类型错误"
        case test = "未知的条件运算符"
        case menu = "选项列表、预设或标签无效"
        case anchor = "存档定位键重复或无效"
        case destination = "跳转目标超出范围"
        case truncated = "指令流已截断，分支缺少后续指令"
        case flag = "无效或保留的状态变量"
    }

    static let basePC = CodingUserInfoKey(rawValue: "reader.instruction.base")!

    private enum Key: String, CodingKey {
        case line, choices, preset, stopKey, set, add, value, target, tests, end, unavailable
    }

    init(from decoder: Decoder) throws {
        func problem(_ detail: Fault) -> ReaderError {
            let offset = decoder.userInfo[Self.basePC] as? Int ?? 0
            let local = decoder.codingPath.last?.intValue ?? 0
            return .script(offset + local, detail)
        }
        do {
            let box = try decoder.container(keyedBy: Key.self)
            // The arity check catches conflicting actions even when one
            // contains null. Metadata outside the instruction schema is inert.
            let n = box.allKeys.count
            if box.contains(.line) {
                guard n == 1 else { throw problem(.shape) }
                self = .dialogue(try box.decode(String.self, forKey: .line))
            } else if box.contains(.set) {
                guard n == 2 else { throw problem(.shape) }
                self = .assign(flag: try box.decode(Int.self, forKey: .set),
                               value: try box.decode(Int.self, forKey: .value))
            } else if box.contains(.target) {
                guard n == (box.contains(.tests) ? 2 : 1) else { throw problem(.shape) }
                let tests = try box.decodeIfPresent([FlagTest].self, forKey: .tests)
                guard tests?.allSatisfy(\.valid) != false else { throw problem(.test) }
                self = .jump(try box.decode(Int.self, forKey: .target), conditions: tests)
            } else if box.contains(.add) {
                guard n == 2 else { throw problem(.shape) }
                self = .increment(flag: try box.decode(Int.self, forKey: .add),
                                  by: try box.decode(Int.self, forKey: .value))
            } else {
                let stop = try box.decodeIfPresent(Int.self, forKey: .stopKey)
                let arity = box.contains(.stopKey) ? 2 : 1
                if box.contains(.choices) {
                    guard n == arity + (box.contains(.preset) ? 1 : 0) else { throw problem(.shape) }
                    let options = try box.decode([Choice].self, forKey: .choices)
                    guard options.allSatisfy({ $0.tests?.allSatisfy(\.valid) != false }) else {
                        throw problem(.test)
                    }
                    self = .menu(options, preset: try box.decodeIfPresent(String.self, forKey: .preset), stop: stop)
                } else if n == arity, box.contains(.end), try box.decode(Bool.self, forKey: .end) {
                    self = .finish(stop)
                } else if n == arity, box.contains(.unavailable), try box.decode(Bool.self, forKey: .unavailable) {
                    self = .blocked(stop)
                } else {
                    throw problem(.shape)
                }
            }
        } catch let issue as ReaderError {
            throw issue
        } catch {
            throw problem(.operand)
        }
    }

    init(target: Int, tests: [FlagTest]? = nil) { self = .jump(target, conditions: tests) }

    /// Can normal execution continue at the next address without a target?
    var fallsThrough: Bool {
        switch self {
        case .dialogue, .assign, .increment: return true
        case .jump(_, let tests): return tests?.isEmpty == false
        case .menu, .finish, .blocked: return false
        }
    }

    // Read-only projections are used by the catalogue, save migration and
    // fast random lookup. They are never used to dispatch the VM.
    var line: String? { if case let .dialogue(id) = self { return id }; return nil }
    var choices: [Choice]? { if case let .menu(rows, _, _) = self { return rows }; return nil }
    var preset: String? { if case let .menu(_, name, _) = self { return name }; return nil }
    var stopKey: Int? {
        switch self {
        case .menu(_, _, let key), .finish(let key), .blocked(let key): return key
        default: return nil
        }
    }
    var target: Int? { if case let .jump(pc, _) = self { return pc }; return nil }
    var tests: [FlagTest]? { if case let .jump(_, list) = self { return list }; return nil }
    var set: Int? { if case let .assign(id, _) = self { return id }; return nil }
    var add: Int? { if case let .increment(id, _) = self { return id }; return nil }
    var value: Int? {
        switch self {
        case .assign(_, let n), .increment(_, let n): return n
        default: return nil
        }
    }
    var end: Bool { if case .finish = self { return true }; return false }
    var unavailable: Bool { if case .blocked = self { return true }; return false }
}

struct FlagTest: Decodable, Hashable, Sendable {
    let flag: Int
    let op: String
    let value: Int

    var valid: Bool { ["==","!=",">","<",">=","<="].contains(op) }

    func passes(_ flags: [Int: Int]) -> Bool {
        let actual = flags[flag, default: 0]
        switch op {
        case "==": return actual == value
        case "!=": return actual != value
        case ">":  return actual > value
        case "<":  return actual < value
        case ">=": return actual >= value
        case "<=": return actual <= value
        default:   return false
        }
    }
}
