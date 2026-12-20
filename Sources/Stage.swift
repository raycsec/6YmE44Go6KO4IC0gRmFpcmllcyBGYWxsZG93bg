import SwiftUI
import UIKit
import ImageIO

/// Composite on a background actor at the source coordinate size; the view fits the complete frame.
actor Compositor {
    static let shared = Compositor()
    private let bitmaps = NSCache<NSURL, UIImage>()

    init() {
        bitmaps.totalCostLimit = 64 * 1024 * 1024
        bitmaps.countLimit = 50
    }

    private func read(_ url: URL?) -> UIImage? {
        guard let url else { return nil }
        if let hit = bitmaps.object(forKey: url as NSURL) { return hit }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2560
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let result = UIImage(cgImage: cg)
        bitmaps.setObject(result, forKey: url as NSURL, cost: cg.bytesPerRow * cg.height)
        return result
    }

    func frame(_ specification: FrameSpec, media: MediaPaths, thumbnail: Bool = false) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let background = read(media.graphic(specification.bg))
        if background == nil && specification.layers.isEmpty { return nil }
        let canvas = CGSize(width: 1280, height: 720)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        var components: [(UIImage, CGRect)] = []
        for layer in specification.layers.prefix(100) {
            guard !Task.isCancelled else { return nil }
            guard let piece = read(media.graphic(layer.path)) else { continue }
            let rect = CGRect(x: layer.x ?? 0, y: layer.y ?? 0,
                              width: layer.width ?? Double(piece.size.width),
                              height: layer.height ?? Double(piece.size.height))
            guard rect.width > 0, rect.height > 0, rect.width < 32768, rect.height < 32768,
                  rect.intersects(CGRect(origin: .zero, size: canvas)) else { continue }
            components.append((piece, rect))
        }
        guard !components.isEmpty || background != nil else { return nil }
        let output = thumbnail ? CGSize(width: 320, height: 180) : canvas
        let renderer = UIGraphicsImageRenderer(size: output, format: format)
        return renderer.image { context in
            if thumbnail { context.cgContext.scaleBy(x: 0.25, y: 0.25) }
            background?.draw(in: CGRect(origin: .zero, size: canvas))
            for (image, bounds) in components { image.draw(in: bounds) }
        }
    }
}

@MainActor
struct PictureStage: View {
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frame: UIImage?
    @State private var zoom: CGFloat = 1
    @State private var shift = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero
    @State private var holding = false
    @State private var glow = 0.0
    @State private var shiftX: CGFloat = 0
    @State private var lastGlow = Date.distantPast

    private var specification: FrameSpec {
        FrameSpec(shelf.line, flags: shelf.engine?.cursor.flags ?? [:])
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if shelf.classic != nil { Color.black } else if frame != nil { Steel.ink } else { NightSky(centerMoon: true) }
                if let frame {
                    Image(uiImage: frame).resizable().scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .scaleEffect((zoom * pinch).clamped(to: 1 ... 4))
            .offset(x: shift.width + drag.width + shiftX, y: shift.height + drag.height)
            .overlay(Steel.ivory.opacity(glow).allowsHitTesting(false))
            .contentShape(Rectangle())
            .clipped()
            .gesture(press)
            .simultaneousGesture(slide(geo.size))
            .simultaneousGesture(magnify(geo.size))
            .simultaneousGesture(taps)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(shelf.hidden ? "显示对话框" : "继续阅读")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { shelf.advance() }
        }
        .clipped()
        .onChange(of: shelf.hidden) { if !$0 { resetTransform() } }
        .task(id: shelf.page) { await applyEffect() }
        .task(id: specification) {
            guard let paths = shelf.paths else { return }
            if specification.bg == nil && specification.layers.isEmpty {
                frame = nil
                return
            }
            let rendered = await Compositor.shared.frame(specification, media: paths)
            if Task.isCancelled { return }
            let animate = !reduceMotion && !shelf.prefs.reducedMotion && shelf.pace != .skip
            let duration: Double = shelf.line?.effect == "fade" ? 0.34 : 0.12
            withAnimation(animate ? .easeOut(duration: duration) : nil) {
                frame = rendered
            }
        }
    }

    private func applyEffect() async {
        glow = 0
        shiftX = 0
        guard !reduceMotion, !shelf.prefs.reducedMotion, shelf.pace != .skip, !shelf.hidden else { return }
        if shelf.line?.effect == "flash", Date().timeIntervalSince(lastGlow) > 1.25 {
            // A single soft pulse, with a cooldown even when the player taps quickly.
            lastGlow = Date()
            withAnimation(.easeIn(duration: 0.13)) { glow = 0.19 }
            do { try await Task.sleep(nanoseconds: 130_000_000) } catch { return }
            withAnimation(.easeOut(duration: 0.33)) { glow = 0 }
        } else if shelf.line?.effect == "quake" {
            for x: CGFloat in [5, -4, 2, 0] {
                withAnimation(.easeInOut(duration: 0.065)) { shiftX = x }
                do { try await Task.sleep(nanoseconds: 65_000_000) } catch { return }
            }
        }
    }

    private var taps: some Gesture {
        let single = TapGesture().onEnded { _ in
            if !holding && pinch == 1 { shelf.advance() }
        }
        if shelf.prefs.doubleTapAuto {
            return AnyGesture(TapGesture(count: 2).exclusively(before: single)
                .onEnded { value in
                    if case .first = value { shelf.toggleAutomatic() }
                }.map { _ in () })
        }
        return AnyGesture(single.map { _ in () })
    }

    private var press: some Gesture {
        LongPressGesture(minimumDuration: 0.46, maximumDistance: 12)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { change in
                guard shelf.prefs.holdSkip, !shelf.hidden else { return }
                if case .second(true, _) = change, !holding {
                    holding = true
                    shelf.beginSkip()
                }
            }
            .onEnded { _ in
                if holding {
                    shelf.endSkip()
                    holding = false
                }
            }
    }

    private func slide(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 18)
            .updating($drag) { value, state, _ in
                if shelf.hidden && zoom > 1 { state = value.translation }
            }
            .onEnded { value in
                if shelf.hidden && zoom > 1 {
                    let combined = CGSize(width: shift.width + value.translation.width,
                                          height: shift.height + value.translation.height)
                    shift = bounded(combined, size: size, scale: zoom)
                } else if shelf.prefs.swipes && !holding {
                    let difference = value.translation
                    guard abs(difference.height) > abs(difference.width) * 1.4 else { return }
                    if difference.height < -52 && !shelf.hidden { shelf.show(.history) }
                    if difference.height > 52 { shelf.toggleHidden() }
                }
            }
    }

    private func magnify(_ size: CGSize) -> some Gesture {
        MagnificationGesture()
            .updating($pinch) { value, state, _ in if shelf.hidden { state = value } }
            .onEnded { value in
                guard shelf.hidden else { return }
                zoom = (zoom * value).clamped(to: 1 ... 4)
                shift = bounded(shift, size: size, scale: zoom)
            }
    }

    private func bounded(_ position: CGSize, size: CGSize, scale: CGFloat) -> CGSize {
        let x = size.width * (scale - 1) / 2
        let y = size.height * (scale - 1) / 2
        return CGSize(width: position.width.clamped(to: -x ... x), height: position.height.clamped(to: -y ... y))
    }

    private func resetTransform() {
        zoom = 1
        shift = .zero
    }
}
