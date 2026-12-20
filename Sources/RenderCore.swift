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
    init(_ scene: FrameSpec, canvas: CanvasSpec) {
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
            let top = min(ideal.minY, gap - tabletBar)
            scene = CGRect(origin: CGPoint(x: ideal.minX, y: top), size: ideal.size)
            let keyW = floor(min(114, (size.width - 2 * max(20,edge) - 63) / 8))
            let start = 0.5 * (size.width - 8 * keyW - 63)
            let h = min(56, max(44, size.height - top - ideal.height - bottom - 8))
            let y = top + ideal.height + max(4, (size.height - top - ideal.height - bottom - h) / 2)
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
        case save, load, hide, export, auto, history, menu, turn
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

    init(_ field: Playfield, marginText: Bool, cameraRight: Bool) {
        base = field
        rightCamera = cameraRight
        let w = field.screen.width, h = field.screen.height
        let free = w - field.scene.width
        let roomy = field.dock == .sides && marginText && free >= 148
        sideText = roomy
        var actions = [Action: CGRect]()
        var original = field.scene
        var tag: CGRect?, words: CGRect?, named: CGRect?
        if roomy {
            let narrow = min(max(65, free * 0.427), free - 82)
            let wide = free - narrow
            let readingBank = cameraRight ? 0 : w - wide
            let tools = cameraRight ? w - narrow : 0
            original.origin.x = cameraRight ? wide : narrow
            let bh: CGFloat = max(44, min(54, floor((h - 212) / 4)))
            let y: CGFloat = h < 390 ? 20 : 27
            let bytes = min(87, max(44, floor(narrow - 22)))
            let left = tools + (cameraRight ? 7 : narrow - 7 - bytes)
            let commandList: [Action] = cameraRight ? [.save, .load, .hide, .turn] : [.save, .load, .hide, .export]
            let anchors = [y, y + bh + 3, h - y - 2 * bh - 3, h - y - bh]
            for (i,kind) in commandList.enumerated() {
                actions[kind] = CGRect(x: left, y: anchors[i], width: bytes, height: bh)
            }
            let centreHeight = anchors[2] - anchors[1] - bh
            tag = CGRect(x: tools + (cameraRight ? 1.5 : narrow - 16.5),
                         y: (h - centreHeight) / 2, width: 15, height: centreHeight)
            let pair: [Action] = cameraRight ? [.auto, .export] : [.auto, .menu]
            if wide >= 90 {
                let pw = min(95, (wide - 2) / 2)
                let x0 = readingBank + (wide - 2 * pw - 1) / 2
                for (i,kind) in pair.enumerated() {
                    actions[kind] = CGRect(x: x0 + CGFloat(i) * (pw + 1), y: anchors[2],
                                           width: pw, height: bh)
                }
            } else {
                actions[pair[1]] = CGRect(x: readingBank + 5, y: anchors[2], width: wide - 10, height: bh)
            }
            actions[cameraRight ? .menu : .turn] = CGRect(
                x: readingBank + (cameraRight ? 13 : 5), y: anchors[3], width: wide - 18, height: bh)
            named = CGRect(x: readingBank + (cameraRight ? 12 : 4), y: 19,
                           width: wide - 16, height: 51)
            words = CGRect(x: readingBank + 6, y: 73, width: wide - 12, height: anchors[2] - 83)
        } else if field.dock == .bottom && field.topSpace >= 49 && w >= 820 {
            let top = field.topSpace
            let bw = min(100, floor((w - 222) / 8))
            let y = max(0, (top - 48) / 2)
            let commands: [Action] = [.save, .load, .hide, .export, .auto, .history, .menu]
            let left = min(25, 0.023 * w)
            for (i,kind) in commands.enumerated() {
                let x = i < 4 ? left + CGFloat(i) * (bw + 5) :
                    w - left - bw - CGFloat(6 - i) * (bw + 5)
                actions[kind] = CGRect(x: x, y: y, width: bw, height: 48)
            }
            let start = left + (bw + 5) * 4
            tag = CGRect(x: start, y: y, width: w - (bw + 5) * 7 - 2 * left,
                         height: 48)
            let bottom = field.keys[7]
            let th = max(45, min(90, h - field.scene.maxY - max(18, field.bottomInset) - 4))
            let ty = field.scene.maxY + max(2, (h - field.scene.maxY - field.bottomInset - th) / 2)
            actions[.turn] = CGRect(x: w - 122, y: bottom.minY, width: 100, height: bottom.height)
            named = CGRect(x: 12, y: ty, width: 158, height: th)
            words = CGRect(x: 180, y: ty, width: w - 314, height: th)
        } else if field.outside {
            for kind in Action.allCases { actions[kind] = field.keys[kind.rawValue] }
        }
        scene = original
        commands = actions
        speaker = named
        text = words
        location = tag
    }
}
