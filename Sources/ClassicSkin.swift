import ImageIO
import SwiftUI
import UIKit

/// Sprite sheets are opened read-only. Cache a bounded number of decoded source pages.
/// Export uses the original asset or a separate text-free plate, never the UI cache.
final class ClassicSkin: @unchecked Sendable {
  private let media: MediaPaths?
  var resources: MediaPaths? { media }
  private let files: [String: String]
  private let cache = VoiceCacheRelief.track(NSCache<NSString, UIImage>())
  let captions: [String: String]
  let tracks: [String]
  let backdrops: [String]
  let backdropLabels: [String]
  let backdropIndex: [String:String]
  let pictureIndex: [String:String]
  let sourceLayerIndex: [String:String]
  let sourceLayerOriginals: [String:String]
  let archiveGroups: [String]
  let archiveCards: [String:ArchiveCard]
  let archiveCompositions: [FrameSpec:ArchiveCard]
  let controls: ControlAtlas?
  let recallButton: [String:String]
  let original: Bool
  let third: Bool
  let cover: CoverProfile?
  let guide: [GuidePage]
  let settingsHelp: [SettingsHint]
  let hintsByKey: [String: SettingsHint]
  let creditPages: [String]
  let pictureText: [String:PictureText]
  // Gallery-only lookup. Do not infer an edition from a cropped or shared plate.
  private let archivePictureKeys: [String:String]

  private static func buildArchivePictureKeys(cards: [ArchiveCard], drawings: [ArchiveComposition],
                                              pictures: [String:PictureText], files: [String:String]) -> [String:String] {
    guard !cards.isEmpty, !pictures.isEmpty else { return [:] }
    let compositeGroups = Set(drawings.map(\.group))
    var conflicts = Set<String>()
    var originals = [String:String]()
    // Count every owner, even one with incompatible dimensions.
    for key in pictures.keys {
      if let source = files[key] {
        let folded = source.lowercased()
        if originals.updateValue(key, forKey:folded) != nil { conflicts.insert(folded) }
      }
    }
    var result = [String:String]()
    var seen = Set<String>()
    for card in cards {
      let folded = card.path.lowercased()
      guard let key = originals[folded], !conflicts.contains(folded),
            let source = files[key] else { continue }
      guard seen.insert(folded).inserted else {
        result.removeValue(forKey:source)
        continue
      }
      guard source.utf8.elementsEqual(card.path.utf8), card.valid,
            !compositeGroups.contains(card.group), let page = pictures[key],
            page.width == card.width, page.height == card.height else { continue }
      result[source] = key
    }
    return result
  }

  func archivePictureKey(for frame: FrameSpec, group: String?) -> String? {
    guard let group, let path = frame.bg, frame.layers.isEmpty,
          frame.screenColor == nil, frame.shadeBefore == nil,
          let key = archivePictureKeys[path], let card = archiveCards[path],
          card.group.utf8.elementsEqual(group.utf8), card.path.utf8.elementsEqual(path.utf8) else { return nil }
    return key
  }

  func archiveCleanPath(_ key: String) -> String? {
    guard third, let source = files[key], archivePictureKeys[source] == key,
          let page = pictureText[key], let plate = files[page.background],
          MediaPaths.validGraphic(plate), distinctPlate(page.background, for:key),
          archivePictureKeys[plate] == nil else { return nil }
    switch key {
    case "historyFrame": return plate
    case "album", "extras", "tracks", "library", "inheritSave", "slotsLoad", "slots",
         "settings1", "settings2", "settings3":
      guard let clean = plainVariant(page.background), let path = files[clean],
            MediaPaths.validGraphic(path), distinctPlate(clean, for:page.background),
            distinctPlate(clean, for:key), archivePictureKeys[path] == nil else { return nil }
      return path
    default: return nil
    }
  }
  let illustratedPages:[String]
  let pictureNotes: [String:PictureNote]
  let staffMenu: StaffMenuSpec?
  let cast: [PortraitSet]
  let portraitAtlas: PortraitAtlas?
  let catalogue: [PicturePlate]
  let standingShift: Double
  let centreFront: Bool
  let intro: IntroFilm?
  let introURL: URL?

  init(theme: ThemeSpec?, media: MediaPaths?) {
    let themeIsThird = theme?.thirdInterface == true
    self.media = media
    captions = theme?.menu ?? [:]
    tracks = Array((theme?.tracks ?? []).prefix(256))
    backdrops = Array((theme?.backdrops ?? []).prefix(4096))
    backdropLabels = theme?.backdropLabels ?? backdrops.indices.map { "第 \($0+1) 幅" }
    backdropIndex = theme?.backdropIndex ?? [:]
    pictureIndex = theme?.pictureIndex ?? [:]
    sourceLayerIndex = theme?.sourceLayerIndex ?? [:]
    sourceLayerOriginals = theme?.sourceLayerOriginals ?? [:]
    var knownGroups = Set<String>()
    let cards = theme?.archiveCards ?? []
    let singles = Dictionary(cards.map { ($0.path,$0) }, uniquingKeysWith:{ first, _ in first })
    files = Self.menuSources(theme, cards:singles)
    var groups = cards.compactMap { knownGroups.insert($0.group).inserted ? $0.group : nil }
    var drawings = [FrameSpec:ArchiveCard]()
    for drawing in theme?.archiveCompositions ?? [] {
      guard let label = drawing.label(in:singles) else { continue }
      drawings[drawing.frame] = label
      if knownGroups.insert(drawing.group).inserted { groups.append(drawing.group) }
    }
    archiveGroups = groups
    archiveCards = singles
    archiveCompositions = drawings
    controls = theme?.controls
    let titles = (theme?.recalls ?? []).enumerated().map { ($0.element.id, "recallRow_\($0.offset)") }
    recallButton = Dictionary(titles,uniquingKeysWith:{ first, _ in first })
    original = theme?.style == "original"
    third = themeIsThird
    cover = theme?.cover
    guide = theme?.guide ?? []
    // Use the mobile action names for help, hover and VoiceOver. Preserve the
    // source keys so the optional side-by-side artwork stays untouched.
    settingsHelp = (theme?.settingsHelp ?? []).map { hint in
      let kind: ConfirmationKind
      let detail: String
      switch hint.key {
      case "confirm-title":
        kind = .title
        detail = "返回标题画面前询问，当前进度仍会自动保存。"
      case "confirm-exit":
        kind = .exit
        detail = "退出应用前询问。已有存档会保留。"
      default: return hint
      }
      return SettingsHint(section:hint.section,key:hint.key,title:kind.title,body:detail)
    }
    hintsByKey = Dictionary(settingsHelp.map { ($0.key,$0) },uniquingKeysWith:{ first,_ in first })
    creditPages = (theme?.creditPages?.isEmpty == false ? theme?.creditPages : nil) ?? ["staff"]
    pictureText = theme?.pictureText ?? [:]
    illustratedPages=ArtCursor.sections(Array(pictureText.keys))
    pictureNotes = theme?.pictureNotes ?? [:]
    staffMenu = theme?.staffMenu
    archivePictureKeys = Self.buildArchivePictureKeys(cards:cards, drawings:theme?.archiveCompositions ?? [], pictures:pictureText, files:files)
    cast = theme?.cast ?? []
    portraitAtlas = theme?.portraitAtlas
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
  func prepareForReading(includePointer:Bool = false) {
    // MenuSheet owns the full-size title and loads it off the main actor.
    // A second copy in the reader cache would persist after leaving the menu.
    let hot = third ? ["new","load","config","chronicle","exit","manual","dialogue",
                       "dialogueFrame","dock_save","dock_load","dock_auto","dock_back","readerWindow","dock_voice"]
                    : ["new","load","dialogue","blue","dock_save","dock_load",
                       "dock_cut","dock_picture","dock_auto","dock_back","dock_jump",
                       "readerFrame","readerName"]
    for key in hot {
      if Task.isCancelled { break }
      _ = image(key)
    }
    if includePointer && !third {
      for key in ["pointerWaiting","pointerSpeaking"] {
        if Task.isCancelled { break }
        if contains(key) { _ = image(key) }
      }
    }
  }

  func purge() { cache.removeAllObjects() }

  /// Some packs include an entrance illustration carrying the original logo
  /// and subtitle but no baked buttons. Resolve that specific pair by asset
  /// identity, never by its position in the gallery. Keep the source and
  /// text-free images available for comparison and lossless direct export.
  private static func menuSources(_ theme:ThemeSpec?, cards:[String:ArchiveCard]) -> [String:String] {
    var paths=theme?.resolvedSprites ?? [:]
    guard theme?.thirdInterface == true else { return paths }
    // Private aliases are valid only as a pair derived from this catalog.
    paths[PictureText.nativeCoverKey]=nil
    paths[PictureText.nativeCoverKey+"_plain"]=nil
    func plane(_ digest:String) -> String { "Art/Planes/\(digest.prefix(2))/\(digest).grd" }
    guard let title=theme?.pictureText?["title"], title.background=="plate_title",
          title.width==1280, title.height==720,
          let plain=paths[title.background],
          paths["title"]==plane("202070f0ce9ab9118264ba80750580901ab45090c7fad7c347fe4f20af99025f"),
          let entrance=cards[plane("d3943239d3a883b1343abf63cd996a04399f25b14e13cec1c67389f54e551cd6")],
          entrance.valid, entrance.width==title.width, entrance.height==title.height,
          entrance.path != plain else { return paths }
    paths[PictureText.nativeCoverKey]=entrance.path
    paths[PictureText.nativeCoverKey+"_plain"]=plain
    return paths
  }

  /// The menu and the illustration browser use the same print layout.
  /// Leave the source catalog intact for raw exports and archive matching.
  func displayPage(_ key:String) -> PictureText? {
    guard var page=pictureText[key] else { return nil }
    guard original, page.width==1280, page.height==720 else { return page }
    switch key {
    case "title" where page.background=="plate_title":
      if third, contains(PictureText.nativeCoverKey) {
        return PictureText(background:PictureText.nativeCoverKey,width:page.width,
                           height:page.height,lines:[])
      }
      // The other titles keep the controls entirely on separate sprites.
      if !third, page.originalJapanese==true, files[key]=="Art/theme/title.png" {
        page.originalLogo=true
      }
    case "tracks" where !third && page.background=="plate_tracks":
      // The list and volume are live controls in the rails. Replace only
      // their empty tracks, retaining the note ribbon and room lighting.
      if files[key]=="Art/theme/tracks.png", plainVariant(page.background) != nil,
         page.signatures==nil, page.logoHeight==nil, page.lines.count==2,
         page.lines.allSatisfy({ $0.box.count==4 && $0.box[1]+$0.box[3]<=78 }) {
        page.originalJapanese=false
        page.signatures=PictureText.musicPanel
      }
    default: break
    }
    return page
  }

  func name(_ key: String, _ fallback: String) -> String {
    captions[key]?.clean ?? fallback
  }

  var settingsTitle: String { third ? name("config",ThirdInterface.titleFallback("config")) : "游戏设定" }
  var chronicleTitle: String { third ? name("chronicle",ThirdInterface.titleFallback("chronicle")) : "年代记" }
  var returnToChronicle: String { "返回" + chronicleTitle }

  func contains(_ key: String) -> Bool { files[key] != nil }
  func distinctPlate(_ key:String, for original:String) -> Bool {
    guard let plate=files[key], let source=files[original] else { return false }
    return key != original && plate.caseInsensitiveCompare(source) != .orderedSame
  }
  // An optional third asset omits printed borders, dials and menu furniture.
  // A declared variant that fails to load must never be sold as a clean page.
  func plainVariant(_ background:String) -> String? {
    let key=background+"_plain"
    return files[key] == nil ? nil:key
  }
  func plainImage(_ key:String, plate:String, source:String, design:CGSize) async -> UIImage? {
    guard distinctPlate(key,for:source), distinctPlate(key,for:plate),
          let image=await instructionImage(key), !Task.isCancelled,
          PlateAlignment.matches(image.size,design) else { return nil }
    return image
  }
  var hasSpeedPreview: Bool { (1...5).allSatisfy { files["speedSample\($0)"] != nil } }
  var hasGuideSheet: Bool { files["guideSheet"] != nil }
  var canOpen: Bool { files["splash1"] != nil }

  func image(_ key: String) -> UIImage? {
    if let image = cache.object(forKey: key as NSString) { return image }
    guard let value = decode(key), let bitmap = value.cgImage else { return nil }
    cache.setObject(value, forKey: key as NSString, cost: bitmap.height * bitmap.bytesPerRow)
    return value
  }

  // Large, infrequently viewed manuals live only for the lifetime of their
  // panel. Opening one should not evict the reader's hot sprite sheets.
  func guideImage() async -> UIImage? {
    await instructionImage("guideSheet")
  }

  func instructionImage(_ key: String) async -> UIImage? {
    guard contains(key), !Task.isCancelled else { return nil }
    let load = Task.detached(priority:.userInitiated) { [self] in
      Task.isCancelled ? nil : decode(key)
    }
    return await withTaskCancellationHandler(operation: { await load.value }, onCancel: { load.cancel() })
  }

  /// Encode away from the UI actor without drawing a screen-sized thumbnail.
  func pagePNG(_ key:String) throws -> Data {
    guard let path=files[key] else { throw ArtworkError.render }
    return try originalPNG(path)
  }

  func originalPNG(_ path:String) throws -> Data {
    guard let media else { throw ArtworkError.render }
    return try Compositor.originalPNG(path,media:media)
  }

  /// A layer may be taller or narrower than the game's logical canvas.
  /// Resolve its own dimensions off the UI thread before fitting a gallery
  /// view. Do not cache a failed lookup or substitute the scene dimensions.
  func originalCanvas(_ path:String) async -> CanvasSpec? {
    guard let media,!Task.isCancelled else { return nil }
    let worker=Task.detached(priority:.userInitiated) { () -> CanvasSpec? in
      guard let url=media.graphic(path),let stamp=Compositor.OriginalSet.Revision(url),
            RenderBudget.Export().permitsFile(stamp.length),
            let size=try? Compositor.dimensions(url),size.valid,stamp.current,
            media.graphic(path)==url else { return nil }
      return size
    }
    return await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{ worker.cancel() })
  }

  private func decode(_ key: String) -> UIImage? {
    guard let path = files[key] else { return nil }
    return decodePath(path)
  }

  /// Do not cache full picker sheets in the reader's toolbar cache. The
  /// visible page owns one original pair and releases it when moving on.
  func portraitSheet(_ number: Int, selected: Bool) async -> UIImage? {
    guard let portraitAtlas, portraitAtlas.sheets.indices.contains(number),
          !Task.isCancelled else { return nil }
    let row = portraitAtlas.sheets[number]
    guard row.count == 2 else { return nil }
    let plane = row[selected ? 1 : 0]
    guard portraitAtlas.planes.indices.contains(plane) else { return nil }
    let path = portraitAtlas.planes[plane]
    let load = Task.detached(priority:.userInitiated) { [self] in
      Task.isCancelled ? nil : decodePath(path)
    }
    return await withTaskCancellationHandler(operation:{ await load.value },onCancel:{ load.cancel() })
  }

  private func decodePath(_ path:String) -> UIImage? {
    guard let url = media?.graphic(path) else { return nil }
    if third && url.pathExtension.lowercased() == "grd" {
      guard let bitmap=Compositor.originalLayer(url) else { return nil }
      return UIImage(cgImage:bitmap)
    }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let bitmap=Compositor.decodedSource(source,url:url)
    else { return nil }
    return UIImage(cgImage: bitmap)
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

  /// Several operation headers have two lines of baked-in lettering.
  /// The large sample belongs only to the generic confirmation. The last
  /// seven unprinted rows are common to every operation-specific dialogue.
  func dialogPaint(_ key:String = "dlgConfirm") -> UIImage? {
    crop("dlgConfirm",4,4,third ? 58:90,64) ?? crop(key,4,61,456,7)
  }

  func sprite(_ key: String, columns: Int = 1, state: Int = 0) -> UIImage? {
    if third && controls?.cells[key] != nil { return thirdFrame(key,state:state) }
    guard columns > 1, let source = image(key)?.cgImage else { return image(key) }
    let w = source.width / columns
    return crop(key, state.clamped(to: 0...(columns - 1)) * w, 0, w, source.height)
  }

  func thirdFrame(_ key:String,state:Int) -> UIImage? {
    guard third, let cells=controls?.cells[key], let bitmap=image(key)?.cgImage,
          let box=ThirdInterface.cell(controls?.sizes?[key],columns:cells,
                                     pixelWidth:bitmap.width,pixelHeight:bitmap.height,state:state)
    else { return nil }
    return crop(key,Int(box.minX),0,Int(box.width),Int(box.height))
  }

  var title: UIImage? { image("title") }
  // The upper 48 rows in the third title contain the name tab and a
  // transparent command strip. Only this 1062 x 128 rectangle is stone.
  var stone: UIImage? {
    third ? crop("dialogue",40,48,1062,128) : crop("dialogue",40,564,976,128)
  }
  var namePlate: UIImage? {
    third ? crop("dialogue",40,4,230,38) : image("readerName")
  }
  var paper: UIImage? { crop("slots", 3, 46, 246, 24) }
  /// Only the continuously tiled backgrounds need matching opposite edges.
  /// Mirror the unprinted slot-paper sample using its original component bytes.
  var tiledPaper: UIImage? {
    let tag = "slots|tiled-paper" as NSString
    if let hit = cache.object(forKey: tag) { return hit }
    guard let src = image("slots")?.cgImage, src.width == 1280, src.height == 720,
          src.bitsPerComponent == 8, src.bitsPerPixel == 24 || src.bitsPerPixel == 32,
          let space = src.colorSpace, space.model == .rgb else { return paper }
    let pixel = src.bitsPerPixel / 8, row = src.bytesPerRow
    guard row >= src.width * pixel, row <= 8192, let bytes = src.dataProvider?.data
    else { return paper }
    let source = bytes as Data, width = 246, height = 24
    guard source.count >= row * src.height else { return paper }
    let stride = 2 * width * pixel
    var result = Data(count: stride * 2 * height)
    for y in 0..<(2 * height) {
      let from = source.startIndex + (46 + min(y, 2 * height - 1 - y)) * row
      for x in 0..<(2 * width) {
        let index = from + (3 + min(x, 2 * width - 1 - x)) * pixel
        let dest = y * stride + x * pixel
        for c in 0..<pixel { result[dest+c] = source[index+c] }
      }
    }
    guard let provider = CGDataProvider(data: result as CFData),
          let bitmap = CGImage(width: 2 * width, height: 2 * height, bitsPerComponent: 8,
                               bitsPerPixel: src.bitsPerPixel, bytesPerRow: stride, space: space,
                               bitmapInfo: src.bitmapInfo, provider: provider, decode: src.decode,
                               shouldInterpolate: false, intent: src.renderingIntent)
    else { return paper }
    let image = UIImage(cgImage: bitmap)
    cache.setObject(image, forKey: tag, cost: result.count)
    return image
  }
  var brass: UIImage? { third ? crop("saveReturn",4,4,19,40) : crop("slots",162,81,255,23) }
  var slate: UIImage? { crop("slots", 162, 113, 255, 61) }
}

extension PictureText {
  fileprivate static let nativeCoverKey="menu_nativeCover"
  fileprivate static let musicPanel=[[48,78,630,636]]
  var isNativeCover:Bool { background==Self.nativeCoverKey }
  private var usesRoomLayer:Bool {
    background=="plate_tracks" && signatures==Self.musicPanel && logoHeight==nil
  }
  var needsMarkupOriginal:Bool { signatures != nil && !usesRoomLayer }

  /// The plain room has been validated alongside the menu plate. The same
  /// clipped region feeds the on-screen drawing and the PNG print pass.
  func markupSource(_ original:UIImage?, plain:UIImage?) -> UIImage? {
    usesRoomLayer ? plain : original
  }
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
  // Bilingual heading strings are split for ordinary multiline labels.
  // These plates have one line. Keep both names within that same line.
  static func caption(_ text: String) -> String {
    guard text.utf8.contains(10) || text.utf8.contains(13) else { return text }
    return text.split(whereSeparator:\.isNewline).joined(separator:" · ")
  }
  var body: some View {
    Text(Self.caption(text))
      .font(roman ? .custom("TimesNewRomanPS-BoldItalicMT", fixedSize: size) : Antique.type(size))
      .tracking(spacing).multilineTextAlignment(.center).lineLimit(1).minimumScaleFactor(0.64)
      .foregroundStyle(Antique.gold)
      .shadow(color: .black, radius: 0.3, x: -0.8, y: -0.6)
      .shadow(color: .black, radius: 0.3, x: 0.9, y: 1)
      .shadow(color: .black.opacity(0.92), radius: 1, x: 1.3, y: 1.4)
  }
}

struct Beveled: ViewModifier {
  var metallic = false
  var inset = false
  @Environment(\.displayScale) private var displayScale
  func body(content: Content) -> some View {
    let light = metallic ? Antique.ivory : Color(red: 0.75, green: 0.85, blue: 1)
    let low = Color.black.opacity(0.92)
    let scale=max(1,displayScale)
    let near=(1.2*scale).rounded()/scale
    let far=(1.5*scale).rounded()/scale
    let rim=light.opacity(0.36)
    let upper=inset ? low : light
    let lower=inset ? light : low
    // Every decoration occupies only its edge. In particular, a panel must
    // never put a transparent rectangular view over its interactive interior.
    return content
      .overlay(alignment:.top) {
        upper.frame(height:near).overlay(alignment:.top) { rim.frame(height:1/scale) }
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      .overlay(alignment:.leading) {
        upper.frame(width:near).overlay(alignment:.leading) { rim.frame(width:1/scale) }
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      .overlay(alignment:.bottom) {
        lower.frame(height:far).overlay(alignment:.bottom) { rim.frame(height:1/scale) }
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      .overlay(alignment:.trailing) {
        lower.frame(width:far).overlay(alignment:.trailing) { rim.frame(width:1/scale) }
          .allowsHitTesting(false).accessibilityHidden(true)
      }
  }
}

/// Stretch the unlettered ends of a button from its normal, pressed or selected state.
/// The visible edge and text may be smaller than the active 44-point rectangle.
struct SlateButtonStyle: ReaderControlArt {
    @Environment(\.interfaceLanguage) private var uiLanguage
  @Environment(\.localArt) private var art
  @Environment(\.isEnabled) private var enabled
  var active = false
  var height: CGFloat = 44
  var pointSize: CGFloat = 16
  var key = "blue"
  @State private var hovered = false
  @ViewBuilder
  func paint(configuration: ButtonStyleConfiguration) -> some View {
    if let art, art.third {
      ThirdControlLabel(skin:art,key:key,pressed:configuration.isPressed,active:active,
                        height:height,point:pointSize,label:configuration.label)
    } else {
      classic(configuration)
    }
  }
  private func classic(_ configuration: ButtonStyleConfiguration) -> some View {
    let lit = active || configuration.isPressed
    let frame = ControlFrame.column(columns:4,enabled:enabled,selected:false,
                                    pressed:configuration.isPressed,hover:active || hovered)
    let t = max(44, height)
    return configuration.label
      .font(Antique.type(uiLanguage == .both ? min(pointSize,16) : pointSize))
        .multilineTextAlignment(.center).lineLimit(uiLanguage == .both ? 2 : 1).minimumScaleFactor(0.70)
      .foregroundColor(active ? Antique.gilt : (lit ? .white : Color(red: 0.025, green: 0.043, blue: 0.092)))
      .shadow(color: lit ? .black : .white.opacity(0.67), radius: 0.36, x: 0.7, y: 0.8)
      .padding(.horizontal, 3).frame(maxWidth: .infinity)
      .frame(height: max(34, t - 5))
      .background {
        if let art, let sheet = art.image(key)?.cgImage {
          let w = sheet.width / 4
          let end = max(4, w / 8)
          // Both checked sheets have flat fill beyond the outer three pixels.
          let edged = (key == "blue" && sheet.width == 656) || (key == "dock_auto" && sheet.width == 224)
          let rim: CGFloat = edged && sheet.height == 32 ? 3 : 0
          HStack(spacing: 0) {
            if let left = art.crop(key, w * frame, 0, end, sheet.height) {
              Image(uiImage: left).resizable(capInsets: EdgeInsets(
                top: rim, leading: rim, bottom: rim, trailing: 0))
            }
            if let right = art.crop(key, w * (frame + 1) - end, 0, end, sheet.height) {
              Image(uiImage: right).resizable(capInsets: EdgeInsets(
                top: rim, leading: 0, bottom: rim, trailing: rim))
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
      .onHover { hovered = $0 }
  }
}

/// Reuse the cached artwork across all cells. Adjacent cells present the
/// same source edge without allocating another, four-times larger bitmap.
struct StoneTiles: View {
  let image: UIImage

  var body: some View {
    let tile = image.size
    let stamp = Image(uiImage: image).interpolation(.none)
    return SwiftUI.Canvas { context, size in
      guard tile.width > 0, tile.height > 0, size.width.isFinite, size.height.isFinite else { return }
      let resolved = context.resolve(stamp)
      let rect = CGRect(origin: .zero, size: tile)
      for (row, y) in stride(from: CGFloat.zero, to: size.height, by: tile.height).enumerated() {
        let flipY = !row.isMultiple(of: 2)
        for (column, x) in stride(from: CGFloat.zero, to: size.width, by: tile.width).enumerated() {
          let flipX = !column.isMultiple(of: 2)
          var cell = context
          cell.translateBy(x: flipX ? x + tile.width : x, y: flipY ? y + tile.height : y)
          cell.scaleBy(x: flipX ? -1 : 1, y: flipY ? -1 : 1)
          cell.draw(resolved, in: rect)
        }
      }
    }
    .clipped()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

struct StoneBackdrop: View {
  let skin: ClassicSkin
  var opacity: Double = 1
  var body: some View {
    ZStack {
      Antique.night
      if let image = skin.stone {
        StoneTiles(image: image)
      }
    }.opacity(opacity).clipped().allowsHitTesting(false).accessibilityHidden(true)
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
  private struct Source:Equatable {
    let owner:ObjectIdentifier
    let key:String
  }
  @State private var loaded:(source:Source,image:UIImage)?
  var body: some View {
    ZStack {
      Color.black
      if let print=skin.pictureText[key] {
        // Reflowed controls own all labels. Keep desktop artwork, including
        // embedded controls, exclusively in the full-size source viewer.
        let source=Source(owner:ObjectIdentifier(skin),key:key)
        StoneBackdrop(skin:skin)
          .task(id:source) {
            guard !Task.isCancelled, loaded?.source != source else { return }
            loaded=nil
            let plate=print.background
            let design=CGSize(width:CGFloat(print.width),height:CGFloat(print.height))
            let image:UIImage
            if let plain=skin.plainVariant(plate) {
              guard let clean=await skin.plainImage(plain,plate:plate,source:key,design:design) else { return }
              image=clean
            } else {
              guard skin.distinctPlate(plate,for:key),
                    let clean=await skin.instructionImage(plate),
                    PlateAlignment.matches(clean.size,design) else { return }
              image=clean
            }
            guard !Task.isCancelled else { return }
            loaded=(source,image)
          }
        if let loaded, loaded.source == source {
          Image(uiImage:loaded.image).resizable().scaledToFit()
        }
        Color.black.opacity(0.16)
      } else if let image = skin.image(key) {
        Image(uiImage:image).resizable().scaledToFit()
      } else if skin.third && !skin.creditPages.contains(key) {
        StoneBackdrop(skin:skin)
        LinearGradient(colors:[Antique.deep.opacity(0.32),Antique.night.opacity(0.58)],
                       startPoint:.top,endPoint:.bottom)
      }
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
      if skin.third {
        Color.clear
      } else if let body = skin.image("selBody") {
        Image(uiImage: body).resizable()
      } else {
        StoneBackdrop(skin: skin)
      }
    }
    .contentShape(Rectangle())
  }
}
