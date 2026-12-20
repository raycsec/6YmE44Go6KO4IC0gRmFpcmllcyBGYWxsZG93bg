import SwiftUI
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
  func makeUIView(context: Context) -> FilmSurfaceView {
    let v = FilmSurfaceView()
    v.backgroundColor = .black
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

@MainActor
private final class FilmSession: ObservableObject {
  let player = AVPlayer()
  @Published private(set) var caption = ""
  @Published private(set) var paused = false
  @Published private(set) var done = false
  private var observer: Any?
  private var state: NSKeyValueObservation?
  private var generation = UUID()

  func start(_ film: IntroFilm, url: URL, volume: Double, active: Bool) {
    guard player.currentItem == nil, url.isFileURL else { return }
    let ticket = UUID()
    generation = ticket
    done = false
    player.volume = Float(min(1,max(0,volume)))
    player.actionAtItemEnd = .pause
    let item = AVPlayerItem(url: url)
    state = item.observe(\.status,options:[.initial,.new]) { [weak self] item,_ in
      if item.status == .failed {
        Task { @MainActor in
          guard self?.generation == ticket else { return }
          self?.done = true
        }
      }
    }
    player.replaceCurrentItem(with:item)
    if let cues = film.cues, !cues.isEmpty {
      let moments = Set(cues.flatMap { [$0.start,$0.end] }).sorted().map {
        NSValue(time:CMTime(seconds:$0,preferredTimescale:600))
      }
      caption = film.caption(at:0) ?? ""
      observer = player.addBoundaryTimeObserver(forTimes:moments,queue:.main) { [weak self] in
        Task { @MainActor in
          guard let self, self.generation == ticket else { return }
          self.caption = film.caption(at:self.player.currentTime().seconds + 0.012) ?? ""
        }
      }
    }
    setActivity(active)
  }

  func toggle(active: Bool) {
    paused.toggle()
    setActivity(active)
  }

  func setActivity(_ active: Bool) {
    if active && !paused && !done { player.play() }
    else { player.pause() }
  }

  func finish() {
    generation = UUID()
    player.pause()
    if let token = observer { player.removeTimeObserver(token) }
    observer = nil
    state?.invalidate()
    state = nil
    player.replaceCurrentItem(with:nil)
  }
}

@MainActor
struct FilmPlayer: View {
  let film: IntroFilm
  let url: URL
  let close: () -> Void
  @EnvironmentObject private var shelf: Shelf
  @Environment(\.scenePhase) private var phase
  @StateObject private var session = FilmSession()
  @State private var showTranslation = true
  @State private var controls = true
  @State private var exited = false
  private func end() {
    guard !exited else { return }
    exited = true
    session.finish()
    close()
  }
  var body: some View {
    GeometryReader { geo in
      ZStack {
        FilmSurface(player:session.player)
          .frame(width:geo.size.width,height:geo.size.height)
          .contentShape(Rectangle())
          .onTapGesture { controls.toggle() }
          .accessibilityLabel("显示或隐藏片头控制")
        if showTranslation && !session.caption.isEmpty {
          VStack {
            Spacer()
            Text(session.caption)
              .font(Antique.type(min(24,max(15,geo.size.height * 0.037))))
              .lineSpacing(3).multilineTextAlignment(.center)
              .foregroundColor(.white)
              .padding(.horizontal,14).padding(.vertical,8)
              .background(Color.black.opacity(0.82))
              .overlay(alignment:.top) { Antique.gilt.frame(height:1) }
              .frame(maxWidth:geo.size.width*0.94)
              .padding(.bottom, max(12,geo.size.height * 0.045))
              .accessibilityIdentifier("film-caption")
          }.allowsHitTesting(false)
        }
        if controls || session.paused {
          VStack {
            HStack(spacing:3) {
              Button(session.paused ? "播放" : "暂停") {
                session.toggle(active: phase == .active)
              }.accessibilityIdentifier("film-pause")
              if film.cues?.isEmpty == false {
                Button(showTranslation ? "隐字" : "显字") { showTranslation.toggle() }
                  .accessibilityIdentifier("film-captions")
              }
              Spacer()
              Button("跳过  〉",action:end)
                .accessibilityIdentifier("film-skip")
            }
            .buttonStyle(FilmControl())
            .padding(.horizontal,10).padding(.top,4)
            Spacer()
          }
        }
      }
      .background(Color.black)
    }
    .onAppear {
      shelf.filmPresentation(true)
      session.start(film,url:url,volume:shelf.prefs.musicVolume,active:phase == .active)
    }
    .onDisappear {
      session.finish()
      shelf.filmPresentation(false)
    }
    .onChange(of:phase) { session.setActivity($0 == .active) }
    .onChange(of:session.done) { if $0 { end() } }
    .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemDidPlayToEndTime)) { signal in
      if let item = signal.object as? AVPlayerItem, session.player.currentItem === item { end() }
    }
    .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemFailedToPlayToEndTime)) { signal in
      if let item = signal.object as? AVPlayerItem, session.player.currentItem === item { end() }
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { end() }
  }
}

private struct FilmControl: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(Antique.type(16))
      .foregroundColor(configuration.isPressed ? .white : Antique.ivory)
      .padding(.horizontal,13).frame(minWidth:65,minHeight:44)
      .background(Color.black.opacity(configuration.isPressed ? 0.9 : 0.68))
      .overlay(alignment:.bottom) { Antique.gilt.opacity(0.7).frame(height:1) }
      .contentShape(Rectangle())
  }
}
