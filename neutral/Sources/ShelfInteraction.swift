/// Resolves a key against the current reader surface. This value owns no
/// views or playback state, so a change of layout cannot consume a choice.
struct ShelfInteraction {
    enum Command: Equatable {
        case reader(ReaderKey.Action)
        case focus(Int)
        case confirm
    }

    let panel: ReaderPanel?
    let hidden: Bool
    let stopped: Bool
    let skipping: Bool
    let choiceCount: Int

    private var showsChoices: Bool {
        panel == nil && !hidden && stopped && choiceCount > 0
    }

    func acceptsChoice(_ row: Int) -> Bool {
        showsChoices && row >= 0 && row < choiceCount
    }

    func command(for key: ReaderKey, focus: Int?) -> Command? {
        if showsChoices {
            switch key {
            case .enter:
                // An unfocused Enter is consumed without selecting a default.
                return .confirm
            case .up, .down, .left, .right:
                let forward = key == .down || key == .right
                guard let focus, acceptsChoice(focus) else {
                    return .focus(forward ? 0 : choiceCount - 1)
                }
                if forward { return .focus(focus == choiceCount - 1 ? 0 : focus + 1) }
                return .focus(focus == 0 ? choiceCount - 1 : focus - 1)
            default: break
            }
        }
        return key.action(panel: panel, hidden: hidden, stopped: stopped, skipping: skipping)
            .map(Command.reader)
    }
}

#if os(iOS)
import SwiftUI
import UIKit

// The rendered label, accessibility action, and eligibility stay with the
// original control. A physical activation calls the same SwiftUI trigger.
@MainActor
protocol ReaderControlArt: PrimitiveButtonStyle {
    associatedtype PaintedLabel: View
    @ViewBuilder func paint(configuration: ButtonStyleConfiguration) -> PaintedLabel
}

private struct ReaderButtonPaint<Art: ReaderControlArt>: ButtonStyle {
    let art: Art
    func makeBody(configuration: Configuration) -> some View {
        art.paint(configuration: configuration)
    }
}

extension ReaderControlArt {
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(ReaderButtonPaint(art: self))
            .readerFocusAction { configuration.trigger() }
    }
}

private struct ReaderStandardControl<Style: PrimitiveButtonStyle>: PrimitiveButtonStyle {
    let style: Style
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(style)
            .readerFocusAction { configuration.trigger() }
    }
}

struct ReaderFocusSwitch: View {
    let title: String
    @Binding private var value: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        self._value = isOn
    }
    var body: some View {
        Toggle(title, isOn: $value).readerFocusToggle($value)
    }
}

private struct ReaderControlScope: Equatable {
    var panel: ReaderPanel?
    var prompt: UUID?
    var level = 0
}

private struct ReaderScopeKey: EnvironmentKey {
    static let defaultValue = ReaderControlScope()
}

private struct ReaderAlternateKey: EnvironmentKey {
    static var defaultValue: (@MainActor () -> Void)? { nil }
}

private extension EnvironmentValues {
    var readerControlScope: ReaderControlScope {
        get { self[ReaderScopeKey.self] }
        set { self[ReaderScopeKey.self] = newValue }
    }
    var readerAlternate: (@MainActor () -> Void)? {
        get { self[ReaderAlternateKey.self] }
        set { self[ReaderAlternateKey.self] = newValue }
    }
}

@MainActor
extension View {
    func readerInteractiveStyle<Style: PrimitiveButtonStyle>(_ style: Style) -> some View {
        buttonStyle(ReaderStandardControl(style: style))
    }
    func readerFocusPanel(_ panel: ReaderPanel?) -> some View {
        transformEnvironment(\.readerControlScope) { $0.panel = panel }
    }
    func readerFocusPrompt(_ prompt: UUID?) -> some View {
        transformEnvironment(\.readerControlScope) {
            if let prompt { $0.prompt = prompt }
        }
    }
    func readerFocusLayer() -> some View {
        transformEnvironment(\.readerControlScope) { $0.level += 1 }
    }
    func readerFocusAlternate(_ enabled: Bool, action: @escaping @MainActor () -> Void) -> some View {
        let alternate: (@MainActor () -> Void)?
        if enabled { alternate = action }
        else { alternate = nil }
        return environment(\.readerAlternate, alternate)
    }
    func readerFocusAction(_ action: @escaping @MainActor () -> Void) -> some View {
        modifier(ReaderFocusRegistration(action: action))
    }
    /// Prefer the toolbar on first entry. The picture itself remains an
    /// ordinary target and is still reachable when the toolbar is hidden.
    func readerFocusSurface(_ action: @escaping @MainActor () -> Void) -> some View {
        modifier(ReaderFocusRegistration(surface: true, action: action))
    }
    func readerFocusAdjust(_ adjust: @escaping @MainActor (Int) -> Void) -> some View {
        modifier(ReaderFocusRegistration(adjust: adjust))
    }
    func readerFocusToggle(_ value: Binding<Bool>) -> some View {
        readerFocusAction { value.wrappedValue.toggle() }
    }
    func readerFocusValues<Value: Equatable>(_ value: Binding<Value>, values: [Value]) -> some View {
        readerFocusAdjust { direction in
            guard !values.isEmpty else { return }
            let forward = direction > 0
            let offset = values.firstIndex(of: value.wrappedValue) ?? (forward ? -1 : 0)
            value.wrappedValue = values[(offset + (forward ? 1 : -1) + values.count) % values.count]
        }
    }
    func readerFocusEditor(_ page: ReaderPanels.Editor, shelf: Shelf) -> some View {
        let panel = shelf.panel, sheet = shelf.sheetVisit, visit = shelf.editorVisit
        let path = shelf.editorPath
        return readerFocusAction {
            guard let panel, shelf.panel == panel, shelf.sheetVisit == sheet,
                  shelf.editorVisit == visit, shelf.editorPath == path, shelf.acceptsGamepadInput else { return }
            shelf.navigateEditors(to: path + [page], root: panel, visit: sheet)
        }
    }
    func readerFocusDestination(_ panel: ReaderPanel, shelf: Shelf) -> some View {
        let sheet = shelf.sheetVisit, visit = shelf.editorVisit
        return readerFocusAction {
            guard shelf.panel == .menu, shelf.sheetVisit == sheet, shelf.editorVisit == visit,
                  shelf.editorPath.isEmpty, shelf.acceptsGamepadInput else { return }
            shelf.show(panel)
        }
    }
}

// Registration stays behind the native control. Only a focused item draws a
// border over its label. Never put a platform view above a touch target.
@MainActor
private struct ReaderFocusRegistration: ViewModifier {
    let surface: Bool
    let action: (@MainActor () -> Void)?
    let adjust: (@MainActor (Int) -> Void)?
    @State private var outline = ReaderFocusCell.Mark.none

    init(surface: Bool = false, action: (@MainActor () -> Void)? = nil,
         adjust: (@MainActor (Int) -> Void)? = nil) {
        self.surface = surface
        self.action = action
        self.adjust = adjust
    }

    func body(content: Content) -> some View {
        let display = $outline
        content
            .background {
                ReaderFocusMarker(surface: surface, action: action, adjust: adjust) {
                    display.wrappedValue = $0
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .overlay {
                if outline != .none {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(outline == .editing ? Color(uiColor: .systemMint)
                                                         : Color(uiColor: .systemYellow), lineWidth: 2.5)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onDisappear {
                if outline != .none { outline = .none }
            }
    }
}

// Registration is passive. Only a navigation command samples geometry, so
// animation, text reveal, and the display refresh rate produce no scans.
private struct ReaderFocusMarker: UIViewRepresentable {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.readerControlScope) private var scope
    @Environment(\.readerAlternate) private var alternate
    @State private var identity = UUID()
    let surface: Bool
    var action: (@MainActor () -> Void)?
    var adjust: (@MainActor (Int) -> Void)?

    let draw: @MainActor (ReaderFocusCell.Mark) -> Void

    init(surface: Bool, action: (@MainActor () -> Void)?, adjust: (@MainActor (Int) -> Void)?,
         draw: @escaping @MainActor (ReaderFocusCell.Mark) -> Void) {
        self.surface = surface
        self.action = action
        self.adjust = adjust
        self.draw = draw
    }

    func makeUIView(context: Context) -> ReaderFocusCell {
        let cell = ReaderFocusCell()
        cell.backgroundColor = .clear
        cell.isUserInteractionEnabled = false
        cell.isAccessibilityElement = false
        cell.accessibilityElementsHidden = true
        return cell
    }
    func updateUIView(_ cell: ReaderFocusCell, context: Context) {
        // A lazy row can retain the platform view after the item changes.
        if !enabled || identity != cell.identity || scope != cell.scope { cell.mark(.none) }
        cell.draw = draw
        cell.identity = identity
        cell.surface = surface
        cell.scope = scope
        if enabled {
            cell.action = action
            cell.adjust = adjust
            cell.alternate = alternate
        } else {
            cell.action = nil
            cell.adjust = nil
            cell.alternate = nil
        }
    }
    static func dismantleUIView(_ cell: ReaderFocusCell, coordinator: ()) {
        cell.retire()
    }
}

@MainActor
private final class ReaderFocusCell: UIView {
    static let mounted = NSHashTable<ReaderFocusCell>.weakObjects()
    private static var serial: UInt64 = 0
    private(set) var order: UInt64 = 0
    var identity: UUID?
    var surface = false
    var scope = ReaderControlScope()
    var action: (@MainActor () -> Void)?
    var adjust: (@MainActor (Int) -> Void)?
    var alternate: (@MainActor () -> Void)?
    enum Mark: Sendable { case none, focus, editing }
    var draw: (@MainActor (Mark) -> Void)?
    private(set) var marking = Mark.none

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            Self.serial &+= 1
            order = Self.serial
            Self.mounted.add(self)
        } else {
            Self.mounted.remove(self)
            mark(.none)
        }
    }
    func retire() {
        action = nil
        adjust = nil
        alternate = nil
        mark(.none)
        draw = nil
        Self.mounted.remove(self)
    }
    func mark(_ state: Mark) {
        guard marking != state else { return }
        marking = state
        // updateUIView may clear an old visit during a SwiftUI update.
        // Coalesce a move, a press, and a detach in one turn without leaving
        // a delayed outline on a control reused by the next page.
        let owner = identity
        Task { @MainActor [weak self] in
            guard let self, self.identity == owner, self.marking == state else { return }
            self.draw?(state)
        }
    }
}

// Keep this geometry independent of SwiftUI. A staggered column must remain
// reachable even when another row has more entries or a longer translation.
private enum ReaderFocusAxis: CaseIterable {
    case left, right, up, down
    var horizontal: Bool { self == .left || self == .right }
    var forward: Bool { self == .right || self == .down }
    var sign: CGFloat { forward ? 1 : -1 }

    func score(from a: CGRect, to b: CGRect) -> CGFloat? {
        let ahead = sign * (horizontal ? b.midX - a.midX : b.midY - a.midY)
        let sameRow = horizontal ? min(a.width, b.width) : min(a.height, b.height)
        guard ahead > max(1, sameRow * 0.35) else { return nil }
        let cross = abs(horizontal ? b.midY - a.midY : b.midX - a.midX)
        let overlap = horizontal ? min(a.maxY, b.maxY) - max(a.minY, b.minY)
                                 : min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let front = horizontal ? a.width + b.width : a.height + b.height
        let gap = max(0, ahead - front * 0.5)
        // Prioritize same-row/column candidates, including controls spanning
        // multiple columns. Resolve unequal sizes by the edge distance first.
        return gap + ahead * 0.18 + cross * 0.28 + max(0, -overlap) * 2.5
    }

    func scrollOffset(current: CGFloat, extent: CGFloat, content: CGFloat,
                      before: CGFloat, after: CGFloat, page: Bool) -> CGFloat? {
        guard extent > 0, content + before + after > extent + 1 else { return nil }
        let step = page ? extent * 0.84 : min(64, extent * 0.4)
        let result = min(content + after - extent, max(-before, current + sign * step))
        return sign * (result - current) > 0.5 ? result : nil
    }
}

// Bounds and scroll ownership are sampled from the current window. Never
// traverse private view classes or synthesize touches to hit SwiftUI content.
@MainActor
private struct ReaderFocusNode {
    let cell: ReaderFocusCell
    let frame: CGRect
    let visible: CGRect
    let scrollers: [UIScrollView]

    init?(_ cell: ReaderFocusCell, in host: UIView) {
        guard cell.action != nil || cell.adjust != nil, !cell.bounds.isEmpty,
              cell.isDescendant(of: host) else { return nil }
        let box = cell.convert(cell.bounds, to: host)
        guard !box.isEmpty, !box.isInfinite, box.midX.isFinite, box.midY.isFinite else { return nil }
        var clipped = box.intersection(host.bounds)
        var chain = [UIScrollView]()
        var cursor: UIView? = cell
        while let view = cursor {
            guard !view.isHidden, view.alpha > 0.01 else { return nil }
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled { chain.append(scroll) }
            if view.clipsToBounds { clipped = clipped.intersection(view.convert(view.bounds, to: host)) }
            if view === host { break }
            cursor = view.superview
        }
        guard !clipped.isEmpty, clipped.width > 1, clipped.height > 1 else { return nil }
        self.cell = cell
        frame = box
        visible = clipped
        scrollers = chain
    }
    func reveal() {
        for scroll in scrollers {
            let rect = cell.convert(cell.bounds, to: scroll)
            if !scroll.bounds.contains(rect) { scroll.scrollRectToVisible(rect, animated: false) }
        }
    }
    func scroll(_ direction: ReaderFocusAxis, page: Bool,
                alternative: ReaderFocusNode? = nil) -> Bool {
        for scroll in scrollers {
            if !page && alternative?.scrollers.contains(where: { $0 === scroll }) == true { break }
            let inset = scroll.adjustedContentInset
            var offset = scroll.contentOffset
            if direction.horizontal {
                guard let x = direction.scrollOffset(current: offset.x, extent: scroll.bounds.width,
                    content: scroll.contentSize.width, before: inset.left, after: inset.right,
                    page: page) else { continue }
                offset.x = x
            } else {
                guard let y = direction.scrollOffset(current: offset.y, extent: scroll.bounds.height,
                    content: scroll.contentSize.height, before: inset.top, after: inset.bottom,
                    page: page) else { continue }
                offset.y = y
            }
            scroll.setContentOffset(offset, animated: false)
            scroll.layoutIfNeeded()
            return true
        }
        return false
    }
}

@MainActor
final class ReaderSurfaceFocus: NSObject, UIGestureRecognizerDelegate {
    private struct Visit: Equatable {
        let scene: UInt64
        let sheet: UInt64
        let editor: UInt64
        let presentation: UInt64
        let owner: ReaderControlScope
    }
    private var visit: Visit?
    private weak var current: ReaderFocusCell?
    private lazy var touchObserver: UITapGestureRecognizer = {
        let gesture = UITapGestureRecognizer(target: nil, action: nil)
        gesture.cancelsTouchesInView = false
        gesture.delaysTouchesBegan = false
        gesture.delaysTouchesEnded = false
        gesture.allowedPressTypes = []
        gesture.delegate = self
        return gesture
    }()

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        clear()
        return false
    }
    func clear() {
        current?.mark(.none)
        current = nil
        visit = nil
    }
    private func focus(_ node: ReaderFocusNode, visit: Visit) {
        if current !== node.cell { current?.mark(.none) }
        self.visit = visit
        current = node.cell
        node.reveal()
        node.cell.mark(.focus)
    }

    private func candidates(in host: UIView, panel: ReaderPanel?, prompt: UUID?) -> [ReaderFocusNode] {
        let visible = ReaderFocusCell.mounted.allObjects.compactMap { cell -> ReaderFocusNode? in
            guard cell.scope.prompt == prompt, prompt != nil || cell.scope.panel == panel else { return nil }
            return ReaderFocusNode(cell, in: host)
        }
        let level = visible.map { $0.cell.scope.level }.max() ?? 0
        return visible.filter { $0.cell.scope.level == level }.sorted {
            if $0.cell.surface != $1.cell.surface { return !$0.cell.surface }
            let a = $0.visible, b = $1.visible
            if a.minY.rounded() != b.minY.rounded() { return a.minY < b.minY }
            if a.minX.rounded() != b.minX.rounded() { return a.minX < b.minX }
            return $0.cell.order < $1.cell.order
        }
    }
    private func neighbor(_ direction: ReaderFocusAxis, from start: ReaderFocusNode,
                          in nodes: [ReaderFocusNode]) -> ReaderFocusNode? {
        var best: ReaderFocusNode?
        var distance = CGFloat.infinity
        for node in nodes where node.cell !== start.cell {
            if let score = direction.score(from: start.frame, to: node.frame), score < distance {
                distance = score
                best = node
            }
        }
        return best
    }

    /// Called only after the window's native input/editor checks. Returning
    /// false preserves the existing dedicated choice, page and Back owners.
    func handle(_ key: ReaderKey, shelf: Shelf, pads: ReaderGamepads, window: UIWindow?) -> Bool {
        guard let window, window.isKeyWindow, let root = window.rootViewController,
              !shelf.exitCommitted, !pads.hasEditorButtons,
              shelf.acceptsGamepadInput || (pads.hasPrompt && shelf.acceptsModalReturn)
        else { clear(); return false }
        var controller = root
        while let child = controller.presentedViewController { controller = child }
        guard controller === root || pads.ownsPresentedSheet,
              let host = controller === root ? root.children.first?.viewIfLoaded ?? root.viewIfLoaded
                                             : controller.viewIfLoaded
        else { clear(); return false }

        let panel = shelf.panel
        let prompt = pads.topFocusPrompt
        let story = panel == nil && prompt == nil && shelf.engine != nil
        let reading = story && !shelf.stopped
        if story && shelf.hidden { clear(); return false }
        if story && shelf.engine?.awaitingChoice == true && current == nil &&
            key != .left && key != .right { return false }
        let direction: ReaderFocusAxis?
        let page = key == .previous || key == .next
        switch key {
        case .left: direction = .left
        case .right: direction = .right
        case .up, .previous: direction = .up
        case .down, .next: direction = .down
        case .escape, .space, .enter: direction = nil
        case .history:
            guard panel == .bookmarks, prompt == nil, current?.alternate != nil else {
                clear()
                return false
            }
            direction = nil
        default: clear(); return false
        }
        if key == .escape && current?.marking != .editing {
            let leaveReaderControls = story && current?.marking == .focus
            clear()
            return leaveReaderControls
        }
        if page && prompt == nil && (reading || panel == .history || pads.focusOwnsPages(panel)),
           current?.marking != .editing {
            clear()
            return false
        }
        if reading && direction == nil && current == nil { return false }
        let nodes = candidates(in: host, panel: panel, prompt: prompt)
        guard let first = nodes.first, let last = nodes.last else {
            clear()
            // A prompt without markers (confirmation, text entry) has a
            // separate responder. Never forward another menu to the story.
            return prompt == nil && !reading && panel != .history && key != .escape
        }
        if touchObserver.view !== window {
            touchObserver.view?.removeGestureRecognizer(touchObserver)
            window.addGestureRecognizer(touchObserver)
            clear()
        }
        let active = Visit(scene: shelf.physicalInputChangedAt, sheet: shelf.sheetVisit,
                           editor: shelf.editorVisit, presentation: pads.promptVisit,
                           owner: first.cell.scope)
        guard visit == active, let current, current.marking != .none,
              let position = nodes.firstIndex(where: { $0.cell === current }) else {
            clear()
            guard key != .escape && key != .history else { return false }
            // Initial confirmation only reveals the target. Never invoke
            // the first action of a newly opened or replaced screen.
            focus(direction?.forward == false ? last : first, visit: active)
            return true
        }
        let selected = nodes[position]
        if current.marking == .editing {
            switch key {
            case .escape, .space, .enter: current.mark(.focus); return true
            case .left, .right, .previous, .next:
                current.adjust?((direction?.forward == true ? 1 : -1) * (page ? 10 : 1))
                return true
            default: current.mark(.focus)
            }
        }
        guard let direction else {
            if key == .escape { clear(); return false }
            if key == .history { current.alternate?(); return true }
            if current.adjust != nil { current.mark(.editing) }
            else { current.action?() }
            return true
        }
        let next = neighbor(direction, from: selected, in: nodes)
        if selected.scroll(direction, page: page, alternative: next) {
            let updated = candidates(in: host, panel: panel, prompt: prompt)
            let same = updated.filter { node in
                node.cell.scope == active.owner && node.scrollers.contains { scroll in
                    selected.scrollers.contains(where: { $0 === scroll })
                }
            }
            let destination = same.min {
                let a = abs($0.visible.midY - selected.visible.midY) + abs($0.visible.midX - selected.visible.midX)
                let b = abs($1.visible.midY - selected.visible.midY) + abs($1.visible.midX - selected.visible.midX)
                return a < b
            }
            if let destination { focus(destination, visit: active) }
            else { clear() }
        } else if let next, !page {
            focus(next, visit: active)
        } else if page {
            focus(direction.forward ? last : first, visit: active)
        } else {
            // At an irregular edge use reading order so even an isolated
            // control is reachable. This also wraps a one-column list.
            let step = direction.forward ? 1 : -1
            focus(nodes[(position + step + nodes.count) % nodes.count], visit: active)
        }
        return true
    }
}
#endif

@MainActor func ff24IsRegistration(_ view: UIView) -> Bool {
    view is ReaderFocusCell
}
#if os(iOS) && targetEnvironment(simulator)
// Touch-only arm of the comparison. Keep the same platform marker and outline,
// but do not put a full-size UIKit view inside the button's accessibility frame.
@MainActor
extension View {
    func readerFocusPoint(_ action: @escaping @MainActor () -> Void) -> some View {
        modifier(ReaderProbeRegistration(action: action))
    }
}

@MainActor
private struct ReaderProbeRegistration: ViewModifier {
    let action: @MainActor () -> Void
    @State private var outline = ReaderFocusCell.Mark.none

    func body(content: Content) -> some View {
        let display = $outline
        content
            .background {
                GeometryReader { geometry in
                    ReaderFocusMarker(surface: false, action: action, adjust: nil) {
                        display.wrappedValue = $0
                    }
                    .frame(width: 0, height: 0)
                    .position(x: geometry.size.width * 0.5, y: geometry.size.height * 0.5)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .overlay {
                if outline != .none {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(outline == .editing ? Color(uiColor: .systemMint)
                                                             : Color(uiColor: .systemYellow), lineWidth: 2.5)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onDisappear {
                if outline != .none { outline = .none }
            }
    }
}
#endif
