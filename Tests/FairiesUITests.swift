#if os(iOS) && targetEnvironment(simulator)
import XCTest
import UIKit

/// Fresh temporary profiles and flat, synthetic colors only.
/// All buttons are reached through the UI. The tests use the existing generated atlas.
final class FairiesUITests: XCTestCase {
    // Only the affected methods emit public operation names. Other selectors
    // are represented by "other". Never emit app text or query descriptions.
    @MainActor private var lastAXMarker = ""
    @MainActor private func markAX(_ phase:String,_ id:String,_ line:UInt) {
        guard name.contains("testClassicDirectPanelsAndGroupReturn") ||
              name.contains("testFirstReaderFrameOpensMenuAndResumesAtSameLine") ||
              name.contains("testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots") ||
              name.contains("testBilingualChoiceRowsStaySeparatedAndDoNotLeakIntoEnd") ||
              name.contains("testOriginalNestedHelpAndOpacityKeepsParent") ||
              name.contains("testSaveCommentSingleKeysBurstAndReopen") ||
              name.contains("testSettingsInsertZoomReturnsToSameTabAndReadingLine") ||
              name.contains("testShortTitleNeedsHorizontalScrollBothWays") else { return }
        let ids:Set<String> = [
            "other","start","resume","load","pick-page",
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
        let launch = XCUIApplication()
        let device = XCUIDevice.shared
        let previous = device.orientation
        defer {
            if launch.state != .notRunning { launch.terminate() }
            XCTAssertTrue(launch.wait(for:.notRunning,timeout:12))
            if previous != device.orientation && (previous.isPortrait || previous.isLandscape) {
                device.orientation = previous
            }
        }
        launch.launchArguments = ["-SessionCheck"] + (flag.map { [$0] } ?? []) +
                              ["-AppleLanguages", "(zh-Hans)",
                               "-AppleLocale", "zh_CN", "-SpeechLocalMandarin", "NO"] + extra
        launch.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        if device.orientation != .landscapeLeft {
            device.orientation = .landscapeLeft
            eventually("initial landscape") { device.orientation == .landscapeLeft }
        }
        markAX("launch","start",#line)
        launch.launch()
        XCTAssertTrue(launch.wait(for:.runningForeground,timeout:25))
        // A preceding method might have rotated then terminated its scene.
        // Get a fresh AX proxy after foreground entry. Let the scene settle
        // before traversing buttons. Never launch a second time.
        let app=XCUIApplication()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        markAX("settle","start",#line)
        RunLoop.current.run(until:Date().addingTimeInterval(UIDevice.current.userInterfaceIdiom == .pad ? 0.9:0.3))
        guard app.state == .runningForeground else { XCTFail("Lost foreground before window query"); return }
        markAX("window","start",#line)
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout:16))
        markAX("geometry","start",#line)
        var previousWindow:CGRect?
        var nextGeometry=0.0
        eventually("stable launch window",seconds:10,observations:2) {
            guard ProcessInfo.processInfo.systemUptime>=nextGeometry else { return false }
            defer { nextGeometry=ProcessInfo.processInfo.systemUptime+0.4 }
            guard app.state == .runningForeground else { previousWindow=nil; return false }
            let window=app.windows.firstMatch
            guard window.exists else { previousWindow=nil; return false }
            let frame=window.frame
            guard !frame.isEmpty,frame.width>=frame.height,
                  [frame.minX,frame.minY,frame.width,frame.height].allSatisfy({$0.isFinite})
            else { previousWindow=nil; return false }
            defer { previousWindow=frame }
            return previousWindow==frame
        }
        markAX("title-query","start",#line)
        XCTAssertTrue(app.buttons.matching(identifier:"start").firstMatch.waitForExistence(timeout:32))
        // The startup surface and the selected title can expose different
        // elements at the same identifier. Wait for two real landscape frames.
        markAX("title","start",#line)
        var previousTitle:CGRect?
        eventually("stable title",seconds:40,failure:{self.detail("start",app,#line)}) {
            let window=app.windows.firstMatch
            let buttons=app.buttons.matching(identifier:"start")
            guard app.state == .runningForeground,window.exists else { previousTitle=nil; return false }
            let bounds=window.frame
            guard bounds.width>=bounds.height,buttons.count==1 else { previousTitle=nil; return false }
            let start=buttons.firstMatch
            guard start.exists,start.isEnabled,start.isHittable else { previousTitle=nil; return false }
            let frame=start.frame
            guard !frame.isEmpty else { previousTitle=nil; return false }
            defer { previousTitle=frame }
            return previousTitle == frame
        }
        run(app)
    }

    @MainActor private func node(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    // Failures carry only known identifiers, state and geometry. No labels,
    // typed values, accessibility dumps, screenshots or device paths.
    @MainActor private func detail(_ id:String,_ app:XCUIApplication,_ line:UInt) -> String {
        let matches=app.descendants(matching:.any).matching(identifier:id)
        let count=matches.count
        var result="line \(line) \(id) n=\(count) b=\(app.buttons.matching(identifier:id).count)"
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
            result += element.isSelected ? "s":"-"
        }
        let active=["reader-menu","menu-actions","start","panel-done","sheet-back",
                    "title-picture","test-column","gallery-jump-field","guide-close"]
        let landmarks=active.enumerated().compactMap { offset,key in
            self.node(key,app).exists ? String(offset):nil
        }.joined()
        return result+" w\(app.windows.count) k\(app.keyboards.count) a\(app.alerts.count) ui"+landmarks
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
            if buttons.count==1,wrappers.count==1,toolbar.count==1,
               !buttons.firstMatch.frame.isEmpty,buttons.firstMatch.frame==wrappers.firstMatch.frame,
               buttons.firstMatch.frame==toolbar.firstMatch.frame {
                return buttons.firstMatch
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
        var element = node(id, app)
        var previous:CGRect?
        let toolbarControl=id=="sheet-back" || id=="panel-done"
        eventually(id,seconds:title ? 28:18,observations:2,failure:{self.detail(id,app,line)}) {
            self.markAX("hit",id,line)
            element=self.node(id,app)
            if toolbarControl { element=app.buttons.matching(identifier:id).firstMatch }
            guard element.exists,element.isEnabled==enabled,element.isHittable || !enabled
            else { previous=nil; return false }
            guard title else { return true }
            let buttons=app.buttons.matching(identifier:id)
            guard app.state == .runningForeground,buttons.count==1 else { previous=nil; return false }
            let button=buttons.firstMatch
            guard button.exists,button.isEnabled==enabled,button.isHittable || !enabled
            else { previous=nil; return false }
            let frame=button.frame
            defer { previous=frame; element=button }
            return !frame.isEmpty && previous==frame
        }
        markAX("unique",id,line)
        element=uniqueTarget(id,app,item:element,line:line)
        XCTAssertFalse(element.frame.isEmpty)
        return element
    }

    @MainActor private func tap(_ id: String, _ app: XCUIApplication,line:UInt = #line) {
        let target=reachable(id, app,line:line)
        markAX("touch",id,line)
        target.tap()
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
                                   _ app: XCUIApplication) {
        XCUIDevice.shared.orientation = orientation
        let window = app.windows.firstMatch
        var stable = 0
        var lastFrame = CGRect.null
        eventually("landscape direction and stable host",seconds:28,observations:5) {
            guard XCUIDevice.shared.orientation == orientation, window.exists,
                  window.frame.height > 0, window.frame.width >= window.frame.height
            else { stable = 0; return false }
            stable = window.frame == lastFrame ? stable + 1 : 0
            lastFrame = window.frame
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

    @MainActor private func centerTap(_ app: XCUIApplication) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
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
            let bounds=region.frame.intersection(app.windows.firstMatch.frame)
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
                rotate(direction, app)
                centerTap(app)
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
                let source=sampleScreen(app)
                tap("guide-text",app)
                assertChanged(source,sampleScreen(app),"manual switched to its verified background")
                tap("guide-text",app)
                assertSame(source,sampleScreen(app),"manual restored the same page")
                sheet.doubleTap()
                eventually("zoomed") { (sheet.value as? String) == "300%" }
                reachable("guide-close", app)
                reachable("guide-export", app)
                tap("guide-hide", app)
                absent("guide-close", app)
                centerTap(app)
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
                rotate(direction, app)
                centerTap(app)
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
            plate.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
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
                rotate(direction, app)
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
                centerTap(app)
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
            centerTap(app)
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
                centerTap(app)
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
            let original=sampleScreen(app)
            tap("reader-menu", app)
            reachable("menu-tab-1",app)
            let menu=sampleScreen(app)
            assertChanged(original,menu,"first frame menu")
            tap("menu-tab-1",app)
            revealInMenu("return-home", app)
            tap("confirm", app)
            reachable("start", app)
            absent("reader-menu", app)
            tap("resume", app)
            XCTAssertEqual(reachable("next-line", app).label, first)
            assertChanged(menu,sampleScreen(app),"return to original line")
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
            assertDock(app,picture:"title-picture",controls:tools)
            let before=sampleScreen(app)
            tap("title-picture", app)
            absent("start", app)
            absent("manage", app)
            let hidden=sampleScreen(app)
            assertChanged(before,hidden,"title controls hidden")
            tap("title-picture", app)
            reachable("start", app)
            reachable("manage", app)
            reachable("title-export", app)
            assertDock(app,picture:"title-picture",controls:tools)
            let restored=sampleScreen(app)
            assertChanged(hidden,restored,"title controls restored")
            assertSame(before,restored,"title restoration")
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
            rotate(.landscapeRight, app)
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
            let rail = node("test-row", app)
            XCTAssertTrue(rail.waitForExistence(timeout: 8),detail("test-row",app,#line))
            XCTAssertEqual(app.descendants(matching:.any).matching(identifier:"test-row").count, 1)
            XCTAssertEqual(rail.frame.width,196,accuracy:2)
            XCTAssertEqual(rail.frame.height,48,accuracy:2)
            let start = reachable("start", app)
            let last = node("title-hide", app)
            XCTAssertFalse(last.exists && last.isHittable)
            XCTAssertTrue(rail.frame.contains(start.frame))
            let x = start.frame.midX
            rail.swipeLeft()
            eventually("left displacement") { !start.exists || start.frame.midX < x - 15 }
            for _ in 0..<10 {
                if last.exists && last.isHittable && rail.frame.contains(last.frame) { break }
                rail.swipeLeft()
            }
            XCTAssertTrue(rail.frame.contains(reachable("title-hide", app).frame))
            XCTAssertFalse(start.exists && start.isHittable)
            tap("title-hide", app)
            absent("test-row", app)
            let picture = reachable("title-picture", app)
            XCTAssertLessThanOrEqual(picture.frame.height,106)
            picture.tap()
            XCTAssertTrue(rail.waitForExistence(timeout:8))
            for _ in 0..<10 {
                if last.exists && last.isHittable && rail.frame.contains(last.frame) { break }
                rail.swipeLeft()
            }
            XCTAssertTrue(rail.frame.contains(reachable("title-hide", app).frame))
            XCTAssertFalse(start.exists && start.isHittable)
            for _ in 0..<10 {
                if start.exists && start.isHittable && rail.frame.contains(start.frame) { break }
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
    @MainActor private func sampleScreen(_ app:XCUIApplication) -> [UInt8] {
        let window=app.windows.firstMatch
        let width=96, height=48
        var bytes=[UInt8](repeating:0,count:width*height)
        let shot=window.screenshot().image
        XCTAssertGreaterThan(shot.size.width,shot.size.height)
        guard let pixels=shot.cgImage else { XCTFail("Missing rendered image"); return [] }
        bytes.withUnsafeMutableBytes { raw in
            guard let ctx=CGContext(data:raw.baseAddress,width:width,height:height,bitsPerComponent:8,
                 bytesPerRow:width,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue)
                else { XCTFail("Missing grayscale context");return }
            ctx.interpolationQuality = .high
            ctx.draw(pixels,in:CGRect(x:0,y:0,width:width,height:height))
        }
        let range=Int(bytes.max() ?? 0)-Int(bytes.min() ?? 0)
        XCTAssertGreaterThan(range,10,"blank output")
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
        let host=app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1)
        let image=reachable(picture,app).frame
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
        for _ in 0..<12 {
            if item.exists && item.isHittable && list.frame.insetBy(dx:-2,dy:-2).contains(item.frame) {
                item.tap()
                return
            }
            if item.exists && item.frame.minY<list.frame.minY {list.swipeDown()}
            else {list.swipeUp()}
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
        fixture("-GenericNavigation") { app in
            for _ in 0..<2 {
                tap("title-settings",app)
                tap("panel-done",app)
                reachable("start",app)
                tap("title-saves",app)
                reachable("page-note",app)
                tap("panel-done",app)
                reachable("start",app)
            }
            tap("start",app)
            let initial=reachable("next-line",app).label
            for child in ["menu-history","menu-help","menu-saves","menu-chapters","menu-settings","menu-voices"] {
                tap("reader-menu",app)
                openGeneric(child,app)
                if child=="menu-saves" {
                    for _ in 0..<2 {
                        tap("page-note",app)
                        let field=reachable("page-note-field",app)
                        field.tap()
                        field.typeText("AB")
                        tap("file-edit-cancel",app)
                        XCTAssertNotEqual(reachable("page-note",app).value as? String,"AB")
                    }
                }
                if child=="menu-chapters" {
                    let field=reachable("chapter-search",app)
                    field.tap()
                    field.typeText("1")
                    tap("sheet-back",app)
                    XCTAssertTrue(field.exists,"first Back dismisses search only")
                    reachable("sheet-back",app)
                }
                if child=="menu-settings" {
                    reach("settings-voices",app,in:app.collectionViews.firstMatch)
                    let speaker=app.buttons.matching(NSPredicate(format:"label CONTAINS %@","观测员")).firstMatch
                    XCTAssertTrue(speaker.waitForExistence(timeout:8))
                    speaker.tap()
                    XCTAssertTrue(node("inspector-gain",app).waitForExistence(timeout:8))
                    tap("sheet-back",app)
                    XCTAssertTrue(speaker.waitForExistence(timeout:8))
                    tap("sheet-back",app)
                    XCTAssertTrue(node("settings-voices",app).waitForExistence(timeout:8))
                }
                tap("sheet-back",app)
                XCTAssertTrue(node("generic-menu-list",app).waitForExistence(timeout:8),child)
                tap("panel-done",app)
                XCTAssertEqual(reachable("next-line",app).label,initial,child)
            }
        }
    }
    @MainActor func testGenericChapterRouteReturnsToExactEntry() {
        fixture("-GenericNavigation") { app in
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
                eventually(text){ next.label.contains(text) }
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
            centerTap(app)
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
            XCTAssertTrue(node("help-row-settings-music",app).waitForExistence(timeout:6))
            tap("settings-help-original",app)
            eventually("original expanded") { (self.node("settings-help-original",app).value as? String)=="已展开" }
            tap("settings-help-original",app)
            tap("settings-help-close",app)
            tap("settings-tab-4",app)
            tap("settings-help",app)
            XCTAssertTrue(node("help-row-graphicEffect",app).waitForExistence(timeout:6))
            absent("help-row-settings-music",app)
            tap("settings-help-close",app)
            tap("settings-speed-frame",app)
            reachable("settings-speed-export",app)
            for _ in 0..<4 where node("settings-speed-prev",app).isEnabled {tap("settings-speed-prev",app)}
            reachable("settings-speed-prev",app,enabled:false)
            for number in 1...5 {
                eventually("correct numbered frame") {self.node("settings-speed-label",app).label=="\(number) / 5"}
                if number != 5 {tap("settings-speed-next",app)}
            }
            reachable("settings-speed-next",app,enabled:false)
            tap("settings-speed-text",app)
            absent("settings-speed-label",app)
            tap("settings-speed-hide",app)
            absent("settings-speed-close",app)
            centerTap(app)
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
        let window=app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1)
        var prior=[CGRect]()
        for key in ids {
            let rect=reachable(key,app).frame
            XCTAssertGreaterThanOrEqual(min(rect.width,rect.height),43.95,key)
            XCTAssertTrue(window.contains(rect),key)
            if let maximum { XCTAssertLessThanOrEqual(rect.width,maximum+1,key) }
            XCTAssertTrue(prior.allSatisfy { !$0.insetBy(dx:0.5,dy:0.5).intersects(rect) },key)
            prior.append(rect)
        }
    }
    @MainActor private func checkSearchDepth(_ app:XCUIApplication) {
        let field=reachable("chapter-search",app)
        let original=reachable("panel-done",app).frame
        let host=app.windows.firstMatch.frame
        field.tap()
        field.typeText("north")
        eventually("directory query") { (field.value as? String)=="north" }
        let active=reachable("panel-done",app).frame
        XCTAssertEqual(active.width,original.width,accuracy:1)
        XCTAssertEqual(active.height,original.height,accuracy:1)
        XCTAssertEqual(active.midX,original.midX,accuracy:2)
        XCTAssertEqual(active.midY,original.midY,accuracy:2)
        XCTAssertEqual(host,app.windows.firstMatch.frame)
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
        let area=app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1)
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
            checkCaptionAndPresets(app)
            tap("panel-done",app)
            tap("start",app)
            let line=reachable("next-line",app).label
            for direction in [UIDeviceOrientation.landscapeRight,.landscapeLeft] {
                rotate(direction,app)
                var frames=[CGRect]()
                for key in ["reader-menu","previous-line","next-line","classic-save","classic-load","automatic","hide"] {
                    let control=node(key,app)
                    XCTAssertTrue(control.waitForExistence(timeout:8),key)
                    let r=control.frame
                    XCTAssertGreaterThanOrEqual(min(r.width,r.height),43.95,key)
                    XCTAssertTrue(app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1).contains(r),key)
                    XCTAssertTrue(frames.allSatisfy{!$0.insetBy(dx:0.5,dy:0.5).intersects(r)},key)
                    frames.append(r)
                }
                tap("reader-menu",app)
                tap("menu-tab-2",app)
                parent(app,tab:2)
                let previous=reachable("menu-rate",app).label
                tap("menu-rate",app)
                eventually("rate change") { self.node("menu-rate",app).label != previous }
                revealInMenu("panel-done",app)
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
                let screen=self.sampleScreen(app)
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
            return !rect.isEmpty && app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1).contains(rect)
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
        guard item.exists, let value=item.value as? String, value.hasSuffix("%") else {return -1}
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
        XCTAssertTrue(app.windows.firstMatch.frame.insetBy(dx:-2,dy:-2).contains(viewport.frame),
                      "outside host "+detail(name+"-original",app,line))
        XCTAssertEqual(image.frame.width/image.frame.height,aspect,accuracy:0.02,name)
        XCTAssertTrue(abs(viewport.frame.width-image.frame.width)<2 ||
                      abs(viewport.frame.height-image.frame.height)<2,"unnecessary inset "+name)
    }

    // Use the actual centre of the scrolled picture, not the screen's centre.
    // Flat pages have broad, solid swatches. A reset to the middle after a pan
    // would move us from the dark side swatch to the bright middle swatch.
    @MainActor private func centerShade(_ name:String,_ app:XCUIApplication)->Int {
        let box=app.windows.firstMatch.frame
        let frame=node(name+"-original",app).frame
        let x=Int(((frame.midX-box.minX)/box.width*96).rounded())
        let y=Int(((frame.midY-box.minY)/box.height*48).rounded())
        let shot=sampleScreen(app)
        guard (3..<93).contains(x),(3..<45).contains(y),shot.count==96*48 else {
            XCTFail("invalid central sample "+name)
            return -1
        }
        var total=0
        for row in (y-2)...(y+2) {
            for column in (x-2)...(x+2) {total+=Int(shot[row*96+column])}
        }
        return total/25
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
        let host=app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1)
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
        let center=centerShade(name,app)
        view.doubleTap()
        zoom(name,300,app)
        reachable(close,app)
        reachable(export,app)
        view.swipeLeft()
        zoom(name,300,app)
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
        rotate(.landscapeRight,app)
        zoom(name,300,app)
        XCTAssertLessThan(abs(centerShade(name,app)-moved),14,"focus lost on rotation")
        view.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
        reachable(close,app)
        reachable(export,app)
        absent(label,app)
        zoom(name,300,app)
        XCTAssertLessThan(abs(centerShade(name,app)-moved),14,"focus lost on reveal")
        shield("restored")
        view.doubleTap()
        checkFit(name,in:app)
        XCTAssertLessThan(abs(centerShade(name,app)-center),14,"reset did not refit")
        // Both touches should begin on the fitted bitmap, never the toolbar
        // or its surrounding letterbox. Inspect actual scroll magnification.
        image.pinch(withScale:1.8,velocity:1.2)
        eventually("pinch changes real UIScrollView scale",seconds:20,observations:3,failure:{
            "\(self.zoomValue(name,app))% "+self.detail(name+"-sheet",app,#line)
        }) {
            (110...600).contains(self.zoomValue(name,app))
        }
        reachable(close,app)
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
            canvas.coordinate(withNormalizedOffset:CGVector(dx:0.34,dy:0.46)).tap()
            absent("saved-frame-close",app)
            blockedSlots()
            canvas.coordinate(withNormalizedOffset:CGVector(dx:0.34,dy:0.46)).tap()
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

}
#endif
