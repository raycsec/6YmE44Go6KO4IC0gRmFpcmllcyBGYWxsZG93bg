import Foundation

/// Snapshot on launch or when a scene becomes active. Never read defaults on
/// pointer movement. System click, selection, text entry and IME stay native.
struct ReaderInput: Equatable, Sendable {
    enum Device: String, CaseIterable, Sendable { case keyboard, gamepad, mouse }
    enum Route: Equatable { case system, resignField, game }

    let keyboard: Bool
    let mouse: Bool
    let gamepad: Bool
    let swapPaceKeys: Bool
    let reverseWheel: Bool
    let swapGamepadButtons: Bool
    let bindings: ReaderBindings

    static let keyboardSetting = "ReaderKeyboardEnabled"
    static let mouseSetting = "ReaderMouseEnabled"
    static let gamepadSetting = "ReaderGamepadEnabled"
    static let swapPaceKeysSetting = "ReaderSwapPaceKeys"
    static let reverseWheelSetting = "ReaderReverseWheel"
    static let swapGamepadButtonsSetting = "ReaderSwapGamepadButtons"

    init(settings: UserDefaults = .standard) {
        func enabled(_ key: String) -> Bool {
            settings.object(forKey:key) == nil || settings.bool(forKey:key)
        }
        keyboard = enabled(Self.keyboardSetting)
        mouse = enabled(Self.mouseSetting)
        gamepad = enabled(Self.gamepadSetting)
        // Unset mappings preserve the controls used by existing installations.
        swapPaceKeys = settings.bool(forKey: Self.swapPaceKeysSetting)
        reverseWheel = settings.bool(forKey: Self.reverseWheelSetting)
        swapGamepadButtons = settings.bool(forKey: Self.swapGamepadButtonsSetting)
        bindings = ReaderBindings(data: settings.data(forKey: ReaderBindings.storageKey),
                                  swapPace: swapPaceKeys, swapAB: swapGamepadButtons,
                                  reverseWheel: reverseWheel)
    }

    /// A focused search owns arrows, Return, shortcuts and text. Back first
    /// removes focus. A modal editor has a separate cancellation ticket.
    func route(_ device: Device, available: Bool, editing: Bool,
               prompt: Bool, back: Bool) -> Route {
        guard available else { return .system }
        switch device {
        case .keyboard: guard keyboard else { return .system }
        case .mouse: guard mouse else { return .system }
        case .gamepad: guard gamepad else { return .system }
        }
        if editing {
            guard back else { return .system }
            if !prompt { return .resignField }
        }
        return .game
    }
}

/// Physical controls are distinct from navigation intents. Never persist localized
/// text, HID layout names, controller identifiers or a per-title game preference.
enum ReaderCommand: String, CaseIterable, Sendable {
    case up, down, left, right, accept, back, previous, next
    case menu, history, bookmarks, replay, automatic, fast, hide, space, unbound
    case control  // Fixed left/right hold with its own press lifetime.

    var repeats: Bool {
        switch self {
        case .left, .right, .up, .down, .previous, .next: return true
        default: return false
        }
    }

    static func resolve(_ actions: Set<Self>) -> Self? {
        if actions.contains(.back) { return .back }
        let other = actions.subtracting([.accept])
        return other.isEmpty ? actions.first : other.count == 1 ? other.first : nil
    }
}

/// A settings snapshot. Source names are stable and independent across devices.
/// Hardware-level swaps apply after the editable map, so old Settings switches
/// continue to work even when the player customizes other buttons.
struct ReaderBindings: Equatable, Sendable {
    typealias Device = ReaderInput.Device
    typealias Map = [String:ReaderCommand]
    static let storageKey = "ReaderInputBindings.v1"
    static let changed = Notification.Name("ReaderInputBindings.changed")
    private static let needed: Set<ReaderCommand> = [.up,.down,.left,.right,.accept,.back]
    private static let base: [Device:Map] = [
        .keyboard: [
            "Up":.up, "Down":.down, "Left":.left, "Right":.right,
            "Enter":.accept, "Esc":.back, "Space":.space, "Delete":.hide,
            "PgUp":.previous, "PgDn":.next, "M":.menu, "R":.history, "S":.bookmarks,
            "V":.replay, "A":.automatic, "F":.fast
        ],
        .gamepad: [
            "Up":.up, "Down":.down, "Left":.left, "Right":.right,
            "A":.accept, "B":.back, "X":.history, "Y":.menu,
            "L1":.previous, "R1":.next, "L2":.replay, "R2":.automatic
        ],
        .mouse: ["RightClick":.back, "WheelUp":.history, "WheelDown":.accept]
    ]
    private static let keyboardSlots = [
        "Up","Down","Left","Right","Enter","Esc","Space","Delete","PgUp","PgDn"
    ] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890".map(String.init)
    static func slots(_ device:Device) -> [String] {
        switch device {
        case .keyboard: return keyboardSlots
        case .gamepad: return ["Up","Down","Left","Right","A","B","X","Y","L1","R1","L2","R2"]
        case .mouse: return ["RightClick","WheelUp","WheelDown"]
        }
    }
    static func choices(_ device:Device) -> [ReaderCommand] {
        ReaderCommand.allCases.filter {
            $0 != .control && ($0 != .space || device == .keyboard)
        }
    }
    private var maps: [Device:Map] = [:]
    private let swaps: Set<Device>

    init(data:Data?, swapPace:Bool, swapAB:Bool, reverseWheel:Bool) {
        var active = Set<Device>()
        if swapPace { active.insert(.keyboard) }
        if swapAB { active.insert(.gamepad) }
        if reverseWheel { active.insert(.mouse) }
        swaps = active
        let saved = Self.decode(data)
        for device in Device.allCases {
            let map = saved[device] ?? Self.base[device,default:[:]]
            maps[device] = translated(map, device)
        }
    }

    private static func decode(_ data:Data?) -> [Device:Map] {
        guard let data, data.count <= 8192,
              let raw = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return [:] }
        var result = [Device:Map]()
        for device in Device.allCases {
            guard let fields = raw[device.rawValue] as? [String:String] else { continue }
            let map = fields.compactMapValues(ReaderCommand.init(rawValue:))
            guard map.count == fields.count, valid(map,for:device) else { continue }
            result[device] = map
        }
        return result
    }

    private static func valid(_ map:Map, for device:Device) -> Bool {
        let values = Set(map.values)
        return Set(map.keys).isSubset(of:slots(device)) && !values.contains(.unbound)
            && values.count == map.count && values.isSubset(of:choices(device))
            && (device == .mouse || needed.isSubset(of:values))
    }

    private func translated(_ raw:Map, _ device:Device) -> Map {
        guard swaps.contains(device) else { return raw }
        let pair: (String,String)
        switch device {
        case .keyboard: pair = ("A","F")
        case .gamepad: pair = ("A","B")
        case .mouse: pair = ("WheelUp","WheelDown")
        }
        var result = raw
        result[pair.0] = raw[pair.1]
        result[pair.1] = raw[pair.0]
        return result
    }

    /// Drafts describe buttons the player sees. If a Settings swap changed
    /// while the editor was inactive, apply that newer swap to the saved map.
    func encode() -> Data? {
        var raw = [String:[String:String]]()
        for device in Device.allCases {
            guard let visible = maps[device], Self.valid(visible,for:device) else { return nil }
            let canonical = translated(visible,device)
            if canonical != Self.base[device] {
                raw[device.rawValue] = canonical.mapValues(\.rawValue)
            }
        }
        return try? JSONSerialization.data(withJSONObject:raw,options:.sortedKeys)
    }

    subscript(_ device:Device,_ slot:String) -> ReaderCommand {
        maps[device]?[slot] ?? .unbound
    }
    func slot(for action:ReaderCommand,on device:Device) -> String? {
        maps[device]?.first(where:{ $0.value == action })?.key
    }
    func customized(_ device:Device) -> Bool {
        maps[device] != translated(Self.base[device,default:[:]],device)
    }
    mutating func reset(_ device:Device) {
        maps[device] = translated(Self.base[device,default:[:]], device)
    }
    /// Moving an occupied action swaps the displaced action into its old
    /// position. Never strand a keyboard or gamepad without a way back.
    @discardableResult
    mutating func assign(_ action:ReaderCommand,to slot:String,on device:Device) -> Bool {
        guard var next = maps[device], Self.slots(device).contains(slot),
              Self.choices(device).contains(action) else { return false }
        if let prior = self.slot(for:action,on:device) { next[prior] = next[slot] }
        next[slot] = action == .unbound ? nil : action
        guard Self.valid(next,for:device) else { return false }
        maps[device] = next
        return true
    }
}

/// The two Control keys each own a hold. Releasing one must not stop the
/// other. Repeated key-down events and stale key-ups after suspension are inert.
struct ReaderControlHold {
    enum Side: Hashable { case left, right }
    private struct Claim { let contact: ObjectIdentifier? }
    private var held = [Side:Claim]()

    mutating func begin(_ side: Side, contact: AnyObject? = nil) -> Bool {
        guard held[side] == nil else { return false }
        held[side] = Claim(contact:contact.map(ObjectIdentifier.init))
        return held.count == 1
    }

    mutating func end(_ side: Side, contact: AnyObject? = nil) -> Bool {
        // A cancelled press can finish after a new press on the same side.
        guard let owner=held[side], owner.contact == contact.map(ObjectIdentifier.init) else { return false }
        held[side]=nil
        return held.isEmpty
    }

    mutating func cancel() -> Bool {
        guard !held.isEmpty else { return false }
        held.removeAll(keepingCapacity:true)
        return true
    }
}

#if canImport(UIKit) && canImport(SwiftUI)
import SwiftUI
import UIKit
import GameController

extension ReaderBindings {
    @MainActor static func keyboardSlot(_ code:UIKeyboardHIDUsage) -> String? {
        switch code {
        case .keyboardReturnOrEnter,.keypadEnter,.keyboardReturn:return "Enter"
        case .keyboardEscape:return "Esc"
        case .keyboardLeftArrow:return "Left"
        case .keyboardRightArrow:return "Right"
        case .keyboardUpArrow:return "Up"
        case .keyboardDownArrow:return "Down"
        case .keyboardSpacebar:return "Space"
        case .keyboardDeleteOrBackspace,.keyboardDeleteForward:return "Delete"
        case .keyboardPageUp:return "PgUp"
        case .keyboardPageDown:return "PgDn"
        default:
            // Use the physical HID usage, not composition text or a localized
            // character. HID's contiguous letter and number rows end with 0.
            let first = Int(UIKeyboardHIDUsage.keyboardA.rawValue)
            let index = Int(code.rawValue) - first
            return (0..<36).contains(index) ? keyboardSlots[10 + index] : nil
        }
    }

    @MainActor func key(_ key:UIKey, genericReader:Bool, editing:Bool) -> ReaderCommand? {
        let flags = key.modifierFlags
        guard flags.intersection([.command,.alternate]).isEmpty else { return nil }
        let code = key.keyCode
        if editing {
            // A remapped letter must never cancel a text field or an IME.
            return code == .keyboardEscape && !flags.contains(.control) ? .back : nil
        }
        if code == .keyboardLeftControl || code == .keyboardRightControl { return .control }
        guard !flags.contains(.control) else { return nil }
        if code == .keyboardUpArrow && flags.contains(.shift) { return .history }
        guard let id = Self.keyboardSlot(code) else { return nil }
        let action = self[.keyboard,id]
        if action != .unbound { return action }
        // Preserve H as a second history shortcut on unmodified generic layouts.
        return code == .keyboardH && genericReader && !flags.contains(.shift) &&
            !customized(.keyboard) ? .history : nil
    }

    /// A stick and a d-pad both emit the player's chosen logical direction.
    /// Physical OS-level controller remapping has already happened here.
    @MainActor func controls(_ pad:GCExtendedGamepad) -> [(GCControllerButtonInput,ReaderCommand)] {
        let physical:[(GCControllerButtonInput,String)] = [
            (pad.dpad.up,"Up"), (pad.dpad.down,"Down"), (pad.dpad.left,"Left"), (pad.dpad.right,"Right"),
            (pad.leftThumbstick.up,"Up"), (pad.leftThumbstick.down,"Down"),
            (pad.leftThumbstick.left,"Left"), (pad.leftThumbstick.right,"Right"),
            (pad.buttonA,"A"), (pad.buttonB,"B"), (pad.buttonX,"X"), (pad.buttonY,"Y"),
            (pad.leftShoulder,"L1"), (pad.rightShoulder,"R1"),
            (pad.leftTrigger,"L2"), (pad.rightTrigger,"R2")
        ]
        return physical.compactMap { button,slot in
            let command = self[.gamepad,slot]
            return command == .unbound ? nil : (button,command)
        }
    }

    static func caption(_ slot:String,language l:SubtitleLanguage) -> String {
        switch slot {
        case "Up": return "↑"
        case "Down": return "↓"
        case "Left": return "←"
        case "Right": return "→"
        case "RightClick": return l.ui("右键","右クリック")
        case "WheelUp": return l.ui("向上滚动","上にスクロール")
        case "WheelDown": return l.ui("向下滚动","下にスクロール")
        default: return slot
        }
    }
}

extension ReaderCommand {
    var padButton: ReadingPadButton? {
        switch self {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .accept,.space: return .accept
        case .back: return .back
        case .history: return .history
        default: return nil
        }
    }
    var key: ReaderKey? {
        switch self {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .accept: return .enter
        case .space: return .space
        case .back: return .escape
        case .history: return .history
        case .previous: return .previous
        case .next: return .next
        case .automatic: return .auto
        case .fast: return .fast
        case .control: return .control
        case .bookmarks: return .bookmarks
        case .hide: return .hide
        case .menu,.replay,.unbound: return nil
        }
    }
    func title(_ l:SubtitleLanguage) -> String {
        switch self {
        case .up: return l.ui("向上","上へ")
        case .down: return l.ui("向下","下へ")
        case .left: return l.ui("向左 / 减少","左へ / 減らす")
        case .right: return l.ui("向右 / 增加","右へ / 増やす")
        case .accept: return l.ui("确认 / 前进","決定 / 進む")
        case .back: return l.ui("取消 / 返回","キャンセル / 戻る")
        case .previous: return l.ui("上一页","前のページ")
        case .next: return l.ui("下一页","次のページ")
        case .menu: return l.ui("阅读菜单","読書メニュー")
        case .history: return l.ui("回看 / 原图对照","履歴 / 原画比較")
        case .bookmarks: return l.ui("存档和读档","セーブ・ロード")
        case .replay: return l.ui("重播配音","ボイス再生")
        case .automatic: return l.ui("自动 / 暂停","オート / 一時停止")
        case .fast: return l.ui("快进至下一停顿","次の停止位置まで早送り")
        case .hide: return l.ui("收起 / 显示","非表示 / 表示")
        case .space: return l.ui("菜单确认 / 阅读时显隐","メニュー決定 / 読書中の表示切替")
        case .control: return l.ui("按住连续快进","長押しで連続早送り")
        case .unbound: return l.ui("未分配","割り当てなし")
        }
    }
}

extension ReaderInput.Device {
    func title(_ l:SubtitleLanguage) -> String {
        switch self {
        case .keyboard: return l.ui("键盘","キーボード")
        case .mouse: return l.ui("鼠标","マウス")
        case .gamepad: return l.ui("手柄","コントローラ")
        }
    }
}

/// Each editor works on a draft. D-pad navigation continues to use the last
/// committed controls until the user explicitly accepts the new map.
@MainActor
struct ReaderInputEditor: View {
    private typealias Device = ReaderInput.Device
    private enum Item: Hashable {
        case cancel, reset, save, tab(Device), slot(String), action(ReaderCommand)
    }
    let language: SubtitleLanguage
    let close: () -> Void
    init(language: SubtitleLanguage, close: @escaping () -> Void) {
        self.language = language
        self.close = close
        let input = ReaderInput()
        _initial = State(initialValue:input)
        _draft = State(initialValue:input.bindings)
    }
    @EnvironmentObject private var pads: ReaderGamepads
    @EnvironmentObject private var shelf: Shelf
    @State private var ticket = UUID()
    @State private var mountedEditor: UInt64?
    @State private var visit: UInt64 = 0
    @State private var initial: ReaderInput
    @State private var draft: ReaderBindings
    @State private var device: Device = .keyboard
    @State private var selecting: String?
    @State private var focus: Item = .tab(.keyboard)
    @State private var notice = ""
    private func word(_ zh:String,_ ja:String) -> String { language.ui(zh,ja) }
    private func caption(_ id:String) -> String { ReaderBindings.caption(id,language:language) }

    private var header:[Item] {
        selecting == nil ? [.cancel,.reset,.save] : [.cancel]
    }
    private var rows:[Item] {
        if selecting != nil {
            return ReaderBindings.choices(device).map(Item.action)
        }
        return Device.allCases.map(Item.tab) + ReaderBindings.slots(device).map(Item.slot)
    }
    // This app is hosted by a UIKit scene. Its delegate updates this exact
    // Shelf, including when the editor is shown inside a full-screen cover.
    // A touch on a visible control does not depend on physical input focus.
    private var active: Bool {
        mountedEditor == shelf.editorVisit && shelf.foreground && !shelf.exitCommitted
    }
    private var heading:String {
        guard let id = selecting else { return word("操作方式","操作設定") }
        return device.title(language).replacingOccurrences(of:"\n",with:" / ") + " · " + caption(id)
    }
    private var explanation:String {
        if selecting != nil {
            return word("选用已有操作会交换两键。保留四向、确认和返回。",
                        "設定済みの操作は入れ替わります。方向・決定・戻るは必須です。")
        }
        let enabled = initial
        switch device {
        case .keyboard:
            return enabled.keyboard
                ? word("按住 Control 连续快进。编辑文字时暂停快捷键。更改后按保存。",
                       "Control 長押しで早送り。文字入力中は無効です。変更後は保存してください。")
                : word("键盘快捷键已在系统设置中关闭。","キーボード操作はシステム設定でオフです。")
        case .gamepad:
            return enabled.gamepad
                ? word("十字键和左摇杆共用方向。L1、R1 是肩键，L2、R2 是扳机。",
                       "方向パッドと左スティックは共通です。L1・R1 はショルダー、L2・R2 はトリガーです。")
                : word("手柄已在系统设置中关闭。","コントローラはシステム設定でオフです。")
        case .mouse:
            return enabled.mouse
                ? word("左键点按。以下设置用于阅读画面。可滚动的列表优先响应滚轮。",
                       "左クリックで選択。以下は読書画面の設定です。リスト上ではスクロールを優先します。")
                : word("鼠标快捷操作已在系统设置中关闭。","マウスのショートカットはシステム設定でオフです。")
        }
    }

    // The editor already owns a single physical input session. Paint ordinary
    // SwiftUI buttons without registering a second set of focus targets.
    @MainActor
    private struct MappingStyle: ButtonStyle {
        let skin: ClassicSkin?
        let prominent: Bool
        let row: Bool
        let focused: Bool
        let selected: Bool

        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed
            let accent = skin == nil ? Steel.gold : Antique.gilt
            return configuration.label
                .foregroundColor(selected || focused ? accent : (skin == nil ? Steel.ivory : Antique.ivory))
                .padding(.horizontal, row ? 10 : 5)
                .padding(.vertical, row ? 7 : 4)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                .background {
                    face(pressed).allowsHitTesting(false).accessibilityHidden(true)
                }
                .overlay {
                    Rectangle().strokeBorder(focused ? accent : (selected ? accent.opacity(0.8) : Steel.line),
                                             lineWidth: focused ? 2 : 1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .brightness(pressed ? 0.13 : 0)
                .contentShape(Rectangle())
        }

        @ViewBuilder private func face(_ pressed: Bool) -> some View {
            if row {
                if skin != nil { (selected || focused ? Antique.deep : Antique.night.opacity(0.88)) }
                else { (selected || focused ? Steel.raised : Steel.panel) }
            } else if let skin {
                ZStack {
                    Antique.deep
                    if prominent || selected {
                        BrassBackdrop(skin: skin)
                        Color.black.opacity(0.35)
                    } else {
                        let key = skin.third ? "saveReturn" : "blue"
                        let columns = skin.third ? 3 : 4
                        let column = ControlFrame.column(columns: columns, enabled: true, selected: false,
                                                         pressed: pressed, hover: focused)
                        SourceBezel(skin: skin, key: key, columns: columns, column: column)
                        Antique.night.opacity(0.63)
                    }
                }
                .modifier(Beveled(metallic: prominent || selected, inset: pressed || selected))
            } else {
                (prominent ? Steel.ruby : (selected ? Antique.deep : Steel.raised))
            }
        }
    }

    @ViewBuilder private func buttonLabel(_ item: Item, _ label: String, _ value: String?,
                                          selected: Bool, row: Bool, narrow: Bool) -> some View {
        let point: CGFloat = narrow ? 14 : 16
        if row {
            HStack(spacing: 8) {
                Text(verbatim: label)
                    .font(shelf.classic == nil ? .system(size: point, weight: .semibold) : Antique.type(point))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if let value {
                    if case .action = item {
                        Image(systemName: "arrow.left.arrow.right").font(.caption).accessibilityHidden(true)
                    }
                    Text(verbatim: value).font(.system(size: point - 1, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.trailing)
                }
                if selected {
                    Image(systemName: "checkmark").font(.callout.bold()).accessibilityHidden(true)
                } else if case .slot = item {
                    Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                }
            }
        } else {
            HStack(spacing: 4) {
                if selected && !narrow {
                    Image(systemName: "checkmark").font(.caption.bold()).accessibilityHidden(true)
                }
                Text(verbatim: label)
                    .font(shelf.classic == nil ? .system(size: point, weight: .semibold) : Antique.type(point))
                    .multilineTextAlignment(.center)
                    .lineLimit(narrow ? 3 : 2)
                    .minimumScaleFactor(0.70)
            }
        }
    }

    private func button(_ item: Item, _ label: String, value: String? = nil, selected: Bool = false,
                        narrow: Bool = false, identifier: String) -> some View {
        let generation = visit
        let row: Bool
        switch item {
        case .slot, .action: row = true
        default: row = false
        }
        return Button {
            guard generation == visit else { return }
            activate(item)
        } label: {
            buttonLabel(item, label, value, selected: selected, row: row, narrow: narrow)
        }
        .buttonStyle(MappingStyle(skin: shelf.classic, prominent: item == .save,
                                  row: row, focused: focus == item, selected: selected))
        .accessibilityIdentifier("input-map-" + identifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .id(item)
    }

    private var title: some View {
        Text(verbatim: heading)
            .font(shelf.classic == nil ? .headline : Antique.type(18))
            .foregroundColor(shelf.classic == nil ? Steel.gold : Antique.gilt)
            .multilineTextAlignment(.center).minimumScaleFactor(0.72).lineLimit(3)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
    }

    private func topBar(narrow: Bool, inlineTitle: Bool) -> some View {
        HStack(spacing: narrow ? 4 : 7) {
            button(.cancel, selecting == nil ? word("取消","キャンセル") : word("返回","戻る"),
                   narrow: narrow, identifier: "cancel")
                .frame(maxWidth: inlineTitle ? 110 : .infinity)
            if inlineTitle { title }
            if selecting == nil {
                button(.reset, word("恢复本页","初期化"), narrow: narrow, identifier: "reset")
                    .frame(maxWidth: inlineTitle ? 120 : .infinity)
                button(.save, word("保存","保存"), narrow: narrow, identifier: "save")
                    .frame(maxWidth: inlineTitle ? 104 : .infinity)
            }
        }
    }

    private func tabs(narrow: Bool) -> some View {
        HStack(spacing: narrow ? 4 : 7) {
            ForEach(Device.allCases, id: \.self) { tab in
                button(.tab(tab), tab.title(language), selected: tab == device,
                       narrow: narrow, identifier: tab.rawValue)
            }
        }
    }

    @ViewBuilder private var feedback: some View {
        if !notice.isEmpty {
            Text(verbatim: notice)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(shelf.classic == nil ? Steel.gold : Antique.gilt)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("input-map-result")
        }
    }

    @ViewBuilder private func content(narrow: Bool) -> some View {
        Text(verbatim: explanation)
            .font(.system(size: 14))
            .foregroundColor(shelf.classic == nil ? Steel.silver : Antique.highlight)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .accessibilityIdentifier("input-map-note")
        if let slot = selecting {
            ForEach(ReaderBindings.choices(device), id: \.self) { action in
                let owner = draft.slot(for: action, on: device)
                let detail: String? = owner.flatMap { $0 == slot ? nil : caption($0) }
                button(.action(action), action.title(language), value: detail,
                       selected: draft[device,slot] == action, narrow: narrow,
                       identifier: "assign-" + action.rawValue)
            }
        } else {
            ForEach(ReaderBindings.slots(device), id: \.self) { id in
                button(.slot(id), caption(id), value: draft[device,id].title(language),
                       narrow: narrow, identifier: device.rawValue + "-" + id)
            }
        }
    }

    private func editor(size: CGSize) -> some View {
        let narrow = size.width < (language == .both ? 480 : 400)
        let inlineTitle = selecting != nil || !narrow
        let pin = size.height >= 230 && size.width >= 320
        let pinFeedback = pin && (size.height >= 300 || size.width >= 540)
        let padding: CGFloat = size.width < 300 || size.height < 210 ? 4 : 9
        return VStack(spacing: pin ? 7 : 4) {
            // Keep the way out reachable even at the end of a long key list.
            topBar(narrow: narrow, inlineTitle: inlineTitle)
            if pin && selecting == nil { tabs(narrow: narrow) }
            if pinFeedback { feedback }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 5) {
                        if !inlineTitle { title }
                        if !pin && selecting == nil { tabs(narrow: narrow) }
                        if !pinFeedback { feedback.id("input-map-feedback") }
                        content(narrow: narrow)
                    }
                }
                .id(device.rawValue + "-" + (selecting ?? ""))
                .onAppear {
                    if case .slot = focus { proxy.scrollTo(focus, anchor: .center) }
                    if case .action = focus { proxy.scrollTo(focus, anchor: .center) }
                }
                .onChange(of: notice) { message in
                    if !pinFeedback && !message.isEmpty {
                        proxy.scrollTo("input-map-feedback", anchor: .top)
                    }
                }
                .onChange(of: focus) { target in
                    if case .tab = target {
                        if !pin { proxy.scrollTo(target, anchor: .top) }
                    } else if !header.contains(target) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
        }
        .padding(padding).frame(maxWidth: 860, maxHeight: .infinity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var body: some View {
        GeometryReader { geometry in
            editor(size: geometry.size)
        }
        .background {
            if let skin = shelf.classic { StoneBackdrop(skin: skin) }
            else { Steel.ink }
        }
        .accessibilityElement(children:.contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("input-map")
        .accessibilityAction(.escape) { activate(.cancel) }
        .background(ReaderSheetMarker(pads:pads,ticket:ticket).allowsHitTesting(false).accessibilityHidden(true))
        .onAppear {
            mountedEditor = shelf.editorVisit
            pads.beginMapping(ticket)
        }
        .onDisappear { retire() }
        .onChange(of:shelf.foreground) { foreground in
            visit &+= 1
            pads.revokePending()
            guard foreground, active else { return }
            let latest = ReaderInput()
            if latest != initial {
                draft = ReaderBindings(data:draft.encode(), swapPace:latest.swapPaceKeys,
                                       swapAB:latest.swapGamepadButtons, reverseWheel:latest.reverseWheel)
                initial = latest
            }
        }
        .onReceive(pads.presses) { event in
            guard event.0 == ticket, pads.ownsMapping, pads.topFocusPrompt == ticket,
                  active else { return }
            switch event.1 {
            case .back: activate(.cancel)
            case .accept: activate(focus)
            case .up,.down,.left,.right: move(event.1)
            case .history: break
            }
        }
    }

    private func move(_ button:ReadingPadButton) {
        let forward = button == .down || button == .right
        let track = header + rows
        guard let i = track.firstIndex(of:focus) else { focus = .cancel; return }
        if selecting == nil {
            if case .tab(let tab) = focus {
                if button == .down { focus = .slot(ReaderBindings.slots(device)[0]); return }
                if button == .up { focus = .save; return }
                if let index = Device.allCases.firstIndex(of:tab) {
                    let all = Device.allCases
                    activate(.tab(all[(index + (forward ? 1:all.count-1)) % all.count]))
                    return
                }
            }
            if button == .down && header.contains(focus) { focus = .tab(device); return }
            if button == .up && i == header.count + Device.allCases.count {
                focus = .tab(device); return
            }
        }
        focus = track[(i + (forward ? 1:track.count-1)) % track.count]
    }

    private func activate(_ item:Item) {
        guard active else {
            // An interrupted parent navigation may invalidate the edit token
            // before the sheet disappears. Let its own Cancel discard the draft.
            if item == .cancel, mountedEditor != nil { finish() }
            return
        }
        visit &+= 1
        pads.revokePending()
        notice = ""
        switch item {
        case .cancel:
            if let id = selecting {
                selecting=nil
                focus = .slot(id)
            } else { finish() }
        case .save:
            guard selecting == nil else { return }
            guard let data = draft.encode() else {
                notice = word("按键分配无效。请恢复本页或取消。","割り当てが無効です。このページを初期化するか、キャンセルしてください。")
                return
            }
            finish(saving:data)
        case .reset:
            guard selecting == nil else { return }
            draft.reset(device)
            notice = word("已恢复本页的默认分配，保存后生效。","このページを初期設定に戻しました。保存すると反映されます。")
            focus = .tab(device)
        case .tab(let tab):
            guard selecting == nil else { return }
            device=tab
            focus=item
        case .slot(let id):
            guard selecting == nil, ReaderBindings.slots(device).contains(id) else { return }
            selecting = id
            focus = .action(draft[device,id])
        case .action(let action):
            guard let id = selecting else { return }
            let previous = draft.slot(for:action,on:device)
            guard draft.assign(action,to:id,on:device) else {
                notice = word("请先把原操作分配给另一键，避免失去方向、确认或返回。",
                              "方向・決定・戻るを残すため、元の操作を先に別のキーに割り当ててください。")
                focus = item
                return
            }
            if let old = previous, old != id {
                notice = language.paired { l in
                    let lhs = ReaderBindings.caption(id,language:l), rhs = ReaderBindings.caption(old,language:l)
                    return l.ui("\(lhs) 与 \(rhs) 的操作已交换，保存后生效。","\(lhs) と \(rhs) を入れ替えました。保存すると反映されます。")
                }
            } else {
                notice = word("保存后生效。","保存すると反映されます。")
            }
            selecting=nil
            focus = .slot(id)
        }
    }

    private func retire() {
        guard mountedEditor != nil else { return }
        mountedEditor = nil
        visit &+= 1
        pads.endMapping(ticket)
    }

    private func finish(saving data:Data? = nil) {
        // Retire before synchronous settings observers can re-enter the editor.
        retire()
        if let data {
            UserDefaults.standard.set(data,forKey:ReaderBindings.storageKey)
            NotificationCenter.default.post(name:ReaderBindings.changed,object:nil)
        }
        close()
    }
}
#endif
