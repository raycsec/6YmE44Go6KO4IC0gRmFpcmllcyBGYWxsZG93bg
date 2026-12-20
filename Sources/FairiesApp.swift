import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import UIKit

@main
@MainActor
final class FairiesApp: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let result = UISceneConfiguration(name: "Landscape", sessionRole: session.role)
        result.delegateClass = LandscapeScene.self
        return result
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        .landscape
    }
}

@MainActor
final class LandscapeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let shelf = Shelf()
    private var host: LandscapeHost? { window?.rootViewController as? LandscapeHost }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let root = RootView().environmentObject(shelf)
            .preferredColorScheme(.dark).tint(Steel.scarlet)
        let host = LandscapeHost(rootView: AnyView(root))
        let window = UIWindow(windowScene: scene)
        window.backgroundColor = .black
        window.rootViewController = host
        self.window = window
        window.makeKeyAndVisible()
        host.requestLandscape()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        shelf.activityChanged(true)
        host?.requestLandscape()
    }
    func sceneWillResignActive(_ scene: UIScene) { shelf.activityChanged(false) }

    @available(iOS 26.0, *)
    func windowScene(_ scene: UIWindowScene, didUpdateEffectiveGeometry previous: UIWindowScene.Geometry) {
        let current = scene.effectiveGeometry
        if current.interfaceOrientation != previous.interfaceOrientation {
            host?.syncLock()
        }
        #if targetEnvironment(simulator)
        host?.recordGeometry()
        #endif
    }
}

/// UIKit queries the root controller for its orientation preference. Only a transition
/// between the two landscape directions is allowed to release the tablet lock.
@MainActor
final class LandscapeHost: UIHostingController<AnyView> {
    private var switching = false
    private var observing = false
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    @available(iOS 26.0, *)
    override var prefersInterfaceOrientationLocked: Bool {
        guard !switching, UIDevice.current.userInterfaceIdiom == .pad else { return false }
        return viewIfLoaded?.window?.windowScene?.effectiveGeometry.interfaceOrientation.isLandscape ?? true
    }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !observing {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            NotificationCenter.default.addObserver(self, selector:#selector(physicalOrientationChanged),
                name:UIDevice.orientationDidChangeNotification, object:nil)
            observing = true
        }
        requestLandscape()
        #if targetEnvironment(simulator)
        if #available(iOS 26.0, *) { recordGeometry() }
        #endif
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if observing {
            NotificationCenter.default.removeObserver(self, name:UIDevice.orientationDidChangeNotification, object:nil)
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            observing = false
        }
    }

    func requestLandscape() {
        guard let scene = viewIfLoaded?.window?.windowScene else { return }
        setNeedsUpdateOfSupportedInterfaceOrientations()
        if !scene.interfaceOrientation.isLandscape {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in }
        }
        if #available(iOS 26.0, *) { syncLock() }
    }

    @available(iOS 26.0, *)
    func syncLock() {
        switching = false
        setNeedsUpdateOfPrefersInterfaceOrientationLocked()
        #if targetEnvironment(simulator)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { [weak self] in self?.recordGeometry() }
        #endif
    }

    @objc private func physicalOrientationChanged() {
        guard #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .pad,
              let scene = viewIfLoaded?.window?.windowScene,
              scene.activationState == .foregroundActive else { return }
        let direction: UIInterfaceOrientationMask
        switch UIDevice.current.orientation {
        case .landscapeLeft: direction = .landscapeRight
        case .landscapeRight: direction = .landscapeLeft
        default: syncLock(); return
        }
        let current = scene.effectiveGeometry.interfaceOrientation
        guard current != (direction == .landscapeLeft ? .landscapeLeft : .landscapeRight) else {
            syncLock()
            return
        }
        switching = true
        setNeedsUpdateOfPrefersInterfaceOrientationLocked()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: direction)) { [weak self] _ in
            DispatchQueue.main.async { self?.syncLock() }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.65) { [weak self] in self?.syncLock() }
    }

    #if targetEnvironment(simulator)
    @available(iOS 26.0, *)
    func recordGeometry() {
        guard let scene = viewIfLoaded?.window?.windowScene else { return }
        let g = scene.effectiveGeometry
        let bounds = g.coordinateSpace.bounds
        let f = g.coordinateSpace.convert(bounds, to: scene.screen.fixedCoordinateSpace)
        let data: [String:Any] = ["landscape":g.interfaceOrientation.isLandscape,
             "locked":g.isInterfaceOrientationLocked,"content":[bounds.width,bounds.height],
             "window":[f.width,f.height],"orientation":g.interfaceOrientation.rawValue]
        if let doc = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first,
           let json = try? JSONSerialization.data(withJSONObject:data) {
            try? json.write(to:doc.appendingPathComponent("orientation-proof.json"),options:.atomic)
        }
    }
    #endif
}

@MainActor
struct RootView: View {
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Steel.ink.ignoresSafeArea()
            if shelf.loading {
                ZStack {
                    Color.black.ignoresSafeArea()
                    ProgressView().tint(.white)
                }
            } else if let skin = shelf.classic {
                OriginalStage(skin: skin)
            } else if shelf.engine != nil {
                ReadingView()
            } else {
                CoverView()
            }
            if let progress = shelf.progress {
                installOverlay(progress)
            } else if let note = shelf.note {
                VStack {
                    Text(note)
                        .font(.callout)
                        .padding(.vertical, 10).padding(.horizontal, 16)
                        .foregroundColor(Steel.ivory)
                        .background(Steel.panel.opacity(0.97), in: Capsule())
                        .padding(.top, 6)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion || shelf.prefs.reducedMotion ? nil : .easeOut(duration: 0.19), value: shelf.note)
        .task { await shelf.launch() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
            shelf.audioInterrupted($0)
        }
        .sheet(item: sheetSelection, onDismiss: shelf.closePanel) { panel in
            ReaderSheet(panel: panel).environmentObject(shelf).preferredColorScheme(.dark)
        }
        .fileImporter(isPresented: $shelf.selectFile, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): shelf.importPack(url)
            case .failure(let error): shelf.alert = error.localizedDescription
            }
        }
        .alert("无法完成操作", isPresented: Binding(get: { shelf.alert != nil }, set: {
            if !$0 { shelf.alert = nil }
        })) {
            Button("知道了", role: .cancel) { shelf.alert = nil }
        } message: {
            Text(shelf.alert ?? "")
        }
    }

    private var sheetSelection: Binding<ReaderPanel?> {
        Binding(get: {
            if shelf.classic != nil && shelf.panel != .works { return nil }
            return shelf.panel
        }, set: { shelf.panel = $0 })
    }

    private func installOverlay(_ progress: ImportProgress) -> some View {
        ZStack {
            Color.black.opacity(0.78).ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
            VStack(spacing: 17) {
                Crest().frame(width: 60, height: 60)
                Text("正在导入资源").font(.headline)
                ProgressView(value: progress.fraction).tint(Steel.scarlet)
                Text(progress.message)
                    .font(.caption.monospacedDigit()).foregroundColor(Steel.silver)
                Button("取消导入", role: .cancel) { shelf.cancelImport() }
                    .frame(minHeight: 44)
            }
            .padding(24).frame(maxWidth: 340)
            .modifier(PanelSurface())
            .padding(.horizontal, 18)
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

@MainActor
struct CoverView: View {
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        GeometryReader { geo in
            let split = geo.size.width >= 600 && geo.size.width > geo.size.height * 1.20
            let small = geo.size.height < 460
            ZStack {
                NightSky(centerMoon: !split).ignoresSafeArea()
                LinearGradient(colors: [Steel.ink.opacity(split ? 0.55 : 0.25), .clear, Steel.ink.opacity(0.42)],
                               startPoint: .leading, endPoint: .trailing).ignoresSafeArea()
                if split {
                    HStack(spacing: 24) {
                        identity(compact: small).frame(maxWidth: .infinity)
                        ScrollView(showsIndicators: false) {
                            actions(compact: small).padding(.vertical, 10)
                                .frame(minHeight: geo.size.height)
                        }
                        .frame(width: min(374, geo.size.width * 0.45))
                    }
                    .padding(.horizontal, min(86, geo.size.width * 0.065))
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 18) {
                            Spacer(minLength: 4)
                            identity(compact: geo.size.height < 710)
                            Spacer(minLength: 10)
                            actions(compact: geo.size.height < 620)
                                .frame(maxWidth: 424)
                        }
                        .padding(.vertical, 16)
                        .padding(.horizontal, 22)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                    }
                }
            }
        }
    }

    private func identity(compact: Bool) -> some View {
        VStack(spacing: compact ? 6 : 13) {
            Crest().frame(width: compact ? 68 : 100, height: compact ? 68 : 100)
            Text(shelf.index?.story.title?.clean ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Fairies")
                .font(.system(size: compact ? 48 : 70, weight: .semibold, design: .serif))
                .tracking(5)
                .minimumScaleFactor(0.48).lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundColor(Steel.ivory)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                Rectangle().fill(Steel.gold).frame(width: 23, height: 1)
                Text(shelf.index?.story.subtitle?.clean ?? "FAIRIES")
                    .font(.system(size: 12, weight: .medium, design: .serif))
                    .tracking(3.5)
                    .lineLimit(1).minimumScaleFactor(0.62)
                Rectangle().fill(Steel.gold).frame(width: 23, height: 1)
            }
            .foregroundColor(Steel.ivory)
        }
        .shadow(color: .black.opacity(0.91), radius: 7, x: 0, y: 2)
        .padding(.horizontal, 6)
    }

    @ViewBuilder
    private func actions(compact: Bool) -> some View {
        VStack(spacing: compact ? 7 : 11) {
            if let index = shelf.index {
                if let saved = shelf.slots[0], !saved.cursor.ended {
                    RowAction(title: "继续阅读", icon: "play.fill", primary: true, detail: saved.title) {
                        shelf.load(0)
                    }
                    .accessibilityIdentifier("resume")
                    RowAction(title: "从头开始", icon: "book") { shelf.start() }
                } else {
                    RowAction(title: "开始阅读", icon: "play.fill", primary: true) { shelf.start() }
                        .accessibilityIdentifier("start")
                }
                if let extra = index.additionalPC {
                    RowAction(title: "追加篇", icon: "sparkles") { shelf.start(extra) }
                }
                HStack(spacing: 8) {
                    ValueButton(title: "章节", icon: "list.bullet") { shelf.show(.library) }
                    ValueButton(title: "存档", icon: "bookmark") { shelf.show(.bookmarks) }
                        .accessibilityIdentifier("title-saves")
                }
                HStack(spacing: 8) {
                    ValueButton(title: "设置", icon: "slider.horizontal.3") { shelf.show(.settings) }
                        .accessibilityIdentifier("title-settings")
                    if !shelf.isDemo {
                        ValueButton(title: "导入", icon: "square.and.arrow.down") { shelf.requestImport() }
                            .accessibilityIdentifier("update-pack")
                    }
                }
                HStack(spacing: 8) {
                    if shelf.isDemo { Eyebrow(text: "界面示例") }
                    Text("\(index.availableCount) 章")
                    Text("·")
                    Text("已读 \(percentage(index))%")
                    if !shelf.isDemo {
                        Spacer()
                        if shelf.paths?.catalog.works.isEmpty == false {
                            Button {
                                shelf.show(.works)
                            } label: {
                                Label("作品", systemImage: "books.vertical").frame(minHeight: 44)
                            }
                            .foregroundColor(Steel.gold)
                        }
                        Button {
                            Task { await shelf.reload() }
                        } label: {
                            Label("重新载入", systemImage: "arrow.clockwise")
                                .frame(minHeight: 44)
                        }
                        .foregroundColor(Steel.silver)
                    }
                }
                .font(.footnote.monospacedDigit()).foregroundColor(Steel.silver)
                .padding(.horizontal, 6)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Eyebrow(text: "本地资源")
                    Text("添加故事").font(.title2.weight(.medium)).foregroundColor(Steel.ivory)
                    Text("在“文件”中选择 .ffpack 资源包，也可通过电脑把 Content 文件夹复制到本应用。")
                        .font(.callout).foregroundColor(Steel.silver)
                        .fixedSize(horizontal: false, vertical: true)
                    RowAction(title: "选择资源包", icon: "square.and.arrow.down", primary: true) {
                        shelf.requestImport()
                    }
                    .accessibilityIdentifier("choose-pack")
                    ValueButton(title: "已复制到本机，重新载入", icon: "arrow.clockwise") {
                        Task { await shelf.reload() }
                    }
                    if shelf.paths?.catalog.works.isEmpty == false {
                        ValueButton(title: "切换作品", icon: "books.vertical") { shelf.show(.works) }
                    }
                    if let message = shelf.loadingMessage, message != MediaPaths.ContentError.missing.localizedDescription {
                        Text(message).font(.footnote).foregroundColor(Steel.scarlet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(18)
                .modifier(PanelSurface(radius: 16))
            }
        }
    }

    private func percentage(_ index: StoryIndex) -> Int {
        let readCount = shelf.visited.reduce(0) { $0 + (index.positions[$1] == nil ? 0 : 1) }
        return readCount * 100 / max(index.positions.count, 1)
    }
}
