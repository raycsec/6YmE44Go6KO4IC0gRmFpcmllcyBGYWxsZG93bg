import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The script, the screen and the exported bitmap have independent coordinate systems.
/// The core only works in source pixels and points. Backends implement drawing and storage.
struct CanvasSpec: Codable, Hashable, Sendable {
    let width: Int
    let height: Int
    static let standard = CanvasSpec(width: 1280, height: 720)
    var valid: Bool {
        (1...8192).contains(width) && (1...8192).contains(height) && width * height <= 16_777_216
    }
    var size: CGSize { CGSize(width: width, height: height) }
    var aspect: CGFloat { CGFloat(width) / CGFloat(max(1, height)) }
    var bounds: CGRect { CGRect(origin: .zero, size: size) }
    func fit(in outer: CGSize) -> CGRect {
        Self.fit(size, into: CGRect(origin: .zero, size: outer))
    }
    static func fit(_ source: CGSize, into box: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let scale = min(box.width / source.width, box.height / source.height)
        let w = source.width * scale
        let h = source.height * scale
        return CGRect(x: box.midX - w * 0.5, y: box.midY - h * 0.5, width: w, height: h)
    }
}

/// Control only the Metal drawable. The scene rectangle, UI and exported
/// source PNG are independent of these settings.
struct PresentationSize {
    static func resolve(_ canvas: CanvasSpec, inside bounds: CGSize, scale: CGFloat,
                        limit: DisplayResolution) -> CanvasSpec? {
        guard canvas.valid, scale.isFinite, scale > 0, bounds.width.isFinite,
              bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else { return nil }
        if limit == .source { return canvas }
        let fit = canvas.fit(in: bounds)
        let height = min(fit.height * scale, CGFloat(limit.heightLimit ?? 8192))
        let ceiling = min(CGFloat(8192) / canvas.aspect,
                          (CGFloat(16_777_216) / canvas.aspect).squareRoot())
        let pixels = min(height, ceiling)
        guard pixels.isFinite, pixels >= 1 else { return nil }
        let output = CanvasSpec(width: Int((pixels * canvas.aspect).rounded()), height: Int(pixels.rounded()))
        return output.valid ? output : canvas
    }

    static func canScale(from source: CanvasSpec, to target: CanvasSpec?) -> Bool {
        guard let target, source.valid, target.valid else { return false }
        return target.width > source.width && target.height > source.height
    }
}

/// Measurements come from Metal presentation timestamps. No target FPS is
/// used to infer that a drawable was presented or a frame limit was reached.
struct FrameMeter {
    private var previous: Double = 0
    private var start: Double = 0
    private var count: Int = 0
    private var longest: Double = 0

    mutating func present(_ t: Double) -> (Int, Double)? {
        guard t.isFinite, t > previous else { return nil }
        if previous == 0 || t - previous > 0.55 {
            start = t
            count = 0
            longest = 0
        } else {
            longest = max(longest, t - previous)
            count += 1
        }
        previous = t
        guard t - start >= 0.98 else { return nil }
        let result = (Int((Double(count) / (t-start)).rounded()), longest * 1000)
        start = t
        count = 0
        longest = 0
        return result
    }
}

struct CanvasItem: Hashable, Sendable {
    let path: String
    let layer: ArtLayer?
    func destination(_ native: CGSize, on canvas: CanvasSpec) -> CGRect {
        guard let layer else { return CanvasSpec.fit(native, into: canvas.bounds) }
        let w = layer.width.map { CGFloat($0) } ?? native.width
        let h = layer.height.map { CGFloat($0) } ?? native.height
        return CGRect(x: layer.x ?? 0, y: layer.y ?? 0, width: w, height: h)
    }
}

/// The same ordered list drives Metal, software, thumbnails and lossless export.
/// Sheet and text decorations do not belong to a render plan.
struct RenderPlan: Hashable, Sendable {
    let canvas: CanvasSpec
    let items: [CanvasItem]
    let shadeBefore: Int?
    init(_ scene: FrameSpec, canvas: CanvasSpec) {
        shadeBefore = scene.shadeBefore
        self.canvas = canvas
        var drawList: [CanvasItem] = []
        if let file = scene.bg?.clean { drawList.append(CanvasItem(path: file, layer: nil)) }
        drawList += scene.layers.map { CanvasItem(path: $0.path, layer: $0) }
        items = drawList
    }
}

struct Playfield: Equatable {
    enum Dock { case sides, bottom, inline }
    let screen: CGSize
    let scene: CGRect
    let dock: Dock
    let keys: [CGRect]
    let bottomInset: CGFloat
    var outside: Bool { dock != .inline }
    var topSpace: CGFloat { max(0, scene.minY) }
    var sideSpace: CGFloat { max(0, scene.minX) }

    init(_ size: CGSize, canvas: CanvasSpec = .standard, edge: CGFloat = 0, bottom: CGFloat = 0) {
        screen = size
        bottomInset = bottom
        let safeEdge = max(0, edge)
        let olderNotch = safeEdge > 0 && safeEdge <= 53 && size.height < 520
        let full = canvas.fit(in: size)
        let ideal: CGRect
        if olderNotch && full.minX >= 68 {
            let box = CGRect(x: edge + 55, y: 0, width: size.width - 2 * (edge + 55), height: size.height)
            ideal = CanvasSpec.fit(canvas.size, into: box)
        } else {
            ideal = full
        }
        let sideSpace = ideal.minX
        let gap = size.height - ideal.height
        let tabletBar = max(73, bottom + 53)
        // The two banks leave a continuous clear zone around the camera in either rotation.
        if sideSpace >= max(68, safeEdge + 6), size.height >= 370, size.width > size.height {
            dock = .sides
            scene = ideal
            let outerEdge: CGFloat = olderNotch ? (safeEdge + 2) : 15
            let keyW = floor(min(100, max(44, sideSpace - 8 - outerEdge)))
            let keyH = floor(min(55, max(44, (size.height - 212) / 4)))
            let inset: CGFloat = size.height < 390 ? 21 : 25
            let l = sideSpace - 8 - keyW
            let r = ideal.maxX + 8
            var rects = [CGRect]()
            for i in 0..<8 {
                let j = i % 4
                let top = inset + CGFloat(j) * (keyH + 3)
                let bottom = size.height - inset - keyH - CGFloat(3 - j) * (keyH + 3)
                rects.append(CGRect(x: i < 4 ? l : r, y: j < 2 ? top : bottom,
                                    width: keyW, height: keyH))
            }
            keys = rects
        } else if gap >= tabletBar + 20, size.width >= 568, size.width > size.height {
            dock = .bottom
            let preferred = min(ideal.minY, gap - tabletBar)
            let split = gap >= (88 + max(0, bottom - 2)) && size.width >= 820
            // Leave matching touch heights above and below, even if iPadOS scales
            // a landscape-only window when the tablet itself turns upright.
            let top = split ? max(44, floor((gap-min(19,bottom))/2)) : preferred
            scene = CGRect(origin: CGPoint(x: ideal.minX, y: top), size: ideal.size)
            let keyW = floor(min(114, (size.width - 2 * max(20,edge) - 63) / 8))
            let start = 0.5 * (size.width - 8 * keyW - 63)
            let h = min(56, max(44, size.height - top - ideal.height - bottom - 8))
            let y = top + ideal.height + max(1, (size.height - top - ideal.height - bottom - h) / 2)
            keys = (0..<8).map { i in
                CGRect(x: start + CGFloat(i) * (keyW + 9), y: y, width: keyW, height: h)
            }
        } else {
            dock = .inline
            let box = CGRect(x: edge, y: 0, width: max(1, size.width - 2 * edge),
                             height: max(1, size.height - bottom))
            scene = CanvasSpec.fit(canvas.size, into: box)
            keys = []
        }
    }
}

/// Control regions are outside the authored rectangle, in screen points. The larger text bank
/// always occupies the long edge opposite the sensor housing. The turn button stays on the right.
struct ReaderMargins {
    enum Action: Int, CaseIterable, Identifiable {
        case save, load, hide, export, auto, history, menu, turn, dialogue, previous, rate
        var id: Int { rawValue }
    }
    let base: Playfield
    let scene: CGRect
    let commands: [Action: CGRect]
    let speaker: CGRect?
    let text: CGRect?
    let location: CGRect?
    let sideText: Bool
    let rightCamera: Bool

    var separate: Bool { base.outside }
    var textOutside: Bool { text != nil }
    var gutter: [CGRect] {
        let s = base.screen
        if base.dock == .sides {
            return [CGRect(x: 0, y: 0, width: scene.minX, height: s.height),
                    CGRect(x: scene.maxX, y: 0, width: s.width - scene.maxX, height: s.height)]
        }
        if base.dock == .bottom {
            return [CGRect(x: 0, y: 0, width: s.width, height: scene.minY),
                    CGRect(x: 0, y: scene.maxY, width: s.width, height: s.height - scene.maxY)]
        }
        return []
    }

    /// Each ornament fits between the two button groups, including their shadows.
    /// No vertical stroke is ever painted beneath a control or the sensor label.
    var trimRects: [CGRect] {
        guard base.dock == .sides && !sideText else { return [] }
        return gutter.compactMap { bank in
            let cells = commands.values.filter { bank.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            guard !cells.contains(where: { $0.minY <= bank.midY && $0.maxY >= bank.midY }) else { return nil }
            let start = (cells.filter { $0.midY < bank.midY }.map(\.maxY).max() ?? 0) + 12
            let end = (cells.filter { $0.midY > bank.midY }.map(\.minY).min() ?? bank.height) - 12
            guard end - start >= 44 else { return nil }
            let x = bank == gutter.first ? bank.maxX - 18 : bank.minX + 18
            let height = min(156, end-start)
            return CGRect(x: x-8, y:(start+end-height)*0.5, width:16, height:height)
        }
    }

    init(_ field: Playfield, marginText: Bool, cameraRight: Bool) {
        base = field
        rightCamera = cameraRight
        let w = field.screen.width, h = field.screen.height
        let free = w - field.scene.width
        let roomy = field.dock == .sides && marginText && free >= 146
        sideText = roomy
        var actions = [Action: CGRect]()
        var original = field.scene
        var tag: CGRect?, words: CGRect?, named: CGRect?
        if roomy {
            let narrow = min(max(65, free * 0.427), free - 90)
            let wide = free - narrow
            let readingBank = cameraRight ? 0 : w - wide
            let tools = cameraRight ? w - narrow : 0
            original.origin.x = cameraRight ? wide : narrow
            let bh: CGFloat = max(44, min(54, floor((h - 212) / 4)))
            let y: CGFloat = h < 390 ? 20 : 27
            let bytes = min(92, max(44, floor(narrow - 18)))
            let left = tools + (cameraRight ? 7 : narrow - 7 - bytes)
            let commandList: [Action] = cameraRight ? [.save, .load, .hide, .turn] : [.save, .load, .hide, .previous]
            let anchors = [y, y + bh + 3, h - y - 2 * bh - 3, h - y - bh]
            for (i,kind) in commandList.enumerated() {
                actions[kind] = CGRect(x: left, y: anchors[i], width: bytes, height: bh)
            }
            let centreHeight = anchors[2] - anchors[1] - bh
            tag = CGRect(x: tools + (cameraRight ? 1.5 : narrow - 16.5),
                         y: (h - centreHeight) / 2, width: 15, height: centreHeight)
            let rows: [[Action]] = cameraRight ? [[.auto, .menu], [.previous, .export]]
                                                  : [[.auto, .menu], [.export, .turn]]
            let pw = min(95, (wide - 2) / 2)
            let x0 = readingBank + (wide - 2 * pw - 1) / 2
            for (row,pair) in rows.enumerated() {
                for (i,kind) in pair.enumerated() {
                    actions[kind] = CGRect(x: x0 + CGFloat(i) * (pw + 1), y: anchors[2 + row],
                                           width: pw, height: bh)
                }
            }
            let rowY = anchors[2] - bh - 3
            actions[.rate] = CGRect(x:x0,y:rowY,width:pw,height:bh)
            actions[.dialogue] = CGRect(x:x0+pw+1,y:rowY,width:pw,height:bh)
            named = CGRect(x: readingBank + (cameraRight ? 9 : 4), y: 16,
                           width: wide - 13, height: 60)
            words = CGRect(x: readingBank + 6, y: 81, width: wide - 12, height: rowY - 88)
        } else if field.dock == .bottom && field.topSpace >= 44 && w >= 820 && marginText {
            let top = field.topSpace
            let bw = min(126, floor((w - 220) / 9))
            let height = min(72, top)
            let y = max(0, (top - height) / 2)
            let commands: [Action] = [.save, .load, .hide, .export, .rate, .auto, .history, .menu]
            let left = min(25, 0.023 * w)
            for (i,kind) in commands.enumerated() {
                let x = i < 4 ? left + CGFloat(i) * (bw + 5) :
                    w - left - bw - CGFloat(7 - i) * (bw + 5)
                actions[kind] = CGRect(x: x, y: y, width: bw, height: height)
            }
            let start = left + (bw + 5) * 4
            tag = CGRect(x: start, y: y, width: w - (bw + 5) * 8 - 2 * left,
                         height: height)
            let th = max(44, min(96, h - field.scene.maxY - min(19,field.bottomInset) - 1))
            let ty = field.scene.maxY + max(0.5, (h - field.scene.maxY - field.bottomInset - th) / 2)
            let tw: CGFloat = min(132, max(95, w * 0.108))
            let speakerWidth: CGFloat = min(198, max(160, w * 0.155))
            let nextHeight = min(th,72)
            actions[.turn] = CGRect(x: w - tw - 20, y: ty + (th - nextHeight)/2, width: tw, height: nextHeight)
            actions[.previous] = CGRect(x: 20, y: ty + (th - nextHeight)/2, width: tw, height: nextHeight)
            named = CGRect(x: tw + 30, y: ty, width: speakerWidth, height: th)
            words = CGRect(x: tw + speakerWidth + 43, y: ty, width: w - speakerWidth - tw * 2 - 80, height: th)
        } else if field.dock == .sides {
            let order: [Action] = [.save, .load, .hide, .previous, .auto, .dialogue, .menu, .turn]
            for (i,kind) in order.enumerated() { actions[kind] = field.keys[i] }
            let rail = field.keys[cameraRight ? 0 : 4]
            actions[.export] = CGRect(x:rail.minX, y:h/2-rail.height-1.5, width:rail.width, height:rail.height)
            actions[.rate] = CGRect(x:rail.minX, y:h/2+1.5, width:rail.width, height:rail.height)
        } else if field.dock == .bottom {
            let order: [Action] = [.previous, .save, .load, .hide, .export, .rate, .auto, .dialogue, .menu, .turn]
            let bw = min(126, floor((w - 66)/10))
            let height = max(44, min(72, h - original.maxY - field.bottomInset))
            let left = 0.5 * (w - bw * 10 - 54)
            for (i,kind) in order.enumerated() {
                actions[kind] = CGRect(x: left + CGFloat(i)*(bw+6),
                    y: original.maxY + max(0.5,(h-original.maxY-field.bottomInset-height)/2),
                    width: bw, height: height)
            }
            if field.topSpace >= 25 {
                tag = CGRect(x: 10, y: 0, width: w - 20, height: field.topSpace)
            }
        }
        scene = original
        commands = actions
        speaker = named
        text = words
        location = tag
    }
}

/// Scene composition uses the same native canvas as regular play. A pose
/// and its expression always move together. All offsets are in source pixels.
struct PortraitBoard {
    enum Field: String, CaseIterable, Identifiable {
        case actor, pose, face, background
        var id: String { rawValue }
        var title: String {
            switch self {
            case .actor: return "人物"
            case .pose: return "服装"
            case .face: return "表情"
            case .background: return "背景"
            }
        }
    }
    struct Position {
        var actor: Int?
        var pose = 0
        var face = 0
    }
    private(set) var slots: [Position] = [Position(),Position(actor:0),Position()]
    var active = 1
    var centreFront = true
    private(set) var setting = 0
    var current: Position { slots[active] }
    var visible: Bool { current.actor != nil }

    func index(_ field: Field) -> Int {
        switch field {
        case .actor: return current.actor ?? -1
        case .pose: return current.pose
        case .face: return current.face
        case .background: return setting
        }
    }
    mutating func choose(_ field: Field, _ value: Int) {
        switch field {
        case .actor: slots[active] = Position(actor:value < 0 ? nil : value)
        case .pose: slots[active].pose = value
        case .face: slots[active].face = value
        case .background: setting = value
        }
    }
    mutating func move(_ field: Field, count: Int, by delta: Int) {
        guard count > 0 else { return }
        let start = index(field)
        let choice = start < 0 ? (delta < 0 ? count-1 : 0) : (start+delta+count) % count
        choose(field,choice)
    }
    func frame(cast: [PortraitSet], backdrops: [String], canvas: CanvasSpec, shift: Double = 0.25) -> FrameSpec {
        let background = backdrops.indices.contains(setting) ? backdrops[setting] : nil
        var layers: [ArtLayer] = []
        for i in centreFront ? [0,2,1] : [1,0,2] {
            let slot=slots[i]
            guard let character=slot.actor, cast.indices.contains(character) else { continue }
            let art=cast[character].frame(background:nil,pose:slot.pose,face:slot.face)
            for var layer in art.layers {
                layer.x=(Double((i-1)*canvas.width)*shift).rounded()
                layers.append(layer)
            }
        }
        return FrameSpec(base:background,art:layers)
    }
}
