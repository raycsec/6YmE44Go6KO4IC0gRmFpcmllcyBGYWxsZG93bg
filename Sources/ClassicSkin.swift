import ImageIO
import SwiftUI
import UIKit

/// Sprite sheets are opened read-only. Cache a bounded number of decoded source pages.
/// Source pixels are never exported, resampled to disk or used to synthesize scene art.
final class ClassicSkin: @unchecked Sendable {
  private let media: MediaPaths?
  var resources: MediaPaths? { media }
  private let files: [String: String]
  private let cache = NSCache<NSString, UIImage>()
  let captions: [String: String]
  let tracks: [String]
  let backdrops: [String]
  let backdropLabels: [String]
  let backdropIndex: [String:String]
  let pictureIndex: [String:String]
  let original: Bool
  let cover: CoverProfile?
  let guide: [GuidePage]
  let creditPages: [String]
  let cast: [PortraitSet]
  let catalogue: [PicturePlate]
  let standingShift: Double
  let centreFront: Bool
  let intro: IntroFilm?
  let introURL: URL?

  init(theme: ThemeSpec?, media: MediaPaths?) {
    var map = theme?.sprites ?? [:]
    for (id, path) in [
      ("title", theme?.titleArt), ("dialogue", theme?.messageArt),
      ("slots", theme?.slotArt), ("new", theme?.stripArt), ("selTop", theme?.choiceArt),
    ] {
      if let path { map[id] = path }
    }
    files = map
    self.media = media
    captions = theme?.menu ?? [:]
    tracks = Array((theme?.tracks ?? []).prefix(256))
    backdrops = Array((theme?.backdrops ?? []).prefix(4096))
    backdropLabels = theme?.backdropLabels ?? backdrops.indices.map { "第 \($0+1) 幅" }
    backdropIndex = theme?.backdropIndex ?? [:]
    pictureIndex = theme?.pictureIndex ?? [:]
    original = theme?.style == "original"
    cover = theme?.cover
    guide = theme?.guide ?? []
    creditPages = (theme?.creditPages?.isEmpty == false ? theme?.creditPages : nil) ?? ["staff"]
    cast = theme?.cast ?? []
    catalogue = theme?.pictures ?? []
    standingShift = theme?.standingShift ?? 0.25
    centreFront = theme?.centreFront ?? true
    intro = theme?.intro
    introURL = theme?.intro.flatMap { media?.film($0.path) }
    cache.countLimit = 96
    cache.totalCostLimit = 44 * 1024 * 1024
  }

  /// Immutable lookup tables and a thread-safe NSCache. Decode common sheets
  /// before publishing the skin to SwiftUI. Rare panels keep lazy loading.
  func prepareForReading() {
    for key in ["title","new","load","dialogue","blue","dock_save","dock_load",
                "dock_cut","dock_picture","dock_auto","dock_back","dock_jump"] {
      if Task.isCancelled { break }
      _ = image(key)
    }
  }

  func purge() { cache.removeAllObjects() }

  func name(_ key: String, _ fallback: String) -> String {
    captions[key]?.clean ?? fallback
  }

  var hasSpeedPreview: Bool { (1...5).allSatisfy { files["speedSample\($0)"] != nil } }

  func image(_ key: String) -> UIImage? {
    if let image = cache.object(forKey: key as NSString) { return image }
    guard let path = files[key], let url = media?.graphic(path),
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = header[kCGImagePropertyPixelWidth] as? Int,
      let h = header[kCGImagePropertyPixelHeight] as? Int,
      w > 0, h > 0, w <= 8192, h <= 8192, w * h < 16_000_000,
      let bitmap = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    else { return nil }
    let value = UIImage(cgImage: bitmap)
    cache.setObject(value, forKey: key as NSString, cost: bitmap.height * bitmap.bytesPerRow)
    return value
  }

  func crop(_ key: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> UIImage? {
    let tag = "\(key)|\(x)|\(y)|\(w)|\(h)" as NSString
    if let hit = cache.object(forKey: tag) { return hit }
    guard let original = image(key)?.cgImage, x >= 0, y >= 0, w > 0, h > 0,
      x + w <= original.width, y + h <= original.height,
      let part = original.cropping(to: CGRect(x: x, y: y, width: w, height: h))
    else { return nil }
    let image = UIImage(cgImage: part)
    cache.setObject(image, forKey: tag, cost: w * h * 4)
    return image
  }

  func sprite(_ key: String, columns: Int = 1, state: Int = 0) -> UIImage? {
    guard columns > 1, let source = image(key)?.cgImage else { return image(key) }
    let w = source.width / columns
    return crop(key, state.clamped(to: 0...(columns - 1)) * w, 0, w, source.height)
  }

  var title: UIImage? { image("title") }
  var stone: UIImage? { crop("dialogue", 40, 564, 976, 128) }
  var paper: UIImage? { crop("slots", 3, 46, 246, 24) }
  var brass: UIImage? { crop("slots", 162, 81, 255, 23) }
  var slate: UIImage? { crop("slots", 162, 113, 255, 61) }
}

private struct LocalArtKey: EnvironmentKey {
  static let defaultValue: ClassicSkin? = nil
}
extension EnvironmentValues {
  var localArt: ClassicSkin? {
    get { self[LocalArtKey.self] }
    set { self[LocalArtKey.self] = newValue }
  }
}

enum Antique {
  static let night = Color(red: 0.037, green: 0.060, blue: 0.107)
  static let deep = Color(red: 0.11, green: 0.17, blue: 0.29)
  static let indigo = Color(red: 0.25, green: 0.35, blue: 0.54)
  static let highlight = Color(red: 0.92, green: 0.96, blue: 1)
  static let gilt = Color(red: 1, green: 0.86, blue: 0.50)
  static let bronze = Color(red: 0.56, green: 0.34, blue: 0.11)
  static let ivory = Color(red: 1, green: 0.97, blue: 0.82)
  static func type(_ size: CGFloat) -> Font {
    for face in ["SongtiSC-Bold", "STSongti-SC-Bold", "STSongti-SC-Regular", "HiraMinProN-W6"] {
      if UIFont(name: face, size: size) != nil { return .custom(face, fixedSize: size) }
    }
    return .system(size: size, weight: .semibold, design: .serif)
  }
  static var gold: LinearGradient {
    LinearGradient(
      stops: [
        .init(color: ivory, location: 0),
        .init(color: gilt, location: 0.34),
        .init(color: Color(red: 0.84, green: 0.55, blue: 0.17), location: 0.55),
        .init(color: gilt, location: 0.81),
        .init(color: ivory, location: 1),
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
      .tracking(spacing).lineLimit(1).minimumScaleFactor(0.64)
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
    let light = metallic ? Antique.ivory : Color(red: 0.75, green: 0.85, blue: 1)
    let low = Color.black.opacity(0.92)
    return
      content
      .overlay(alignment: .top) { (inset ? low : light).frame(height: 1.2) }
      .overlay(alignment: .leading) { (inset ? low : light).frame(width: 1.2) }
      .overlay(alignment: .bottom) { (inset ? light : low).frame(height: 1.5) }
      .overlay(alignment: .trailing) { (inset ? light : low).frame(width: 1.5) }
  }
}

/// Stretch the unlettered ends of a button from its normal, pressed or selected state.
/// The visible edge and text may be smaller than the active 44-point rectangle.
struct SlateButtonStyle: ButtonStyle {
  @Environment(\.localArt) private var art
  @Environment(\.isEnabled) private var enabled
  var active = false
  var height: CGFloat = 44
  var pointSize: CGFloat = 16
  var key = "blue"
  func makeBody(configuration: Configuration) -> some View {
    let lit = active || configuration.isPressed
    let frame = !enabled ? 3 : (configuration.isPressed ? 2 : (active ? 1 : 0))
    let t = max(44, height)
    return configuration.label
      .font(Antique.type(pointSize)).lineLimit(1).minimumScaleFactor(0.74)
      .foregroundColor(lit ? .white : Color(red: 0.025, green: 0.043, blue: 0.092))
      .shadow(color: lit ? .black : .white.opacity(0.67), radius: 0.36, x: 0.7, y: 0.8)
      .padding(.horizontal, 3).frame(maxWidth: .infinity)
      .frame(height: max(34, t - 5))
      .background {
        if let art, let sheet = art.image(key)?.cgImage {
          let w = sheet.width / 4
          let end = max(4, w / 8)
          HStack(spacing: 0) {
            if let left = art.crop(key, w * frame, 0, end, sheet.height) {
              Image(uiImage: left).resizable()
            }
            if let right = art.crop(key, w * (frame + 1) - end, 0, end, sheet.height) {
              Image(uiImage: right).resizable()
            }
          }
        } else {
          (lit ? Antique.indigo : Color(red: 0.51, green: 0.60, blue: 0.72))
        }
      }
      .modifier(Beveled(inset: configuration.isPressed))
      .opacity(enabled ? 1 : 0.58)
      .frame(minWidth: 44, minHeight: t)
      .contentShape(Rectangle())
  }
}

struct StoneBackdrop: View {
  let skin: ClassicSkin
  var opacity: Double = 1
  var body: some View {
    ZStack {
      if let image = skin.stone {
        Image(uiImage: image).resizable()
      } else {
        Antique.night
      }
    }.opacity(opacity).clipped().accessibilityHidden(true)
  }
}

struct BrassBackdrop: View {
  let skin: ClassicSkin
  var body: some View {
    ZStack {
      if let image = skin.brass { Image(uiImage: image).resizable() } else { Antique.bronze }
    }.accessibilityHidden(true)
  }
}

struct OriginalBackground: View {
  let skin: ClassicSkin
  let key: String
  var body: some View {
    ZStack {
      Color.black
      if let image = skin.image(key) { Image(uiImage: image).resizable().scaledToFit() }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct ClassicChoiceStrip: View {
  let skin: ClassicSkin
  let number: Int
  let title: String
  var selected = false
  var body: some View {
    HStack(spacing: 12) {
      Text(String(format: "%02d", number)).font(Antique.type(18))
        .foregroundColor(.black).frame(width: 60).frame(maxHeight: .infinity)
        .background {
          if let paper = skin.paper { Image(uiImage: paper).resizable() } else { Antique.ivory }
        }
        .modifier(Beveled(metallic: true))
      Text(title).font(Antique.type(18)).foregroundColor(selected ? Antique.gilt : .white)
        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 12).shadow(color: .black, radius: 1, x: 1, y: 1)
      Spacer(minLength: 8)
    }
    .frame(minHeight: 50)
    .background {
      if let body = skin.image("selBody") {
        Image(uiImage: body).resizable()
      } else {
        StoneBackdrop(skin: skin)
      }
    }
    .contentShape(Rectangle())
  }
}
