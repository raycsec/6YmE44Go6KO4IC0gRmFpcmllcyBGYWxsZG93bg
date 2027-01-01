#if os(iOS) && targetEnvironment(simulator)
import XCTest
import UIKit

/// Fresh temporary profiles and flat, synthetic colors only.
/// All buttons are reached through the UI. The tests use the existing generated atlas.
final class FairiesUITests: XCTestCase {
    // Only the affected methods emit public operation names. Other selectors
    // are represented by "other". Never emit app text or query descriptions.
    @MainActor private var lastAXMarker = ""
    // Navigation D1. Values are observed at existing XCTest reads only.
    // 9 means no sample. No label, app strings or paths are serialized.
    @MainActor private var d1Case=0
    @MainActor private var d1Start=0.0
    @MainActor private var d1Serial=0
    @MainActor private var d1Previous=[Int]()
    @MainActor private func beginD1() {
        let method=name
        d1Case=0
        d1Serial=0
        d1Previous=[]
        d1Start=ProcessInfo.processInfo.systemUptime
        if method.contains("testOriginalSettingsHelpAndSpeedViewer") { d1Case=1 }
        if method.contains("testShortTitleNeedsHorizontalScrollBothWays") { d1Case=2 }
        if method.contains("testThirdTitleAndReaderEdgesSurviveRotation") { d1Case=3 }
        if method.contains("testTitleFirstPictureTapRestoresBothRailsAndTextState") { d1Case=4 }
        d1(1,.landscapeLeft)
    }
    @MainActor private func d1(_ phase:Int,_ requested:UIDeviceOrientation?=nil,
                               _ actual:UIDeviceOrientation?=nil,_ tries:Int=0,_ stable:Int=0,
                               site:UInt = #line) {
        guard d1Case>0,d1Serial<768 else { return }
        let target=requested?.rawValue ?? 9
        let seen=actual?.rawValue ?? 9
        let key=[phase,Int(site),target,seen,stable]
        if key==d1Previous && tries>5 && tries%20 != 0 { return }
        d1Previous=key
        d1Serial+=1
        let elapsed=Int((ProcessInfo.processInfo.systemUptime-d1Start)*1000)
        print("NAV-D1",d1Case,d1Serial,phase,site,target,seen,tries,stable,elapsed)
    }
    @MainActor private func d1Step(_ phase:String,_ line:UInt) {
        guard d1Case>0 else { return }
        switch phase {
        case "launch": d1(10,site:line)
        case "settle": d1(11,site:line)
        case "window": d1(12,site:line)
        case "title-query": d1(13,site:line)
        case "geometry": d1(14,site:line)
        case "title": d1(15,site:line)
        case "ready": d1(30,site:line)
        case "unique": d1(31,site:line)
        case "touch": d1(32,site:line)
        case "absent": d1(34,site:line)
        case "list": d1(35,site:line)
        default: break
        }
    }

    @MainActor private func markAX(_ phase:String,_ id:String,_ line:UInt) {
        d1Step(phase,line)
        guard name.contains("testClassicDirectPanelsAndGroupReturn") || name.contains("testGenericChapterRouteReturnsToExactEntry") || name.contains("testGenericMenuRapidReentryAndEditorOwnership") ||
              name.contains("testFirstReaderFrameOpensMenuAndResumesAtSameLine") ||
              name.contains("testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots") ||
              name.contains("testBilingualChoiceRowsStaySeparatedAndDoNotLeakIntoEnd") ||
              name.contains("testOriginalNestedHelpAndOpacityKeepsParent") ||
              name.contains("testSaveCommentSingleKeysBurstAndReopen") ||
              name.contains("testSettingsInsertZoomReturnsToSameTabAndReadingLine") ||
              name.contains("testShortTitleNeedsHorizontalScrollBothWays") else { return }
        let ids:Set<String> = [
            "other","start","resume","load","pick-page","quick-save","quick-load","cancel","finish-session","settings-tab-6","confirm-all",
            "settings","settings-tab-0","chapters","album","manage",
            "update-pack","panel-done","title-picture","next-line","reader-menu",
            "menu-tab-1","menu-tab-2","menu-tab-3","return-home","confirm",
            "menu-saves","menu-load","switch-slots","game-settings","menu-gallery",
            "gallery-count","menu-history","current-transcript","menu-library","chapter-search",
            "menu-speakers","settings-tab-3","menu-chronicle","classic-save","next-page",
            "save-19","save-and-stay","saved-pictures","saved-picture-19","view-slot-image",
            "saved-frame-close","saved-frame-original","saved-frame-export","slot-comment-field","saved-frame-hide",
            "saved-frame-text","saved-frame-label","saved-frame-sheet"
        ]
        let marker="NAV-AX "+phase+" "+(ids.contains(id) ? id:"other")+" "+String(line)
        if marker != lastAXMarker {
            lastAXMarker=marker
            print(marker)
        }
    }

    override func setUp() {
        super.setUp()
        addTeardownBlock {
            await MainActor.run {
                let app=XCUIApplication()
                if app.state != .notRunning {app.terminate()}
                XCTAssertTrue(app.wait(for:.notRunning,timeout:10))
            }
        }
    }
    @MainActor private func fixture(_ flag: String?, extra: [String] = [], run: @MainActor (XCUIApplication) -> Void) {
        continueAfterFailure = false
        beginD1()
        let launch = XCUIApplication()
        let device = XCUIDevice.shared
        let previous = device.orientation
        d1(2,.landscapeLeft,previous)
        defer {
            d1(90)
            if launch.state != .notRunning { launch.terminate() }
            XCTAssertTrue(launch.wait(for:.notRunning,timeout:12))
            let finalDirection=device.orientation
            d1(91,previous,finalDirection)
            if previous != finalDirection && (previous.isPortrait || previous.isLandscape) {
                d1(92,previous)
                device.orientation = previous
                d1(93,previous)
            }
        }
        launch.launchArguments = ["-SessionCheck"] + (flag.map { [$0] } ?? []) +
                              ["-AppleLanguages", "(zh-Hans)",
                               "-AppleLocale", "zh_CN", "-SpeechLocalMandarin", "NO"] + extra
        launch.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        let initialDirection=device.orientation
        d1(3,.landscapeLeft,initialDirection)
        if initialDirection != .landscapeLeft {
            d1(4,.landscapeLeft)
            device.orientation = .landscapeLeft
            d1(5,.landscapeLeft)
            var tries=0
            eventually("initial landscape") {
                tries+=1
                let seen=device.orientation
                self.d1(6,.landscapeLeft,seen,tries)
                return seen == .landscapeLeft
            }
        }
        markAX("launch","start",#line)
        launch.launch()
        d1(7)
        XCTAssertTrue(launch.wait(for:.runningForeground,timeout:25))
        // A preceding method might have rotated then terminated its scene.
        // Get a fresh AX proxy after foreground entry. Let the scene settle
        // before traversing buttons. Never launch a second time.
        let app=XCUIApplication()
        d1(8)
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        markAX("settle","start",#line)
        RunLoop.current.run(until:Date().addingTimeInterval(UIDevice.current.userInterfaceIdiom == .pad ? 0.9:0.3))
        guard app.state == .runningForeground else { XCTFail("Lost foreground before window query"); return }
        markAX("window","start",#line)
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout:16))
        markAX("title-query","start",#line)
        XCTAssertTrue(padTitle136(app))
        markAX("geometry","start",#line)
        var previousWindow:CGRect?
        var nextGeometry=0.0
        eventually("stable launch window",seconds:10,observations:2) {
            guard ProcessInfo.processInfo.systemUptime>=nextGeometry else { return false }
            defer { nextGeometry=ProcessInfo.processInfo.systemUptime+0.4 }
            guard let window=WindowGate.sample(app,"start") else { previousWindow=nil;return false }
            let frame=window.frame
            guard !frame.isEmpty,frame.width>=frame.height,
                  [frame.minX,frame.minY,frame.width,frame.height].allSatisfy({$0.isFinite})
            else { previousWindow=nil; return false }
            defer { previousWindow=frame }
            return previousWindow==frame
        }
        // The startup surface and the selected title can expose different
        // elements at the same identifier. Wait for two real landscape frames.
        markAX("title","start",#line)
        var previousTitle:CGRect?
        var titleBounds:CGRect?
        eventually("stable title",seconds:40,failure:{self.detail("start",app,#line)}) {
            let buttons=app.buttons.matching(identifier:"start")
            guard let window=WindowGate.sample(app,"start") else { previousTitle=nil; return false }
            let bounds=window.frame
            guard bounds.width>=bounds.height,buttons.count==1 else { previousTitle=nil; return false }
            let start=buttons.firstMatch
            guard start.exists,start.isEnabled,start.isHittable else { previousTitle=nil; return false }
            let frame=start.frame
            guard !frame.isEmpty,bounds.contains(frame),window.window.frame==bounds
            else { previousTitle=nil;return false }
            defer { previousTitle=frame; titleBounds=bounds }
            return previousTitle == frame && titleBounds==bounds
        }
        d1(16)
        run(app)
        d1(17)
    }

    @MainActor private func node(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    // Failures carry only known identifiers, state and geometry. No labels,
    // typed values, accessibility dumps, screenshots or device paths.
    @MainActor private func detail(_ id:String,_ app:XCUIApplication,_ line:UInt) -> String {
        let matches=app.descendants(matching:.any).matching(identifier:id)
        let count=matches.count
        var sensor="", result="line \(line) \(id) n=\(count) b=\(app.buttons.matching(identifier:id).count)"
        for index in 0..<min(2,count) {
            let element=matches.element(boundBy:index)
            guard element.exists else { continue }
            let rect=element.frame
            let shape=[rect.minX,rect.minY,rect.width,rect.height].map { value in
                value.isFinite && abs(value) < 50000 ? String(Int(value.rounded())):"?"
            }.joined(separator:",")
            result += " t\(element.elementType.rawValue)[\(shape)]"
            result += element.isEnabled ? "e":"-"
            result += element.isHittable ? "h":"-"
            result += element.isSelected ? "s":"-"; sensor += entryObservation(id,element)
        }
        let active=["reader-menu","menu-actions","start","panel-done","sheet-back",
                    "title-picture","test-column","gallery-jump-field","guide-close"]
        let landmarks=active.enumerated().compactMap { offset,key in
            self.node(key,app).exists ? String(offset):nil
        }.joined()
        return result+" w\(app.windows.count) k\(app.keyboards.count) a\(app.alerts.count) ui"+landmarks+sensor
    }

    @MainActor private func eventually(_ what: String, seconds: TimeInterval = 18,
                                       observations:Int=1,
                                       failure:(@MainActor () -> String)?=nil,
                                       _ check: @MainActor () -> Bool) {
        let began=ProcessInfo.processInfo.systemUptime
        var attempts=0
        repeat {
            attempts += 1
            if check() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        } while attempts < observations || ProcessInfo.processInfo.systemUptime < began+seconds
        let elapsed=Int(ProcessInfo.processInfo.systemUptime-began)
        d1(96,nil,nil,attempts)
        XCTFail("Missing transition: " + what + " [\(attempts) checks in \(elapsed)s] " + (failure?() ?? ""))
    }

    // UIBarButtonItem may expose its non-button host and the one UIButton
    // under the same identifier on iOS 26. Accept only this exact shape.
    // Any other duplicate, especially a second active button, is a failure.
    @MainActor private func uniqueTarget(_ id:String,_ app:XCUIApplication,
                                         item:XCUIElement,line:UInt)->XCUIElement {
        let matches=app.descendants(matching:.any).matching(identifier:id)
        let count=matches.count
        if count==1 { return item }
        if count==2, id=="sheet-back" || id=="panel-done" {
            let buttons=app.buttons.matching(identifier:id)
            let wrappers=app.otherElements.matching(identifier:id)
            let toolbar=app.navigationBars.buttons.matching(identifier:id)
            if buttons.count==1,wrappers.count==1,toolbar.count==1 {
                let single=buttons.firstMatch, rect=single.frame
                if !rect.isEmpty,rect==wrappers.firstMatch.frame,rect==toolbar.firstMatch.frame {
                    return single }
            }
        }
        XCTFail("Nonunique control "+detail(id,app,line))
        return item
    }

    @MainActor @discardableResult
    private func reachable(_ id: String, _ app: XCUIApplication,
                           enabled: Bool = true,line:UInt = #line) -> XCUIElement {
        markAX("ready",id,line)
        let title=id=="settings" || id=="start"
        let toolbarControl=id=="sheet-back" || id=="panel-done"
        var element=toolbarControl ? app.buttons.matching(identifier:id).firstMatch : node(id,app)
        var previous:CGRect?, initial=true
        eventually(id,seconds:title ? 28:18,observations:2,failure:{self.detail(id,app,line)}) {
            self.markAX("hit",id,line)
            if !initial { element=toolbarControl ? app.buttons.matching(identifier:id).firstMatch : self.node(id,app) }
            initial=false
            guard element.exists,element.isEnabled==enabled,element.isHittable || !enabled
            else { previous=nil; return false }
            guard title else { return true }
            let buttons=app.buttons.matching(identifier:id)
            guard app.state == .runningForeground,buttons.count==1 else { previous=nil; return false }
            let button=buttons.firstMatch
            guard button.exists,button.isEnabled==enabled,button.isHittable || !enabled
            else { previous=nil; return false }
            let frame=button.frame
            guard !frame.isEmpty && previous==frame else {previous=frame;return false}
            guard let owner=WindowGate.sample(app,id),owner.frame.contains(frame) else {previous=nil;return false}
            element=button
            return true
        }
        markAX("unique",id,line)
        element=uniqueTarget(id,app,item:element,line:line)
        XCTAssertFalse(element.frame.isEmpty)
        return element
    }

    @MainActor private func tap(_ id: String, _ app: XCUIApplication,line:UInt = #line, marker:Int=0) {
        let target=reachable(id, app,line:line)
        markAX("touch",id,line); if marker != 0 { print("NAV-TEN46",marker) }
        target.tap()
        d1(33,site:line)
        if id.hasPrefix("menu-tab-") {
            eventually("selected "+id,failure:{self.detail(id,app,line)}) {
                let active=self.node(id,app)
                return active.exists && active.isSelected && self.node("menu-actions",app).exists
            }
        }
    }

    @MainActor private func absent(_ id: String, _ app: XCUIApplication,line:UInt = #line) {
        markAX("absent",id,line)
        var misses = 0
        eventually("dismiss " + id,seconds:25,observations:4,failure:{self.detail(id,app,line)}) {
            misses = self.node(id, app).exists ? 0 : misses + 1
            return misses >= 3
        }
    }

    @MainActor private func rotate(_ orientation: UIDeviceOrientation,
                                   _ app: XCUIApplication,near id:String) {
        d1(20,orientation)
        XCUIDevice.shared.orientation = orientation
        d1(21,orientation)
        var tries=0
        var atTarget=false
        var stable = 0
        var lastFrame = CGRect.null
        eventually("landscape direction and stable host",seconds:28,observations:5) {
            tries+=1
            let seen=XCUIDevice.shared.orientation
            guard seen == orientation else {
                self.d1(22,orientation,seen,tries)
                atTarget=false
                stable = 0; lastFrame = .null; return false
            }
            if !atTarget { self.d1(23,orientation,seen,tries); atTarget=true }
            guard let window=WindowGate.sample(app,id) else {
                self.d1(24,orientation,seen,tries)
                stable = 0; lastFrame = .null; return false
            }
            let sampled=window.frame
            guard sampled.height>0,sampled.width>=sampled.height,window.window.frame==sampled
            else {
                self.d1(25,orientation,seen,tries)
                stable=0;lastFrame = .null;return false
            }
            stable = sampled == lastFrame ? stable + 1 : 0
            lastFrame = sampled
            self.d1(26,orientation,seen,tries,stable)
            return stable >= 4
        }
    }

    @MainActor private func foregroundAgain(_ app: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        eventually("background") {
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    @MainActor private func centerTap(_ app: XCUIApplication,near id:String) {
        var prior:CGRect?
        eventually("stable input window "+id,seconds:16,observations:2) {
            WindowGate.restore(app,id,prior:&prior)
        }
    }

    @MainActor private func revealInMenu(_ id: String, _ app: XCUIApplication,
                                          in area: String = "menu-actions",line:UInt = #line) {
        markAX("list",id,line)
        XCTAssertTrue(node(area,app).waitForExistence(timeout:8),detail(area,app,line))
        for _ in 0..<7 {
            // Selecting a group replaces the ScrollView and invalidates the
            // old accessibility snapshot. Query the real scroll host anew.
            markAX("locate",id,line)
            let scroll=app.scrollViews.matching(identifier:area).firstMatch
            let region=scroll.exists ? scroll:node(area,app)
            let button=node(id,app)
            guard region.exists else { break }
            guard let owner=WindowGate.sample(app,area) else { XCTFail("No menu owner "+area);return }
            let bounds=region.frame.intersection(owner.frame)
            guard !bounds.isEmpty else { XCTFail("Clipped menu "+area);return }
            let rect=button.exists ? button.frame:nil
            if let rect,bounds.insetBy(dx:-1,dy:-1).contains(rect) {
                tap(id,app,line:line)
                return
            } else if let rect,rect.minY < bounds.minY {
                region.swipeDown()
            } else { region.swipeUp() }
        }
        XCTFail("Menu: " + detail(id,app,line) + " " + detail(area,app,line))
    }

    @MainActor func testAboutKeepsTextChoiceAcrossRotationButNotNextVisit() {
        fixture(nil) { app in
            tap("start", app)
            tap("reader-menu", app)
            tap("menu-tab-3", app)
            revealInMenu("menu-help", app)
            for direction in [UIDeviceOrientation.landscapeRight, .landscapeLeft] {
                tap("help-about", app)
                XCTAssertTrue(node("about-name", app).waitForExistence(timeout: 8),
                              "orientation "+String(direction.rawValue)+" "+detail("about-name",app,#line)+" | " +
                              detail("about-picture",app,#line)+" | "+detail("about-back",app,#line))
                reachable("about-export", app)
                tap("about-text", app)
                absent("about-name", app)
                reachable("about-back", app)
                tap("about-hide", app)
                absent("about-back", app)
                rotate(direction, app,near:"about-picture")
                centerTap(app,near:"about-picture")
                reachable("about-back", app)
                absent("about-name", app)
                tap("about-back", app)
                reachable("help-about", app)
                absent("about-export", app)
            }
            tap("help-done", app)
            XCTAssertTrue(reachable("menu-tab-3", app).isSelected,detail("menu-tab-3",app,#line))
        }
    }

    @MainActor func testManualCanRestoreRailsWhileZoomedAndExitOneLevel() {
        fixture(nil) { app in
            tap("show-guide", app)
            for _ in 0..<2 {
                tap("guide-switch", app)
                let sheet = node("guide-sheet", app)
                XCTAssertTrue(sheet.waitForExistence(timeout: 8))
                assertDock(app,picture:"guide-sheet",
                           controls:["guide-close","guide-switch","guide-export","guide-text","guide-hide"],aspect:2)
                let source=sampleScreen(app,near:"guide-sheet")
                tap("guide-text",app)
                assertChanged(source,sampleScreen(app,near:"guide-sheet"),"manual switched to its verified background")
                tap("guide-text",app)
                assertSame(source,sampleScreen(app,near:"guide-sheet"),"manual restored the same page")
                sheet.doubleTap()
                eventually("zoomed") { (sheet.value as? String) == "300%" }
                reachable("guide-close", app)
                reachable("guide-export", app)
                tap("guide-hide", app)
                absent("guide-close", app)
                centerTap(app,near:"guide-sheet")
                reachable("guide-switch", app)
                eventually("retained zoom") { sheet.exists && (sheet.value as? String) == "300%" }
                tap("guide-switch", app)
                absent("guide-sheet", app)
                absent("guide-export", app)
                reachable("guide-close", app)
            }
            tap("guide-close", app)
            reachable("show-guide", app)
        }
    }

    @MainActor func testLockedGalleryCannotExportAfterDraftCancelAndReveal() {
        fixture("-GalleryNavigation") { app in
            tap("start", app)
            tap("reader-menu", app)
            revealInMenu("return-home", app)
            tap("confirm", app)
            tap("chapters", app)
            tap("album", app)
            tap("gallery-item-0", app)
            reachable("gallery-export", app)
            let initial = reachable("gallery-index", app).label
            XCTAssertEqual(initial, "1 / 2")
            for invalid in ["0","99999999999999999999"] {
                tap("gallery-index", app)
                let input = reachable("gallery-jump-field", app)
                input.tap()
                input.typeText(invalid)
                eventually("complete draft") { (input.value as? String) == invalid }
                reachable("gallery-jump-go", app, enabled: false)
                absent("gallery-export", app)
                tap("gallery-jump-cancel", app)
                XCTAssertEqual(reachable("gallery-index", app).label, initial)
            }
            tap("gallery-index", app)
            let input = reachable("gallery-jump-field", app)
            reachable("gallery-jump-go",app,enabled:false)
            input.tap()
            input.typeText("２")
            tap("gallery-jump-go", app)
            eventually("locked page") { self.node("gallery-index", app).label == "2 / 2" }
            let locked = reachable("gallery-index", app).label
            for direction in [UIDeviceOrientation.landscapeRight, .landscapeLeft] {
                reachable("gallery-export", app, enabled: false)
                reachable("gallery-prev", app)
                tap("gallery-hide-text", app)
                absent("gallery-index", app)
                rotate(direction, app,near:"gallery-viewer")
                centerTap(app,near:"gallery-viewer")
                XCTAssertEqual(reachable("gallery-index", app).label, locked)
                reachable("gallery-export", app, enabled: false)
            }
            tap("gallery-prev", app)
            reachable("gallery-export", app)
            XCTAssertEqual(reachable("gallery-index", app).label, initial)
            // A zoomed drag belongs to the image, never to the page switcher.
            tap("gallery-inspect",app)
            zoom("gallery-focus",240,app)
            let plate=node("gallery-focus-original",app)
            XCTAssertTrue(plate.waitForExistence(timeout:8))
            plate.swipeLeft()
            XCTAssertEqual(reachable("gallery-index",app).label,initial)
            zoom("gallery-focus",240,app)
            plate.doubleTap()
            checkFit("gallery-focus",in:app)
            plate.doubleTap()
            zoom("gallery-focus",300,app)
            tap("gallery-hide-text",app)
            absent("gallery-index",app)
            absent("gallery-export",app)
            zoom("gallery-focus",300,app)
            XCTAssertTrue(WindowGate.elementTap(app,"gallery-focus-original",plate,0.5,0.5))
            XCTAssertEqual(reachable("gallery-index",app).label,initial)
            zoom("gallery-focus",300,app)
            tap("gallery-close",app)
            absent("gallery-focus-original",app)
            XCTAssertEqual(reachable("gallery-index",app).label,initial)
            reachable("gallery-export",app)
            tap("gallery-close", app)
            reachable("gallery-item-0", app)
            reachable("gallery-locked-2", app, enabled: false)
        }
    }

    @MainActor private func advanceToDecision(_ app: XCUIApplication) {
        for _ in 0..<14 {
            if node("choice-hide", app).waitForExistence(timeout: 0.6) { return }
            let next = node("next-line", app)
            eventually("decision or next") {
                self.node("choice-hide", app).exists || (next.exists && next.isHittable && next.isEnabled)
            }
            if node("choice-hide", app).exists { return }
            next.tap()
        }
        XCTFail("No decision reached in the neutral story")
    }

    @MainActor func testBilingualChoiceRowsStaySeparatedAndDoNotLeakIntoEnd() {
        fixture(nil) { app in
            tap("settings", app)
            tap("settings-tab-1", app)
            revealInMenu("settings-language-both", app, in: "subtitle-controls")
            eventually("bilingual selected") { self.node("settings-language-both", app).isSelected }
            tap("panel-done", app)
            tap("start", app)
            advanceToDecision(app)
            let first = node("choice-prompt-primary", app)
            let second = node("choice-prompt-secondary", app)
            for direction in [UIDeviceOrientation.landscapeRight, .landscapeLeft] {
                rotate(direction, app,near:"choice-prompt-primary")
                let hide=reachable("choice-hide",app)
                let export=reachable("choice-export",app)
                let answer=reachable("choice-0",app)
                eventually("two nonempty distinct rows",seconds:25,failure:{
                    self.detail("choice-prompt-primary",app,#line) + " " +
                        self.detail("choice-prompt-secondary",app,#line)
                }) {
                    first.exists && second.exists && !first.label.isEmpty &&
                    !second.label.isEmpty && first.label != second.label &&
                    Self.logicalOrder(hide:hide.frame,export:export.frame,primary:first.frame,
                                      secondary:second.frame,answer:answer.frame)
                }
                reachable("choice-0", app)
                let leading = first.label
                let trailing = second.label
                XCTAssertEqual(leading,"请选择观测塔。")
                XCTAssertEqual(trailing,"観測塔を選んでください。")
                tap("choice-hide", app)
                absent("choice-prompt-primary", app)
                absent("choice-prompt-secondary", app)
                absent("choice-0", app)
                centerTap(app,near:"scene-surface")
                reachable("choice-hide", app)
                eventually("unchanged decision") {
                    first.exists && second.exists && first.label == leading &&
                    second.label == trailing && self.node("choice-0", app).exists
                }
            }
            revealInMenu("choice-0", app, in: "decision-scroll")
            absent("choice-0", app)
            reachable("next-line", app)
            advanceToDecision(app)
            let title = node("ending-scene-title", app)
            eventually("end card title") { title.exists && !title.label.isEmpty }
            absent("choice-0", app)
            absent("choice-prompt-secondary", app)
            let endLabel = title.label
            tap("choice-hide", app)
            absent("ending-scene-title", app)
            centerTap(app,near:"scene-surface")
            eventually("restored end card") { title.exists && title.label == endLabel }
            absent("choice-0", app)
            revealInMenu("ending-directory", app, in: "decision-scroll")
            XCTAssertTrue(node("chapter-list", app).waitForExistence(timeout: 8))
            tap("panel-done", app)
            eventually("same end after directory") { title.exists && title.label == endLabel }
            absent("choice-0", app)
            revealInMenu("ending-title", app, in: "decision-scroll")
            reachable("start", app)
            absent("resume", app)
        }
    }


    // Enable this additional test only with the simulator fault hook in the debug application.
    @MainActor func testFailedManualRestoresWithoutDismissOrExtraPageAdvance() {
        fixture(nil, extra: ["-RetryNavigationGuide"]) { app in
            tap("show-guide", app)
            tap("guide-switch", app)
            reachable("guide-retry", app)
            absent("guide-sheet", app)
            absent("guide-export", app)
            reachable("guide-text", app, enabled: false)
            reachable("guide-close", app)
            tap("guide-retry", app)
            XCTAssertTrue(node("guide-sheet", app).waitForExistence(timeout: 10))
            absent("guide-retry", app)
            reachable("guide-text", app)
            reachable("guide-export", app)
            tap("guide-switch", app)
            absent("guide-sheet", app)
            tap("guide-switch", app)
            XCTAssertTrue(node("guide-sheet", app).waitForExistence(timeout: 8))
            absent("guide-retry", app)
            tap("guide-close", app)
            reachable("start", app)
        }
        for mode in ["-UnmappedNavigationGuide","-RetryNavigationPlate"] {
            fixture(nil,extra:[mode]) { app in
                tap("show-guide",app)
                tap("guide-switch",app)
                reachable("guide-original-export",app)
                let sheet=reachable("guide-sheet",app)
                XCTAssertTrue(sheet.label.contains("原文"),"flat manual must announce original text")
                absent("guide-text",app)
                absent("guide-export",app)
                let fallback=mode=="-RetryNavigationPlate"
                assertDock(app,picture:"guide-sheet",
                           controls:["guide-close","guide-switch","guide-original-export","guide-hide"] +
                               (fallback ? ["guide-retry"]:[]),aspect:2)
                tap("guide-hide",app)
                absent("guide-close",app)
                centerTap(app,near:"guide-sheet")
                reachable("guide-original-export",app)
                if fallback {
                    tap("guide-retry",app)
                    reachable("guide-export",app)
                    absent("guide-retry",app)
                    absent("guide-original-export",app)
                    reachable("guide-text",app)
                    XCTAssertFalse(reachable("guide-sheet",app).label.contains("原文"))
                } else { absent("guide-retry",app) }
                tap("guide-switch",app)
                absent("guide-sheet",app)
                tap("guide-close",app)
                reachable("show-guide",app)
            }
        }
    }
    @MainActor func testFirstReaderFrameOpensMenuAndResumesAtSameLine() {
        fixture(nil) { app in
            absent("resume", app)
            tap("start", app)
            let first = reachable("next-line", app).label
            XCTAssertTrue(first.contains("清晨到站"))
            let original=sampleScreen(app,near:"next-line")
            tap("reader-menu", app)
            reachable("menu-tab-1",app)
            let menu=sampleScreen(app,near:"menu-tab-1")
            assertChanged(original,menu,"first frame menu")
            tap("menu-tab-1",app)
            revealInMenu("return-home", app)
            tap("confirm", app)
            reachable("start", app)
            absent("reader-menu", app)
            tap("resume", app)
            XCTAssertEqual(reachable("next-line", app).label, first)
            assertChanged(menu,sampleScreen(app,near:"next-line"),"return to original line")
            reachable("reader-menu", app)
            absent("start", app)
        }
    }

    @MainActor private func checkArtworkSource(_ prefix:String,_ app:XCUIApplication) {
        let source=prefix+"-source", text=prefix+"-text"
        let before=reachable(source,app).label
        let initial=reachable(text,app).label
        XCTAssertFalse(before.isEmpty)
        XCTAssertFalse(initial.isEmpty)
        tap(source,app)
        XCTAssertNotEqual(reachable(source,app).label,before)
        XCTAssertEqual(reachable(text,app,enabled:false).label,initial)
        tap(source,app)
        XCTAssertEqual(reachable(source,app).label,before)
        XCTAssertEqual(reachable(text,app).label,initial)
    }

    @MainActor func testTitleFirstPictureTapRestoresBothRailsAndTextState() {
        fixture(nil, extra:["-TitleNavigation"]) { app in
            let tools=["start","load","settings","chapters","manage","show-guide","title-export","title-source","title-text","title-hide"]
            d1(70)
            assertDock(app,picture:"title-picture",controls:tools)
            d1(71)
            let before=sampleScreen(app,near:"title-picture")
            tap("title-picture", app)
            absent("start", app)
            absent("manage", app)
            d1(72)
            let hidden=sampleScreen(app,near:"title-picture")
            assertChanged(before,hidden,"title controls hidden")
            tap("title-picture", app)
            reachable("start", app)
            reachable("manage", app)
            reachable("title-export", app)
            d1(70)
            assertDock(app,picture:"title-picture",controls:tools)
            d1(73)
            let restored=sampleScreen(app,near:"title-picture")
            assertChanged(hidden,restored,"title controls restored")
            assertSame(before,restored,"title restoration")
            d1(74)
            checkArtworkSource("title",app)
            let original = reachable("title-text", app).label
            XCTAssertFalse(original.isEmpty)
            tap("title-text", app)
            eventually("title text changed") { self.node("title-text", app).label != original }
            let changed = reachable("title-text", app).label
            XCTAssertFalse(changed.isEmpty)
            tap("title-hide", app)
            absent("title-export", app)
            absent("start", app)
            d1(75)
            rotate(.landscapeRight, app,near:"title-picture")
            tap("title-picture", app)
            XCTAssertEqual(reachable("title-text", app).label, changed)
            tap("title-text", app)
            eventually("title reset") { self.node("title-text", app).label == original }
            tap("show-guide", app)
            tap("guide-close", app)
            reachable("title-export", app)
            reachable("start", app)
        }
    }

    @MainActor func testLaunchChoiceCancelResetThenConfirm() {
        fixture(nil, extra:["-TitleNavigation","-SelectorNavigation"]) { app in
            // Reach each end normally. The south branch cannot open the selector.
            for answer in [1,0] {
                tap("start",app)
                reachable("reader-menu",app)
                absent("launch-picture",app)
                advanceToDecision(app)
                revealInMenu("choice-"+String(answer),app,in:"decision-scroll")
                reachable("next-line",app)
                advanceToDecision(app)
                revealInMenu("ending-title",app,in:"decision-scroll")
                reachable("start",app)
            }
            tap("start", app)
            XCTAssertTrue(reachable("launch-option-0", app).isSelected)
            reachable("launch-confirm", app)
            assertDock(app,picture:"launch-picture",controls:["launch-option-0","launch-option-1","launch-option-2",
                       "launch-option-3","launch-confirm","launch-cancel","launch-export","launch-source","launch-text","launch-hide"])
            absent("reader-menu", app)
            for i in [1,2,3,3] {
                let id = "launch-option-\(i)"
                tap(id, app)
                eventually("exclusive selection") {
                    (0..<4).allSatisfy { j in
                        let item = self.node("launch-option-\(j)", app)
                        return item.exists && item.isSelected == (i == j)
                    }
                }
                reachable("launch-confirm", app)
                reachable("launch-export", app)
                XCTAssertEqual(reachable("launch-picture", app).label, "Test \(i)")
            }
            checkArtworkSource("launch",app)
            let original = reachable("launch-text", app).label
            XCTAssertFalse(original.isEmpty)
            tap("launch-text", app)
            eventually("selection text") { self.node("launch-text", app).label != original }
            tap("launch-hide", app)
            absent("launch-confirm", app)
            absent("launch-option-3", app)
            tap("launch-picture", app)
            XCTAssertTrue(reachable("launch-option-3", app).isSelected)
            let changed = reachable("launch-text", app).label
            XCTAssertFalse(changed.isEmpty)
            XCTAssertNotEqual(changed, original)
            tap("launch-cancel", app)
            reachable("title-picture", app)
            absent("launch-confirm", app)
            absent("resume", app)
            tap("start", app)
            XCTAssertTrue(reachable("launch-option-0", app).isSelected)
            tap("launch-option-2", app)
            eventually("selection 2") { self.node("launch-option-2", app).isSelected }
            tap("launch-confirm", app)
            reachable("reader-menu", app)
            reachable("next-line", app)
            absent("launch-picture", app)
        }
    }

    @MainActor func testShortTitleNeedsHorizontalScrollBothWays() {
        fixture(nil, extra:["-TitleNavigation","-ShortNavigation"]) { app in
            d1(50)
            let rail = node("test-row", app)
            XCTAssertTrue(rail.waitForExistence(timeout: 8),detail("test-row",app,#line))
            XCTAssertEqual(app.descendants(matching:.any).matching(identifier:"test-row").count, 1)
            XCTAssertEqual(rail.frame.width,196,accuracy:2)
            XCTAssertEqual(rail.frame.height,48,accuracy:2)
            let start = reachable("start", app)
            let last = node("title-hide", app)
            XCTAssertFalse(last.exists && last.isHittable)
            XCTAssertTrue(rail.frame.contains(start.frame))
            d1(51)
            let x = start.frame.midX
            d1(52)
            rail.swipeLeft()
            d1(53)
            eventually("left displacement") { !start.exists || start.frame.midX < x - 15 }
            for _ in 0..<10 {
                if last.exists && last.isHittable && rail.frame.contains(last.frame) { break }
                d1(52)
                rail.swipeLeft()
            }
            XCTAssertTrue(rail.frame.contains(reachable("title-hide", app).frame))
            XCTAssertFalse(start.exists && start.isHittable)
            tap("title-hide", app)
            absent("test-row", app)
            let picture = reachable("title-picture", app)
            XCTAssertLessThanOrEqual(picture.frame.height,106)
            d1(54)
            picture.tap()
            d1(55)
            XCTAssertTrue(rail.waitForExistence(timeout:8))
            for _ in 0..<10 {
                if last.exists && last.isHittable && rail.frame.contains(last.frame) { break }
                d1(52)
                rail.swipeLeft()
            }
            XCTAssertTrue(rail.frame.contains(reachable("title-hide", app).frame))
            XCTAssertFalse(start.exists && start.isHittable)
            for _ in 0..<10 {
                if start.exists && start.isHittable && rail.frame.contains(start.frame) { break }
                d1(56)
                rail.swipeRight()
            }
            XCTAssertTrue(rail.frame.contains(reachable("start", app).frame))
            tap("start", app)
            reachable("reader-menu", app)
            absent("test-row", app)
        }
    }
    // iPad can lock its system window while LandscapeHost rotates the game
    // through 180 degrees inside that window. Derive the reading direction
    // from the two toolbar controls, independently of the text under test.
    private static func logicalOrder(hide:CGRect,export:CGRect,primary:CGRect,
                                     secondary:CGRect,answer:CGRect)->Bool {
        guard [hide,export,primary,secondary,answer].allSatisfy({!$0.isEmpty}),
              abs(hide.midY-export.midY)<1.5 else { return false }
        if hide.maxX <= export.minX+0.5 {
            return max(hide.maxY,export.maxY)<=primary.minY+0.5 &&
                   primary.maxY<=secondary.minY+0.5 && secondary.maxY<=answer.minY+0.5
        }
        guard export.maxX<=hide.minX+0.5 else { return false }
        return min(hide.minY,export.minY)>=primary.maxY-0.5 &&
               primary.minY>=secondary.maxY-0.5 && secondary.minY>=answer.maxY-0.5
    }
    /// The screenshot is used in memory only. Compare a tiny luminance grid
    /// instead of persisting an XCUI attachment, paths or screen contents.
    @MainActor private func sampleScreen(_ app:XCUIApplication,near id:String,region:XCUIElement?=nil,sourceLine:UInt=#line) -> [UInt8] {
        guard let snapshot=WindowGate.sample(app,id) else { XCTFail("No sample owner "+id);return [] }
        let window=snapshot.window, fixed=snapshot.frame
        let width=96, height=48
        var bytes=[UInt8](repeating:0,count:width*height)
        let shot=PlateShot32.capture(window,fixed,id,region)
        guard WindowGate.sample(app,id)?.frame==fixed,window.frame==fixed else {
            XCTFail("Sample window changed "+id);return []
        }
        XCTAssertGreaterThan(shot.windowSize.width,shot.windowSize.height,"line \(sourceLine)")
        guard let pixels=shot.cgImage else { XCTFail("Missing rendered image line \(sourceLine)"); return [] }
        bytes.withUnsafeMutableBytes { raw in
            guard let ctx=CGContext(data:raw.baseAddress,width:width,height:height,bitsPerComponent:8,
                 bytesPerRow:width,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue)
                else { XCTFail("Missing grayscale context");return }
            ctx.interpolationQuality = .high
            shot.draw(ctx,pixels,CGRect(x:0,y:0,width:width,height:height))
        }
        let range=Int(bytes.max() ?? 0)-Int(bytes.min() ?? 0)
        XCTAssertGreaterThan(range,10,"blank output line \(sourceLine)")
        return bytes
    }
    @MainActor private func difference(_ a:[UInt8],_ b:[UInt8])->Int {
        XCTAssertEqual(a.count,96*48)
        XCTAssertEqual(b.count,a.count)
        return zip(a,b).filter { abs(Int($0.0)-Int($0.1))>16 }.count
    }
    @MainActor private func assertChanged(_ a:[UInt8],_ b:[UInt8],_ why:String) {
        XCTAssertGreaterThan(difference(a,b),32,why)
    }
    @MainActor private func assertSame(_ a:[UInt8],_ b:[UInt8],_ why:String) {
        XCTAssertLessThan(difference(a,b),115,why)
    }
    @MainActor private func assertDock(_ app:XCUIApplication,picture:String,controls:[String],
                                        aspect:CGFloat=16.0/9.0) {
        let image=reachable(picture,app).frame
        let host=WindowGate.sample(app,picture)?.frame.insetBy(dx:-1,dy:-1) ?? .null
        XCTAssertTrue(host.contains(image),picture)
        XCTAssertEqual(image.width/image.height,aspect,accuracy:0.02,picture)
        var buttons=[(String,CGRect)]()
        for key in controls {
            let rect=reachable(key,app).frame
            XCTAssertGreaterThanOrEqual(min(rect.height,rect.width),43.95,key)
            XCTAssertTrue(host.contains(rect),key)
            XCTAssertFalse(image.insetBy(dx:1,dy:1).intersects(rect),key)
            for (other,frame) in buttons {
                XCTAssertFalse(frame.insetBy(dx:0.5,dy:0.5).intersects(rect),key+" / "+other)
            }
            buttons.append((key,rect))
        }
    }
    @MainActor private func parent(_ app:XCUIApplication,tab:Int) {
        let active=reachable("menu-tab-"+String(tab),app)
        XCTAssertTrue(active.isSelected,detail("menu-tab-"+String(tab),app,#line))
        XCTAssertTrue(node("menu-actions",app).exists,detail("menu-actions",app,#line))
        absent("next-line",app)
    }
    @MainActor private func reach(_ key:String,_ app:XCUIApplication,in list:XCUIElement) {
        let item=node(key,app)
        XCTAssertTrue(list.waitForExistence(timeout:8))
        if key == "settings-voices" {
            if seek22(item,in:list,sequence:22000) { return }
        } else {
            for _ in 0..<12 {
                if item.exists && item.isHittable && list.frame.insetBy(dx:-2,dy:-2).contains(item.frame) { item.tap(); return }
                if item.exists, item.frame.minY < list.frame.minY { list.swipeDown() } else { list.swipeUp() }
            }
        }
        XCTFail("Unreachable child "+key)
    }
    @MainActor private func openGeneric(_ key:String,_ app:XCUIApplication) {
        let list=node("generic-menu-list",app)
        XCTAssertTrue(list.waitForExistence(timeout:8),"parent before "+key)
        if !node(key,app).isHittable {list.swipeDown()}
        reach(key,app,in:list)
        reachable("sheet-back",app)
        absent("panel-done",app)
    }
    @MainActor func testGenericMenuRapidReentryAndEditorOwnership() {
        fixtureWithTallSecondLine { app in
            var ten46Turn=0; for _ in 0..<2 {
                ten46Turn += 1; print("NAV-TEN46",9550+ten46Turn); tap("title-settings",app)
                tap("panel-done",app)
                reachable("start",app)
                print("NAV-TEN46",9580+ten46Turn); tap("title-saves",app)
                reachable("page-note",app)
                tap("panel-done",app)
                reachable("start",app)
            }
            print("NAV-TEN46",9630); tap("start",app)
            print("NAV-TEN46",9640); let initial=reachable("next-line",app).label
            var ten46Child=0; for child in ["menu-history","menu-help","menu-saves","menu-chapters","menu-settings","menu-voices"] {
                ten46Child += 1; print("NAV-TEN46",9660+ten46Child); tap("reader-menu",app)
                rapidChild13(child,app,turn:ten46Child)
                print("NAV-TEN46",9680+ten46Child); if child=="menu-saves" {
                    var ten46Edit=0; for _ in 0..<2 {
                        ten46Edit += 1; print("NAV-TEN46",9700+ten46Edit); tap("page-note",app,marker:9702+ten46Edit)
                        print("NAV-TEN46",9710+ten46Edit); let field=reachable("page-note-field",app)
                        print("NAV-TEN46",9720+ten46Edit); field.tap()
                        print("NAV-TEN46",9730+ten46Edit); field.typeText("AB")
                        print("NAV-TEN46",9740+ten46Edit); tap("file-edit-cancel",app,marker:9742+ten46Edit)
                        print("NAV-TEN46",9750+ten46Edit); XCTAssertNotEqual(reachable("page-note",app).value as? String,"AB")
                    }
                }
                if child=="menu-chapters" {
                    let field=reachable("chapter-search",app)
                    field.tap()
                    field.typeText("1")
                    tap("sheet-back",app)
                    print("NAV-TEN46",9830); XCTAssertTrue(field.exists,"first Back dismisses search only")
                    reachable("sheet-back",app)
                }
                if child=="menu-settings" {
                    reach("settings-voices",app,in:app.collectionViews.firstMatch)
                    let speaker=app.buttons.matching(NSPredicate(format:"label CONTAINS %@","观测员")).firstMatch
                    print("NAV-TEN46",9890); XCTAssertTrue(speaker.waitForExistence(timeout:8))
                    speaker.tap()
                    print("NAV-TEN46",9910); XCTAssertTrue(node("inspector-gain",app).waitForExistence(timeout:8))
                    tap("sheet-back",app)
                    print("NAV-TEN46",9930); XCTAssertTrue(speaker.waitForExistence(timeout:8))
                    tap("sheet-back",app)
                    print("NAV-TEN46",9950); XCTAssertTrue(node("settings-voices",app).waitForExistence(timeout:8))
                }
                tap("sheet-back",app)
                print("NAV-TEN46",9980+ten46Child); XCTAssertTrue(node("generic-menu-list",app).waitForExistence(timeout:8),child)
                tap("panel-done",app)
                print("NAV-TEN46",10000+ten46Child); XCTAssertEqual(reachable("next-line",app).label,initial,child)
            }
        }
    }
    @MainActor func testGenericChapterRouteReturnsToExactEntry() {
        fixture("-GenericNavigation",extra:["-ProbeReaderEntry"]) { app in
            tap("start",app)
            let line=reachable("next-line",app).label
            tap("reader-menu",app)
            openGeneric("menu-chapters",app)
            for _ in 0..<2 {
                revealInMenu("chapter-scenes-station",app,in:"chapter-list")
                reachable("chapter-route-catalog-south",app)
                tap("chapter-scenes-back",app)
            }
            revealInMenu("chapter-scenes-station",app,in:"chapter-list")
            tap("chapter-route-catalog-north",app)
            for text in ["清晨到站","钟表校准","请选择观测塔","北塔见日出"] {
                let next=reachable("next-line",app)
                eventually(text,failure:{ self.detail("next-line",app,#line) }){ next.label.contains(text) }
                next.tap()
            }
            reachable("chapter-route-catalog-north",app)
            tap("chapter-scenes-back",app)
            tap("sheet-back",app)
            XCTAssertTrue(node("generic-menu-list",app).waitForExistence(timeout:8))
            tap("panel-done",app)
            XCTAssertEqual(reachable("next-line",app).label,line)
        }
    }
    @MainActor func testOriginalNestedHelpAndOpacityKeepsParent() {
        fixture(nil) { app in
            tap("start",app)
            let line=reachable("next-line",app).label
            tap("reader-menu",app)
            tap("menu-tab-3",app)
            parent(app,tab:3)
            revealInMenu("menu-help",app)
            checkChromeRow(["help-original","help-opacity","help-about","help-done"],app,maximum:118)
            tap("help-original",app)
            reachable("original-help-export",app)
            tap("original-help-text",app)
            absent("original-help-label",app)
            tap("original-help-hide",app)
            absent("original-help-back",app)
            centerTap(app,near:"desktop-sheet")
            tap("original-help-opacity",app)
            let top=reachable("live-opacity-move",app).frame
            tap("live-opacity-move",app)
            eventually("moved controls") { self.node("live-opacity-move",app).frame.midY > top.midY+10 }
            tap("live-opacity-reset",app)
            tap("live-opacity-back",app)
            tap("original-help-back",app)
            tap("help-opacity",app)
            tap("live-opacity-back",app)
            tap("help-done",app)
            parent(app,tab:3)
            revealInMenu("live-opacity",app)
            tap("live-opacity-back",app)
            parent(app,tab:3)
            revealInMenu("panel-done",app)
            XCTAssertEqual(reachable("next-line",app).label,line)
        }
    }
    @MainActor func testOriginalSettingsHelpAndSpeedViewer() {
        fixture(nil) { app in
            tap("settings",app)
            tap("settings-help",app)
            d1(40)
            XCTAssertTrue(node("help-row-settings-music",app).waitForExistence(timeout:6))
            tap("settings-help-original",app)
            eventually("original expanded") { (self.node("settings-help-original",app).value as? String)=="已展开" }
            tap("settings-help-original",app)
            tap("settings-help-close",app)
            tap("settings-tab-4",app)
            tap("settings-help",app)
            d1(41)
            XCTAssertTrue(node("help-row-graphicEffect",app).waitForExistence(timeout:6))
            absent("help-row-settings-music",app)
            tap("settings-help-close",app)
            tap("settings-speed-frame",app)
            reachable("settings-speed-export",app)
            for _ in 0..<4 where node("settings-speed-prev",app).isEnabled {tap("settings-speed-prev",app)}
            reachable("settings-speed-prev",app,enabled:false)
            for number in 1...5 {
                d1(42,nil,nil,number)
                eventually("correct numbered frame") {self.node("settings-speed-label",app).label=="\(number) / 5"}
                if number != 5 {tap("settings-speed-next",app)}
            }
            reachable("settings-speed-next",app,enabled:false)
            tap("settings-speed-text",app)
            absent("settings-speed-label",app)
            tap("settings-speed-hide",app)
            absent("settings-speed-close",app)
            d1(43)
            centerTap(app,near:"settings-speed-picture")
            tap("settings-speed-close",app)
            XCTAssertTrue(reachable("settings-tab-4",app).isSelected)
            tap("panel-done",app)
            reachable("start",app)
        }
    }
    @MainActor func testClassicDirectPanelsAndGroupReturn() {
        fixture("-TitleNavigation") { app in
            for (button,inside) in [("load","pick-page"),("settings","settings-tab-0"),
                                     ("chapters","album"),("manage","update-pack")] {
                tap(button,app)
                reachable(inside,app)
                if button=="load" {
                    absent("switch-slots",app)
                    XCTAssertTrue(node("load-1",app).waitForExistence(timeout:8))
                }
                tap("panel-done",app)
                reachable("title-picture",app)
            }
            tap("start",app)
            tap("next-line",app)
            let current=reachable("next-line",app).label
            tap("reader-menu",app)
            for (tab,button,inside) in [(1,"menu-saves","switch-slots"),(1,"menu-load","switch-slots"),
                                        (1,"game-settings","settings-tab-0"),(1,"menu-gallery","gallery-count"),
                                        (2,"menu-history","current-transcript"),(3,"menu-library","chapter-search"),
                                        (3,"menu-speakers","settings-tab-3"),(3,"menu-chronicle","album")] {
                tap("menu-tab-"+String(tab),app)
                revealInMenu(button,app)
                XCTAssertTrue(node(inside,app).waitForExistence(timeout:9),button)
                if inside=="chapter-search" { checkSearchDepth(app) }
                if inside=="switch-slots" {
                    let saving=button=="menu-saves"
                    let first=saving ? "save-1":"load-1"
                    let second=saving ? "load-1":"save-1"
                    XCTAssertTrue(node(first,app).waitForExistence(timeout:8))
                    tap(inside,app)
                    XCTAssertTrue(node(second,app).waitForExistence(timeout:8))
                    absent(first,app)
                    tap(inside,app)
                    XCTAssertTrue(node(first,app).waitForExistence(timeout:8))
                    absent(second,app)
                }
                tap("panel-done",app)
                parent(app,tab:tab)
            }
            tap("menu-tab-1",app)
            // On a fresh profile Quick Save is immediate and closes the menu.
            // Verify the slot became available, then explicitly enable confirmation.
            revealInMenu("quick-save",app)
            XCTAssertEqual(reachable("next-line",app).label,current)
            absent("cancel",app)
            tap("reader-menu",app)
            tap("menu-tab-1",app)
            eventually("quick save wrote a slot") {
                let b=self.node("quick-load",app)
                return b.exists && b.isEnabled
            }
            revealInMenu("game-settings",app)
            tap("settings-tab-6",app)
            reach("confirm-all",app,in:node("confirmation-controls",app))
            tap("panel-done",app)
            parent(app,tab:1)
            for item in ["quick-save","return-home","finish-session"] {
                revealInMenu(item,app)
                tap("cancel",app)
                parent(app,tab:1)
            }
            revealInMenu("panel-done",app)
            XCTAssertEqual(reachable("next-line",app).label,current)
        }
    }
    // New geometry probes run in the existing synthetic 20-method matrix.
    // IDs, metrics and summaries only. Never attach screen or keyboard images.
    @MainActor private func checkChromeRow(_ ids:[String],_ app:XCUIApplication,maximum:CGFloat?=nil) {
        var rowWindow:CGRect?
        var prior=[CGRect]()
        for key in ids {
            let rect=reachable(key,app).frame
            XCTAssertGreaterThanOrEqual(min(rect.width,rect.height),43.95,key)
            if rowWindow==nil { rowWindow=WindowGate.sample(app,key)?.frame.insetBy(dx:-1,dy:-1) }
            XCTAssertTrue(rowWindow?.contains(rect)==true,key)
            if let maximum { XCTAssertLessThanOrEqual(rect.width,maximum+1,key) }
            XCTAssertTrue(prior.allSatisfy { !$0.insetBy(dx:0.5,dy:0.5).intersects(rect) },key)
            prior.append(rect)
        }
    }
    @MainActor private func checkSearchDepth(_ app:XCUIApplication) {
        let field=reachable("chapter-search",app)
        let original=reachable("panel-done",app).frame
        guard let host=WindowGate.sample(app,"chapter-search",allowKeyboard:true)?.frame else { XCTFail("No search window");return }
        field.tap()
        field.typeText("north")
        eventually("directory query") { (field.value as? String)=="north" }
        let active=reachable("panel-done",app).frame
        XCTAssertEqual(active.width,original.width,accuracy:1)
        XCTAssertEqual(active.height,original.height,accuracy:1)
        XCTAssertEqual(active.midX,original.midX,accuracy:2)
        XCTAssertEqual(active.midY,original.midY,accuracy:2)
        XCTAssertEqual(host,WindowGate.sample(app,"chapter-search",allowKeyboard:true)?.frame ?? .null)
        if app.keyboards.firstMatch.exists {
            XCTAssertFalse(active.intersects(app.keyboards.firstMatch.frame))
            XCTAssertFalse(field.frame.intersects(app.keyboards.firstMatch.frame))
        }
        tap("panel-done",app)
        eventually("Back ends editing, not the directory") {
            !app.keyboards.firstMatch.exists && field.exists && (field.value as? String)=="north"
        }
        tap("chapter-search-clear",app)
        tap("chapter-scenes-station",app)
        let route=reachable("route-search",app)
        route.tap()
        route.typeText("south")
        eventually("route query") { (route.value as? String)=="south" }
        tap("chapter-scenes-back",app)
        eventually("route editor consumed Back") {
            !app.keyboards.firstMatch.exists && route.exists && (route.value as? String)=="south"
        }
        reachable("chapter-route-catalog-south",app)
        tap("chapter-scenes-back",app)
        reachable("chapter-search",app)
        absent("route-search",app)
    }
    @MainActor private func checkCaptionAndPresets(_ app:XCUIApplication) {
        tap("settings-language-both",app)
        eventually("visible bilingual preview") {
            self.node("settings-preview-secondary",app).exists
            && self.node("settings-language-both",app).isSelected
        }
        let speaker=node("settings-preview-speaker",app)
        let text=node("settings-preview-primary",app)
        XCTAssertTrue(speaker.waitForExistence(timeout:8) && text.waitForExistence(timeout:8))
        XCTAssertTrue(speaker.label.contains("预览") && speaker.label.contains("プレビュー"))
        let area=WindowGate.sample(app,"settings-preview-speaker")?.frame.insetBy(dx:-1,dy:-1) ?? .null
        XCTAssertTrue(area.contains(speaker.frame))
        XCTAssertFalse(speaker.frame.insetBy(dx:0.5,dy:0.5).intersects(text.frame))
        tap("third-settings-page-2",app)
        XCTAssertTrue(reachable("settings-tab-5",app).isSelected)
        var labels=Set<String>()
        for index in 1...4 {
            let base="choice"+String(index)
            let label=node("default-heading-"+base,app)
            let commands=[-1,0,1].map{"default-"+base+"-"+String($0)}
            // The fourth row can start outside a compact phone's scroll area.
            // Move the actual list, leaving the tab bar and selected page intact.
            let action=node(commands[0],app)
            if !action.exists || !action.isHittable || !area.contains(action.frame) {
                let list=app.scrollViews.containing(.any,identifier:"default-heading-choice1").firstMatch
                XCTAssertTrue(list.waitForExistence(timeout:5))
                list.swipeUp()
            }
            XCTAssertTrue(label.waitForExistence(timeout:8))
            let name=label.label
            XCTAssertFalse(name.isEmpty || name.hasPrefix("选项组") || name==base)
            XCTAssertTrue(labels.insert(name).inserted)
            XCTAssertTrue(area.contains(label.frame))
            checkChromeRow(commands,app)
            for command in commands {
                XCTAssertFalse(label.frame.insetBy(dx:0.5,dy:0.5).intersects(node(command,app).frame),command)
            }
            for pick in [0,1,-1] {
                let chosen="default-"+base+"-"+String(pick)
                tap(chosen,app)
                eventually("preset active "+chosen) {
                    commands.allSatisfy { self.node($0,app).isSelected==($0==chosen) }
                }
            }
        }
        tap("third-settings-page-1",app)
        tap("settings-language-zh",app)
        eventually("single-language preview restored") {
            !self.node("settings-preview-secondary",app).exists && self.node("settings-language-zh",app).isSelected
        }
    }

    @MainActor func testThirdTitleAndReaderEdgesSurviveRotation() {
        fixture("-ThirdNavigation") { app in
            tap("settings",app)
            tap("third-settings-page-1",app)
            XCTAssertTrue(reachable("settings-tab-1",app).isSelected)
            d1(60)
            checkCaptionAndPresets(app)
            tap("panel-done",app)
            tap("start",app)
            let line=reachable("next-line",app).label
            for direction in [UIDeviceOrientation.landscapeRight,.landscapeLeft] {
                d1(61)
                rotate(direction,app,near:"next-line")
                var frames=[CGRect]()
                for key in ["reader-menu","previous-line","next-line","classic-save","classic-load","automatic","hide"] {
                    d1(62,nil,nil,frames.count+1)
                    let control=node(key,app)
                    XCTAssertTrue(control.waitForExistence(timeout:8),key)
                    let r=control.frame
                    XCTAssertGreaterThanOrEqual(min(r.width,r.height),43.95,key)
                    XCTAssertTrue(WindowGate.sample(app,key)?.frame.insetBy(dx:-1,dy:-1).contains(r)==true,key)
                    XCTAssertTrue(frames.allSatisfy{!$0.insetBy(dx:0.5,dy:0.5).intersects(r)},key)
                    frames.append(r)
                }
                tap("reader-menu",app)
                tap("menu-tab-2",app)
                d1(63)
                parent(app,tab:2)
                let previous=reachable("menu-rate",app).label
                tap("menu-rate",app)
                eventually("rate change") { self.node("menu-rate",app).label != previous }
                revealInMenu("panel-done",app)
                d1(64)
                XCTAssertEqual(reachable("next-line",app).label,line)
            }
        }
    }
    @MainActor func testSaveCommentSingleKeysBurstAndReopen() {
        fixture(nil) { app in
            tap("start",app)
            tap("classic-save",app)
            let input=node("slot-comment-field",app)
            let count=node("slot-comment-length",app)
            let keyboard=app.keyboards.firstMatch
            @MainActor func focus() {
                self.tap("save-1",app)
                self.tap("slot-comment-field",app)
                let keep=self.node("save-and-stay",app)
                self.eventually("focus and software keyboard") {
                    input.exists && keyboard.exists && !keyboard.frame.isEmpty && input.isHittable &&
                    keep.isHittable && keyboard.frame.intersection(input.frame.union(keep.frame)).isEmpty
                }
            }
            @MainActor func expect(_ prefix:String) {
                self.eventually("exact input and draft after \(prefix.count) digits",seconds:4) {
                    (input.value as? String) == prefix && count.label == "\(prefix.count)/84"
                }
                XCTAssertTrue(keyboard.exists)
            }
            focus()
            let digits="726489"
            var prefix=""
            for digit in digits {
                let next=String(digit)
                input.typeText(next)
                prefix+=next
                expect(prefix)
            }
            tap("cancel",app)
            absent("slot-comment-field",app)
            XCTAssertFalse((reachable("save-1",app).value as? String ?? "").contains(digits))
            focus()
            XCTAssertEqual(count.label,"0/84")
            input.typeText(digits)
            expect(digits)
            let extra=String(repeating:"3",count:78)
            input.typeText(extra)
            expect(digits+extra)
            reachable("save-and-stay",app)
            input.typeText("9")
            expect(digits+extra+"9")
            reachable("confirm",app,enabled:false)
            reachable("save-and-stay",app,enabled:false)
            input.typeText(XCUIKeyboardKey.delete.rawValue)
            expect(digits+extra)
            tap("save-and-stay",app)
            absent("slot-comment-field",app)
            XCTAssertTrue((reachable("save-1",app).value as? String ?? "").contains(digits+extra))
            tap("save-1",app)
            XCTAssertEqual(reachable("slot-comment-field",app).value as? String,digits+extra)
            XCTAssertEqual(count.label,"84/84")
            tap("cancel",app)
            absent("slot-comment-field",app)
            tap("panel-done",app)
            XCTAssertTrue(reachable("next-line",app).label.contains("清晨到站"))
        }
    }
    @MainActor func testRapidGalleryPageChangesKeepExportOnCurrentPixels() {
        fixture("-GalleryNavigation") { app in
            tap("start",app)
            let first=reachable("next-line",app)
            XCTAssertTrue(first.label.contains("清晨到站"))
            first.tap()
            eventually("second mark") { first.label.contains("钟表校准") }
            tap("reader-menu",app)
            revealInMenu("return-home",app)
            tap("confirm",app)
            tap("chapters",app)
            tap("album",app)
            let cell=reachable("gallery-item-0",app)
            XCTAssertEqual(cell.value as? String,"2 / 2")
            cell.tap()
            let prev=node("gallery-prev",app)
            let next=node("gallery-next",app)
            let export=node("gallery-export",app)
            let number=node("gallery-index",app)
            @MainActor func ready(_ label:String) -> [UInt8] {
                self.eventually("export for "+label,seconds:5) {
                    number.exists && number.label == label && export.exists && export.isEnabled && export.isHittable
                }
                let screen=self.sampleScreen(app,near:"gallery-index")
                XCTAssertEqual(number.label,label)
                XCTAssertTrue(export.isEnabled)
                return screen
            }
            let one=ready("1 / 2")
            next.tap()
            let two=ready("2 / 2")
            assertChanged(one,two,"page colours must differ")
            prev.tap()
            next.tap()
            prev.tap()
            assertSame(one,ready("1 / 2"),"stale page-two renderer")
            next.tap()
            prev.tap()
            next.tap()
            assertSame(two,ready("2 / 2"),"stale page-one renderer")
            tap("gallery-close",app)
            reachable("gallery-item-0",app)
            absent("gallery-export",app)
        }
    }

    // Supplemental navigation tests. Append inside FairiesUITests in the
    // isolated navigation fixture only. No call here grants photo access.
    @MainActor private func menuEntry(_ id:String,_ fallback:String,in app:XCUIApplication,line:UInt = #line) {
        var selected:XCUIElement?
        markAX("submenu",id,line)
        // Both the page menu and the long-press menu present a new AX tree.
        // Yield once for presentation. The full target check below is required.
        RunLoop.current.run(until:Date().addingTimeInterval(0.4))
        eventually("native submenu "+id) {
            guard app.state == .runningForeground else { return false }
            self.markAX("id",id,line)
            let identified=self.node(id,app)
            if identified.exists && identified.isHittable && identified.isEnabled {
                selected=identified
                return true
            }
            // The native menu may have discarded the app identifier. The
            // title fallback must still be a reachable, enabled button.
            self.markAX("title-fallback",id,line)
            let named=app.buttons.matching(NSPredicate(format:"label == %@",fallback)).firstMatch
            guard named.exists && named.isHittable && named.isEnabled else { return false }
            selected=named
            return true
        }
        guard let selected else { XCTFail("No native menu target "+id); return }
        markAX("native-tap",id,line)
        selected.tap()
    }

    @MainActor private func visibleCaption(_ id:String,_ app:XCUIApplication)->String {
        let label=node(id,app)
        // Text is descriptive, so it need not have an activation point.
        // Real controls are still subject to the stronger reachable() check.
        eventually("visible caption "+id) {
            guard label.exists,!label.label.isEmpty else { return false }
            let rect=label.frame
            return !rect.isEmpty && (WindowGate.sample(app,id)?.frame.insetBy(dx:-1,dy:-1) ?? .null).contains(rect)
        }
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:id).count,1,id)
        return label.label
    }

    @MainActor private func openInsert(_ app:XCUIApplication,id:String="settings-insert-open") {
        let button=node(id,app)
        XCTAssertTrue(button.waitForExistence(timeout:6))
        // The phone's right-hand preview column can be shorter than its
        // paragraph plus the artwork. Never scroll the adjacent settings list.
        let column=app.scrollViews.containing(.button,identifier:id).firstMatch
        for _ in 0..<3 {
            if button.isHittable { break }
            XCTAssertTrue(column.exists)
            if button.frame.midY < column.frame.midY { column.swipeDown() }
            else { column.swipeUp() }
        }
        tap(id,app)
    }

    @MainActor private func zoomValue(_ name:String,_ app:XCUIApplication)->Int {
        let item=node(name+"-sheet",app)
        guard item.exists,let raw=item.value as? String,
              let value=raw.split(separator:"|").first,value.hasSuffix("%") else {return -1}
        return Int(value.dropLast()) ?? -1
    }

    @MainActor private func zoom(_ name:String,_ percent:Int,_ app:XCUIApplication) {
        eventually("actual zoom \(name) \(percent)%",seconds:18,observations:2,failure:{
            "\(self.zoomValue(name,app))% "+self.detail(name+"-sheet",app,#line)
        }) { self.zoomValue(name,app)==percent }
    }

    @MainActor private func checkFit(_ name:String,aspect:CGFloat=16.0/9.0,in app:XCUIApplication,line:UInt = #line) {
        zoom(name,100,app)
        let image=node(name+"-sheet",app)
        let viewport=node(name+"-original",app)
        XCTAssertTrue(viewport.waitForExistence(timeout:5),
                      detail(name+"-original",app,line)+" | "+detail(name+"-sheet",app,line))
        eventually("finished fit "+name,seconds:5) {
            let bounds=viewport.frame,frame=image.frame
            return !bounds.isEmpty && !frame.isEmpty &&
                bounds.insetBy(dx:-1.2,dy:-1.2).contains(frame) &&
                (abs(bounds.width-frame.width)<2 || abs(bounds.height-frame.height)<2)
        }
        let visible=viewport.frame.insetBy(dx:-1.2,dy:-1.2)
        XCTAssertFalse(image.frame.isEmpty)
        XCTAssertTrue(visible.contains(image.frame),"cropped at fit "+name)
        let host=WindowGate.sample(app,name+"-original")?.frame
        XCTAssertTrue(host?.insetBy(dx:-2,dy:-2).contains(viewport.frame)==true,fitDiagnostic(host,name+"-original",app,line))
        XCTAssertEqual(image.frame.width/image.frame.height,aspect,accuracy:0.02,name)
        XCTAssertTrue(abs(viewport.frame.width-image.frame.width)<2 ||
                      abs(viewport.frame.height-image.frame.height)<2,"unnecessary inset "+name)
    }

    @MainActor private func probe(_ name:String,_ app:XCUIApplication) -> [Int] {
        let item=node(name+"-sheet",app)
        guard item.exists,let raw=item.value as? String else { return [] }
        let parts=raw.split(separator:"|",omittingEmptySubsequences:false)
        guard parts.count==2,parts.first?.hasSuffix("%")==true else { return [] }
        let numbers=parts[1].split(separator:",",omittingEmptySubsequences:false)
        let result=numbers.compactMap { Int($0) }
        guard numbers.count==8,result.count==8,result.allSatisfy({(0...10000).contains($0)}) else { return [] }
        return result
    }

    @MainActor private func settledFocus(_ name:String,_ app:XCUIApplication)->[Int] {
        var prior=[Int](),result=[Int]()
        eventually("settled focus "+name,seconds:6,observations:2,failure:{String(describing:prior)}) {
            let sample=self.probe(name,app)
            defer {prior=sample}
            guard sample.count==8, sample==prior, sample[6]==0 else {return false}
            result=sample
            return true
        }
        return result
    }

    @MainActor private func centerShade(_ name:String,_ app:XCUIApplication,sourceLine:UInt=#line)->Int {
        let view=node(name+"-original",app)
        guard let host=WindowGate.sample(app,name+"-original")?.frame,
              view.exists,host.insetBy(dx:-2,dy:-2).contains(view.frame) else {
            XCTFail("No viewport owner "+name);return -1
        }
        let rect=view.frame
        let shot=sampleScreen(app,near:name+"-original",region:view,sourceLine:sourceLine)
        guard !rect.isEmpty,view.exists,view.frame==rect,shot.count==96*48 else {
            XCTFail("invalid central sample "+name);return -1
        }
        // Integrate exactly five pixel widths per axis about (47.5,23.5).
        // A 180-degree turn reverses these weights without shifting the sample.
        let w=[1,2,2,2,2,1]
        var sum=0
        for y in 0..<6 {
            for x in 0..<6 { sum+=w[y]*w[x]*Int(shot[(21+y)*96+45+x]) }
        }
        return sum/100
    }

    @MainActor private func explorePlate(_ name:String,tools:String,
                                          close:String,blocked:[String],app:XCUIApplication) {
        let view=node(name+"-original",app)
        let hide=tools+"-hide",export=tools+"-export",label=tools+"-label",toggle=tools+"-text"
        let covered=app.descendants(matching:.any).matching(
            NSPredicate(format:"identifier IN %@",blocked as NSArray))
        @MainActor func shield(_ phase:String,line:UInt = #line) {
            // Keep a single pass/fail snapshot. Only inspect allowlisted
            // identifiers after a failure, without ever recording labels.
            let count=covered.count
            @MainActor func conflicts() -> String {
                var rows=[String]()
                for index in 0..<min(4,count) {
                    let item=covered.element(boundBy:index)
                    guard item.exists else { continue }
                    let key=item.identifier
                    guard blocked.contains(key) else { continue }
                    let rect=item.frame
                    let size=[rect.minX,rect.minY,rect.width,rect.height].map { value in
                        value.isFinite && abs(value)<50000 ? String(Int(value.rounded())):"?"
                    }.joined(separator:",")
                    rows.append(key+"["+size+"]")
                }
                return "underlying controls reachable during "+name+" "+phase+" line "+String(line)+" | "+rows.joined(separator:" | ")
            }
            XCTAssertEqual(count,0,conflicts())
        }
        let image=node(name+"-sheet",app)
        XCTAssertTrue(image.waitForExistence(timeout:8),
                      detail(name+"-sheet",app,#line)+" | "+detail(name+"-original",app,#line)+" | " +
                      detail(tools+"-picture",app,#line))
        checkFit(name,in:app)
        let initial=reachable(toggle,app).label
        let visible=visibleCaption(label,app)
        var controls:[CGRect]=[]
        let host=WindowGate.sample(app,name+"-original")?.frame.insetBy(dx:-1,dy:-1) ?? .null
        for id in [close,export,hide,toggle] {
            let rect=reachable(id,app).frame
            XCTAssertGreaterThanOrEqual(min(rect.width,rect.height),43.95,id)
            XCTAssertTrue(host.contains(rect),id)
            XCTAssertFalse(rect.insetBy(dx:1,dy:1).intersects(view.frame),id)
            for earlier in controls { XCTAssertFalse(rect.insetBy(dx:1,dy:1).intersects(earlier),id) }
            controls.append(rect)
        }
        shield("initial")
        tap(toggle,app)
        absent(label,app)
        XCTAssertNotEqual(reachable(toggle,app).label,initial)
        checkFit(name,in:app)
        let center=fitShade46(name,app)
        view.doubleTap()
        zoom(name,300,app)
        reachable(close,app)
        reachable(export,app)
        view.swipeLeft()
        zoom(name,300,app)
        let panned=settledFocus(name,app)
        let moved=centerShade(name,app)
        XCTAssertGreaterThan(abs(moved-center),18,"pan did not move to a side swatch")
        shield("panned")
        tap(toggle,app)
        XCTAssertEqual(visibleCaption(label,app),visible)
        zoom(name,300,app)
        tap(toggle,app)
        absent(label,app)
        zoom(name,300,app)
        XCTAssertLessThan(abs(centerShade(name,app)-moved),14,"focus lost on lettering change")
        tap(hide,app)
        absent(close,app)
        absent(export,app)
        zoom(name,300,app)
        XCTAssertLessThan(abs(centerShade(name,app)-moved),14,"focus lost on hide")
        shield("hidden")
        rotate(.landscapeRight,app,near:name+"-original")
        zoom(name,300,app)
        let rotated=settledFocus(name,app)
        guard panned.count==8,rotated.count==8 else { XCTFail("missing focus");return }
        let error=max(abs(panned[0]-rotated[0]),abs(panned[1]-rotated[1]))
        XCTAssertLessThan(error,50,"rotation center \(panned) -> \(rotated)")
        XCTAssertLessThan(abs(centerShade(name,app)-moved),14,"focus lost on rotation \(panned) -> \(rotated)")
        XCTAssertTrue(WindowGate.elementTap(app,name+"-original",view,0.5,0.5))
        reachable(close,app)
        reachable(export,app)
        absent(label,app)
        zoom(name,300,app)
        XCTAssertLessThan(abs(centerShade(name,app)-moved),14,"focus lost on reveal")
        shield("restored")
        view.doubleTap()
        checkFit(name,in:app)
        XCTAssertLessThan(abs(fitShade46(name,app)-center),14,"reset did not refit")
        // Send a single real spread to the scroll view, not the passive image.
        let ready=settledFocus(name,app)
        guard ready.count==8,ready[7]==1,view.exists,view.isHittable,
              image.exists,image.isHittable,view.isEnabled,
              let pinchBox=WindowGate.sample(app,name+"-original")?.frame,
              pinchBox.insetBy(dx:-2,dy:-2).contains(view.frame),
              image.frame.contains(CGPoint(x:view.frame.midX,y:view.frame.midY)) else {
            XCTFail("pinch owner \(ready) "+detail(name+"-original",app,#line));return
        }
        _ = padZoom136(name,(view.value as? String) ?? "",ready,4); view.pinch(withScale:1.8,velocity:0.45)
        let rawDistance=padZoom136(name,(view.value as? String) ?? "",probe(name,app),5)
        let measures=rawDistance.dropFirst(8).split(separator:",").compactMap { Int($0) }
        let numeric=rawDistance.hasPrefix("gesture-") && measures.count==7 &&
          measures.allSatisfy({(0...9999).contains($0)}) ? measures:[]
        eventually("pinch changes real UIScrollView scale",seconds:20,observations:3,failure:{
            _ = self.padZoom136(name,(view.value as? String) ?? "",self.probe(name,app),6); return "spread \(numeric) pinch \(ready) -> \(self.probe(name,app)) z\(self.zoomValue(name,app)) "+self.detail(name+"-sheet",app,#line)
        }) {
            let observed=self.probe(name,app)
            return observed.count==8 && observed[2]==ready[2]+1 && observed[3]==ready[3]+1 &&
                observed[4]==ready[4] && (110...600).contains(self.zoomValue(name,app))
        }
        _ = padZoom136(name,(view.value as? String) ?? "",probe(name,app),7); reachable(close,app)
        shield("pinched")
        view.doubleTap()
        checkFit(name,in:app)
        tap(toggle,app)
        XCTAssertEqual(visibleCaption(label,app),visible)
        XCTAssertEqual(reachable(toggle,app).label,initial)
        shield("reset")
    }

    @MainActor private func assertSlotHidden(_ id:String,_ app:XCUIApplication) {
        XCTAssertFalse(node(id,app).exists,id)
    }

    @MainActor func testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots() {
        fixture(nil) { app in
            tap("start",app)
            let line=reachable("next-line",app).label
            tap("classic-save",app)
            tap("next-page",app)
            tap("save-19",app)
            tap("save-and-stay",app)
            let card=reachable("save-19",app)
            let value=card.value as? String
            XCTAssertFalse((value ?? "").isEmpty)
            let second=reachable("pick-page",app).label
            tap("pick-page",app)
            menuEntry("saved-pictures","查看存档画面",in:app)
            menuEntry("saved-picture-19","存档 19",in:app)
            let blocked=["save-19","save-20","panel-done","pick-page","previous-page",
                         "next-page","delete-mode","switch-slots","slot-comment-field","next-line"]
            XCTAssertEqual(visibleCaption("saved-frame-label",app),"存档 19")
            explorePlate("saved-frame",tools:"saved-frame",close:"saved-frame-close",blocked:blocked,app:app)
            tap("saved-frame-close",app)
            absent("saved-frame-original",app)
            XCTAssertEqual(reachable("pick-page",app).label,second)
            XCTAssertEqual(reachable("save-19",app).value as? String,value)
            absent("save-1",app)
            card.press(forDuration:0.95)
            menuEntry("view-slot-image","查看存档画面",in:app)
            reachable("saved-frame-export",app)
            checkFit("saved-frame",in:app)
            XCTAssertEqual(visibleCaption("saved-frame-label",app),"存档 19")
            // Tap the picture where the covered grid was. No slot is invoked.
            @MainActor func blockedSlots(_ line:UInt = #line) {
                self.markAX("cover","saved-frame-original",line)
                let count=app.descendants(matching:.any).matching(
                    NSPredicate(format:"identifier IN %@",blocked as NSArray)).count
                if count != 0 {
                    for id in blocked { self.assertSlotHidden(id,app) }
                }
                XCTAssertEqual(count,0,"underlying slot controls reachable",line:line)
            }
            let canvas=node("saved-frame-original",app)
            XCTAssertTrue(WindowGate.elementTap(app,"saved-frame-original",canvas,0.34,0.46))
            absent("saved-frame-close",app)
            blockedSlots()
            XCTAssertTrue(WindowGate.elementTap(app,"saved-frame-original",canvas,0.34,0.46))
            reachable("saved-frame-close",app)
            blockedSlots()
            tap("saved-frame-close",app)
            XCTAssertEqual(reachable("pick-page",app).label,second)
            XCTAssertEqual(reachable("save-19",app).value as? String,value)
            absent("slot-comment-field",app)
            tap("panel-done",app)
            XCTAssertEqual(reachable("next-line",app).label,line)
        }
    }

    @MainActor func testSettingsInsertZoomReturnsToSameTabAndReadingLine() {
        fixture("-InsertNavigation",extra:["-RetryNavigationInsert"]) { app in
            tap("start",app)
            let line=reachable("next-line",app).label
            tap("reader-menu",app)
            tap("menu-tab-1",app)
            revealInMenu("game-settings",app)
            tap("settings-tab-4",app)
            XCTAssertTrue(node("picture-retry",app).waitForExistence(timeout:6))
            absent("settings-insert-open",app)
            absent("settings-insert-original",app)
            openInsert(app,id:"picture-retry")
            absent("picture-retry",app)
            XCTAssertTrue(node("settings-insert-open",app).waitForExistence(timeout:6))
            absent("settings-insert-original",app)
            XCTAssertTrue(reachable("settings-tab-4",app).isSelected)
            openInsert(app)
            let blocked=["panel-done","settings-tab-4","settings-insert-open","settings-insert-replay",
                         "reader-menu","next-line","menu-tab-1"]
            explorePlate("settings-insert",tools:"settings-insert",close:"settings-insert-close",
                         blocked:blocked,app:app)
            tap("settings-insert-close",app)
            XCTAssertTrue(reachable("settings-tab-4",app).isSelected)
            absent("settings-insert-original",app)
            openInsert(app)
            checkFit("settings-insert",in:app)
            XCTAssertFalse(visibleCaption("settings-insert-label",app).isEmpty)
            tap("settings-insert-close",app)
            tap("panel-done",app)
            parent(app,tab:1)
            revealInMenu("panel-done",app)
            XCTAssertEqual(reachable("next-line",app).label,line)
        }
    }

    @MainActor func testDesktopZoomAndPanReturnOnlyToNestedHelp() {
        fixture(nil) { app in
            tap("start",app)
            let line=reachable("next-line",app).label
            tap("reader-menu",app)
            tap("menu-tab-3",app)
            revealInMenu("menu-help",app)
            tap("help-original",app)
            explorePlate("desktop",tools:"original-help",close:"original-help-back",
                         blocked:["help-original","help-done","reader-menu","next-line","menu-tab-3"],app:app)
            tap("original-help-back",app)
            absent("desktop-original",app)
            reachable("help-original",app)
            tap("help-done",app)
            parent(app,tab:3)
            revealInMenu("panel-done",app)
            XCTAssertEqual(reachable("next-line",app).label,line)
        }
    }

    // Exercise scrolling after the unchanged menu/edit assertions on their
    // existing isolated profile. No additional launch, permission or test ID.
    @MainActor private func fixtureWithTallSecondLine(_ body:@MainActor (XCUIApplication)->Void) {
        fixture("-GenericNavigation",extra:["-TallSecondLine","-CaptionWindows"]) { app in
            body(app)
            let key="next-line"
            let original=reachable(key,app)
            print("NAV-TEN46",17920); XCTAssertEqual(original.label,"清晨到站。")
            let scrolls=app.scrollViews.containing(.button,identifier:key)
            print("NAV-TEN46",17940); XCTAssertEqual(scrolls.count,0,"single line must not have a scrolling ancestor")
            let menu=reachable("reader-menu",app)
            let menuFrame=menu.frame
            print("NAV-TEN46",17970); tap(key,app)
            eventually("long line scroll owner",failure:{ self.detail(key,app,#line) }) { scrolls.count==1 }
            let scroll=scrolls.firstMatch
            let line=reachable(key,app)
            let identity=line.label
            print("NAV-TEN46",18020); XCTAssertTrue(identity.hasPrefix("钟表校准。"))
            guard let owner=WindowGate.sample(app,key) else { XCTFail("no caption owner"); return }
            let frame=scroll.frame
            print("NAV-TEN46",18050); XCTAssertTrue(owner.frame.contains(frame))
            XCTAssertGreaterThanOrEqual(min(frame.height,frame.width),44)
            XCTAssertFalse(frame.intersects(menuFrame))
            @MainActor func stable()->Bool {
                guard let current=WindowGate.sample(app,key),current.frame==owner.frame,
                      scrolls.count==1,scroll.exists,scroll.frame==frame,
                      menu.exists,menu.frame==menuFrame,line.exists,line.isHittable,line.isEnabled,
                      line.label==identity else { return false }
                return true
            }
            print("NAV-TEN46",18150); XCTAssertTrue(stable())
            let top=sampleScreen(app,near:key,region:scroll)
            let up=menuFrame.midY<frame.midY
            if up { scroll.swipeUp() } else { scroll.swipeDown() }
            print("NAV-TEN46",18190); XCTAssertTrue(stable(),"drag moved the card or advanced the dialogue")
            let moved=sampleScreen(app,near:key,region:scroll)
            print("NAV-TEN46",18210); assertChanged(top,moved,"caption pixels did not scroll")
            var restored=moved
            for _ in 0..<3 {
                if up { scroll.swipeDown() } else { scroll.swipeUp() }
                XCTAssertTrue(stable(),"reverse drag changed the active row")
                restored=sampleScreen(app,near:key,region:scroll)
                if difference(top,restored)<115 { break }
            }
            print("NAV-TEN46",18290); assertSame(top,restored,"transcript did not return to its first row")
            print("NAV-TEN46",18300); XCTAssertTrue(stable()); self.resizeCaption(app,identity); print("NAV-TEN46",18301); XCTAssertTrue(stable())
            tap(key,app)
            eventually("one caption release advances exactly one line",failure:{ self.detail(key,app,#line) }) {
                let current=self.node(key,app)
                return current.exists && current.isHittable && current.label=="请选择观测塔。" && scrolls.count==0
            }
            print("NAV-TEN46",18360); XCTAssertEqual(reachable(key,app).label,"请选择观测塔。")
            XCTAssertEqual(reachable("reader-menu",app).frame,menuFrame); self.menuChanges22(app)
        }
    }

    // Failure-only observations. These re-queries describe the follow-up
    // snapshot without turning a missing owner into a geometry failure.
    @MainActor private func fitDiagnostic(_ host:CGRect?,_ id:String,_ app:XCUIApplication,_ line:UInt)->String {
        if let host {
            let box=[host.minX,host.minY,host.width,host.height].map { value in
                value.isFinite && abs(value)<50000 ? String(Int(value.rounded())):"?"
            }.joined(separator:",")
            return "outside host ["+box+"] "+detail(id,app,line)
        }
        let owners=app.windows.containing(.any,identifier:id).count
        let ancestors=app.alerts.containing(.any,identifier:id).count
        return "host unavailable owners=\(owners) alertParents=\(ancestors) "+detail(id,app,line)
    }

    @MainActor private func entryObservation(_ id:String,_ element:XCUIElement)->String { if id=="next-line",let code=CaptionObservation.read(element.value as? String) { return code }
        guard id=="next-line", let value=element.value as? String, value.hasPrefix("nav-hit-v1-"),
              let mask=Int(value.dropFirst(11)), (131072...262143).contains(mask),
              value=="nav-hit-v1-\(mask)" else { return "" }
        return " hit=\(mask)"
    }
}
@MainActor private enum WindowGate {
    struct Sample {
        let window: XCUIElement
        let frame: CGRect
    }
    static func sample(_ app:XCUIApplication, _ id:String="", allowKeyboard:Bool=false,
                       landscape:Bool=true) -> Sample? {
        guard app.state == .runningForeground,
              allowKeyboard || app.keyboards.count==0 else { return nil }
        // .isModal containers can appear as alerts even when the target is
        // their own child. A count alone cannot identify an interruption.
        let alerts=app.alerts.count
        if alerts>0 {
            guard !id.isEmpty,app.alerts.containing(.any,identifier:id).count==alerts,
                  app.alerts.count==alerts else { return nil }
        }
        let windows=id.isEmpty ? app.windows : app.windows.containing(.any,identifier:id)
        guard windows.count==1 else { return nil }
        let window=windows.firstMatch
        guard window.exists else { return nil }
        let frame=window.frame
        guard frame.width>=44, frame.height>=44, !landscape || frame.width>=frame.height,
              [frame.minX,frame.minY,frame.width,frame.height].allSatisfy({$0.isFinite}) else { return nil }
        return Sample(window:window,frame:frame)
    }
    static func owner(_ app:XCUIApplication, _ id:String="", allowKeyboard:Bool=false,
                      landscape:Bool=true) -> XCUIElement? {
        sample(app,id,allowKeyboard:allowKeyboard,landscape:landscape)?.window
    }

    // Rotation changes only the reported screenPoint. The normalized input is unchanged.
    enum Axes:CaseIterable {
        case direct, left, right
        @MainActor func local(_ p:CGPoint,in r:CGRect) -> CGPoint {
            switch self {
            case .direct:return p
            case .left:return CGPoint(x:p.y,y:r.height-p.x)
            case .right:return CGPoint(x:r.width-p.y,y:p.x)
            }
        }
    }
    private static func fits(_ p:CGPoint,_ target:CGPoint,_ rect:CGRect) -> Bool {
        rect.contains(p) && abs(p.x-target.x)<=1.5 && abs(p.y-target.y)<=1.5
    }
    static func axes(_ window:XCUIElement,_ screen:CGRect) -> Axes? {
        guard window.exists,window.frame==screen else { return nil }
        var valid:[Axes]=screen.origin == .zero && screen.width>screen.height ? Axes.allCases:[.direct]
        for v in [CGVector(dx:0.25,dy:0.25),CGVector(dx:0.75,dy:0.25),CGVector(dx:0.25,dy:0.75)] {
            let reported=window.coordinate(withNormalizedOffset:v).screenPoint
            let actual=CGPoint(x:screen.minX+v.dx*screen.width,y:screen.minY+v.dy*screen.height)
            valid.removeAll { !fits($0.local(reported,in:screen),actual,screen) }
            if valid.isEmpty { return nil }
        }
        return valid.count==1 && window.frame==screen ? valid.first:nil
    }

    static func drag(_ start:CGPoint,_ end:CGPoint,axes:Axes,screen:CGRect,area:CGRect,
                     path:(x:CGFloat,start:CGFloat,end:CGFloat)) -> Bool {
        let p=axes.local(start,in:screen),q=axes.local(end,in:screen)
        let x=screen.minX+screen.width*path.x
        let a=CGPoint(x:x,y:screen.minY+screen.height*path.start)
        let b=CGPoint(x:x,y:screen.minY+screen.height*path.end)
        return screen.contains(p) && screen.contains(q) && fits(p,a,area) && fits(q,b,area) &&
            abs(p.x-q.x)<=2 && abs(p.y-q.y)>10 && (p.y<q.y)==(path.start<path.end)
    }

    static func restore(_ app:XCUIApplication,_ id:String,prior:inout CGRect?) -> Bool {
        guard let sample=sample(app,id) else {prior=nil;return false}
        let screen=sample.frame, w=sample.window
        guard prior==screen else {prior=screen;return false}
        let touch=w.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        guard let axes=axes(w,screen) else {prior=nil;return false}
        let fixed=touch.screenPoint
        let center=CGPoint(x:screen.midX,y:screen.midY)
        guard fits(axes.local(fixed,in:screen),center,screen),
              Self.sample(app,id)?.frame==screen,w.exists,w.frame==screen,
              touch.screenPoint==fixed else {prior=nil;return false}
        touch.tap()
        return true
    }

    static func elementTap(_ app:XCUIApplication,_ id:String,_ element:XCUIElement,_ x:CGFloat,_ y:CGFloat) -> Bool {
        guard let sample=sample(app,id),element.exists else { return false }
        let screen=sample.frame, w=sample.window, box=element.frame
        let view=box.intersection(screen)
        let target=CGPoint(x:box.minX+box.width*x,y:box.minY+box.height*y)
        guard !view.isEmpty,view.contains(target),let mapping=axes(w,screen) else { return false }
        let touch=element.coordinate(withNormalizedOffset:CGVector(dx:x,dy:y))
        let point=touch.screenPoint
        guard fits(mapping.local(point,in:screen),target,view),element.exists,element.frame==box,
              Self.sample(app,id)?.frame==screen,w.frame==screen,touch.screenPoint==point else { return false }
        touch.tap()
        return true
    }
}
@MainActor private enum CaptionObservation {
    static func read(_ value:String?) -> String? {
        guard let value, value.hasPrefix("nav-cap-"), value.count<=56 else { return nil }
        let parts=value.dropFirst(8).split(separator:",",omittingEmptySubsequences:false)
        let numbers=parts.compactMap { Int($0) }
        guard parts.count==9, numbers.count==9, (131072...262143).contains(numbers[0]),
              numbers.dropFirst().allSatisfy({ (0...255).contains($0) }) else { return nil }
        let text=numbers.map { String($0) }.joined(separator:",")
        return "nav-cap-"+text==value ? " cap="+text:nil
    }
}

/// Independent of the proposal transform. Verify actual AX rectangles
/// and the delivery counters, including an upside-down game inside iPadOS.
private enum CaptionWindowRule {
    static func size(_ value:String?,step:Int)->CGSize? {
        guard let value,value.count<16 else { return nil }
        let parts=value.split(separator:",",omittingEmptySubsequences:false)
        let a=parts.compactMap { Int($0) }
        guard a.count==3,a[0]==step,a.map({String($0)}).joined(separator:",")==value else { return nil }
        let w=a[1],h=a[2]
        switch step {
        case 1:guard (276...490).contains(w),w==h else { return nil }
        case 2:guard w==320,h==160 else { return nil }
        case 3:guard w==224,h==132 else { return nil }
        case 4:guard (528...720).contains(w),(132...160).contains(h),w>=4*h else { return nil }
        default:return nil
        }
        return CGSize(width:CGFloat(w),height:CGFloat(h))
    }

    static func stable(_ cap:[Int])->Bool {
        guard cap.count==9,(131072...262143).contains(cap[0]),
              cap.dropFirst().allSatisfy({(0...255).contains($0)}) else { return false }
        let hit=cap[0],ax=cap[1],target=(hit>>14)&7
        let required=1|2|4|8|512|1024|4096
        let blocked=16|32|64|128|256|2048|8192
        return hit & required == required && hit & blocked == 0 && (target==1 || target==2)
            && ax & 31 == 31 && ax & 64 == 0 && cap[5]==1 && cap[6]==1 && cap[8]==0
    }

    static func within(_ item:CGRect, _ host:CGRect)->Bool {
        guard !item.isNull,!item.isEmpty,!host.isNull,!host.isEmpty,
              [item.minX,item.minY,item.maxX,item.maxY,host.minX,host.minY,host.maxX,host.maxY]
                .allSatisfy({$0.isFinite}) else {return false}
        return min(item.width,item.height)>=43.95 && item.minX>=host.minX-0.6 &&
            item.minY>=host.minY-0.6 && item.maxX<=host.maxX+0.6 && item.maxY<=host.maxY+0.6
    }

    static func layout(_ host:CGRect,_ size:CGSize,_ step:Int,
                       scene:CGRect,line:CGRect,scroll:CGRect,menu:CGRect,hide:CGRect,key:CGRect,why:inout Int)->Bool {
        let boxes=[scene,line,menu,hide,key]
        guard boxes.allSatisfy({within($0,host)}),within(scroll,host),within(line,scroll) else { why=57;return false }
        for i in boxes.indices {
            for j in boxes.indices where i<j {
                let overlap=boxes[i].intersection(boxes[j])
                if !overlap.isNull && overlap.width>0.6 && overlap.height>0.6 { why=58;return false }
            }
        }
        guard [scene,menu,hide,key].allSatisfy({!$0.insetBy(dx:0.6,dy:0.6).intersects(scroll)}),
              abs(menu.midY-hide.midY)<1 else { why=59;return false }
        let upright=menu.midY<scene.midY
        let bar:CGFloat=size.height<190 ? 44:52
        let top=upright ? scene.minY-bar : scene.maxY+bar-size.height
        let left=upright ? scene.minX : scene.maxX-size.width
        let reader=CGRect(origin:CGPoint(x:left,y:top),size:size)
        let tools=CGRect(x:left,y:upright ? top : reader.maxY-bar,width:size.width,height:bar)
        guard within(reader,host),within(menu,tools),within(hide,tools),within(scroll,reader),
              !reader.intersects(key),abs(reader.midY-key.midY)<1.01,
              abs(upright ? key.minX-reader.maxX-8 : reader.minX-key.maxX-8)<1.01 else {why=60;return false}
        if step==1 {
            why=61;return abs(scene.width-size.width)<1 &&
                (upright ? scene.maxY<=scroll.minY+0.6 : scroll.maxY<=scene.minY+0.6)
        }
        why=62;return abs(scene.height+bar-size.height)<1 &&
            (upright ? scene.maxX<=scroll.minX+0.6 : scroll.maxX<=scene.minX+0.6)
    }
}

private struct CaptionWindowShot:Equatable {
    let size:CGSize
    let scene,line,scroll,menu,hide,button:CGRect
    let cap:[Int]

    @MainActor static func capture(_ app:XCUIApplication,_ step:Int,_ text:String,why:inout Int)->Self? {
        guard app.state == .runningForeground,let tree=try? app.snapshot() else {why=1;return nil}
        let ids=["scene-surface","next-line","reader-menu","nav-window-hide","nav-window-size"]
        var boxes=[String:CGRect](), window:CGRect?,scroll:CGRect?,owners=0,windows=0
        var seen=0,blocked=false,mask=[Int](),size:CGSize?
        @MainActor func read(_ item:any XCUIElementSnapshot,_ depth:Int)->Int {
            guard !blocked,depth<96,seen<4096 else { why=2;blocked=true;return 0 }
            seen+=1
            if item.elementType == .alert || item.elementType == .keyboard {why=3;blocked=true;return 0}
            var tags=0
            let id=item.identifier
            if let i=ids.firstIndex(of:id) {
                guard item.isEnabled else {why=4+i;blocked=true;return 0};guard boxes[id]==nil else {why=9+i;blocked=true;return 0}
                boxes[id]=item.frame
                tags |= 1<<i
                if id=="next-line" {
                    guard item.elementType == .button,item.label==text else {why=14;blocked=true;return 0};guard
                          let value=CaptionObservation.read(item.value as? String) else {why=15;blocked=true;return 0}
                    mask=value.dropFirst(5).split(separator:",").compactMap {Int($0)}
                }
                if id=="nav-window-size" { size=CaptionWindowRule.size(item.value as? String,step:step) }
            }
            for child in item.children {
                if blocked { break }
                tags |= read(child,depth+1)
            }
            if item.elementType == .window && tags != 0 {
                windows+=1
                if tags==31 {window=item.frame}
            }
            if item.elementType == .scrollView && tags & 2 != 0 {
                owners+=1
                if tags==2 {scroll=item.frame}
            }
            return tags
        }
        let found=read(tree,0);guard found==31,!blocked else {if !blocked {why=20+found};return nil};guard windows==1,let window else {why=52;return nil};guard owners==1,let scroll else {why=53;return nil};guard let size else {why=54;return nil};guard
              let scene=boxes[ids[0]],let line=boxes[ids[1]],let menu=boxes[ids[2]],
              let hide=boxes[ids[3]],let button=boxes[ids[4]] else {why=56;return nil};guard
              CaptionWindowRule.stable(mask) else {why=55;return nil};guard
              CaptionWindowRule.layout(window,size,step,scene:scene,line:line,scroll:scroll,
                                       menu:menu,hide:hide,key:button,why:&why) else {return nil}
        return Self(size:size,scene:scene,line:line,scroll:scroll,menu:menu,hide:hide,button:button,cap:mask)
    }
}

extension FairiesUITests {
    @MainActor private func measuredWindow(_ app:XCUIApplication,_ step:Int,_ text:String,_ action:Int)->CaptionWindowShot? {
        var current:CaptionWindowShot?,last:CaptionWindowShot?;var why=0,captured=0,aligned=0;var logged=Set<Int>()
        eventually("CW136 \(step) \(action)",seconds:11,failure:{"CWQ=\(why),\(captured),\(aligned) "+self.detail("next-line",app,#line)}) {
            guard let row=CaptionWindowShot.capture(app,step,text,why:&why) else {last=nil;return false};captured+=1
            defer {last=row}
            guard last==row else {why=last==nil ? 64:65;return false};aligned+=1
            let line=self.node("next-line",app)
            let live=line.frame
            guard line.isEnabled,line.isHittable else {why=66;return false}
            guard live==line.frame,
                  CaptionGrid32.observe(row.line,live,step:step,op:action,group:1,logged:&logged)
            else {why=67;return false}
            current=row
            return true
        }
        return current
    }

    @MainActor private func narrowToolbar(_ app:XCUIApplication) {
        let area=reachable("reader-tools-scroll",app)
        let scene=reachable("scene-surface",app)
        let menu=node("reader-menu",app)
        let hide=node("nav-window-hide",app)
        for attempt in 0...2 {
            if menu.exists,hide.exists,CaptionWindowRule.within(menu.frame,area.frame),
               CaptionWindowRule.within(hide.frame,area.frame),menu.isHittable,hide.isHittable { return }
            guard attempt<2 else {break}
            if area.frame.midY<scene.frame.midY { area.swipeUp() } else { area.swipeDown() }
        }
        XCTFail("CW136 3 6 "+detail("next-line",app,#line))
    }

    @MainActor private func resizeCaption(_ app:XCUIApplication,_ text:String) {
        print("NAV-TEN46",21210); rotate(.landscapeRight,app,near:"next-line")
        for step in 1...4 {
            let selector=node("nav-window-size",app)
            print("NAV-TEN46",21240+step); eventually("CW136 \(step) 1",seconds:10,failure:{self.detail("next-line",app,#line)}) {
                selector.exists && selector.isHittable &&
                    CaptionWindowRule.size(selector.value as? String,step:step) != nil
            }
            if step==3 { narrowToolbar(app) }
            guard let start=measuredWindow(app,step,text,2) else {return}
            if step==2 {
                print("NAV-MR13",7,0,1); tap("reader-menu",app)
                print("NAV-MR13",7,0,2); reachable("generic-menu-list",app)
                print("NAV-MR13",7,0,3); absent("next-line",app)
                print("NAV-MR13",7,0,4); tap("panel-done",app)
                print("NAV-MR13",7,0,5); guard let restored=measuredWindow(app,step,text,3) else {return}
                print("NAV-MR13",7,0,6); compare22(start,restored); XCTAssertTrue(restored==start,"CW136 2 3 "+detail("next-line",app,#line))
            }
            if step==3 {
                tap("nav-window-hide",app)
                absent("next-line",app)
                absent("reader-menu",app)
                let scene=reachable("scene-surface",app)
                XCTAssertEqual(scene.frame.width,start.size.width,accuracy:0.6)
                XCTAssertEqual(scene.frame.height,start.size.height,accuracy:0.6)
                XCTAssertFalse(scene.frame.intersects(selector.frame))
                scene.tap()
                narrowToolbar(app)
                guard let restored=measuredWindow(app,step,text,4) else {return}
                XCTAssertTrue(restored==start,"CW136 3 4 "+detail("next-line",app,#line))
            }
            if step==3 || step==4 {
                let viewport=app.scrollViews.containing(.button,identifier:"next-line").firstMatch
                var logged=Set<Int>()
                guard viewport.exists else { XCTFail("No caption viewport"); return }
                let rect=viewport.frame
                guard viewport.frame==rect,
                      CaptionGrid32.observe(start.scroll,rect,step:step,op:5,group:2,logged:&logged) else {
                    XCTFail("CW136 \(step) 5 "+detail("next-line",app,#line)); return
                }
                let before=sampleScreen(app,near:"next-line",region:viewport)
                let up=start.menu.midY<start.scroll.midY
                if up { viewport.swipeUp() } else { viewport.swipeDown() }
                guard let moved=measuredWindow(app,step,text,7) else {return}
                XCTAssertTrue(moved.scroll==start.scroll && moved.line==start.line && moved.menu==start.menu)
                let after=sampleScreen(app,near:"next-line",region:viewport)
                let motion=difference(before,after)
                XCTAssertGreaterThan(motion,32,"CW136 \(step) 7 "+detail("next-line",app,#line))
                for attempt in 1...3 {
                    if up { viewport.swipeDown() } else { viewport.swipeUp() }
                    guard let restored=measuredWindow(app,step,text,8) else {return}
                    XCTAssertTrue(restored.scroll==start.scroll && restored.line==start.line && restored.menu==start.menu)
                    let pixels=sampleScreen(app,near:"next-line",region:viewport)
                    if difference(before,pixels)<min(115,max(4,motion/4)) { break }
                    if attempt==3 { XCTFail("CW136 \(step) 8 "+detail("next-line",app,#line)) }
                }
            }
            guard let end=measuredWindow(app,step,text,9) else {return}
            XCTAssertTrue(end.size==start.size && end.cap[5...8]==start.cap[5...8])
            print("NAV-CW136",step,Int(end.size.width),Int(end.size.height),
                  Int(end.line.width.rounded()),Int(end.line.height.rounded()),end.cap.map {String($0)}.joined(separator:","))
            if step<4 { tap("nav-window-size",app) }
        }
        rotate(.landscapeLeft,app,near:"next-line")
        absent("nav-window-size",app)
        XCTAssertTrue(reachable("next-line",app).label==text,"CW136 5 9 "+detail("next-line",app,#line))
    }
}

// Disposable iPad retry only. Keep the original title query and both landscape guards.
extension FairiesUITests {
    @MainActor private func padTitle136(_ app: XCUIApplication) -> Bool {
        guard name.contains("testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots") else {
            return app.buttons.matching(identifier:"start").firstMatch.waitForExistence(timeout:32)
        }
        print("NAV-PD136 3 1")
        let start=ProcessInfo.processInfo.systemUptime
        var attempts=0,miss=0,stable=0,previous:[CGRect]?
        while true {
            guard app.state == .runningForeground else { return false }
            attempts+=1
            var total=0,rejected=false,pair:[CGRect]?
            @MainActor func collect(_ node:any XCUIElementSnapshot,_ owner:CGRect?,_ depth:Int) {
                guard !rejected,total<4096,depth<96 else {rejected=true;return}
                total+=1
                let box=node.elementType == .window ? node.frame:owner
                if node.identifier == "start" {
                    guard pair==nil,node.elementType == .button,node.isEnabled,let host=box,
                          host.width>=host.height,!host.isEmpty,!node.frame.isEmpty,
                          host.contains(node.frame),[host,node.frame].allSatisfy({ rect in
                              [rect.minX,rect.minY,rect.width,rect.height].allSatisfy { $0.isFinite }
                          }) else {rejected=true;return}
                    pair=[host,node.frame]
                }
                for child in node.children {
                    if rejected {return}
                    collect(child,box,depth+1)
                }
            }
            if let tree=try? app.snapshot() {collect(tree,nil,0)}
            else {miss+=1}
            let elapsed=ProcessInfo.processInfo.systemUptime-start
            let remaining=32-elapsed
            if !rejected,let pair {
                stable = pair==previous ? stable+1:1
                previous=pair
            } else {stable=0;previous=nil}
            guard remaining>0,stable<3 else {
                print("NAV-PD136 3 2",min(attempts,9999),min(miss,9999),stable,
                      min(999999,Int(elapsed*1000)))
                guard remaining>0,stable==3 else {return false}
                let found=app.buttons.matching(identifier:"start").firstMatch.waitForExistence(timeout:remaining)
                print("NAV-PD136 3 3",found ? 1:0)
                return found
            }
            RunLoop.current.run(until:Date().addingTimeInterval(min(0.12,remaining)))
        }
    }

    @MainActor private func padZoom136(_ name:String,_ raw:String,_ state:[Int],_ phase:Int) -> String {
        let fields310=raw.split(separator:"|",omittingEmptySubsequences:false)
        let parts=Array(fields310.prefix(2))
        let original=String(parts.first ?? "")
        let tag:Int
        switch name {
        case "settings-insert":tag=1
        case "desktop":tag=2
        case "saved-frame":tag=3
        default:return original
        }
        defer {
            if fields310.count==3 {
                let marks=fields310[2].split(separator:",",omittingEmptySubsequences:false)
                let values=marks.compactMap { Int($0) }
                if marks.count==10,values.count==10,values.allSatisfy({(0...9999).contains($0)}) {
                    print("NAV-PF310",tag,phase,1,values.map {String($0)}.joined(separator:" "))
                } else {print("NAV-PF310",tag,phase,0)}
            } else {print("NAV-PF310",tag,phase,0)}
        }
        guard parts.count==2,original.hasPrefix("gesture-"),state.count==8,
              state.allSatisfy({(0...10000).contains($0)}) else {
            print("NAV-PD136",tag,phase,0)
            return original
        }
        let fields=original.dropFirst(8).split(separator:",",omittingEmptySubsequences:false)
        let extra=parts[1].split(separator:",",omittingEmptySubsequences:false)
        let values=(fields+extra).compactMap {Int($0)}
        guard fields.count==7,extra.count==9,values.count==16,
              values.allSatisfy({(0...9999).contains($0)}) else {
            print("NAV-PD136",tag,phase,0)
            return original
        }
        print("NAV-PD136",tag,phase,1,(values+state).map {String($0)}.joined(separator:" "))
        return original
    }
}

private enum CaptionGrid32 {
    private static func edges(_ r:CGRect) -> [CGFloat] {
        [r.minX,r.minY,r.maxX,r.maxY]
    }

    static func code(_ expected:CGRect, _ live:CGRect) -> Int {
        guard [expected,live].allSatisfy({ rect in
            !rect.isNull && !rect.isEmpty && min(rect.width,rect.height) >= 43.95 &&
                edges(rect).allSatisfy { $0.isFinite && abs($0) <= 32768 }
        }) else { return 5 }
        if live == expected { return 1 }
        if expected.integral == live || live.integral == expected { return 2 }
        let a=edges(expected), b=edges(live)
        // Keep the existing grid conversions. Across AX APIs only, also accept
        // four zero deltas at the same millipoint precision as NAV-CWG32.
        for scale: CGFloat in [1,2,3] {
            func onGrid(_ values:[CGFloat])->[CGFloat] {
                values.map { ($0*scale).rounded()/scale }
            }
            if onGrid(a)==b || onGrid(b)==a { return scale==1 ? 3:4 }
        }
        return zip(a,b).allSatisfy { x,y in (abs(x-y)*1000).rounded()==0 } ? 4:6
    }

    static func observe(_ expected:CGRect, _ live:CGRect, step:Int, op:Int, group:Int,
                        logged:inout Set<Int>) -> Bool {
        let result=code(expected,live)
        if logged.insert(result).inserted {
            let differences=zip(edges(expected),edges(live)).map { a,b -> Int in
                let d=abs(a-b)*1000
                return d.isFinite ? Int(min(65535,d.rounded())) : 65535
            }
            print("NAV-CWG32",step,op,group,result,differences[0],differences[1],differences[2],differences[3])
        }
        return result <= 4
    }
}

#endif

#if os(iOS) && targetEnvironment(simulator)
// centerShade's six symmetric weights on each axis tolerate a half turn.
// A caption compares congruent viewports; it can be wider OR taller.
private enum Plate32 {
    static func valid(_ view:CGRect,in owner:CGRect,plate:Bool)->Bool {
        !view.isEmpty && owner.width>owner.height && min(view.width,view.height)>=43.95 &&
        owner.insetBy(dx:-2,dy:-2).contains(view) &&
        (!plate || abs(view.width/view.height-16.0/9.0)<=0.02)
    }
    static func turn(_ raw:CGSize,for frame:CGRect)->Bool? {
        guard !frame.isEmpty,raw.width.isFinite,raw.height.isFinite,min(raw.width,raw.height)>0 else { return nil }
        let normal=abs(raw.width*frame.height-raw.height*frame.width)
        let turned=abs(raw.height*frame.height-raw.width*frame.width)
        let swap=turned<normal
        guard min(normal,turned)<=3*(frame.width+frame.height),
              (swap ? raw.height:raw.width)+2>=frame.width,
              (swap ? raw.width:raw.height)+2>=frame.height else { return nil }
        return swap
    }
    // Some element captures describe the full surface or an empty image.
    // A window fallback must be cropped back to the *same* viewport.
    static func crop(_ raw:CGSize,_ owner:CGRect,_ view:CGRect,_ axis:Int)->CGRect? {
        guard valid(view,in:owner,plate:false),let rotated=turn(raw,for:owner) else { return nil }
        let local=view.offsetBy(dx:-owner.minX,dy:-owner.minY)
        var region=local,extent=owner.size
        if rotated {
            let centered=abs(view.midX-owner.midX)<=0.5 && abs(view.midY-owner.midY)<=0.5
            guard centered || axis==1 || axis==2 else { return nil }
            extent=CGSize(width:owner.height,height:owner.width)
            region=axis==2
                ? CGRect(x:local.minY,y:owner.width-local.maxX,width:local.height,height:local.width)
                : CGRect(x:owner.height-local.maxY,y:local.minX,width:local.height,height:local.width)
        }
        let sx=raw.width/extent.width,sy=raw.height/extent.height
        let box=CGRect(x:region.minX*sx,y:region.minY*sy,width:region.width*sx,height:region.height*sy)
            .integral.intersection(CGRect(origin:.zero,size:raw))
        return turn(box.size,for:view) != nil ? box:nil
    }
}

@MainActor private struct PlateShot32 {
    let cgImage:CGImage?
    let windowSize:CGSize
    let rotated:Bool
    static func capture(_ w:XCUIElement,_ owner:CGRect,_ id:String,_ element:XCUIElement?)->Self {
        let plate=["desktop-original","saved-frame-original","settings-insert-original"].contains(id)
        guard (plate || id=="next-line"),let element else {
            let image=element?.screenshot().image ?? w.screenshot().image
            return Self(cgImage:image.cgImage,windowSize:image.size,rotated:false)
        }
        let missing=Self(cgImage:nil,windowSize:owner.size,rotated:false)
        guard element.exists else { return missing }
        let frame=element.frame
        guard Plate32.valid(frame,in:owner,plate:plate) else { return missing }
        func sample(_ image:CGImage)->Self? {
            let raw=CGSize(width:image.width,height:image.height)
            guard let rotated=Plate32.turn(raw,for:frame),element.exists,element.frame==frame else { return nil }
            return Self(cgImage:image,windowSize:owner.size,rotated:rotated)
        }
        if id != "desktop-original",let image=element.screenshot().image.cgImage,let shot=sample(image) { return shot }
        guard element.exists,element.frame==frame,w.frame==owner,
              let full=w.screenshot().image.cgImage else { return missing }
        let raw=CGSize(width:full.width,height:full.height)
        var axis=0
        if raw.width<raw.height && (abs(frame.midX-owner.midX)>0.5 || abs(frame.midY-owner.midY)>0.5) {
            switch WindowGate.axes(w,owner) {
            case .left?: axis=1
            case .right?: axis=2
            default: return missing
            }
        }
        guard let box=Plate32.crop(raw,owner,frame,axis),let part=full.cropping(to:box),
              element.exists,element.frame==frame else { return missing }
        return sample(part) ?? missing
    }
    func draw(_ context:CGContext,_ image:CGImage,_ box:CGRect) {
        guard rotated else { context.draw(image,in:box);return }
        context.saveGState()
        context.translateBy(x:box.width,y:0)
        context.rotate(by:CGFloat.pi/2)
        context.draw(image,in:CGRect(x:0,y:0,width:box.height,height:box.width))
        context.restoreGState()
    }
}
#endif

#if os(iOS) && targetEnvironment(simulator)
// At fit the desktop changes between two preloaded images of identical size.
// The AX percentage can precede the rendered frame. Both endpoints use the
// same window crop and must present the same centre twice, without reference
// to the expected value. A persistent mismatch still fails the original test.
private extension FairiesUITests {
    @MainActor func fitShade46(_ name:String,_ app:XCUIApplication,sourceLine:UInt=#line)->Int {
        guard name=="desktop" else { return centerShade(name,app,sourceLine:sourceLine) }
        let focus=settledFocus(name,app)
        guard focus.count==8,focus[6]==0,zoomValue(name,app)==100 else {
            XCTFail("desktop is not at rest line \(sourceLine)")
            return -1
        }
        guard abs(focus[0]-5000)<50,abs(focus[1]-5000)<50 else {
            XCTFail("desktop fit off centre line \(sourceLine)")
            return -1
        }
        let view=node("desktop-original",app), image=node("desktop-sheet",app)
        let bounds=view.frame, frame=image.frame
        guard !frame.isEmpty,bounds.insetBy(dx:-1.2,dy:-1.2).contains(frame),
              abs(bounds.midX-frame.midX)<2,abs(bounds.midY-frame.midY)<2 else {
            XCTFail("desktop fit moved line \(sourceLine)")
            return -1
        }
        var previous:Int?
        for _ in 0..<3 {
            let shade=centerShade(name,app,sourceLine:sourceLine)
            guard (0...255).contains(shade),view.exists,image.exists,
                  view.frame==bounds,image.frame==frame,zoomValue(name,app)==100,
                  probe(name,app)==focus,!node("original-help-label",app).exists else {
                XCTFail("desktop changed during capture line \(sourceLine)")
                return -1
            }
            if previous==shade { return shade }
            previous=shade
        }
        XCTFail("desktop fit not stable line \(sourceLine)")
        return -1
    }
}
#endif

#if os(iOS) && targetEnvironment(simulator)
extension FairiesUITests {
    // The generic menu is a dismissible system sheet. Reveal a lower
    // row by moving the content up. Never pull the sheet down simply
    // because the desired row is temporarily absent or not yet hittable.
    @MainActor private func rapidChild13(_ key:String,_ app:XCUIApplication,turn:Int) {
        let list=node("generic-menu-list",app)
        func note(_ n:Int,_ state:Int) { print("NAV-MR13",turn,n,state) }
        note(0,1)
        guard list.waitForExistence(timeout:8) else {
            note(0,2); XCTFail("parent before "+key); return
        }
        let item=node(key,app)
        note(0,3); var observed=list.waitForExistence(timeout:8)
        guard observed else {
            note(0,4); XCTFail("parent during "+key); return
        }
        var moved=0
        var stationary=0
        while true {
            guard observed || list.exists else {note(moved,5); XCTFail("parent left "+key); return}; observed=false
            let bounds=list.frame
            let box=item.exists ? item.frame : .zero
            let live = !box.isEmpty && item.isHittable
            let request=Self.rapidMove13(bounds,box,live)
            if request==1 {
                guard list.exists, item.exists, item.isHittable,
                      list.frame.insetBy(dx:-2,dy:-2).contains(item.frame) else {
                    note(moved,6); XCTFail("child changed "+key); return
                }
                note(moved,7)
                item.tap()
                note(moved,8)
                break
            }
            if request==0 {
                guard stationary<5 else {
                    note(moved,9); XCTFail("stationary child "+key); return
                }
                stationary+=1
                RunLoop.current.run(until:Date().addingTimeInterval(0.12))
                continue
            }
            guard moved<12 else {note(moved,10); XCTFail("Unreachable child "+key); return}
            moved+=1
            stationary=0
            if request==3 {
                note(moved,11)
                list.swipeDown()
            } else {
                note(moved,12)
                list.swipeUp()
            }
        }
        reachable("sheet-back",app)
        note(moved,13)
        absent("panel-done",app)
        note(moved,14)
    }

    // 0 wait, 1 tap, 2 advance the list, 3 proven above the visible list.
    private static func rapidMove13(_ list:CGRect,_ item:CGRect,_ hit:Bool)->Int {
        guard !list.isEmpty, !list.isInfinite, list.midX.isFinite, list.midY.isFinite else { return 0 }
        guard !item.isEmpty, !item.isInfinite, item.midX.isFinite, item.midY.isFinite else { return 2 }
        let bounds=list.insetBy(dx:-2,dy:-2)
        if bounds.contains(item) { return hit ? 1:0 }
        guard item.midX>=bounds.minX && item.midX<=bounds.maxX && item.height<=bounds.height else { return 0 }
        if item.minY<bounds.minY { return 3 }
        return item.maxY>bounds.maxY ? 2:0
    }
}
#endif

#if os(iOS) && targetEnvironment(simulator)
// Append-only probes. Keep the original assertion sites and all four caption measurements.
extension FairiesUITests {
    @MainActor private func checkpoint22(_ code: Int) {
        print("NAV-TEN46",code)
    }

    @MainActor private func compare22(_ before: CaptionWindowShot, _ after: CaptionWindowShot) {
        checkpoint22(23000)
        let changed = [before.size != after.size, before.scene != after.scene,
                       before.line != after.line, before.scroll != after.scroll,
                       before.menu != after.menu, before.hide != after.hide,
                       before.button != after.button, before.cap != after.cap]
        for (index,differs) in changed.enumerated() where differs {
            checkpoint22(23001+index)
        }
        // The existing stable predicate validates exactly nine entries.
        for (index,pair) in zip(before.cap,after.cap).enumerated() where pair.0 != pair.1 {
            checkpoint22(23010+index)
        }
        checkpoint22(23099)
    }

    @MainActor private func seek22(_ item: XCUIElement, in list: XCUIElement,
                                   sequence: Int) -> Bool {
        // A miss after drag 12 has to be observed just like the initial sample.
        // A visible but transiently inactive row gets a bounded settling window.
        var previous = 0
        for move in 0...12 {
            guard list.exists else { checkpoint22(sequence+move*10+8); return false }
            let frame = list.frame
            guard !frame.isEmpty, frame.width.isFinite, frame.height.isFinite else {
                checkpoint22(sequence+move*10+8)
                return false
            }
            let region = frame.insetBy(dx:-2,dy:-2)
            var box = item.exists ? item.frame : .null
            if !box.isEmpty && region.contains(box) {
                for poll in 0...4 {
                    if item.isHittable && item.isEnabled && item.exists && list.exists &&
                        list.frame.insetBy(dx:-2,dy:-2).contains(item.frame) {
                        checkpoint22(sequence+move*10+9)
                        item.tap()
                        return true
                    }
                    if poll == 4 { break }
                    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.12))
                    box = item.exists ? item.frame : .null
                    if box.isEmpty || !region.contains(box) { break }
                }
            }

            var reason = 1
            if !box.isEmpty {
                if box.minY < region.minY { reason=2 }
                else if box.maxY > region.maxY { reason=3 }
                else if !region.contains(box) { reason=4 }
                else if !item.isEnabled { reason=5 }
                else { reason=6 }
            }
            checkpoint22(sequence+move*10+reason)
            guard move < 12 else { break }
            // Keep overlapping pages, especially for the phone's short landscape Form.
            // A label occluded by the bar is moved toward the middle of the list.
            let reverse = reason == 2 || (reason == 6 && box.midY < frame.midY)
            let small = reason == 2 || reason == 3 || reason == 6 || previous == 2
            let top: CGFloat = small ? 0.47 : 0.28
            let bottom: CGFloat = small ? 0.72 : 0.84
            // Stay near the list margin, away from centred slider thumbs.
            let start = list.coordinate(withNormalizedOffset:CGVector(dx:0.08,dy:reverse ? top : bottom))
            let end = list.coordinate(withNormalizedOffset:CGVector(dx:0.08,dy:reverse ? bottom : top))
            start.press(forDuration:0.06, thenDragTo:end, withVelocity:.slow, thenHoldForDuration:0.12)
            previous=reason
        }
        return false
    }

    @MainActor private func returnAlert22(_ app: XCUIApplication, choice: String) {
        let alerts=app.alerts
        let selected=alerts.buttons.matching(identifier:choice)
        eventually("return title prompt",seconds:12) {
            alerts.count==1 && selected.count==1 &&
                selected.firstMatch.isEnabled && selected.firstMatch.isHittable
        }
        guard alerts.count==1, selected.count==1 else { return }
        selected.firstMatch.tap()
        eventually("close return title prompt",seconds:12) { alerts.count==0 }
    }

    @MainActor private func menuChanges22(_ app: XCUIApplication) {
        checkpoint22(24000)
        let original=reachable("next-line",app).label
        tap("reader-menu",app)
        let menu=reachable("generic-menu-list",app)
        checkpoint22(24001)
        guard seek22(node("menu-settings",app),in:menu,sequence:24100) else {
            XCTFail("settings entry"); return
        }
        reachable("sheet-back",app)
        let form=app.collectionViews.firstMatch
        XCTAssertTrue(form.waitForExistence(timeout:8))
        checkpoint22(24300)
        guard seek22(node("form-input-mapping",app),in:form,sequence:24400) else {
            XCTFail("input mapping entry"); return
        }
        checkpoint22(24600)
        reachable("input-map-cancel",app)
        for (i,key) in ["input-map-gamepad","input-map-mouse","input-map-keyboard"].enumerated() {
            tap(key,app)
            eventually("selected input device",seconds:10) {
                let item=self.node(key,app)
                return item.exists && item.isSelected && item.isEnabled && item.isHittable
            }
            checkpoint22(24601+i)
        }
        tap("input-map-cancel",app)
        absent("input-map-cancel",app)
        reachable("sheet-back",app)
        checkpoint22(24604)
        tap("sheet-back",app)
        reachable("generic-menu-list",app)
        tap("panel-done",app)
        XCTAssertEqual(reachable("next-line",app).label,original)
        checkpoint22(24605)

        // Enter the title route twice, first preserving the current reading session.
        tap("reader-menu",app)
        reachable("generic-menu-list",app)
        tap("return-title",app)
        checkpoint22(24606)
        returnAlert22(app,choice:"return-title-cancel")
        reachable("return-title",app)
        tap("panel-done",app)
        XCTAssertEqual(reachable("next-line",app).label,original)
        checkpoint22(24607)
        tap("reader-menu",app)
        reachable("generic-menu-list",app)
        tap("return-title",app)
        checkpoint22(24608)
        returnAlert22(app,choice:"return-title-confirm")
        reachable("start",app)
        reachable("title-settings",app)
        absent("generic-menu-list",app)
        absent("next-line",app)
        checkpoint22(24609)
    }
}
#endif
