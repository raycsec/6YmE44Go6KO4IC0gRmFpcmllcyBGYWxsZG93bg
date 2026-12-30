import SwiftUI
import Combine
@preconcurrency import AVFoundation

/// A local video has its own timebase. Captions are display-only and remain
/// editable in the book. There is no web view, script engine or network URL.
@MainActor
private final class FilmSurfaceView: UIView {
  override class var layerClass: AnyClass { AVPlayerLayer.self }
  var picture: AVPlayerLayer { layer as! AVPlayerLayer }
}

@MainActor
private struct FilmSurface: UIViewRepresentable {
  let player: AVPlayer
  var transparent = false
  func makeUIView(context: Context) -> FilmSurfaceView {
    let v = FilmSurfaceView()
    v.backgroundColor = transparent ? .clear : .black
    v.isOpaque = !transparent
    v.picture.videoGravity = .resizeAspect
    v.picture.player = player
    return v
  }
  func updateUIView(_ surface: FilmSurfaceView, context: Context) {
    if surface.picture.player !== player { surface.picture.player = player }
  }
  static func dismantleUIView(_ surface: FilmSurfaceView, coordinator: ()) {
    surface.picture.player = nil
  }
}

/// Movie cues in a scene are background layers. They never own the
/// dialogue clock, change audio sessions, advance the story or draw captions.
struct SceneFilmMoment: Sendable {
    let url: URL
    let time: CMTime
    var revision: Compositor.OriginalSet.Revision? = nil
}

@MainActor
final class SceneFilmClock: ObservableObject {
    let player = AVQueuePlayer()
    private var loop: AVPlayerLooper?
    private var asset: URL?
    private var revision: Compositor.OriginalSet.Revision?
    private var path: String?
    private var owner: UUID?

    func bind(_ key: String, media: MediaPaths?, owner token: UUID, active: Bool) {
        guard let file = media?.film(key), file.isFileURL else { clear(); return }
        let editable=Compositor.tracksChanges(file,media:media)
        let stamp=editable ? Compositor.OriginalSet.Revision(file) : nil
        guard !editable || stamp != nil else { clear(); return }
        if asset != file || revision != stamp {
            clear()
            asset = file
            revision = stamp
            player.isMuted = true
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            let template = AVPlayerItem(url:file)
            template.preferredForwardBufferDuration = 1
            loop = AVPlayerLooper(player:player, templateItem:template)
        }
        // Several script keys may resolve to the same physical clip.
        path = key
        owner = token
        activity(active, owner:token)
    }

    func activity(_ active: Bool, owner token: UUID) {
        guard owner == token else { return }
        if active { player.play() } else { player.pause() }
    }

    func close(owner token: UUID) {
        if owner == token { clear() }
    }

    private func clear() {
        player.pause()
        loop?.disableLooping()
        loop = nil
        player.removeAllItems()
        asset = nil
        revision = nil
        path = nil
        owner = nil
    }

    func moment(for key: String, media: MediaPaths) -> SceneFilmMoment? {
        guard let asset, key == path, media.film(key) == asset, revision?.current != false,
              let item = player.currentItem, item.status == .readyToPlay else { return nil }
        var now = item.currentTime()
        if !now.isNumeric || now < .zero { now = .zero }
        if item.duration.isNumeric && now >= item.duration { now = .zero }
        return SceneFilmMoment(url:asset,time:now,revision:revision)
    }
}

@MainActor
struct InlineSceneFilm: View {
    let path: String
    let overlay: FrameSpec
    let active: Bool
    let media: MediaPaths?
    let canvas: CanvasSpec
    let clock: SceneFilmClock
    @EnvironmentObject private var shelf: Shelf
    @State private var owner = UUID()
    @State private var pending: UIImage?
    @State private var shown: OverlayRequest?
    private struct OverlayRequest: Equatable {
        let frame: FrameSpec
        let roots: [URL]
        let canvas: CanvasSpec
        let folderVisit: UInt64?
    }

    private struct Resource: Equatable {
        let path: String
        let roots: [URL]
        let folderVisit: UInt64?
    }
    var body: some View {
        // Re-check editable movie files and the foreground after the
        // same publication barrier as the static scene beneath the film.
        let folderVisit = media?.usesFolder == true ? shelf.artworkVisit : nil
        let resource = Resource(path:path, roots:media?.contentRoots ?? [], folderVisit:folderVisit)
        let request = OverlayRequest(frame:overlay, roots:resource.roots, canvas:canvas, folderVisit:folderVisit)
        let play = active && (folderVisit == nil || !shelf.preparingArtwork(at:resource.roots))
        ZStack {
            FilmSurface(player:clock.player, transparent:true)
            if shown == request, let pending {
                Image(uiImage:pending).resizable().scaledToFit()
            }
        }
        .aspectRatio(canvas.aspect,contentMode:.fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { clock.bind(path,media:media,owner:owner,active:play) }
        .onChange(of:resource) { _ in clock.bind(path,media:media,owner:owner,active:play) }
        .onChange(of:play) { value in clock.activity(value,owner:owner) }
        .onDisappear { clock.close(owner:owner) }
        .task(id:request) {
            guard let media, !overlay.layers.isEmpty else {
                pending = nil
                shown = nil
                return
            }
            let image = await Compositor.shared.frame(overlay,media:media,canvas:canvas)
            guard !Task.isCancelled else { return }
            pending = image
            shown = request
        }
    }
}

private extension AVURLAsset {
    func checkExportSize() async throws {
        guard let track = try await loadTracks(withMediaType:.video).first else { throw ArtworkError.render }
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let extent = CGRect(origin:.zero,size:size).applying(transform).standardized.size
        let estimate = RenderBudget.Export()
        guard estimate.permitsMovie(size), estimate.permitsMovie(extent) else { throw ArtworkError.tooLarge }
        try Task.checkCancellation()
    }
}

extension Compositor {
    /// Sample the original stream at the tap time. Composite only source
    /// layers, never the UI, system overlays, MetalFX output or performance HUD.
    func moviePNG(_ moment: SceneFilmMoment, foreground: FrameSpec, media: MediaPaths,
                  canvas: CanvasSpec, freshCapture: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        guard canvas.valid, moment.url.isFileURL else { throw ArtworkError.render }
        let plan = RenderPlan(foreground, canvas:canvas)
        let originals = try OriginalSet(plan, media:media, film:moment.url)
        guard moment.revision?.current != false else { throw ArtworkError.render }
        let source = AVURLAsset(url:moment.url)
        try await source.checkExportSize()
        let generator = AVAssetImageGenerator(asset:source)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let result = try await generator.image(at:moment.time)
        try Task.checkCancellation()
        try originals.check(media)
        return try exportPNG(plan, media:media, originals:originals,
                             freshCapture:freshCapture, film:result.image)
    }
}

@MainActor
private final class FilmSession: ObservableObject {
  let player = AVPlayer()
  @Published private(set) var caption = ""
  @Published private(set) var source = CanvasSpec.standard.size
  @Published private(set) var transport = FilmTransport()
  @Published private(set) var done = false
  private var observer: Any?
  private var state: NSKeyValueObservation?
  private var sizeWatch: NSKeyValueObservation?
  private var generation = UUID()
  private var playing = false
  private var sourceURL: URL?
  private var sourceRevision: Compositor.OriginalSet.Revision?
  var sourceChanged: Bool { sourceRevision?.current == false }

  func start(_ film: IntroFilm, url: URL, volume: Double, active: Bool, watchSource:Bool=false) {
    guard transport.begin(active:active) else { return }
    guard url.isFileURL else { done = true; return }
    if watchSource {
      guard let stamp=Compositor.OriginalSet.Revision(url) else { done=true; return }
      sourceRevision=stamp
    }
    let ticket = UUID()
    generation = ticket
    sourceURL = url
    changeVolume(volume)
    player.actionAtItemEnd = .pause
    player.allowsExternalPlayback = false
    let item = AVPlayerItem(url:url)
    player.replaceCurrentItem(with:item)
    state = item.observe(\.status,options:[.initial,.new]) { [weak self] _,_ in
      Task { @MainActor [weak self] in
        guard let self, self.generation == ticket else { return }
        switch self.player.currentItem?.status {
        case .failed: self.done = true
        case .readyToPlay: self.refreshSize()
        default: break
        }
      }
    }
    sizeWatch = item.observe(\.presentationSize,options:[.new]) { [weak self] _,_ in
      Task { @MainActor [weak self] in
        guard let self, self.generation == ticket else { return }
        self.refreshSize()
      }
    }
    if let cues = film.cues, !cues.isEmpty {
      let moments = Set(cues.flatMap { [$0.start,$0.end] }).sorted().map {
        NSValue(time:CMTime(seconds:$0,preferredTimescale:60_000))
      }
      caption = film.caption(at:0) ?? ""
      observer = player.addBoundaryTimeObserver(forTimes:moments,queue:.main) { [weak self] in
        Task { @MainActor [weak self] in
          guard let self, self.generation == ticket else { return }
          let now = self.player.currentTime().seconds
          guard now.isFinite else { return }
          let text = film.caption(at:max(0,now)) ?? ""
          if text != self.caption { self.caption = text }
        }
      }
    }
    applyTransport()
  }

  private func refreshSize() {
    if let size = player.currentItem?.presentationSize, size != source,
       size.width.isFinite, size.height.isFinite, min(size.width,size.height) > 0 {
      source = size
    }
  }

  func changeVolume(_ level: Double) {
    let gain = FilmTransport.gain(level)
    player.volume = gain
    player.isMuted = gain == 0
  }

  func send(_ event: FilmTransport.Event) {
    guard !done else { return }
    transport.send(event)
    applyTransport()
  }

  private func applyTransport() {
    let next = transport.shouldPlay && !done
    guard next != playing else { return }
    playing = next
    // Keep the display awake during foreground video playback only. Inline
    // scene loops deliberately opt out, as they can repeat indefinitely.
    player.preventsDisplaySleepDuringVideoPlayback = next
    if next { player.play() } else { player.pause() }
  }

  /// Snapshot the time before the asynchronous decode and Photos request.
  /// Never silently substitute a title image for a frame that is still loading.
  func capture() -> SceneFilmMoment? {
    guard !done, transport.open, let url=sourceURL, !sourceChanged,
          let item=player.currentItem, item.status == .readyToPlay else { return nil }
    let now = item.currentTime()
    guard now.isNumeric, now >= .zero, !item.duration.isNumeric || now < item.duration else { return nil }
    return SceneFilmMoment(url:url,time:now,revision:sourceRevision)
  }

  @discardableResult
  func finish() -> Bool {
    guard transport.close() else { return false }
    generation = UUID()
    sourceURL = nil
    sourceRevision = nil
    applyTransport()
    if let token = observer { player.removeTimeObserver(token) }
    observer = nil
    state?.invalidate()
    state = nil
    sizeWatch?.invalidate()
    sizeWatch = nil
    player.replaceCurrentItem(with:nil)
    return true
  }
}

/// The user's pause and caption selection survive a temporary loss of focus.
/// A disconnected output or denied interruption requires a deliberate restart.
private struct FilmTransport: Equatable {
  enum Event {
    case togglePlay, toggleControls, toggleCaption
    case activity(Bool), interrupted, ended(resume:Bool), disconnected
  }

  private var started = false
  private(set) var open = false
  private(set) var active = false
  private var userPaused = false
  private var interrupted = false
  private(set) var controls = true
  private(set) var translation = true
  var paused: Bool { userPaused || interrupted }
  var shouldPlay: Bool { open && active && !paused }
  var showCaption: Bool { open && controls && translation }

  static func gain(_ value: Double) -> Float {
    value.isFinite ? Float(min(1,max(0,value))) : 0
  }

  mutating func begin(active: Bool) -> Bool {
    guard !started else { return false }
    started = true
    open = true
    self.active = active
    return true
  }

  mutating func send(_ event: Event) {
    guard open else { return }
    switch event {
    case .togglePlay:
      guard active else { return }
      userPaused = !paused
      interrupted = false
    case .toggleControls: controls.toggle()
    case .toggleCaption: translation.toggle()
    case .activity(let value): active = value
    case .interrupted: interrupted = true
    case .ended(let resume):
      guard interrupted else { return }
      interrupted = false
      if !resume { userPaused = true }
    case .disconnected:
      userPaused = true
    }
  }

  mutating func close() -> Bool {
    guard open else { return false }
    open = false
    return true
  }
}

private extension Compositor {
  /// Decode exactly the tapped time from the original local stream. No player
  /// view, drawable, display scale, subtitle or HUD contributes to the PNG.
  func filmFramePNG(_ moment: SceneFilmMoment) async throws -> Data {
    try Task.checkCancellation()
    guard moment.url.isFileURL, moment.time.isNumeric, moment.time >= .zero,
          let revision=OriginalSet.Revision(moment.url), moment.revision?.current != false else { throw ArtworkError.render }
    let source = AVURLAsset(url:moment.url)
    try await source.checkExportSize()
    let generator = AVAssetImageGenerator(asset:source)
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let result = try await generator.image(at:moment.time)
    try Task.checkCancellation()
    guard revision.current else { throw ArtworkError.render }
    let frame = result.image
    guard frame.width > 0, frame.height > 0, frame.width <= 16_384, frame.height <= 16_384,
          frame.width * frame.height <= 67_108_864 else { throw ArtworkError.tooLarge }
    let size = CanvasSpec(width:frame.width,height:frame.height)
    var estimate = RenderBudget.Export()
    guard estimate.includeFilm(size,rowBytes:frame.bytesPerRow),
          estimate.permits(size,pixel:frame.bitsPerComponent>8 ? 8:4) else {
      throw ArtworkError.tooLarge
    }
    let bytes=try Self.checkedPNG(frame,expected:size)
    guard revision.current else { throw ArtworkError.render }
    return bytes
  }
}

@MainActor
struct FilmPlayer: View {
  private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
  let film: IntroFilm
  let url: URL
  let close: () -> Void
  @Environment(\.localArt) private var art
  @EnvironmentObject private var shelf: Shelf
  @StateObject private var session = FilmSession()
  @State private var photoSurface=PhotoSurface()
  @State private var presented = false
  @State private var exited = false

  private var hasTranslation: Bool { film.cues?.isEmpty == false }

  private func end() {
    guard !exited else { return }
    exited = true
    photoSurface.retire()
    session.finish()
    close()
  }

  private func togglePlayback() {
    guard !exited, session.transport.open else { return }
    if shelf.cardNeedsRecovery {
      // A missing interruption-end notification leaves both the parent and
      // local transport parked. Reacquire once, then resume this film only.
      let target=session
      shelf.retryCardPlayback { [weak target] in
        guard let target, target.transport.open, !target.done else { return }
        target.send(.activity(true))
        if target.transport.paused { target.send(.togglePlay) }
      }
    } else if shelf.filmPlaybackActive {
      session.send(.togglePlay)
    }
  }

  private func saveFrame() {
    guard !exited, !shelf.exporting else { return }
    guard shelf.artworkSaveReady() else { return }
    guard let moment = session.capture() else {
      if session.sourceChanged {
        shelf.showNote(uiLanguage.ui("影片已更换，请重新打开后再存图。","映像が変更されました。もう一度開いてから保存してください。"))
      } else { shelf.showNote(uiLanguage.ui("影片正在载入，请稍后再存图。")) }
      return
    }
    guard PhotoAdmission.begin() else { shelf.showNote(uiLanguage.ui("另一个窗口正在保存图片，请稍后再试。")); return }
    let surface=photoSurface
    let origin=shelf.photoOrigin(surface)
    shelf.exporting = true
    Task { @MainActor [shelf] in
      defer { shelf.exporting = false; PhotoAdmission.finish() }
      do {
        let bytes = try await Compositor.export.filmFramePNG(moment)
        try Task.checkCancellation()
        guard let pixels = ExportGrid.pngSize(bytes) else { throw ArtworkError.render }
        guard !shelf.pendingArtworkRead else { throw ArtworkError.render }
        try await AlbumWriter.add(bytes)
        guard shelf.photoOrigin(surface) == origin else { return }
        shelf.showPhotoNote(uiLanguage.ui("已存入相册 · \(pixels.width) × \(pixels.height) PNG", "写真に保存しました · \(pixels.width) × \(pixels.height) PNG"),
                      origin:origin,surface:surface,saved:true)
      } catch {
        if shelf.photoOrigin(surface) == origin { shelf.showPhotoNote(error.localizedDescription,origin:origin,surface:surface) }
      }
    }
  }

  var body: some View {
    GeometryReader { geo in
      if let skin=art ?? shelf.classic {
        let showText = session.transport.showCaption && hasTranslation
        let separate = shelf.prefs.marginText && showText
        let height = geo.size.height
        VStack(spacing:0) {
          MediaStage(skin:skin,source:session.source,visible:session.transport.controls,
                     firstCount:hasTranslation ? 3 : 2,secondCount:2) {
            FilmSurface(player:session.player)
              .contentShape(Rectangle())
              .onTapGesture { session.send(.toggleControls) }
              .accessibilityElement()
              .accessibilityIdentifier("film-surface")
              .accessibilityLabel(session.transport.controls ? uiLanguage.ui("隐藏控制与字幕") : uiLanguage.ui("显示影片控制"))
              .accessibilityAddTraits(.isButton)
              .accessibilityAction { session.send(.toggleControls) }
              .overlay(alignment:.bottom) {
                if showText && !separate && !session.caption.isEmpty {
                  caption(height)
                    .padding(.horizontal,12)
                    .padding(.bottom,max(8,height * 0.035))
                }
              }
          } leading: { vertical in
            Button(session.transport.paused || shelf.cardNeedsRecovery ? uiLanguage.ui("播放") : uiLanguage.ui("暂停"),action:togglePlayback)
              .disabled(!shelf.filmPlaybackActive && !shelf.cardNeedsRecovery)
              .accessibilityIdentifier("film-pause")
              .frame(width:vertical ? nil : 72)
            if hasTranslation {
              Button(session.transport.translation ? uiLanguage.ui("隐字") : uiLanguage.ui("显字")) { session.send(.toggleCaption) }
                .accessibilityHint(uiLanguage.ui("仅切换额外翻译字幕"))
                .accessibilityIdentifier("film-captions")
                .frame(width:vertical ? nil : 72)
            }
            Button(uiLanguage.ui("隐藏")) { session.send(.toggleControls) }
              .accessibilityIdentifier("film-hide")
              .frame(width:vertical ? nil : 72)
          } trailing: { vertical in
            let surface=photoSurface, visit=MenuSheet.Visit(shelf), parent=shelf.panel
            Button(uiLanguage.ui("存图")) {
              guard surface === photoSurface, visit.active(shelf,panel:parent) else { return }
              guard presented,session.transport.controls else { return }
              saveFrame()
            }
              .disabled(shelf.exporting)
              .accessibilityIdentifier("film-export")
              .onDisappear { photoSurface.retire(); photoSurface=PhotoSurface() }
              .accessibilityHint(uiLanguage.ui("保存当前原片帧，不含界面与额外翻译字幕"))
              .frame(width:vertical ? nil : 72)
            Button(uiLanguage.ui("跳过"),action:end)
              .accessibilityIdentifier("film-skip")
              .frame(width:vertical ? nil : 72)
          }
          if separate {
            ZStack {
              Color.black
              if !session.caption.isEmpty { caption(height) }
            }
            .frame(height:min(88,max(44,height*0.15)))
          }
        }
        .frame(width:geo.size.width,height:height)
      }
    }
    .background(Color.black)
    .onAppear {
      guard !presented, !exited else { return }
      guard (art ?? shelf.classic) != nil else { end(); return }
      presented = true
      shelf.filmPresentation(true)
      session.start(film,url:url,volume:shelf.prefs.musicVolume,active:shelf.filmPlaybackActive,
                    watchSource:Compositor.tracksChanges(url,media:(art ?? shelf.classic)?.resources))
    }
    .onDisappear {
      guard presented else { return }
      presented = false
      photoSurface.retire()
      session.finish()
      shelf.filmPresentation(false)
    }
    .onChange(of:shelf.filmPlaybackActive) { session.send(.activity($0)) }
    .onChange(of:shelf.prefs.musicVolume) { session.changeVolume($0) }
    .onChange(of:session.done) { if $0 { end() } }
    .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)
        .receive(on:DispatchQueue.main)) { event in
      guard let raw = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue:raw) else { return }
      if type == .began { session.send(.interrupted) }
      else {
        let options = event.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let allow = AVAudioSession.InterruptionOptions(rawValue:options).contains(.shouldResume)
        session.send(.ended(resume:allow))
      }
    }
    .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.routeChangeNotification)
        .receive(on:DispatchQueue.main)) { event in
      guard let raw = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
            let reason = AVAudioSession.RouteChangeReason(rawValue:raw) else { return }
      if reason == .oldDeviceUnavailable || reason == .noSuitableRouteForCategory {
        session.send(.disconnected)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.mediaServicesWereLostNotification)
        .receive(on:DispatchQueue.main)) { _ in
      session.send(.disconnected)
    }
    .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.mediaServicesWereResetNotification)
        .receive(on:DispatchQueue.main)) { _ in
      session.send(.disconnected)
    }
    .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemDidPlayToEndTime)
        .receive(on:DispatchQueue.main)) { signal in
      if let item = signal.object as? AVPlayerItem, session.player.currentItem === item { end() }
    }
    .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemFailedToPlayToEndTime)
        .receive(on:DispatchQueue.main)) { signal in
      if let item = signal.object as? AVPlayerItem, session.player.currentItem === item { end() }
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { end() }
    .modifier(ReaderBackPrompt { end() })
  }

  private func caption(_ height:CGFloat) -> some View {
    Text(session.caption)
      .font(Antique.type(min(24,max(15,height*0.037))))
      .minimumScaleFactor(0.75)
      .lineSpacing(2).multilineTextAlignment(.center)
      .foregroundColor(.white)
      .padding(.horizontal,14).padding(.vertical,5)
      .background(Color.black.opacity(0.82))
      .overlay(alignment:.top) { Antique.gilt.frame(height:1) }
      .accessibilityIdentifier("film-caption")
      .allowsHitTesting(false)
  }
}
