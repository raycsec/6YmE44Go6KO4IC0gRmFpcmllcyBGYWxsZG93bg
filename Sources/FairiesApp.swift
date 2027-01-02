import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import UIKit
import Darwin
import GameController
import Combine

@main
@MainActor
final class FairiesApp: UIResponder, UIApplicationDelegate {
    func application(_ application:UIApplication,
                     didFinishLaunchingWithOptions options:[UIApplication.LaunchOptionsKey:Any]?) -> Bool {
        StorageRequest.retireLegacyRequests()
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let result = UISceneConfiguration(name: "Landscape", sessionRole: session.role)
        result.delegateClass = LandscapeScene.self
        return result
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        LandscapeHost.windowMask
    }
}

/// Describes only the no-argument action we ask UIKit to dispatch. The scene
/// checks availability at runtime because UIApplication has no public exit API.
@objc private protocol GameSuspension: AnyObject {
    func suspend()
}

@MainActor
final class LandscapeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let shelf = Shelf()
    private var host: LandscapeHost? { window?.rootViewController as? LandscapeHost }

    // A retained Shelf must never mistake a dead scene's weak callback
    // for a working exit route. A reconnect can reuse the same scene.
    private weak var exitScene: UIScene?
    private var exitVisit: UInt64 = 0
    // The active scene owns the screen, independently of speech and of
    // SwiftUI rebuilding a page. An explicit lock still suspends playback.
    private let displayOwner = UUID()
    private func bindExit(_ scene: UIScene) {
        exitScene = scene
        exitVisit &+= 1
        let visit = exitVisit
        shelf.onApplicationExit = { [weak self, weak scene] in
            guard let self, let scene, self.exitScene === scene, self.exitVisit == visit else { return }
            self.finishApplication()
        }
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        bindExit(scene)
        let root = AssetRoot().environmentObject(shelf)
            .preferredColorScheme(.dark).tint(Steel.scarlet)
        let host = LandscapeHost(rootView: AnyView(root), shelf:shelf)
        let window = ReaderInputWindow(windowScene: scene)
        window.backgroundColor = .black
        window.rootViewController = host
        self.window = window
        window.makeKeyAndVisible()
        host.requestLandscape()
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-VisitSettings"),
           let link = URL(string:UIApplication.openSettingsURLString) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                UIApplication.shared.open(link)
            }
        }
        #endif
    }

    // Only an explicit Exit command may reach this point. Saves, read markers
    // and audio shutdown have already finished. Normal home/background events
    // never request process termination.
    private func finishApplication() {
        guard shelf.exitCommitted else { return }
        PlaybackDisplay.hold(displayOwner,active:false)
        host?.suspendInput()
        window?.isUserInteractionEnabled = false
        let app = UIApplication.shared
        let grace = app.beginBackgroundTask(withName: "Finish game session") {
            Darwin.exit(EXIT_SUCCESS)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if grace != .invalid { UIApplication.shared.endBackgroundTask(grace) }
            Darwin.exit(EXIT_SUCCESS)
        }
        // UIKit does not publicly promise the suspend selector. Fall back to a
        // window fade if the selector or background time is unavailable.
        let selector = #selector(GameSuspension.suspend)
        if grace != .invalid, app.responds(to: selector) {
            UIControl(frame: .zero).sendAction(selector, to: app, for: nil)
        } else {
            UIView.animate(withDuration: 0.17) { [weak self] in self?.window?.alpha = 0 }
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard !shelf.exitCommitted, window?.windowScene === scene else { return }
        bindExit(scene)
        PlaybackDisplay.hold(displayOwner,active:true)
        AssetProgress.shared.foreground()
        if !AssetProgress.shared.blocksReader { AssetIntegrity.shared.foreground() }
        host?.refreshViewport()
        if let paths=shelf.paths,paths.usesFolder {
            shelf.preparingArtwork=paths.contentRoots
            let visit=exitVisit
            Task { [weak self, weak scene] in
                guard let self,let scene,self.exitScene === scene,self.exitVisit==visit else { return }
                await Compositor.revisitDocuments()
                guard self.exitScene === scene,self.exitVisit==visit,
                      self.shelf.foreground,!self.shelf.exitCommitted else { return }
                // A superseded visit must not release a newer barrier.
                defer { self.shelf.preparingArtwork=nil }
                guard self.shelf.paths?.usesFolder==true,
                      self.shelf.paths?.contentRoots==paths.contentRoots else { return }
                self.shelf.revisitArtwork()
            }
        } else if shelf.preparingArtwork != nil {
            shelf.preparingArtwork=nil
        }
        shelf.activityChanged(true)
        host?.listenToControllers()
        host?.requestLandscape()
    }
    func sceneWillResignActive(_ scene: UIScene) {
        guard exitScene === scene else { return }
        PlaybackDisplay.hold(displayOwner,active:false)
        host?.suspendInput()
        shelf.activityChanged(false)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        guard exitScene === scene else { return }
        PlaybackDisplay.hold(displayOwner,active:false)
        exitScene = nil
        shelf.onApplicationExit = nil
        host?.suspendInput()
    }

    // The left and right inset values can remain identical on a half-turn.
    // On earlier systems the orientation callback is the only change signal.
    func windowScene(_ scene: UIWindowScene, didUpdate previousCoordinateSpace: UICoordinateSpace,
                     interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation,
                     traitCollection previousTraitCollection: UITraitCollection) {
        if window?.windowScene === scene { host?.refreshViewport() }
    }

    @available(iOS 26.0, *)
    func windowScene(_ scene: UIWindowScene, didUpdateEffectiveGeometry previous: UIWindowScene.Geometry) {
        let current = scene.effectiveGeometry
        if window?.windowScene === scene { host?.refreshViewport() }
        if current.interfaceOrientation != previous.interfaceOrientation {
            host?.syncLock()
        }
        #if targetEnvironment(simulator)
        host?.recordGeometry()
        #endif
    }
}

/// Capture this host's UIKit margins. A SwiftUI subtree which deliberately
/// ignores horizontal insets cannot reliably use its own insets for the sensor.
@MainActor
private final class ReaderPhoneWindow: ObservableObject {
    @Published private(set) var span:ReaderPhoneSpan?

    private static func measure(_ view:UIView) -> ReaderPhoneSpan? {
        guard let window=view.window,let scene=window.windowScene else { return nil }
        let size=view.bounds.size
        var edge=view.safeAreaInsets
        let phone=UIDevice.current.userInterfaceIdiom == .phone
        // A hosting view can already consume one or both safe edges. Prefer
        // the union measured in its own full window, never another scene.
        if phone, abs(size.width-window.bounds.width)<0.75,
           abs(size.height-window.bounds.height)<0.75 {
            let system=window.safeAreaInsets
            edge.left=max(edge.left,system.left)
            edge.right=max(edge.right,system.right)
            edge.top=max(edge.top,system.top)
            edge.bottom=max(edge.bottom,system.bottom)
        }
        let direction:UIInterfaceOrientation
        if #available(iOS 26.0,*) { direction=scene.effectiveGeometry.interfaceOrientation }
        else { direction=scene.interfaceOrientation }
        return ReaderPhoneSpan(screen:size,phone:phone,
                               left:edge.left,right:edge.right,top:edge.top,bottom:edge.bottom,
                               cameraRight:direction.isLandscape ? direction == .landscapeLeft : nil)
    }

    func inspect(_ view:UIView) {
        guard span != Self.measure(view) else { return }
        // Do not publish inside a layout pass or apply a stale rotation.
        Task { @MainActor [weak self,weak view] in
            guard let self,let view else { return }
            let fresh=Self.measure(view)
            if self.span != fresh { self.span=fresh }
        }
    }
}

/// Bridge only game-owned sheets; all system windows and composition stay native.
@MainActor
final class ReaderInputWindow: UIWindow {
    override func sendEvent(_ event:UIEvent) {
        if let presses=event as? UIPressesEvent,
           let host=rootViewController as? LandscapeHost, host.sheetPresses(presses) { return }
        super.sendEvent(event)
    }
}

/// One owner per foreground window. Binding and teardown happen on the
/// main actor. A late callback from a detached device has no authority.
@MainActor
final class ReaderGamepads: NSObject, ObservableObject {
    let presses = PassthroughSubject<(UUID, ReadingPadButton), Never>()
    private struct Binding {
        let ticket: UUID
        let buttons: [GCControllerButtonInput]
    }
    private var connected = [ObjectIdentifier:Binding]()
    private var prompts = [UUID]()
    private(set) var promptVisit: UInt64 = 0
    var hasPrompt: Bool { !prompts.isEmpty }
    var topFocusPrompt:UUID? { prompts.last }
    func focusOwnsPages(_ panel:ReaderPanel?) -> Bool { owner(.left,in:panel) != nil }
    private var mappingTicket:UUID?
    var ownsMapping:Bool { mappingTicket != nil && mappingTicket == prompts.last }
    func beginMapping(_ ticket:UUID) {
        if let old=mappingTicket { hidePrompt(old) }
        revokePending()
        showPrompt(ticket,padButtons:true)
        mappingTicket=ticket
    }
    func endMapping(_ ticket:UUID) {
        guard mappingTicket == ticket else { return }
        revokePending()
        mappingTicket=nil
        hidePrompt(ticket)
    }
    // Only a visible app-owned sheet may take Back while a native controller
    // is presented. A file picker, permission prompt or alert stays native.
    private var sheets=[UUID:() -> Bool]()
    func markSheet(_ id:UUID,visible:@escaping () -> Bool) {
        if sheetPages.contains(id), sheets[id] != nil { pageVisit &+= 1 }
        sheets[id]=visible
    }
    func forgetSheet(_ id:UUID) {
        if sheetPages.contains(id), sheets[id] != nil { pageVisit &+= 1 }
        sheets[id]=nil
    }
    var ownsPresentedSheet:Bool {
        guard let top=prompts.last else { return false }
        return sheets[top]?() == true
    }
    func ownsSheet(_ id:UUID) -> Bool {
        prompts.last == id && ownsPresentedSheet
    }
    func ownsSheetPage(_ id:UUID) -> Bool {
        prompts.last(where:sheetPages.contains) == id && sheets[id]?() == true
    }
    private var receive: ((ReaderCommand) -> Void)?
    var claimSheetBack: ((UITouch) -> (() -> Bool)?)?

    // X normally opens the history. Only an onscreen comparison button in
    // the same panel, with the same topmost prompt, may temporarily own X.
    private var comparison:(id:UUID,panel:ReaderPanel?,prompt:UUID?)?
    func mountComparison(_ id:UUID,panel:ReaderPanel?) {
        if comparison?.id != id || comparison?.panel != panel || comparison?.prompt != prompts.last {
            promptVisit=DispatchTime.now().uptimeNanoseconds
        }
        comparison=(id,panel,prompts.last)
    }
    func unmountComparison(_ id:UUID) {
        if comparison?.id == id {
            promptVisit=DispatchTime.now().uptimeNanoseconds
            comparison=nil
        }
    }
    func acceptsComparison(_ shelf:Shelf) -> Bool {
        guard let comparison, comparison.panel == shelf.panel,
              comparison.prompt == prompts.last else { return false }
        return shelf.acceptsGamepadInput || (shelf.storyCredits && shelf.acceptsModalReturn)
    }

    // Only an explicitly mounted menu owns these non-destructive commands.
    private var menuOwners = [ReaderPanel:(id:UUID, pages:Bool)]()
    func mountMenu(_ panel:ReaderPanel, id:UUID, pages:Bool) {
        if menuOwners[panel]?.id != id || menuOwners[panel]?.pages != pages {
            promptVisit=DispatchTime.now().uptimeNanoseconds
        }
        menuOwners[panel] = (id, pages)
    }
    func unmountMenu(_ panel:ReaderPanel, id:UUID) {
        if menuOwners[panel]?.id == id {
            promptVisit=DispatchTime.now().uptimeNanoseconds
            menuOwners[panel] = nil
        }
    }
    func setMenuPages(_ panel:ReaderPanel, id:UUID, pages:Bool) {
        if menuOwners[panel]?.id == id && menuOwners[panel]?.pages != pages {
            promptVisit=DispatchTime.now().uptimeNanoseconds
            menuOwners[panel]?.pages = pages
        }
    }
    private func owner(_ button:ReadingPadButton, in panel:ReaderPanel?) -> UUID? {
        guard let panel, let menu=menuOwners[panel] else { return nil }
        switch button {
        case .back: return menu.id
        case .left,.right: return menu.pages ? menu.id : nil
        default: return nil
        }
    }
    // Panels with a local editor, paging, or a nested destination must own
    // Back themselves. Never let an unmounted child pop its parent instead.
    private func plainBack(_ panel:ReaderPanel?) -> Bool {
        switch panel {
        case .appearance, .readerHelp, .deskHelp, .about, .music, .credits: return true
        default: return false
        }
    }
    func acceptsBack(in panel:ReaderPanel?) -> Bool {
        hasPrompt || panel == nil || panel == .history || plainBack(panel) || owner(.back,in:panel) != nil
    }
    func accepts(_ shelf:Shelf,back:Bool) -> Bool {
        if shelf.acceptsGamepadInput { return true }
        guard back,let ticket=prompts.last,modalReturns.contains(ticket) else { return false }
        return shelf.acceptsModalReturn
    }
    // The startup picker owns the root. The in-game picker must still
    // own the top visible sheet, never an alert or a child editor.
    let workInputs = PassthroughSubject<(visit:UInt64,button:ReadingPadButton),Never>()
    fileprivate func ownsWorkSheet(_ shelf:Shelf) -> Bool {
        shelf.panel == .works && prompts.last.map(sheetPages.contains) == true && ownsPresentedSheet
    }
    fileprivate func ownsWorkPicker(_ shelf:Shelf) -> Bool {
        shelf.choosingEdition ? shelf.panel == nil && !hasPrompt : ownsWorkSheet(shelf)
    }
    private func sendWorkInput(_ button:ReadingPadButton, to shelf:Shelf) {
        switch button {
        case .back:
            if !shelf.choosingEdition { _ = cancelTopPrompt() }
        case .history: break
        default: workInputs.send((shelf.sheetVisit,button))
        }
    }

    func menuKey(_ key:ReaderKey, to shelf:Shelf) -> Bool {
        guard accepts(shelf,back:key == .escape) else { return false }
        if ownsWorkPicker(shelf) {
            let action:ReadingPadButton
            switch key {
            case .left,.previous: action = .left
            case .right,.next: action = .right
            case .up: action = .up
            case .down: action = .down
            case .enter,.space: action = .accept
            case .escape: action = .back
            default: return true
            }
            sendWorkInput(action,to:shelf)
            return true
        }
        if hasPrompt { return key == .escape && cancelTopPrompt() }
        let button:ReadingPadButton
        switch key {
        case .escape: button = .back
        case .previous,.left: button = .left
        case .next,.right: button = .right
        default: return false
        }
        if let id=owner(button,in:shelf.panel) { presses.send((id,button)) }
        else if button == .back && plainBack(shelf.panel) { shelf.closePanel() }
        else { return false }
        return true
    }

    func showPrompt(_ id: UUID,modalReturn: Bool = false,sheetPage:Bool = false,sheetRoot:Bool = false,
                    padButtons:Bool = false) {
        hidePrompt(id)
        promptVisit = DispatchTime.now().uptimeNanoseconds
        if sheetPage {
            // SwiftUI may mount a restored child before the parent page.
            // A page must stay underneath its editor or expanded scene.
            let index = sheetRoot ? prompts.startIndex :
                (prompts.firstIndex { !sheetPages.contains($0) } ?? prompts.endIndex)
            prompts.insert(id,at:index)
            sheetPages.insert(id)
        } else { prompts.append(id) }
        if modalReturn { modalReturns.insert(id) }
        if padButtons { padEditors.insert(id) }
    }
    private var padEditors=Set<UUID>()
    var hasEditorButtons:Bool {
        guard let top=prompts.last else { return false }
        return padEditors.contains(top)
    }

    // Native alerts obscure the marker, while the page stays registered.
    // An editor, keyboard or search prompt above it does not replace the page.
    private var pageVisit:UInt64=0
    private var sheetPages=Set<UUID>() {
        didSet { if oldValue != sheetPages { pageVisit &+= 1 } }
    }
    func sheetRegistration(_ id:UUID) -> UInt64? {
        guard prompts.last(where:sheetPages.contains) == id, sheets[id] != nil else { return nil }
        return pageVisit
    }
    var resignSheetSearch:(() -> Bool)?
    private var modalReturns=Set<UUID>()
    func hidePrompt(_ id: UUID) {
        if prompts.contains(id) { promptVisit = DispatchTime.now().uptimeNanoseconds }
        prompts.removeAll { $0 == id }
        sheetPages.remove(id)
        modalReturns.remove(id)
        padEditors.remove(id)
    }

    /// The safe margins are outside the prompt view. Send their tap to
    /// the same one-shot cancellation path while a prompt owns the menu.
    func cancelTopPrompt() -> Bool {
        guard let id = prompts.last else { return false }
        if sheetPages.contains(id), resignSheetSearch?() == true { return true }
        presses.send((id, .back))
        return true
    }

    func dispatch(_ button: ReadingPadButton, to shelf: Shelf) {
        if ownsWorkPicker(shelf) {
            if shelf.acceptsGamepadInput { sendWorkInput(button,to:shelf) }
            return
        }
        if button == .history, let comparison, acceptsComparison(shelf) {
            presses.send((comparison.id,button))
            return
        }
        guard accepts(shelf,back:button == .back) else { return }
        if button == .back, cancelTopPrompt() { return }
        if let id = prompts.last ?? owner(button,in:shelf.panel) {
            presses.send((id, button))
        } else if button == .back && plainBack(shelf.panel) {
            shelf.closePanel()
        } else if let key = button.readerKey(panel: shelf.panel) {
            _ = shelf.keyDown(key)
        }
    }

    private var mappings: ReaderBindings?
    var didDetach:(() -> Void)?

    // Callbacks capture the resolved command, so changes retire the previous
    // handlers and pending turn as one operation before a fresh attachment.
    func configureButtons(_ next: ReaderBindings) {
        guard mappings != next else { return }
        revokePending()
        stop()
        mappings=next
    }

    func listen(_ callback: @escaping (ReaderCommand) -> Void) {
        guard receive == nil else { return }
        receive = callback
        let center = NotificationCenter.default
        center.addObserver(self, selector:#selector(refresh(_:)), name:.GCControllerDidConnect, object:nil)
        center.addObserver(self, selector:#selector(refresh(_:)), name:.GCControllerDidDisconnect, object:nil)
        synchronize()
    }

    @objc nonisolated private func refresh(_ note: Notification) {
        Task { @MainActor [weak self] in self?.synchronize() }
    }

    private func synchronize() {
        guard receive != nil, let mappings else { return }
        let controllers = GCController.controllers()
        let active = Set(controllers.map(ObjectIdentifier.init))
        for id in Array(connected.keys) where !active.contains(id) { detach(id) }
        for device in controllers {
            let id = ObjectIdentifier(device)
            guard connected[id] == nil, let pad = device.extendedGamepad else { continue }
            let keys=mappings.controls(pad)
            let ticket = UUID()
            connected[id] = Binding(ticket:ticket, buttons:keys.map { $0.0 })
            for (button, key) in keys {
                button.pressedChangedHandler = { [weak self] _, _, pressed in
                    guard pressed else { return }
                    let sent = DispatchTime.now().uptimeNanoseconds
                    Task { @MainActor [weak self] in
                        guard let self, self.connected[id]?.ticket == ticket else { return }
                        self.collect(key, from:id, ticket:ticket, sent:sent)
                    }
                }
            }
        }
    }

    // Several handlers may report one physical controller sample. Wait one
    // main queue turn, not a fixed debounce interval. Back has priority;
    // navigation moves focus and can never approve the new item as well.
    fileprivate var captureVisit: (() -> (() -> Bool))?
    fileprivate var sceneBoundary: (() -> UInt64)?
    private struct PendingPad {
        let ticket:UUID
        var buttons: Set<ReaderCommand>
        let isCurrent: () -> Bool
        var command:ReaderCommand? { ReaderCommand.resolve(buttons) }
    }
    private var pending = [ObjectIdentifier:PendingPad]()
    private var padTurn:UInt64=0
    private var lastInputChange:UInt64 = 0
    // Only the time stamp is sampled off the main actor. A keyboard, pointer
    // or prompt can take ownership before the button's first actor hop.
    func revokePending() {
        lastInputChange=DispatchTime.now().uptimeNanoseconds
        pending.removeAll(keepingCapacity:true)
    }
    private func collect(_ button:ReaderCommand, from id:ObjectIdentifier, ticket:UUID, sent:UInt64) {
        guard let scene=sceneBoundary?(), sent > max(scene,promptVisit,lastInputChange) else { return }
        if pending[id]?.ticket == ticket, pending[id]?.isCurrent() == true {
            pending[id]?.buttons.insert(button)
            return
        }
        guard let visit=captureVisit?() else { return }
        let needsTurn=pending.isEmpty
        pending[id]=PendingPad(ticket:ticket,buttons:[button],isCurrent:visit)
        // The focus belongs to the reader. Two pads cannot move it and
        // commit the new selection in one turn. Drop stale devices before
        // resolving conflicts, so disconnecting one cannot cancel the other.
        guard needsTurn else { return }
        padTurn &+= 1
        let turn=padTurn, epoch=lastInputChange
        DispatchQueue.main.async { [weak self] in
            guard let self, self.padTurn==turn, self.lastInputChange==epoch else { return }
            var group:PendingPad?
            for (source,sample) in self.pending {
                guard self.connected[source]?.ticket == sample.ticket, sample.isCurrent() else { continue }
                if group == nil { group=sample }
                else { group?.buttons.formUnion(sample.buttons) }
            }
            self.pending.removeAll(keepingCapacity:true)
            if let command=group?.command { self.receive?(command) }
        }
    }

    private func detach(_ id: ObjectIdentifier) {
        pending[id]=nil
        guard let binding = connected.removeValue(forKey:id) else { return }
        for button in binding.buttons { button.pressedChangedHandler = nil }
        didDetach?()
    }

    func stop() {
        guard receive != nil else { return }
        receive = nil
        NotificationCenter.default.removeObserver(self, name:.GCControllerDidConnect, object:nil)
        NotificationCenter.default.removeObserver(self, name:.GCControllerDidDisconnect, object:nil)
        for id in Array(connected.keys) { detach(id) }
    }
}

/// The game is always a landscape view. A resizable iPadOS window and the game's
/// coordinate space can differ. Never project a landscape rectangle into a small
/// strip across the middle of a tall display. Give it the long axis of the display.
@MainActor
final class LandscapeHost: UIViewController, UIGestureRecognizerDelegate {
    private let content: UIHostingController<AnyView>
    private let shelf:Shelf
    fileprivate let pads: ReaderGamepads
    private let phoneWindow: ReaderPhoneWindow
    private var playingRight = true
    private var lockPadDirection = false
    private var padTurn: UUID?
    private var observing = false
    private var input = ReaderInput()
    private var controls = ReaderControlHold()
    private let surfaceFocus = ReaderSurfaceFocus()
    private weak var editingField: (UIView & UITextInput)?
    private var editingVisit:UInt64=0
    private lazy var endEditingTap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target:self,action:#selector(tapOutsideField(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        return tap
    }()

    static var windowMask: UIInterfaceOrientationMask {
        // On iPadOS 26 a restrictive outer window causes system letterboxing even
        // if isInterfaceOrientationLocked is true. Only the window can resize.
        if #available(iOS 26.0,*), UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return .landscape
    }

    init(rootView:AnyView,shelf:Shelf) {
        self.shelf=shelf
        let controllers = ReaderGamepads()
        pads = controllers
        let phone = ReaderPhoneWindow()
        phoneWindow = phone
        content = UIHostingController(rootView:AnyView(rootView.environmentObject(controllers).environmentObject(phone)))
        // Keyboard avoidance must not resize the stage or replace a panel's
        // ScrollView branch while a field inside that panel owns focus.
        if #available(iOS 16.4, *) { content.safeAreaRegions = .container }
        super.init(nibName:nil,bundle:nil)
        // A sheet receives secondary clicks outside the root gesture tree.
        // Preserve text editing and bind the release to this input visit.
        controllers.claimSheetBack = { [weak self] touch in
            guard let self, self.route(.mouse,back:true) == .game else { return nil }
            if let field=self.editingField, field.isFirstResponder,
               field.bounds.contains(touch.location(in:field)) { return nil }
            let current=self.captureInputVisit()
            return { [weak self] in current() && self?.route(.mouse,back:true) == .game }
        }
    }
    @available(*,unavailable)
    required init?(coder:NSCoder) { fatalError() }

    func listenToControllers() {
        guard viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return }
        wheelIsCurrent = nil
        let updated = ReaderInput()
        if updated != input {
            releaseControls()
            surfaceFocus.clear()
            pads.revokePending()
            input = updated
        }
        shelf.pointerChoicesEnabled = input.mouse
        if !input.keyboard { releaseControls() }
        guard input.gamepad else { pads.stop(); return }
        pads.captureVisit = { [weak self] in self?.captureInputVisit() ?? { false } }
        pads.sceneBoundary = { [weak self] in self?.shelf.physicalInputChangedAt ?? .max }
        pads.didDetach = { [weak self] in self?.surfaceFocus.clear() }
        pads.configureButtons(input.bindings)
        pads.listen { [weak self] command in
            guard let self else { return }
            // A controller may move to an editor button, but must never
            // claim a live composition or submit a focused text field.
            let move=(command == .left || command == .right) && self.pads.hasEditorButtons
            let release=command == .accept && self.editingField?.isFirstResponder == true
            switch self.route(.gamepad,back:command == .back || release,
                              comparison:command == .history,move:move) {
            case .game:
                if release { self.editingField?.resignFirstResponder() }
                else { _ = self.performInput(command) }
            case .resignField: self.editingField?.resignFirstResponder()
            case .system: break
            }
        }
    }

    @objc private func mappingsChanged(_ note:Notification) {
        listenToControllers()
    }

    // Invalidate a gesture or controller sample even if the same panel
    // is reopened before its last callback. Do not retain a departed UI.
    private func captureInputVisit() -> () -> Bool {
        let scene=shelf.choicePresentation, alert=shelf.alertVisit, editor=shelf.editorVisit
        let page=shelf.subpage, edit=editingVisit, prompt=pads.promptVisit
        let hidden=shelf.hidden, textHidden=shelf.dialogueHidden
        let sceneBoundary=shelf.physicalInputChangedAt
        return { [weak self] in
            guard let self else { return false }
            return self.shelf.physicalInputChangedAt==sceneBoundary && self.shelf.choicePresentation==scene &&
                self.shelf.alertVisit==alert &&
                self.shelf.editorVisit==editor && self.shelf.subpage==page &&
                self.editingVisit==edit && self.pads.promptVisit==prompt &&
                self.shelf.hidden==hidden && self.shelf.dialogueHidden==textHidden
        }
    }
    private var wheelIsCurrent:(() -> Bool)?

    func suspendInput() {
        surfaceFocus.clear()
        wheelIsCurrent=nil
        releaseControls()
        pads.stop()
    }

    private func releaseControls() {
        if controls.cancel() { shelf.releaseKeyboardSkip() }
    }

    private func route(_ device:ReaderInput.Device, back:Bool, comparison:Bool=false,
                       move:Bool=false) -> ReaderInput.Route {
        // Preserve native physical keyboard navigation for VoiceOver and let
        // Switch Control own its configured input devices.
        if UIAccessibility.isSwitchControlRunning ||
            (device == .keyboard && UIAccessibility.isVoiceOverRunning) { return .system }
        // The native input method owns a marked candidate, including Escape.
        if let field=editingField, field.isFirstResponder, field.markedTextRange != nil { return .system }
        let window = viewIfLoaded?.window
        let unobscured=presentedViewController == nil && content.presentedViewController == nil
        let available = window?.isKeyWindow == true && window?.windowScene?.activationState == .foregroundActive &&
            (unobscured || pads.ownsPresentedSheet) &&
            (AssetProgress.shared.blocksReader || pads.accepts(shelf,back:back) ||
             (comparison && pads.acceptsComparison(shelf)) ||
             // A storage review pauses the workspace. Only its mounted modal may
             // receive mapped focus keys. Save transfers have non-nil progress.
             ((shelf.storyCredits || shelf.resumePrompt || (shelf.transferring && shelf.progress == nil)) &&
                pads.accepts(shelf,back:true)))
        return input.route(device, available:available, editing:editingField?.isFirstResponder == true && !move,
                           prompt:pads.hasPrompt, back:back)
    }

    private func controlSide(_ key:UIKey) -> ReaderControlHold.Side? {
        switch key.keyCode {
        case .keyboardLeftControl: return .left
        case .keyboardRightControl: return .right
        default: return nil
        }
    }

    // Only a physical up or cancellation may re-arm single-shot commands.
    // Weak identity neither retains UI events nor conflates a new key press
    // with a reused address. Arrows may repeat. Control already keeps
    // its own hold until key-up and cannot restart it on a repeat.
    private struct AnsweredKey {
        weak var press:UIPress?
        let sentToSystem:Bool
        var mayRepeat:(() -> Bool)? = nil
    }
    // Track physical shortcuts even while an editor, a system chord or an
    // inactive window owns them. A repeat is never a fresh game command.
    private func singleShot(_ key:UIKey) -> Bool {
        if let command=routedKey(key) { return !command.repeats }
        return controlSide(key) != nil || ReaderBindings.keyboardSlot(key.keyCode) != nil
    }
    private var answeredKeys=[AnsweredKey]()
    private func retire(_ presses:Set<UIPress>) {
        answeredKeys.removeAll { key in
            guard let press=key.press else { return true }
            return presses.contains { $0 === press }
        }
    }
    private func routedKey(_ key:UIKey) -> ReaderCommand? {
        let action = input.bindings.key(key,genericReader:shelf.classic == nil && shelf.canRead,
                                        editing:editingField?.isFirstResponder == true)
        if action == .space, pads.hasPrompt || shelf.panel != nil || shelf.engine == nil ||
            (shelf.stopped && !shelf.hidden) { return .accept }
        return action
    }

    /// All devices share the same topmost owner, including the input editor.
    /// Navigation never falls through a prompt, even when a command is absent.
    @discardableResult
    private func performInput(_ command:ReaderCommand) -> Bool {
        if pads.ownsMapping || pads.ownsWorkPicker(shelf) {
            if let button=command.padButton { pads.dispatch(button,to:shelf) }
            else if command == .previous || command == .next {
                pads.dispatch(command == .previous ? .left : .right,to:shelf)
            }
            return true
        }
        // No gameplay can run until the delta has committed. The focused
        // primary action is identical for physical confirm, Space and touch.
        let installation = AssetProgress.shared
        if installation.blocksReader {
            if command == .left || command == .right || command == .back {
                installation.selectBackup(command == .right)
                return true
            }
            if command == .accept || command == .space {
                switch installation.state {
                case .problem(.approval(let offer)) where installation.backupFocused:
                    installation.approve(offer)
                case .problem: installation.retry()
                case .running where installation.backupFocused: installation.pause()
                case .running: installation.requestBackground()
                default: break
                }
            }
            return true
        }
        if command == .history && pads.acceptsComparison(shelf) {
            pads.dispatch(.history,to:shelf)
            return true
        }
        if let key=command.key, !pads.hasEditorButtons,
           editingField?.isFirstResponder != true,
           surfaceFocus.handle(key,shelf:shelf,pads:pads,window:viewIfLoaded?.window) { return true }
        if pads.hasPrompt {
            if let button=command.padButton { pads.dispatch(button,to:shelf) }
            return true
        }
        guard shelf.acceptsGamepadInput else { return false }
        if let panel=shelf.panel {
            if panel == .history, command == .history { return shelf.keyDown(.escape) }
            guard let key=command.key else { return false }
            return pads.menuKey(key,to:shelf) || shelf.keyDown(key)
        }
        switch command {
        case .menu:
            guard shelf.canRead else { return false }
            shelf.show(.menu)
            return true
        case .replay:
            guard shelf.canRead else { return false }
            shelf.replay()
            return true
        case .previous:
            guard shelf.canRead else { return false }
            if shelf.canGoBack { shelf.previousPage() }
            return true
        case .next:
            guard shelf.canRead else { return false }
            return shelf.keyDown(.enter)
        default:
            guard let key=command.key else { return false }
            return shelf.keyDown(key)
        }
    }

    // UIKit can terminate a presented controller's responder chain before
    // LandscapeHost. Only bridge keys for a mounted, topmost app-owned sheet.
    fileprivate func sheetPresses(_ event:UIPressesEvent) -> Bool {
        let all=event.allPresses
        let ended=all.filter { $0.phase == .ended || $0.phase == .cancelled }
        if !ended.isEmpty { retire(Set(ended)) }
        guard input.keyboard, pads.ownsPresentedSheet, editingField?.isFirstResponder != true,
              route(.keyboard,back:true) == .game else { return false }
        let down=all.filter { $0.phase == .began }
        guard !down.isEmpty, down.allSatisfy({ press in
            guard let key=press.key, let command=routedKey(key) else { return false }
            return command != .control
        }) else { return false }
        return routePresses(Set(down)).isEmpty
    }

    override func pressesBegan(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
        let forwarded = routePresses(presses)
        if !forwarded.isEmpty { super.pressesBegan(forwarded,with:event) }
    }

    private func routePresses(_ presses:Set<UIPress>) -> Set<UIPress> {
        answeredKeys.removeAll { $0.press == nil }
        var fresh=presses
        var forwarded=Set<UIPress>()
        for press in presses {
            guard let prior=answeredKeys.first(where:{ $0.press === press }) else { continue }
            if prior.mayRepeat?() == true { continue }
            fresh.remove(press)
            if prior.sentToSystem { forwarded.insert(press) }
        }
        if !fresh.isEmpty {
            // Escape can resign the field in this very batch. Keep even
            // repeatable editor keys with their original owner until key-up.
            let editing=editingField?.isFirstResponder == true
            // Let held navigation scroll the same menu, never the story
            // uncovered by a close, even when Escape shares this batch.
            let menu = !editing && (shelf.choosingEdition || shelf.panel != nil || pads.hasPrompt) ? captureInputVisit() : nil
            let choice = !editing && menu == nil && shelf.stopped ? shelf.choicePresentation : nil
            let unhandled=routeNewPresses(fresh)
            for press in fresh {
                if let menu, let key=press.key, !singleShot(key) {
                    if !answeredKeys.contains(where:{ $0.press === press }) {
                        // A system-owned shortcut stays with UIKit even if a
                        // modifier is released while its arrow remains held.
                        let system=unhandled.contains(press)
                        answeredKeys.append(AnsweredKey(press:press,sentToSystem:system,mayRepeat:system ? nil:menu))
                    }
                    continue
                }
                if let choice, let key=press.key, routedKey(key)?.repeats == true {
                    // Moving focus retires the old visit. Re-arm only within this
                    // question and never take a held key back from the system.
                    let system=unhandled.contains(press)
                    let visit = !system && choice == shelf.choicePresentation ? captureInputVisit() : nil
                    answeredKeys.removeAll { $0.press === press }
                    answeredKeys.append(AnsweredKey(press:press,sentToSystem:system,mayRepeat:visit))
                    continue
                }
                if editing {
                    guard press.key != nil else { continue }
                } else {
                    guard let key=press.key else { continue }
                    // Keep navigation forwarded by the title or startup screen with
                    // UIKit until key-up. A repeat must not move a new work picker.
                    // Page commands in the reader are single shots. One
                    // long press cannot skip several lines or start a story.
                    guard singleShot(key) || routedKey(key)?.repeats == true else { continue }
                }
                answeredKeys.append(AnsweredKey(press:press,sentToSystem:unhandled.contains(press)))
            }
            forwarded.formUnion(unhandled)
        }
        return forwarded
    }

    private func routeNewPresses(_ presses:Set<UIPress>) -> Set<UIPress> {
        var unhandled=presses
        if input.keyboard {
            let keys=presses.compactMap { $0.key }
            if !keys.isEmpty { pads.revokePending(); wheelIsCurrent=nil }
            let commands=Set(keys.compactMap(routedKey))
            let returning=commands.contains(.back)
            // Command / Option and Control shortcuts belong to the responder
            // chain. Release an earlier held skip as soon as the chord forms.
            let reserved=keys.contains { !$0.modifierFlags.intersection([.command,.alternate]).isEmpty }
            let control=keys.contains { controlSide($0) != nil || $0.modifierFlags.contains(.control) }
            if reserved || (!returning && control && keys.contains { controlSide($0)==nil }) {
                releaseControls()
                return presses
            }
            if returning && route(.keyboard,back:true) == .system {
                releaseControls()
                return presses
            }
            if !returning && route(.keyboard,back:false) == .system {
                releaseControls()
                return presses
            }
            // UIPress is an unordered set. Choose once, before a command can
            // replace a page or close a modal. Two Control sides still need
            // independent key-up accounting. Ambiguous directions cancel.
            let command=ReaderCommand.resolve(commands)
            var answered = false
            for press in presses {
                guard let key=press.key, let shortcut=routedKey(key) else { continue }
                if shortcut != command || (answered && shortcut != .control) {
                    unhandled.remove(press)
                    continue
                }
                switch route(.keyboard,back:shortcut == .back) {
                case .system: continue
                case .resignField:
                    editingField?.resignFirstResponder()
                    answered = true
                    unhandled.remove(press)
                case .game:
                    let side = controlSide(key)
                    if let side, !controls.begin(side,contact:press) { unhandled.remove(press); continue }
                    if performInput(shortcut) {
                        answered = true
                        unhandled.remove(press)
                    } else if let side { _ = controls.end(side,contact:press) }
                }
            }
        }
        return unhandled
    }

    override func pressesEnded(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
        retire(presses)
        for press in presses {
            if let side=press.key.flatMap(controlSide), controls.end(side,contact:press) { shelf.releaseKeyboardSkip() }
        }
        super.pressesEnded(presses,with:event)
    }

    override func pressesCancelled(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
        if presses.isEmpty { answeredKeys.removeAll();releaseControls() }
        else { retire(presses) }
        for press in presses {
            if let side=press.key.flatMap(controlSide), controls.end(side,contact:press) { shelf.releaseKeyboardSkip() }
        }
        super.pressesCancelled(presses,with:event)
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { Self.windowMask }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    @available(iOS 26.0,*)
    override var prefersInterfaceOrientationLocked: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && lockPadDirection
    }
    override var prefersStatusBarHidden: Bool { true }
    // UIKit owns the bottom-edge affordance. Auto-hiding the indicator
    // changes this back to single-swipe exit, so let the system keep it dim.
    override var prefersHomeIndicatorAutoHidden: Bool { false }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        addChild(content)
        content.view.backgroundColor = .black
        view.addSubview(content.view)
        content.didMove(toParent:self)
        let center = NotificationCenter.default
        center.addObserver(self, selector:#selector(fieldBegan(_:)), name:UITextField.textDidBeginEditingNotification, object:nil)
        center.addObserver(self, selector:#selector(fieldEnded(_:)), name:UITextField.textDidEndEditingNotification, object:nil)
        center.addObserver(self, selector:#selector(fieldBegan(_:)), name:UITextView.textDidBeginEditingNotification, object:nil)
        center.addObserver(self, selector:#selector(fieldEnded(_:)), name:UITextView.textDidEndEditingNotification, object:nil)

        center.addObserver(self, selector:#selector(resignedKey(_:)), name:UIWindow.didResignKeyNotification, object:nil)
        center.addObserver(self, selector:#selector(mappingsChanged(_:)), name:ReaderBindings.changed, object:nil)
        let button=UITapGestureRecognizer(target:self,action:#selector(secondaryButton(_:)))
        button.buttonMaskRequired = .secondary
        button.allowedTouchTypes=[NSNumber(value:UITouch.TouchType.indirectPointer.rawValue)]
        button.delegate=self
        content.view.addGestureRecognizer(button)
        let wheel=UIPanGestureRecognizer(target:self,action:#selector(turnWheel(_:)))
        wheel.allowedScrollTypesMask = .discrete
        wheel.allowedTouchTypes=[]
        wheel.delegate=self
        content.view.addGestureRecognizer(wheel)
    }

    @objc private func resignedKey(_ note:Notification) {
        guard let window=note.object as? UIWindow, viewIfLoaded?.window === window else { return }
        surfaceFocus.clear()
        releaseControls()
        wheelIsCurrent=nil
        pads.revokePending()
    }

    // Observe only this window, including the safe margins outside the
    // artwork. Never intercept taps intended for the field or its clear icon.
    @objc private func fieldBegan(_ note:Notification) {
        guard let field=note.object as? (UIView & UITextInput), let window=viewIfLoaded?.window,
              field.window === window else { return }
        surfaceFocus.clear()
        releaseControls()
        wheelIsCurrent=nil
        pads.revokePending()
        editingVisit &+= 1
        editingField=field
        // Native searchable fields (for example the speaker list) live in
        // the modal navigation bar. Back first releases their keyboard.
        let owner=editingVisit, visit=shelf.sheetVisit
        pads.resignSheetSearch = { [weak self, weak field, weak window] in
            guard let self, let field, let window, self.shelf.sheetVisit==visit,
                  self.viewIfLoaded?.window === window, field.window === window,
                  self.editingVisit==owner, self.editingField === field,
                  field.returnKeyType == .search, field.isFirstResponder else { return false }
            return field.resignFirstResponder()
        }
        // Save/gallery editors own their own backdrop and cancellation.
        if field.returnKeyType == .search, endEditingTap.view !== window {
            window.addGestureRecognizer(endEditingTap)
        } else if field.returnKeyType != .search {
            endEditingTap.view?.removeGestureRecognizer(endEditingTap)
        }
    }
    @objc private func fieldEnded(_ note:Notification) {
        guard let field=note.object as? (UIView & UITextInput), editingField === field else { return }
        wheelIsCurrent=nil
        pads.revokePending()
        editingField=nil
        pads.resignSheetSearch=nil
        endEditingTap.view?.removeGestureRecognizer(endEditingTap)
    }
    @objc private func tapOutsideField(_ gesture:UITapGestureRecognizer) {
        guard gesture.state == .ended, let field=editingField, field.returnKeyType == .search,
              field.isFirstResponder, let window=field.window else { return }
        // A Back button in the same touch sequence owns the first dismissal.
        // Let it run before treating that touch as a blank area of the page.
        // A reused text field or another visit is a distinct editing session.
        let visit=shelf.sheetVisit, session=editingVisit
        DispatchQueue.main.async { [weak self, weak field, weak window] in
            guard let self, let field, let window,
                  self.viewIfLoaded?.window === window, field.window === window,
                  self.editingField === field, self.editingVisit == session,
                  self.shelf.sheetVisit == visit, field.isFirstResponder,
                  field.returnKeyType == .search else { return }
            field.resignFirstResponder()
        }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === endEditingTap || other === endEditingTap
    }
    private var wheelState=ReaderWheel()
    func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
        if gestureRecognizer === endEditingTap {
            guard let field=editingField, field.isFirstResponder else { return false }
            return !field.bounds.contains(gestureRecognizer.location(in:field))
        }
        let back=gestureRecognizer is UITapGestureRecognizer
        guard route(.mouse,back:back) != .system else { return false }
        if back {
            if let field=editingField, field.isFirstResponder {
                return !field.bounds.contains(gestureRecognizer.location(in:field))
            }
            if canTurnWheel { return input.bindings[.mouse,"RightClick"] != .unbound }
            return pads.acceptsBack(in:shelf.panel) && (pads.hasPrompt || shelf.panel != nil || shelf.engine != nil)
        }
        guard canTurnWheel else { return false }
        // Let a long dialogue, a list of choices or a scrollable side rail
        // handle input within its own viewport without also turning a page.
        let point=gestureRecognizer.location(in:content.view)
        var current=content.view.hitTest(point,with:nil)
        while let node=current {
            if let scroll=node as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentSize.height+scroll.adjustedContentInset.top+scroll.adjustedContentInset.bottom
                 > scroll.bounds.height+1 { return false }
            if node === content.view { break }
            current=node.superview
        }
        return true
    }
    @objc private func secondaryButton(_ gesture:UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        pads.revokePending()
        wheelIsCurrent=nil
        switch route(.mouse,back:true) {
        case .game:
            if canTurnWheel { performInput(input.bindings[.mouse,"RightClick"]) }
            else { performInput(.back) }
        case .resignField: editingField?.resignFirstResponder()
        case .system: break
        }
    }
    private var canTurnWheel:Bool {
        !shelf.choosingEdition && shelf.engine != nil && shelf.panel == nil && !shelf.hidden && !shelf.stopped && !pads.hasPrompt
    }
    @objc private func turnWheel(_ gesture:UIPanGestureRecognizer) {
        guard canTurnWheel, route(.mouse,back:false) == .game else {
            wheelIsCurrent=nil
            return
        }
        switch gesture.state {
        case .began:
            wheelIsCurrent=captureInputVisit()
            wheelState.begin()
        case .changed,.ended:
            guard wheelIsCurrent?() == true else { wheelIsCurrent=nil;return }
            if gesture.state == .ended { wheelIsCurrent=nil }
        default:
            wheelIsCurrent=nil
            return
        }
        let delta=gesture.translation(in:content.view)
        if let key=wheelState.step(dx:delta.x,dy:delta.y) {
            pads.revokePending()
            performInput(input.bindings[.mouse,key == .history ? "WheelUp":"WheelDown"])
        }
    }

    func refreshViewport() {
        guard isViewLoaded else { return }
        phoneWindow.inspect(view)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        positionGame()
        phoneWindow.inspect(view)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        phoneWindow.inspect(view)
    }

    private func positionGame() {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let window = view.window?.windowScene
        let system:UIInterfaceOrientation
        if #available(iOS 26.0,*), UIDevice.current.userInterfaceIdiom == .pad {
            system = window?.effectiveGeometry.interfaceOrientation ?? .unknown
        } else { system = window?.interfaceOrientation ?? .unknown }
        let tall = bounds.height > bounds.width
        let angle:CGFloat
        if tall {
            let reverse = system == .portraitUpsideDown
            angle = (playingRight != reverse) ? .pi/2 : -.pi/2
        } else {
            // A wide game and its native sheets share the scene's coordinate
            // space. Never rotate just the content underneath an upright sheet.
            angle = 0
        }
        let size = CGSize(width:max(bounds.width,bounds.height),height:min(bounds.width,bounds.height))
        let transform = CGAffineTransform(rotationAngle:angle)
        let game = content.view!
        let center = CGPoint(x:bounds.midX,y:bounds.midY)
        UIView.performWithoutAnimation {
            if game.bounds.size != size { game.bounds = CGRect(origin:.zero,size:size) }
            if game.center != center { game.center = center }
            if game.transform != transform { game.transform = transform }
        }
    }

    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        listenToControllers()
        if !observing {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            NotificationCenter.default.addObserver(self, selector:#selector(physicalOrientationChanged),
                name:UIDevice.orientationDidChangeNotification, object:nil)
            observing = true
        }
        requestLandscape()
    }

    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        suspendInput()
        if observing {
            NotificationCenter.default.removeObserver(self, name:UIDevice.orientationDidChangeNotification, object:nil)
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            observing = false
        }
    }

    func requestLandscape() {
        guard let scene = viewIfLoaded?.window?.windowScene else { return }
        setNeedsUpdateOfSupportedInterfaceOrientations()
        if #available(iOS 26.0,*) {
            physicalOrientationChanged()
            syncLock()
        }
        if Self.windowMask == .landscape && !scene.interfaceOrientation.isLandscape {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations:.landscape)) { _ in }
        }
    }

    @available(iOS 26.0,*)
    func syncLock() {
        if padTurn != nil, let scene=viewIfLoaded?.window?.windowScene,
           scene.effectiveGeometry.interfaceOrientation == (playingRight ? .landscapeRight : .landscapeLeft) {
            padTurn=nil
        }
        setNeedsUpdateOfPrefersInterfaceOrientationLocked()
        viewIfLoaded?.setNeedsLayout()
        #if targetEnvironment(simulator)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { [weak self] in self?.recordGeometry() }
        #endif
    }

    @objc private func physicalOrientationChanged() {
        guard #available(iOS 26.0,*), UIDevice.current.userInterfaceIdiom == .pad else { return }
        let side:Bool
        switch UIDevice.current.orientation {
        case .landscapeLeft: side=true
        case .landscapeRight: side=false
        case .portrait,.portraitUpsideDown:
            padTurn=nil
            if !lockPadDirection {
                lockPadDirection=true
                setNeedsUpdateOfPrefersInterfaceOrientationLocked()
            }
            positionGame()
            return
        default: return  // No new direction while face-up, face-down or unknown.
        }
        playingRight=side
        // UIKit can apply a renewed lock before a pending half-turn, especially
        // on the return from an adaptive sheet. Permit both native landscape
        // directions for the whole landscape interval, not just one callback.
        if lockPadDirection {
            lockPadDirection=false
            setNeedsUpdateOfPrefersInterfaceOrientationLocked()
        }
        padTurn=nil
        positionGame()
        guard let scene=viewIfLoaded?.window?.windowScene,
              scene.activationState == .foregroundActive,scene.session.role == .windowApplication,
              view.bounds.width>view.bounds.height else { return }
        let geometry=scene.effectiveGeometry
        let target:UIInterfaceOrientation=side ? .landscapeRight : .landscapeLeft
        guard geometry.interfaceOrientation.isLandscape,
              geometry.interfaceOrientation != target else { return }
        // A stale effective lock flag can already be false on the return turn.
        // Request the actual side from the owning window only if still needed.
        let turn=UUID()
        padTurn=turn
        DispatchQueue.main.async { [weak self,weak scene] in
            guard let self,self.padTurn==turn else { return }
            self.padTurn=nil
            guard let scene,self.viewIfLoaded?.window?.windowScene === scene,
                  scene.activationState == .foregroundActive,
                  scene.effectiveGeometry.interfaceOrientation.isLandscape,
                  scene.effectiveGeometry.interfaceOrientation != target else { return }
            let mask:UIInterfaceOrientationMask=side ? .landscapeRight : .landscapeLeft
            // Respect a system refusal. The fallback must match native sheets.
            scene.requestGeometryUpdate(.iOS(interfaceOrientations:mask)) { _ in }
        }
    }

    #if targetEnvironment(simulator)
    @available(iOS 26.0, *)
    func recordGeometry() {
        guard let scene = viewIfLoaded?.window?.windowScene else { return }
        let g = scene.effectiveGeometry
        let bounds = g.coordinateSpace.bounds
        let f = g.coordinateSpace.convert(bounds, to: scene.screen.fixedCoordinateSpace)
        let playable = content.view.bounds
        guard playable.width > 0, playable.height > 0 else { return }
        let data: [String:Any] = ["landscape":playable.width > playable.height,
             "bottomDeferred":preferredScreenEdgesDeferringSystemGestures == .bottom && !prefersHomeIndicatorAutoHidden,
             "locked":g.isInterfaceOrientationLocked,"content":[playable.width,playable.height],
             "container":[bounds.width,bounds.height],
             "window":[f.width,f.height],"orientation":g.interfaceOrientation.rawValue]
        if let doc = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first,
           let json = try? JSONSerialization.data(withJSONObject:data) {
            try? json.write(to:doc.appendingPathComponent("orientation-proof.json"),options:.atomic)
        }
    }
    #endif
}

/// The idle timer belongs to the application. Concurrent readers, a visible
/// film and an import may overlap. Restore only a value changed here.
@MainActor
private enum PlaybackDisplay {
    private static var owners = Set<UUID>()
    private static var changed = false

    static func hold(_ id:UUID, active:Bool) {
        if active {
            guard owners.insert(id).inserted, owners.count == 1 else { return }
            changed = !UIApplication.shared.isIdleTimerDisabled
            if changed { UIApplication.shared.isIdleTimerDisabled = true }
        } else {
            guard owners.remove(id) != nil, owners.isEmpty else { return }
            if changed { UIApplication.shared.isIdleTimerDisabled = false }
            changed = false
        }
    }
}

@MainActor
private struct PlaybackDisplayOwner: ViewModifier {
    let requested:Bool
    @Environment(\.scenePhase) private var phase
    @State private var id = UUID()
    @State private var mounted = false
    private var active:Bool { requested && phase == .active }

    func body(content:Content) -> some View {
        content
            .onAppear { mounted = true; PlaybackDisplay.hold(id,active:active) }
            .onChange(of:active) { value in
                if mounted { PlaybackDisplay.hold(id,active:value) }
            }
            .onDisappear { mounted = false; PlaybackDisplay.hold(id,active:false) }
    }
}

extension View {
    @MainActor func playbackDisplayActive(_ value:Bool) -> some View {
        modifier(PlaybackDisplayOwner(requested:value))
    }
}

/// A native sheet owns its own alert. A late dismiss from an old sheet or
/// an earlier error must never clear a newer message with identical text.
@MainActor
private struct ReaderFailure: ViewModifier {
    @EnvironmentObject private var shelf: Shelf
    let insideSheet:Bool
    let visit:UInt64

    private var display:Binding<Bool> {
        let issue=shelf.alertVisit
        let current:()->Bool = {
            let presented=shelf.panel != nil && (shelf.classic == nil || shelf.panel == .works)
            return presented==insideSheet && shelf.sheetVisit==visit && shelf.alertVisit==issue
        }
        return Binding(get:{ current() && shelf.alert != nil },set:{ shown in
            if !shown && current() { shelf.alert=nil }
        })
    }

    func body(content:Content) -> some View {
        let visible=display
        let language=shelf.prefs.subtitles
        let title=language.ui("无法完成操作","操作を完了できません")
        let dismiss=language == .both ? "知道了 / OK" : language.ui("知道了","OK")
        return content.alert(Text(verbatim:title),isPresented:visible) {
            Button(dismiss,role:.cancel) { visible.wrappedValue=false }
        } message: {
            Text(language.notice(shelf.alert ?? ""))
        }
    }
}

private enum InterfaceLanguageKey: EnvironmentKey {
    static let defaultValue: SubtitleLanguage = .zh
}
extension EnvironmentValues {
    var interfaceLanguage: SubtitleLanguage {
        get { self[InterfaceLanguageKey.self] }
        set { self[InterfaceLanguageKey.self] = newValue }
    }
}

@MainActor
struct RootView: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @EnvironmentObject private var phoneWindow:ReaderPhoneWindow
    private var phoneRails:ReaderPhoneSpan? {
        shelf.classic == nil ? nil : phoneWindow.span
    }

    var body: some View {
        let visit = shelf.sheetVisit
        let width=phoneRails
        // A fixed window-sized child is centred in the host's *safe*
        // height, shifting the picture up by half the home inset. Give the
        // root that edge instead and let the stage take its actual proposal.
        // Only the classic stage owns the horizontal sensor margins.
        let fullHeight = shelf.renderer.maximizePicture && width?.cameraRight != nil
        let stageEdges: Edge.Set = width == nil ? .bottom : (fullHeight ? .horizontal : [.horizontal, .bottom])
        ZStack {
            Steel.ink.ignoresSafeArea()
            // Preserve the current menu's state until a switch has succeeded.
            if !shelf.loading, shelf.choosingEdition, let list = shelf.bundledWorks, let root = shelf.paths {
                BundledBookPicker(works:list.works, content:root.packaged, selectedID:shelf.lastBundledID) { shelf.selectWork($0) }
            } else if !shelf.loading && shelf.collectionUnavailable {
                ScrollView {
                    VStack(spacing:16) {
                        Text(uiLanguage.ui("内置作品目录暂时无法读取。","内蔵作品の一覧を読み込めませんでした。"))
                            .foregroundColor(Steel.ivory).multilineTextAlignment(.center)
                        Button(uiLanguage.ui("重新载入","再読み込み")) {
                            guard shelf.collectionUnavailable, !shelf.loading else { return }
                            Task { await shelf.reload() }
                        }
                        .frame(minHeight:48)
                        .accessibilityIdentifier("bundled-books-retry")
                    }.padding(16).frame(maxWidth:.infinity)
                }
            } else if let skin = shelf.classic, !shelf.loading || shelf.panel != nil {
                OriginalStage(skin: skin, phoneRails:width)
                    .frame(width:fullHeight ? width?.screen.width : nil)
                    .ignoresSafeArea(.container, edges:stageEdges)
                    .id(shelf.index?.story.projectID)
                    .allowsHitTesting(!shelf.loading && shelf.progress == nil)
                    .accessibilityHidden(shelf.loading || shelf.progress != nil)
            } else if !shelf.loading {
                let covered = shelf.panel != nil || shelf.progress != nil || shelf.selectFile
                Group {
                    if shelf.engine != nil {
                        ReadingView()
                            .padding(.top,shelf.renderer.counter && !shelf.hidden ? shelf.renderer.hudOptions.size.reserve : 0)
                            .ignoresSafeArea(.container,edges:.bottom)
                    } else { CoverView() }
                }
                .disabled(covered)
                .allowsHitTesting(!covered)
                .accessibilityElement(children:covered ? .ignore:.contain)
                .accessibilityHidden(covered)
            }
            if shelf.loading {
                ZStack {
                    Color.black.ignoresSafeArea()
                    ProgressView().tint(.white)
                }
            } else if let progress = shelf.progress {
                if let request=shelf.saveExport {
                    exportOverlay(request)
                } else {
                    installOverlay(progress)
                }
            } else if shelf.alert == nil, let note = shelf.note {
                if shelf.currentOutputWarning {
                    if shelf.panel != .settings && shelf.panel != .speakers,
                       let warning=shelf.presentedNotice() {
                        VStack(spacing:0) {
                            OutputStopBar(message:warning,sheet:nil)
                            Spacer()
                        }.allowsHitTesting(false)
                    }
                } else {
                    VStack {
                        Text(uiLanguage.notice(note))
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
        }
        .modifier(MediaVolumeFeedback())
        .ignoresSafeArea(.container, edges:fullHeight ? .bottom : [])
        .ignoresSafeArea(.keyboard, edges: .all)
        .animation(reduceMotion || shelf.prefs.reducedMotion ? nil : .easeOut(duration: 0.19), value: shelf.note)
        .task { await shelf.launch() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            shelf.updatePerformance()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            shelf.updatePerformance()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            shelf.releaseSpareAudio(memoryWarning: true)
            shelf.classic?.purge()
            Task { await Compositor.flushAll() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) {
            shelf.audioInterrupted($0)
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)) { shelf.audioRouteChanged($0) }
        .onReceive(NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange)
            .receive(on: DispatchQueue.main)) { shelf.audioEngineChanged($0) }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereLostNotification)
            .receive(on: DispatchQueue.main)) { _ in
            shelf.audioOutputLost()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: DispatchQueue.main)) { _ in
            shelf.audioOutputLost()
        }
        .sheet(item: sheetSelection) { route in
            ReaderSheet(panel:route.panel,mountedVisit:route.id)
                .modifier(ReaderFailure(insideSheet:true,visit:route.id))
                .id(route.id).environmentObject(shelf).preferredColorScheme(.dark)
        }
        .background {
            if let request = shelf.fileRequest {
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    .fileImporter(isPresented: Binding(
                        get: { shelf.fileRequest?.id == request.id && shelf.selectFile },
                        set: { if !$0 { shelf.dismissFilePicker(request) } }
                    ), allowedContentTypes: [.data]) { result in
                        shelf.finishFilePicker(request, result:result)
                    }
                    .id(request.id)
            }
        }
        .modifier(ReaderFailure(insideSheet:false,visit:visit))
        .modifier(StorageActions())
        .environment(\.interfaceLanguage, shelf.prefs.subtitles)
    }

    // SwiftUI may ask the item binding for a new value before rebuilding
    // the presentation closure. The panel and its visit travel together.
    private struct SheetRoute: Identifiable {
        let panel: ReaderPanel
        let id: UInt64
    }

    private var sheetSelection: Binding<SheetRoute?> {
        let owner = shelf.panel
        let visit = shelf.sheetVisit
        let editor = shelf.editorVisit
        return Binding(get: {
            if shelf.classic != nil && shelf.panel != .works { return nil }
            guard let panel = shelf.panel else { return nil }
            return SheetRoute(panel:panel,id:shelf.sheetVisit)
        }, set: { destination in
            guard shelf.sheetVisit == visit, shelf.editorVisit == editor,
                  shelf.editorPath.isEmpty, shelf.panel == owner else { return }
            // Presentation writes can only dismiss the matching route.
            if destination == nil, owner == .works || shelf.classic == nil {
                // A delayed dismissal callback cannot also close the parent.
                shelf.closePanel()
            }
        })
    }

    private func exportOverlay(_ request:SaveTransfer.ExportRequest) -> some View {
        let cancel={ shelf.cancelSaveExport(request) }
        return ZStack {
            Color.black.opacity(0.78).ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
            VStack(spacing:8) {
                HStack {
                    ProgressView().tint(Steel.scarlet)
                    Text(uiLanguage.ui("正在导出存档")).font(.headline)
                }
                Button(action:cancel) {
                    Text(uiLanguage.ui("取消导出","書き出しをキャンセル"))
                        .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
                }
                .buttonStyle(SlateButtonStyle()).environment(\.localArt,shelf.classic)
                .accessibilityIdentifier("export-saves-cancel")
            }
            .padding(12).frame(maxWidth:340).modifier(PanelSurface()).padding(.horizontal,18)
            .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape, cancel)
            .modifier(ReaderBackPrompt(modalReturn:true,cancel:cancel))
            .id(ObjectIdentifier(request))
        }
    }

    private func installOverlay(_ progress: ImportProgress) -> some View {
        ZStack {
            Color.black.opacity(0.78).ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
            VStack(spacing: 17) {
                Crest().frame(width: 60, height: 60)
                Text(shelf.transferring ? uiLanguage.ui("正在处理存档") : uiLanguage.ui("正在导入资源")).font(.headline)
                if shelf.transferring { ProgressView().tint(Steel.scarlet) }
                else { ProgressView(value: progress.fraction).tint(Steel.scarlet) }
                Text(uiLanguage.notice(progress.message))
                    .font(.caption.monospacedDigit()).foregroundColor(Steel.silver)
                if !shelf.transferring {
                    Button(uiLanguage.ui("取消导入"), role: .cancel) { shelf.cancelImport() }
                        .frame(minHeight: 44)
                }
            }
            .padding(24).frame(maxWidth: 340)
            .modifier(PanelSurface())
            .padding(.horizontal, 18)
        }
    }
}

@MainActor
struct CoverView: View {
    private var uiLanguage: SubtitleLanguage { shelf.prefs.subtitles }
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

    // Keep a delayed release on the title from replacing an active reader
    // or presenting a picker during a different visit.
    private func titleActionAllowed() -> () -> Bool {
        let visit=MenuSheet.Visit(shelf)
        let boundary=shelf.inputChangedAt
        return { [weak shelf] in
            guard let shelf, visit.active(shelf,panel:nil), boundary==shelf.inputChangedAt else { return false }
            return shelf.engine==nil && shelf.classic==nil && !shelf.loading && !shelf.selectFile && shelf.progress==nil
        }
    }

    @ViewBuilder
    private func actions(compact: Bool) -> some View {
        let active=titleActionAllowed()
        VStack(spacing: compact ? 7 : 11) {
            if let index = shelf.index {
                if let saved = shelf.slots[0], saved.cursor.canContinue {
                    RowAction(title: uiLanguage.ui("继续阅读"), icon: "play.fill", primary: true, detail: saved.title) {
                        if active() { shelf.chooseResume(true) }
                    }
                    .accessibilityIdentifier("resume")
                    RowAction(title: uiLanguage.ui("从头开始"), icon: "book") { if active() { shelf.start() } }
                        .accessibilityIdentifier("restart-new")
                } else {
                    RowAction(title: uiLanguage.ui("开始阅读"), icon: "play.fill", primary: true) { if active() { shelf.start() } }
                        .accessibilityIdentifier("start")
                }
                if let extra = index.additionalPC {
                    RowAction(title: uiLanguage.ui("追加篇"), icon: "sparkles") { if active() { shelf.start(extra) } }
                }
                HStack(spacing: 8) {
                    ValueButton(title: uiLanguage.ui("章节"), icon: "list.bullet") { if active() { shelf.show(.library) } }
                        .accessibilityIdentifier("chapters")
                    ValueButton(title: uiLanguage.ui("存档"), icon: "bookmark") { if active() { shelf.show(.bookmarks) } }
                        .accessibilityIdentifier("title-saves")
                }
                HStack(spacing: 8) {
                    ValueButton(title: uiLanguage.ui("设置"), icon: "slider.horizontal.3") { if active() { shelf.show(.settings) } }
                        .accessibilityIdentifier("title-settings")
                    if !shelf.isDemo {
                        ValueButton(title: uiLanguage.ui("导入"), icon: "square.and.arrow.down") { if active() { shelf.requestImport() } }
                            .accessibilityIdentifier("update-pack")
                    }
                }
                HStack(spacing: 8) {
                    if shelf.isDemo { Eyebrow(text: uiLanguage.ui("界面示例")) }
                    Text(uiLanguage.ui("\(index.availableCount) 章", "全\(index.availableCount)章"))
                    Text("·")
                    Text(uiLanguage.ui("已读 \(percentage(index))%", "既読 \(percentage(index))%"))
                    if !shelf.isDemo {
                        Spacer()
                        if shelf.offersWorks {
                            Button {
                                if active() { shelf.show(.works) }
                            } label: {
                                Label(uiLanguage.ui("切换作品","作品を切り替える"), systemImage: "books.vertical").frame(minHeight: 44)
                            }
                            .foregroundColor(Steel.gold)
                        }
                        Button {
                            Task { if active() { await shelf.reload() } }
                        } label: {
                            Label(uiLanguage.ui("重新载入"), systemImage: "arrow.clockwise")
                                .frame(minHeight: 44)
                        }
                        .foregroundColor(Steel.silver)
                    }
                }
                .font(.footnote.monospacedDigit()).foregroundColor(Steel.silver)
                .padding(.horizontal, 6)
                if !shelf.isDemo && shelf.bundledWorks == nil {
                    Text(uiLanguage.noticeLines(shelf.modelImportHint)).font(.footnote).foregroundColor(Steel.silver)
                        .fixedSize(horizontal:false,vertical:true)
                        .accessibilityIdentifier("voice-model-import-hint")
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Eyebrow(text: uiLanguage.ui("本地资源"))
                    Text(uiLanguage.ui("添加故事")).font(.title2.weight(.medium)).foregroundColor(Steel.ivory)
                    Text(EmbeddedSpeech.required
                         ? uiLanguage.ui("在「文件」中选择 .ffpack 资源包。中文语音模型已内置。")
                         : uiLanguage.ui("在「文件」中选择 .ffpack 资源包或 .ffmodel 语音模型。也可通过电脑把 Content 文件夹复制到本应用。"))
                        .font(.callout).foregroundColor(Steel.silver)
                        .fixedSize(horizontal: false, vertical: true)
                    RowAction(title: uiLanguage.ui("选择资源包"), icon: "square.and.arrow.down", primary: true) {
                        if active() { shelf.requestImport() }
                    }
                    .accessibilityIdentifier("choose-pack")
                    ValueButton(title: uiLanguage.ui("已复制到本机，重新载入"), icon: "arrow.clockwise") {
                        Task { if active() { await shelf.reload() } }
                    }
                    if shelf.offersWorks {
                        ValueButton(title: uiLanguage.ui("切换作品"), icon: "books.vertical") { if active() { shelf.show(.works) } }
                    }
                    if let message = shelf.loadingMessage, message != MediaPaths.ContentError.missing.localizedDescription {
                        Text(uiLanguage.notice(message)).font(.footnote).foregroundColor(Steel.scarlet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(18)
                .modifier(PanelSurface(radius: 16))
            }
            ReaderTitleExit(allowed: active)
        }
    }

    private func percentage(_ index: StoryIndex) -> Int {
        let readCount = shelf.visited.reduce(0) { $0 + (index.positions[$1] == nil ? 0 : 1) }
        return readCount * 100 / max(index.positions.count, 1)
    }
}

/// Keep transient audio status out of the editor's hit targets. The compact
/// copy is visual only. Assistive technology always gets the complete reason.
@MainActor
struct OutputStopBar: View {
    @EnvironmentObject private var shelf: Shelf
    let message:String
    let sheet:UInt64?
    static let height:CGFloat=24

    static func short(_ message:String, _ language:SubtitleLanguage) -> String {
        let label:String
        switch message {
        case "音频设备已断开，已停止播放": label=language.ui("设备断开，已停止","機器切断・停止")
        case "暂无可用音频输出，已停止播放": label=language.ui("无输出，已停止","出力なし・停止")
        case "音频中断后已停止，请点按重播": label=language.ui("中断，请点按重播","中断・タップで再生")
        default: label=language.ui("无输出，请稍后重试","出力なし・後で再試行")
        }
        return label.replacingOccurrences(of:"\n",with:" / ")
    }

    static func brief(_ message:String, _ language:SubtitleLanguage) -> String {
        let label:String
        switch message {
        case "音频中断后已停止，请点按重播": label=language.ui("重播","再生")
        case "音频输出暂不可用，请稍后重试": label=language.ui("重试","再試行")
        default: label=language.ui("已停止","停止")
        }
        return label.replacingOccurrences(of:"\n",with:" / ")
    }

    var body: some View {
        let language=shelf.prefs.subtitles
        let full=language.notice(message)
        let serial=shelf.noteEvent
        ViewThatFits(in:.horizontal) {
            Text(full.replacingOccurrences(of:"\n",with:" / ")).fixedSize(horizontal:true,vertical:false)
            Text(Self.short(message,language)).fixedSize(horizontal:true,vertical:false)
            Text(Self.brief(message,language)).minimumScaleFactor(0.75)
        }
        .font(.system(size:14,weight:.medium)).lineLimit(1)
        .foregroundColor(Steel.ivory).padding(.horizontal,6)
        .frame(maxWidth:sheet == nil ? .infinity:174).frame(height:Self.height).background(Steel.panel)
        .allowsHitTesting(false)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(full))
        .accessibilityIdentifier("audio-output-notice")
        .task(id:serial) { @MainActor in
            if !Task.isCancelled, UIAccessibility.isVoiceOverRunning,
               shelf.claimOutputSpeech(serial,sheet:sheet) {
                UIAccessibility.post(notification:.announcement,argument:full)
            }
        }
    }
}

// MARK: - Offline resource modules (generated v1)
// 51ce12a2a7a0c773ef6e6bf5d8949189e38c46afd5ab353943ab8fa11cbc9022
#if os(iOS)

// MARK: - AssetBackground
#if os(iOS)
import Foundation
import UIKit
@preconcurrency import BackgroundTasks

enum AssetBackgroundMode: Equatable, Sendable {
    case automatic, requesting, continued, limited
}

enum AssetBackgroundExpiration: Equatable, Sendable {
    case preparation, continued
}

// BGTaskScheduler.submit can block. Keep registration, submission and the
// cancellation of an unclaimed request in order, without waiting on the UI.
private let assetRequestQueue = DispatchQueue(label: "reader.assets.scheduler", qos: .utility)

// The scheduler may expire a task on a non-main queue while a successful
// finish is already queued on MainActor. Decide the outcome before hopping.
private final class AssetTaskOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var expired = false
    private var finished = false

    func markExpired() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, !expired else { return false }
        expired = true
        return true
    }

    func finishWasExpired() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        return expired
    }
}

/// The installer owns the work. This object only lends it execution time.
/// One instance per installer, one begin/finish pair per operation.
@MainActor
final class AssetBackground {
    private(set) var mode: AssetBackgroundMode = .automatic
    private(set) var expiration: AssetBackgroundExpiration?
    var onChange: (() -> Void)?

    @MainActor private final class Job {
        let shortExpired: @MainActor () -> Void
        var continuedExpired: (@MainActor () -> Void)?
        var grace = UIBackgroundTaskIdentifier.invalid
        var observer: NSObjectProtocol?
        var requestID: String?
        var task: BGTask?
        let outcome = AssetTaskOutcome()
        var title = "", subtitle = ""
        var completed: Int64 = 0, total: Int64 = 1
        var delivery: Task<Void, Never>?

        init(_ expired: @escaping @MainActor () -> Void) {
            shortExpired = expired
        }

        func endGrace() {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
                self.observer = nil
            }
            guard grace != .invalid else { return }
            let id = grace
            grace = .invalid
            UIApplication.shared.endBackgroundTask(id)
        }

        func close(success: Bool) {
            delivery?.cancel()
            delivery = nil
            endGrace()
            if let task {
                self.task = nil
                task.expirationHandler = nil
                #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
                if #available(iOS 26.0, *), success, let active = task as? BGContinuedProcessingTask {
                    publish(to: active, finished: true)
                }
                #endif
                task.setTaskCompleted(success: success)
            } else if let id = requestID {
                assetRequestQueue.async {
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
                }
            }
            requestID = nil
        }

        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        @available(iOS 26.0, *)
        func publish(to task: BGContinuedProcessingTask, finished: Bool = false) {
            let progress = task.progress
            if progress.totalUnitCount != total { progress.totalUnitCount = total }
            let value = finished ? total : min(completed, total - 1)
            if progress.completedUnitCount != value { progress.completedUnitCount = value }
            if task.title != title || task.subtitle != subtitle {
                task.updateTitle(title, subtitle: subtitle)
            }
        }
        #endif
    }

    private var current: Job?

    init() {}

    deinit {
        if let job = current {
            Task { @MainActor in job.close(success: false) }
        }
    }

    /// Silent first-launch preparation must never request a Live Activity.
    func beginPreparation(expired: @escaping @MainActor () -> Void) {
        guard current == nil else { return }
        let job = Job(expired)
        current = job
        expiration = nil
        let app = UIApplication.shared
        let token = app.beginBackgroundTask(withName: "Asset update") { [weak self, weak job] in
            guard let self, let job, self.current === job, job.task == nil else { return }
            self.end(success: false, reason: .preparation)
        }
        guard current === job else {
            if token != .invalid { app.endBackgroundTask(token) }
            return
        }
        job.grace = token
        if token == .invalid {
            // Foreground work is still allowed. With no assertion there may
            // never be an expiration callback when the app leaves the screen.
            job.observer = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: app, queue: .main
            ) { @Sendable [weak self, weak job] _ in
                MainActor.assumeIsolated {
                    guard let self, let job, self.current === job, job.task == nil else { return }
                    self.end(success: false, reason: .preparation)
                }
            }
            if app.applicationState == .background { end(success: false, reason: .preparation) }
        }
    }

    /// Call from a foreground user action. Upgrade the existing preparation
    /// in place, preserving both its progress and its short-time protection.
    func begin(title: String, subtitle: String, expired: @escaping @MainActor () -> Void) {
        if current == nil { beginPreparation(expired: expired) }
        guard let job = current, job.continuedExpired == nil else { return }
        job.continuedExpired = expired
        job.title = title
        job.subtitle = subtitle
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *), UIApplication.shared.applicationState == .active,
           let id = Self.allowedIdentifier() {
            job.requestID = id
            mode = .requesting
            submit(id, job: job)
            onChange?()
            return
        }
        #endif
        mode = .limited
        onChange?()
    }

    /// Counts must describe the entire installation, including all its phases.
    /// Coalesce bursts without losing the final update or an early snapshot.
    func report(completed: Int, total: Int, title: String, subtitle: String) {
        guard let job = current else { return }
        if total > 0 {
            job.total = Int64(total)
            job.completed = Int64(min(total, max(0, completed)))
        }
        job.title = title
        job.subtitle = subtitle
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        guard #available(iOS 26.0, *), job.task != nil, job.delivery == nil else { return }
        job.delivery = Task { @MainActor [weak job] in
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            guard let job, let task = job.task as? BGContinuedProcessingTask else { return }
            job.delivery = nil
            job.publish(to: task)
        }
        #endif
    }

    func finish(success: Bool) {
        end(success: success, reason: nil)
    }

    private func end(success: Bool, reason: AssetBackgroundExpiration?) {
        guard let job = current else { return }
        current = nil
        mode = .automatic
        let result: AssetBackgroundExpiration? = job.outcome.finishWasExpired() ? .continued : reason
        expiration = result
        job.close(success: success && result == nil)
        switch result {
        case .preparation: job.shortExpired()
        case .continued: job.continuedExpired?()
        case nil: break
        }
        if current == nil { onChange?() }
    }

    #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
    // Self-signing may change the bundle ID without rewriting every plist
    // value. Never register an ID from a different application or a bare '*'.
    private static func allowedIdentifier() -> String? {
        let bundle = Bundle.main
        guard let base = bundle.bundleIdentifier, !base.isEmpty, !base.contains("*"),
              let modes = bundle.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
              modes.contains("processing"),
              let permitted = bundle.object(forInfoDictionaryKey:
                  "BGTaskSchedulerPermittedIdentifiers") as? [String] else { return nil }
        let prefix = base + ".assets.refresh."
        guard permitted.contains(prefix + "*") else { return nil }
        return prefix + UUID().uuidString
    }

    @available(iOS 26.0, *)
    private func submit(_ id: String, job: Job) {
        let title = job.title, subtitle = job.subtitle
        assetRequestQueue.async { [weak self, weak job] in
            guard job != nil else { return }
            let scheduler = BGTaskScheduler.shared
            // iOS 26 allows dynamic continued-processing registration. Use a
            // unique concrete ID once; the scheduler keeps only weak captures.
            let registered = scheduler.register(forTaskWithIdentifier: id, using: .main) {
                @Sendable [weak self, weak job] task in
                MainActor.assumeIsolated {
                    guard let self, let job, self.current === job,
                          job.requestID == task.identifier, job.task == nil,
                          let active = task as? BGContinuedProcessingTask else {
                        task.setTaskCompleted(success: false)
                        return
                    }
                    self.accept(active, job: job)
                }
            }
            if registered, job != nil {
                let request = BGContinuedProcessingTaskRequest(
                    identifier: id, title: title, subtitle: subtitle)
                request.strategy = .fail
                do {
                    try scheduler.submit(request)
                    return
                } catch {
                    // Keep the already-running UIKit assertion and installer.
                }
            }
            DispatchQueue.main.async { [weak self, weak job] in
                guard let self, let job, self.current === job, job.task == nil else { return }
                job.requestID = nil
                self.mode = .limited
                self.onChange?()
            }
        }
    }

    @available(iOS 26.0, *)
    private func accept(_ active: BGContinuedProcessingTask, job: Job) {
        job.task = active
        let outcome = job.outcome
        active.expirationHandler = { @Sendable [weak self, weak job, outcome] in
            // System cancellation and expiration use the same callback.
            guard outcome.markExpired() else { return }
            DispatchQueue.main.async { [weak self, weak job] in
                guard let self, let job, self.current === job else { return }
                self.end(success: false, reason: .continued)
            }
        }
        job.publish(to: active)
        mode = .continued
        job.endGrace()
        onChange?()
    }
    #endif
}
#endif

// MARK: - AssetProgress
#if os(iOS)
import SwiftUI
import UIKit

enum AssetPhase: Equatable, Sendable {
    case idle
    case running(AssetStep, Int, Int)
    case clearing(Int, Int)
    case clearPaused, clearFailed(AssetFault)
    case pausing, disabled
    case ready
    case problem(AssetFault)
}

/// One coordinator per process, even if UIKit recreates a scene. Only the
/// compact progress UI observes it; the running game never ticks with I/O.
@MainActor
final class AssetProgress: ObservableObject {
    static let shared = AssetProgress()
    @Published private(set) var state: AssetPhase = .idle
    @Published private(set) var backupFocused = false
    @Published private(set) var decisionFailed = false
    private(set) var pausedAt: AssetDirective?
    private var holdClear = false
    private var clearedFiles = 0
    @Published private(set) var mode: AssetBackgroundMode = .automatic
    private(set) var completedBytes: Int64 = 0
    private(set) var totalBytes: Int64 = 0
    private(set) var fraction: Double = 0
    private let background = AssetBackground()
    private var operation: Task<Void, Never>?
    private var ticket: UInt64 = 0
    private var systemPaused = false
    private var foregroundDuringRun = false
    private var language = SubtitleLanguage.zh

    private init() {
        background.onChange = { [weak self] in
            guard let self else { return }
            let next = self.background.mode
            if self.mode != next { self.mode = next }
        }
    }

    var blocksReader: Bool { AssetDepot.incremental && state != .ready }

    func foreground() {
        if operation != nil {
            // The scene can activate before UIKit delivers the grace-period
            // expiration, or after cancellation while the worker is closing.
            // Record either order once per operation. Never start a second job.
            foregroundDuringRun = true
            return
        }
        let interrupted = state == .problem(.paused) || state == .clearPaused
        guard state == .idle || (interrupted && systemPaused) else { return }
        do {
            if let request = try AssetDepot.directive() {
                switch request.action {
                case .paused:
                    showPause(request)
                case .removing:
                    if AssetDepot.incremental { state = .problem(.noBaseline) }
                    else if request.held == true { showClearPause(request) }
                    else { removeFiles(interactive: false) }
                case .disabled:
                    state = AssetDepot.incremental ? .problem(.noBaseline) : .disabled
                }
                return
            }
            start(interactive: false)
        } catch {
            // An unreadable decision is not permission to resume or erase.
            state = .problem(AssetFault.mapped(error))
        }
    }

    private func record(_ intent: AssetDirective?) -> Bool {
        do {
            try AssetDepot.decide(intent)
            decisionFailed = false
            return true
        } catch {
            decisionFailed = true
            return false
        }
    }

    private func showPause(_ snapshot: AssetDirective) {
        pausedAt = snapshot
        fraction = snapshot.fraction
        completedBytes = snapshot.bytes
        totalBytes = snapshot.total
        systemPaused = false
        state = .problem(.paused)
    }

    func pause() {
        guard case .running(let step, let done, let count) = state, step != .finishing,
              let job = operation else { return }
        let snapshot = AssetDirective(.paused, done: max(0, done), count: max(0, count),
                                      bytes: max(0, completedBytes), total: max(0, totalBytes), fraction: fraction)
        // Record the decision first. The actual resume position always comes
        // from the verified cursor or journal, never from this UI snapshot.
        guard record(snapshot) else { return }
        pausedAt = snapshot
        systemPaused = false
        backupFocused = false
        state = .pausing
        job.cancel()
    }

    func clear() {
        guard !AssetDepot.incremental else { return }
        switch state {
        case .ready, .running, .problem: break
        default: return
        }
        guard record(AssetDirective(.removing)) else { return }
        removeFiles(interactive: true)
    }

    func pauseClear() {
        guard case .clearing = state, let job = operation else { return }
        holdClear = true
        systemPaused = false
        state = .pausing
        job.cancel()
    }

    func resumeClear() {
        guard operation == nil, !AssetDepot.incremental else { return }
        switch state {
        case .clearPaused, .clearFailed: break
        default: return
        }
        do {
            guard let intent = try AssetDepot.directive(), intent.action == .removing else {
                throw AssetFault.invalid
            }
            guard record(AssetDirective(.removing, count: intent.count, total: intent.total)) else { return }
            removeFiles(interactive: true)
        } catch {
            state = .clearFailed(AssetFault.mapped(error))
        }
    }

    private func showClearPause(_ snapshot: AssetDirective) {
        pausedAt = snapshot
        completedBytes = snapshot.bytes
        totalBytes = snapshot.total
        fraction = snapshot.fraction
        systemPaused = snapshot.held != true
        state = .clearPaused
    }

    private func removeFiles(interactive: Bool) {
        guard !AssetDepot.incremental else { return }
        // Claim the foreground action immediately. The old writer is fenced
        // by its ticket and must finish before any directory can be retired.
        ticket &+= 1
        let id = ticket
        let previous = operation
        previous?.cancel()
        background.finish(success: false)
        backupFocused = false
        pausedAt = nil
        holdClear = false
        clearedFiles = 0
        systemPaused = false
        foregroundDuringRun = false
        language = SubtitleLanguage.appDefault() == .ja ? .ja : .zh
        completedBytes = 0
        totalBytes = 0
        fraction = 0
        state = .clearing(0, 0)
        operation = Task.detached(priority: .utility) {
            await previous?.value
            do {
                try Task.checkCancellation()
                try AssetDepot.clearPrepared { reading in
                    DispatchQueue.main.async { AssetProgress.shared.consumeRemoval(reading, id: id) }
                }
                await AssetProgress.shared.cleared(id, failure: nil)
            } catch {
                await AssetProgress.shared.cleared(id, failure: AssetFault.mapped(error))
            }
        }
        background.beginPreparation { [weak self] in self?.expire(id) }
        if interactive { requestBackground() }
    }

    private func consumeRemoval(_ reading: AssetReading, id: UInt64) {
        guard ticket == id, case .clearing = state, let job = operation, !job.isCancelled,
              reading.fraction >= fraction else { return }
        completedBytes = reading.written
        totalBytes = reading.bytes
        fraction = reading.fraction
        if reading.step == .removing { clearedFiles = reading.done }
        state = .clearing(reading.done, reading.files)
        report()
    }

    private func cleared(_ id: UInt64, failure: AssetFault?) {
        guard ticket == id, operation != nil else { return }
        operation = nil
        if failure == nil {
            fraction = 1
            completedBytes = totalBytes
            let title = language.ui("更新资源已清除", "更新用データを削除しました")
            background.report(completed: 10_000, total: 10_000, title: title, subtitle: "100%")
        }
        background.finish(success: failure == nil)
        guard let failure else {
            state = .disabled
            return
        }
        guard failure == .paused else {
            state = .clearFailed(failure)
            return
        }
        // Commit a pause after the sole writer has stopped. A late cancel
        // cannot overwrite a successful .disabled or a newly saved total.
        do {
            guard let intent = try AssetDepot.directive(), intent.action == .removing else {
                throw AssetFault.invalid
            }
            let done = min(intent.count, clearedFiles)
            let saved = AssetDirective(.removing, done: done, count: intent.count,
                                       bytes: totalBytes > 0 ? completedBytes : 0, total: intent.total,
                                       fraction: fraction, held: holdClear)
            if holdClear && !record(saved) {
                state = .clearFailed(.io(EIO))
                return
            }
            showClearPause(saved)
            if systemPaused, foregroundDuringRun, UIApplication.shared.applicationState == .active {
                removeFiles(interactive: false)
            }
        } catch {
            state = .clearFailed(AssetFault.mapped(error))
        }
    }

    func retry() {
        guard operation == nil else { return }
        switch state {
        case .disabled, .problem: break
        default: return
        }
        guard record(nil) else { return }
        start(interactive: true)
    }

    func selectBackup(_ selected: Bool) {
        switch state {
        case .running(let step, _, _) where step != .finishing:
            backupFocused = selected
        case .problem(.approval) where operation == nil:
            backupFocused = selected
        default: break
        }
    }

    func approve(_ offer: AssetCopyOffer) {
        guard state == .problem(.approval(offer)), operation == nil,
              UIApplication.shared.applicationState == .active else { return }
        start(interactive: true, approval: offer)
    }

    /// This is called from a button or the matching hardware action only.
    /// Raising the execution allowance never re-enqueues the filesystem work.
    func requestBackground() {
        guard operation != nil, mode == .automatic,
              UIApplication.shared.applicationState == .active else { return }
        switch state {
        case .running, .clearing: break
        default: return
        }
        let id = ticket
        let text = labels()
        background.begin(title: text.0, subtitle: text.1) { [weak self] in
            self?.expire(id)
        }
        report()
    }

    private func start(interactive: Bool, approval: AssetCopyOffer? = nil) {
        guard operation == nil else { return }
        backupFocused = false
        pausedAt = nil
        decisionFailed = false
        ticket &+= 1
        let id = ticket
        language = SubtitleLanguage.appDefault() == .ja ? .ja : .zh
        systemPaused = false
        foregroundDuringRun = false
        completedBytes = 0
        totalBytes = 0
        fraction = 0
        state = .running(.checking, 0, 0)
        let priority: TaskPriority = AssetDepot.incremental ? .userInitiated : .utility
        operation = Task.detached(priority: priority) {
            do {
                try AssetDepot.run(allowing: approval) { reading in
                    DispatchQueue.main.async {
                        AssetProgress.shared.consume(reading, id: id)
                    }
                }
                await AssetProgress.shared.finish(id, failure: nil)
            } catch {
                await AssetProgress.shared.finish(id, failure: AssetFault.mapped(error))
            }
        }
        background.beginPreparation { [weak self] in self?.expire(id) }
        if interactive { requestBackground() }
    }

    private func expire(_ id: UInt64) {
        guard id == ticket, let job = operation else { return }
        // A system expiration must not revive a manual pause.
        switch state {
        case .running, .clearing:
            systemPaused = true
            job.cancel()
        default: break
        }
    }

    private func consume(_ reading: AssetReading, id: UInt64) {
        guard ticket == id, case .running = state, let job = operation,
              !job.isCancelled, reading.fraction >= fraction else { return }
        completedBytes = reading.written
        totalBytes = reading.bytes
        fraction = reading.fraction
        state = .running(reading.step, reading.done, reading.files)
        report()
    }

    private func labels() -> (String, String) {
        if case .clearing(let done, let total) = state {
            let title = language.ui("清除更新资源", "更新用データを削除")
            let subtitle = total > 0 ? "\(Int(fraction * 100))% · \(done)/\(total)"
                : language.ui("已统计 \(done) 个文件", "\(done) ファイルを確認済み")
            return (title, subtitle)
        }
        let title = AssetDepot.incremental ? language.ui("更新游戏资源", "ゲームの更新")
                                          : language.ui("准备离线资源", "リソースの準備")
        guard case .running(let step, let done, let total) = state else { return (title, "") }
        let detail = total > 0 ? " · \(done)/\(total)" : ""
        return (title, "\(step.title(language)) \(Int(fraction * 100))%\(detail)")
    }

    private func report() {
        let text = labels()
        background.report(completed: Int(fraction * 10_000), total: 10_000, title: text.0, subtitle: text.1)
    }

    private func finish(_ id: UInt64, failure: AssetFault?) {
        guard ticket == id, operation != nil else { return }
        operation = nil
        if let pausedAt {
            background.finish(success: false)
            mode = .automatic
            showPause(pausedAt)
            return
        }
        if failure == .paused, systemPaused, foregroundDuringRun,
           UIApplication.shared.applicationState == .active {
            // expire() already closed the short assertion. start() consumes
            // this activation without resubmitting any user background task.
            start(interactive: false)
            return
        }
        if let failure {
            state = .problem(failure)
        } else {
            fraction = 1
            let done = language.ui("资源已就绪", "準備完了")
            background.report(completed: 10_000, total: 10_000, title: done, subtitle: "100%")
            state = .ready
        }
        background.finish(success: failure == nil)
        mode = .automatic
    }
}

/// An explicit integrity check persists independently from installation. The
/// active reader content is immutable. Full-edition preparation writes only to
/// the standby tree, and incremental readers are gated until commit.
@MainActor
final class AssetIntegrity: ObservableObject {
    enum Phase {
        case initial, idle, starting, running(AssetReading), stopping
        case interrupted, cancelled, failed(AssetFault), passed(Int, Int64)
    }
    static let shared = AssetIntegrity()
    @Published private(set) var phase: Phase = .initial
    @Published private(set) var mode: AssetBackgroundMode = .automatic
    private var job: Task<Void, Never>?
    private var serial: UInt64 = 0
    private var cancelRequested = false
    private var reactivated = false
    private let background = AssetBackground()
    private let cancelKey = "FairiesAssetsV1.check.cancelled"
    private var language = SubtitleLanguage.zh

    private init() {
        background.onChange = { [weak self] in
            guard let self else { return }
            self.mode = self.background.mode
        }
    }

    func foreground() {
        guard !AssetProgress.shared.blocksReader else { return }
        if job != nil {
            reactivated = true
            return
        }
        switch phase {
        case .initial, .interrupted: start(fresh:false)
        default: break
        }
    }

    func recheck() {
        guard job == nil, !AssetProgress.shared.blocksReader,
              UIApplication.shared.applicationState == .active else { return }
        start(fresh:true)
    }

    func cancel() {
        guard let job, !cancelRequested else { return }
        cancelRequested = true
        // A process kill between this tap and the final cursor write must
        // never start another check on the next launch.
        UserDefaults.standard.set(true, forKey:cancelKey)
        phase = .stopping
        job.cancel()
    }

    private func start(fresh: Bool) {
        guard job == nil else { return }
        serial &+= 1
        let id = serial
        language = SubtitleLanguage.appDefault() == .ja ? .ja : .zh
        reactivated = false
        cancelRequested = !fresh && UserDefaults.standard.bool(forKey:cancelKey)
        if fresh { UserDefaults.standard.removeObject(forKey:cancelKey) }
        phase = cancelRequested ? .stopping : .starting
        let discard = cancelRequested
        job = Task.detached(priority:.utility) {
            if discard {
                await AssetIntegrity.shared.finish(id, .success(.idle))
                return
            }
            do {
                let result = try AssetAudit.run(fresh:fresh) { value in
                    DispatchQueue.main.async { AssetIntegrity.shared.consume(id, value) }
                }
                await AssetIntegrity.shared.finish(id, .success(result))
            } catch {
                await AssetIntegrity.shared.finish(id, .failure(AssetFault.mapped(error)))
            }
        }
        if discard { return }
        let expire: @MainActor () -> Void = { [weak self] in
            guard let self, self.serial == id else { return }
            self.job?.cancel()
        }
        if fresh {
            background.begin(title:title, subtitle:language.ui("核对目录", "一覧を確認中"), expired:expire)
        } else {
            background.beginPreparation(expired:expire)
        }
    }

    private var title: String { language.ui("校验资源完整性", "リソースの整合性チェック") }

    private func consume(_ id: UInt64, _ reading: AssetReading) {
        guard serial == id, let job, !job.isCancelled else { return }
        phase = .running(reading)
        let label = language.ui("已检查", "確認済み")
        let text = "\(label) \(reading.done)/\(reading.files) · \(Int(reading.fraction * 100))%"
        background.report(completed:Int(reading.fraction * 10_000), total:10_000, title:title, subtitle:text)
    }

    private func finish(_ id: UInt64, _ result: Result<AssetAudit.Result, AssetFault>) {
        guard serial == id, job != nil else { return }
        job = nil
        if cancelRequested {
            background.finish(success:false)
            do {
                try AssetAudit.cancel()
                UserDefaults.standard.removeObject(forKey:cancelKey)
                phase = .cancelled
            } catch {
                phase = .failed(AssetFault.mapped(error))
            }
            return
        }
        switch result {
        case .success(.idle):
            phase = .idle
            background.finish(success:true)
        case .success(.passed(let files, let bytes)):
            background.report(completed:10_000, total:10_000, title:title, subtitle:language.ui("校验通过", "チェック完了"))
            phase = .passed(files,bytes)
            background.finish(success:true)
        case .failure(.paused):
            background.finish(success:false)
            phase = .interrupted
            if reactivated && UIApplication.shared.applicationState == .active { foreground() }
        case .failure(let fault):
            background.finish(success:false)
            phase = .failed(fault)
        }
    }
}

@MainActor
private struct AssetUpdateGate: View {
    @ObservedObject private var progress = AssetProgress.shared
    var body: some View {
        if progress.state == .ready {
            RootView().onAppear { AssetIntegrity.shared.foreground() }
        }
        else { AssetLaunchView() }
    }
}

@MainActor
struct AssetRoot: View {
    var body: some View {
        if AssetDepot.incremental {
            AssetUpdateGate()
        } else {
            RootView()
        }
    }
}
#endif
#endif
// End of offline resource modules.
