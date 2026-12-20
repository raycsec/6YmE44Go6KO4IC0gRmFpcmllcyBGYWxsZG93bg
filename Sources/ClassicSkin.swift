import SwiftUI
import UIKit
import ImageIO

/// Optional local-only chrome. Atlas coordinates are expressed in source pixels.
/// Crops are display views of the decoded texture; no source file is rewritten.
struct ClassicSkin {
    let title: UIImage?
    let stone: UIImage?
    let paper: UIImage?
    let brass: UIImage?
    let slate: UIImage?
    let stripLeft: UIImage?
    let stripRight: UIImage?
    let choiceEdge: UIImage?
    let captions: [String: String]

    init(theme: ThemeSpec?, media: MediaPaths?) {
        func read(_ path: String?) -> UIImage? {
            guard let url = media?.graphic(path),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = metadata[kCGImagePropertyPixelWidth] as? Int,
                  let height = metadata[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= 8192, height <= 8192,
                  width * height < 16_000_000,
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return UIImage(cgImage: image)
        }
        func cut(_ image: UIImage?, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> UIImage? {
            guard let bitmap = image?.cgImage, bitmap.width >= Int(x + w), bitmap.height >= Int(y + h),
                  let fragment = bitmap.cropping(to: CGRect(x: x, y: y, width: w, height: h)) else { return nil }
            return UIImage(cgImage: fragment)
        }
        title = read(theme?.titleArt)
        let frame = read(theme?.messageArt)
        stone = cut(frame, 40, 564, 976, 128) ?? frame
        let grid = read(theme?.slotArt)
        paper = cut(grid, 3, 46, 246, 24)
        brass = cut(grid, 162, 81, 255, 23)
        slate = cut(grid, 162, 113, 255, 61)
        let strip = read(theme?.stripArt)
        stripLeft = cut(strip, 0, 0, 223, 56)
        stripRight = cut(strip, 422, 0, 208, 56)
        choiceEdge = cut(read(theme?.choiceArt), 4, 5, 48, 20)
        captions = theme?.menu ?? [:]
    }

    func name(_ key: String, _ fallback: String) -> String {
        captions[key]?.clean ?? fallback
    }
}

enum Antique {
    static let night = Color(red: 0.037, green: 0.060, blue: 0.107)
    static let deep = Color(red: 0.11, green: 0.17, blue: 0.29)
    static let indigo = Color(red: 0.25, green: 0.35, blue: 0.54)
    static let highlight = Color(red: 0.92, green: 0.96, blue: 1.0)
    static let gilt = Color(red: 1.0, green: 0.86, blue: 0.50)
    static let bronze = Color(red: 0.56, green: 0.34, blue: 0.11)
    static let ivory = Color(red: 1.0, green: 0.97, blue: 0.82)

    static func type(_ size: CGFloat) -> Font {
        for face in ["STSongti-SC-Bold", "SongtiSC-Bold", "STSongti-SC-Regular", "HiraMinProN-W6"] {
            if UIFont(name: face, size: size) != nil { return .custom(face, fixedSize: size) }
        }
        return .system(size: size, weight: .semibold, design: .serif)
    }

    static var gold: LinearGradient {
        LinearGradient(stops: [
            .init(color: ivory, location: 0.0),
            .init(color: gilt, location: 0.34),
            .init(color: Color(red: 0.84, green: 0.55, blue: 0.17), location: 0.55),
            .init(color: gilt, location: 0.81),
            .init(color: ivory, location: 1.0)
        ], startPoint: .top, endPoint: .bottom)
    }
}

struct GoldScript: View {
    let text: String
    let size: CGFloat
    var spacing: CGFloat = 1
    var roman = false

    var body: some View {
        Text(text)
            .font(roman ? .custom("TimesNewRomanPS-BoldItalicMT", fixedSize: size) : Antique.type(size))
            .tracking(spacing)
            .lineLimit(1).minimumScaleFactor(0.58)
            .foregroundStyle(Antique.gold)
            .shadow(color: .black, radius: 0.3, x: -0.8, y: -0.6)
            .shadow(color: .black, radius: 0.3, x: 0.9, y: 1)
            .shadow(color: .black.opacity(0.92), radius: 1, x: 1.3, y: 1.4)
    }
}

struct Beveled: ViewModifier {
    var metallic = false
    var inset = false

    func body(content: Content) -> some View {
        let light = metallic ? Antique.ivory : Color(red: 0.75, green: 0.85, blue: 1.0)
        let low = Color.black.opacity(0.92)
        return content
            .overlay(alignment: .top) { (inset ? low : light).frame(height: 1.5) }
            .overlay(alignment: .leading) { (inset ? low : light).frame(width: 1.5) }
            .overlay(alignment: .bottom) { (inset ? light : low).frame(height: 1.5) }
            .overlay(alignment: .trailing) { (inset ? light : low).frame(width: 1.5) }
    }
}

struct SlateButtonStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        let lit = active || configuration.isPressed
        let upper = lit ? Color(red: 0.48, green: 0.63, blue: 0.95) : Color(red: 0.47, green: 0.57, blue: 0.72)
        let lower = lit ? Color(red: 0.19, green: 0.30, blue: 0.62) : Color(red: 0.16, green: 0.25, blue: 0.39)
        return configuration.label
            .font(Antique.type(16))
            .foregroundColor(lit ? Antique.ivory : .white)
            .lineLimit(1).minimumScaleFactor(0.73)
            .shadow(color: .black.opacity(0.9), radius: 0.4, x: 1, y: 1)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(LinearGradient(colors: [upper, lower], startPoint: .top, endPoint: .bottom))
            .modifier(Beveled(inset: configuration.isPressed))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

struct StoneBackdrop: View {
    let skin: ClassicSkin
    var opacity: Double = 1

    var body: some View {
        ZStack {
            Antique.night
            if let image = skin.stone {
                Image(uiImage: image).resizable(resizingMode: .tile)
            } else {
                LinearGradient(colors: [Antique.deep, Antique.night, Antique.deep],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Canvas { context, size in
                    for row in 0 ... Int(size.height / 13) {
                        for col in -1 ... Int(size.width / 63) {
                            let offset: CGFloat = row.isMultiple(of: 2) ? 0 : 29
                            let block = CGRect(x: CGFloat(col * 63) + offset, y: CGFloat(row * 13),
                                               width: 62, height: 12)
                            context.stroke(Path(block), with: .color(Color.white.opacity(0.047)), lineWidth: 0.7)
                        }
                    }
                }
            }
        }
        .opacity(opacity).clipped().accessibilityHidden(true)
    }
}

struct BrassBackdrop: View {
    let skin: ClassicSkin
    var body: some View {
        ZStack {
            LinearGradient(colors: [Antique.gilt, Antique.bronze, Antique.gilt],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let brass = skin.brass { Image(uiImage: brass).resizable() }
        }.accessibilityHidden(true)
    }
}

struct ClassicChoiceStrip: View {
    let skin: ClassicSkin
    let number: Int
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Antique.ivory
                if let chip = skin.choiceEdge { Image(uiImage: chip).resizable() }
                Text(String(format: "%02d", number)).font(Antique.type(17)).foregroundColor(.black)
            }
            .frame(width: 72)
            .modifier(Beveled(metallic: true))
            Text(title)
                .font(Antique.type(17)).foregroundColor(.white)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 11)
            Spacer(minLength: 8)
        }
        .frame(minHeight: 48)
        .background(Antique.night.opacity(0.88))
        .overlay(alignment: .bottom) { Antique.gilt.frame(height: 1.3) }
        .contentShape(Rectangle())
    }
}
