import Foundation

/// Logical scene units and output pixels are independent. The densest visible
/// source sets a lower bound on BOTH axes, including explicitly shrunk sprites.
/// Keep the authored aspect ratio exactly, regardless of the display or HUD.
struct ExportGrid: Sendable {
    let canvas: CanvasSpec
    private var density: CGFloat = 1

    init(_ canvas: CanvasSpec) { self.canvas = canvas }

    mutating func include(_ source: CanvasSpec, in rect: CGRect) -> Bool {
        guard canvas.valid, source.valid,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite,
              rect.size.width > 0, rect.size.height > 0 else { return false }
        guard rect.intersects(canvas.bounds), !rect.intersection(canvas.bounds).isEmpty else { return true }
        density = max(density, CGFloat(source.width) / rect.width, CGFloat(source.height) / rect.height)
        return density.isFinite
    }

    /// Use the smallest integer multiple of the reduced aspect ratio. Avoid a
    /// whole extra pixel grid when a floating point fit is one ulp too large.
    var pixels: CanvasSpec? {
        guard canvas.valid, density.isFinite else { return nil }
        var a = canvas.width, b = canvas.height
        while b != 0 { (a, b) = (b, a % b) }
        let units = density * CGFloat(a)
        guard units.isFinite, units <= 16_384 else { return nil }
        let count = max(a, Int(ceil(units - 4 * units.ulp)))
        let w = (canvas.width / a) * count, h = (canvas.height / a) * count
        // Fail before allocating an impossible bitmap. No lower-resolution
        // fallback is ever substituted for a lossless export.
        guard w <= 16_384, h <= 16_384, w * h <= 67_108_864 else { return nil }
        return CanvasSpec(width: w, height: h)
    }

    static func exactPixels(_ source: CGSize, in rect: CGRect, scale: CGFloat) -> Bool {
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool {
            abs(a - b) <= 8 * max(1, max(abs(a), abs(b))).ulp
        }
        return near(source.width, rect.width * scale) && near(source.height, rect.height * scale)
            && near(rect.minX * scale, (rect.minX * scale).rounded())
            && near(rect.minY * scale, (rect.minY * scale).rounded())
    }

    /// Read IHDR directly to report the actual dimensions delivered to Photos.
    /// The encoder/decoder already established that the full payload is PNG.
    static func pngSize(_ bytes: Data) -> CanvasSpec? {
        guard bytes.count >= 24, bytes.starts(with: [137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]) else { return nil }
        let width = bytes.dropFirst(16).prefix(4).reduce(0) { $0 * 256 + Int($1) }
        let height = bytes.dropFirst(20).prefix(4).reduce(0) { $0 * 256 + Int($1) }
        guard width > 0 && height > 0 else { return nil }
        return CanvasSpec(width:width, height:height)
    }
}
