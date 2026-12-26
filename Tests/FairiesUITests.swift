#if os(iOS) && targetEnvironment(simulator)
import XCTest
import UIKit

/// Fresh temporary profiles and flat, synthetic colors only.
/// All buttons are reached through the UI. The tests use the existing generated atlas.
final class FairiesUITests: XCTestCase {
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
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        let previous = device.orientation
        defer {
            if app.state != .notRunning { app.terminate() }
            if previous.isPortrait || previous.isLandscape { device.orientation = previous }
        }
        app.launchArguments = ["-SessionCheck"] + (flag.map { [$0] } ?? []) +
                              ["-AppleLanguages", "(zh-Hans)",
                               "-AppleLocale", "zh_CN", "-SpeechLocalMandarin", "NO"] + extra
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        device.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:25))
        XCTAssertTrue(node("start", app).waitForExistence(timeout: 30))
        run(app)
    }

    @MainActor private func node(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func eventually(_ what: String, seconds: TimeInterval = 8,
                                       _ check: @MainActor () -> Bool) {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if check() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        } while ProcessInfo.processInfo.systemUptime < end
        XCTFail("Missing transition: " + what)
    }

    @MainActor @discardableResult
    private func reachable(_ id: String, _ app: XCUIApplication,
                           enabled: Bool = true) -> XCUIElement {
        let element = node(id, app)
        eventually(id) {
            element.exists && element.isEnabled == enabled && (element.isHittable || !enabled)
        }
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: id).count, 1, id)
        XCTAssertFalse(element.frame.isEmpty)
        return element
    }

    @MainActor private func tap(_ id: String, _ app: XCUIApplication) {
        reachable(id, app).tap()
    }

    @MainActor private func absent(_ id: String, _ app: XCUIApplication) {
        var misses = 0
        eventually("dismiss " + id) {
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
        eventually("landscape direction and stable host") {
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

    @MainActor private func revealInMenu(_ id: String, _ app: XCUIApplication, in area: String = "menu-actions") {
        let region = node(area, app)
        let button = node(id, app)
        XCTAssertTrue(region.waitForExistence(timeout: 8))
        for _ in 0..<7 {
            if button.exists && button.isHittable &&
                region.frame.insetBy(dx: -1, dy: -1).contains(button.frame) {
                button.tap()
                return
            }
            if button.exists && button.frame.minY < region.frame.minY {
                region.swipeDown()
            } else { region.swipeUp() }
        }
        XCTFail("Not reachable from the menu: " + id)
    }

    @MainActor func testAboutKeepsTextChoiceAcrossRotationButNotNextVisit() {
        fixture(nil) { app in
            tap("start", app)
            tap("reader-menu", app)
            tap("menu-tab-3", app)
            revealInMenu("menu-help", app)
            for direction in [UIDeviceOrientation.landscapeRight, .landscapeLeft] {
                tap("help-about", app)
                XCTAssertTrue(node("about-name", app).waitForExistence(timeout: 8))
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
            XCTAssertTrue(reachable("menu-tab-3", app).isSelected)
        }
    }

    @MainActor func testManualCanRestoreRailsWhileZoomedAndExitOneLevel() {
        fixture(nil) { app in
            tap("show-guide", app)
            for _ in 0..<2 {
                tap("guide-switch", app)
                let sheet = node("guide-sheet", app)
                XCTAssertTrue(sheet.waitForExistence(timeout: 8))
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
                eventually("two nonempty distinct rows") {
                    first.exists && second.exists && !first.label.isEmpty &&
                    !second.label.isEmpty && first.label != second.label &&
                    first.frame.height > 0 && second.frame.height > 0 &&
                    first.frame.maxY <= second.frame.minY + 0.5
                }
                reachable("choice-0", app)
                let leading = first.label
                let trailing = second.label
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

    @MainActor func testTitleFirstPictureTapRestoresBothRailsAndTextState() {
        fixture(nil, extra:["-TitleNavigation"]) { app in
            let tools=["start","load","settings","chapters","manage","show-guide","title-export","title-text","title-hide"]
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
                       "launch-option-3","launch-confirm","launch-cancel","launch-export","launch-text","launch-hide"])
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
            XCTAssertTrue(rail.waitForExistence(timeout: 8))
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
    @MainActor private func assertDock(_ app:XCUIApplication,picture:String,controls:[String]) {
        let host=app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1)
        let image=reachable(picture,app).frame
        XCTAssertTrue(host.contains(image),picture)
        XCTAssertEqual(image.width/image.height,16.0/9.0,accuracy:0.02,picture)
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
        XCTAssertTrue(active.isSelected)
        XCTAssertTrue(node("menu-actions",app).exists)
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
            for (button,inside) in [("load","switch-slots"),("settings","settings-tab-0"),
                                     ("chapters","album"),("manage","update-pack")] {
                tap(button,app)
                reachable(inside,app)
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
    @MainActor func testThirdTitleAndReaderEdgesSurviveRotation() {
        fixture("-ThirdNavigation") { app in
            tap("settings",app)
            tap("third-settings-page-1",app)
            XCTAssertTrue(reachable("settings-tab-1",app).isSelected)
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
    @MainActor private func menuEntry(_ id:String,_ fallback:String,in app:XCUIApplication) {
        let identified=node(id,app)
        // Some system menu presentations retain only the localized title.
        // Never match the identically titled slot in the obscured file grid.
        let named=app.buttons.matching(NSPredicate(format:"label == %@",fallback)).firstMatch
        var selected:XCUIElement?
        eventually("native submenu "+id) {
            selected=[identified,named].first { $0.exists && $0.isHittable && $0.isEnabled }
            return selected != nil
        }
        selected?.tap()
    }

    @MainActor private func visibleCaption(_ id:String,_ app:XCUIApplication)->String {
        let label=node(id,app)
        // Text is descriptive, so it need not have an activation point.
        // Real controls are still subject to the stronger reachable() check.
        eventually("visible caption "+id) {
            label.exists && !label.label.isEmpty && !label.frame.isEmpty &&
            app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1).contains(label.frame)
        }
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:id).count,1,id)
        return label.label
    }

    @MainActor private func openInsert(_ app:XCUIApplication) {
        let id="settings-insert-open"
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
        eventually("actual zoom \(name) \(percent)%",seconds:5) {self.zoomValue(name,app)==percent}
    }

    @MainActor private func checkFit(_ name:String,aspect:CGFloat=16.0/9.0,in app:XCUIApplication) {
        zoom(name,100,app)
        let image=node(name+"-sheet",app)
        let viewport=node(name+"-original",app)
        XCTAssertTrue(viewport.waitForExistence(timeout:5))
        eventually("finished fit "+name,seconds:5) {
            let bounds=viewport.frame,frame=image.frame
            return !bounds.isEmpty && !frame.isEmpty &&
                bounds.insetBy(dx:-1.2,dy:-1.2).contains(frame) &&
                (abs(bounds.width-frame.width)<2 || abs(bounds.height-frame.height)<2)
        }
        let visible=viewport.frame.insetBy(dx:-1.2,dy:-1.2)
        XCTAssertFalse(image.frame.isEmpty)
        XCTAssertTrue(visible.contains(image.frame),"cropped at fit "+name)
        XCTAssertTrue(app.windows.firstMatch.frame.insetBy(dx:-2,dy:-2).contains(viewport.frame))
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
        @MainActor func shield() {
            // Query all underlying controls in a single accessibility snapshot.
            XCTAssertEqual(covered.count,0,"underlying controls reachable during "+name)
        }
        let image=node(name+"-sheet",app)
        XCTAssertTrue(image.waitForExistence(timeout:8))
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
        shield()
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
        shield()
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
        shield()
        rotate(.landscapeRight,app)
        zoom(name,300,app)
        XCTAssertLessThan(abs(centerShade(name,app)-moved),14,"focus lost on rotation")
        view.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
        reachable(close,app)
        reachable(export,app)
        absent(label,app)
        zoom(name,300,app)
        XCTAssertLessThan(abs(centerShade(name,app)-moved),14,"focus lost on reveal")
        shield()
        view.doubleTap()
        checkFit(name,in:app)
        XCTAssertLessThan(abs(centerShade(name,app)-center),14,"reset did not refit")
        view.pinch(withScale:1.8,velocity:1.2)
        eventually("pinch changes real UIScrollView scale") {
            (110...600).contains(self.zoomValue(name,app))
        }
        reachable(close,app)
        shield()
        view.doubleTap()
        checkFit(name,in:app)
        tap(toggle,app)
        XCTAssertEqual(visibleCaption(label,app),visible)
        XCTAssertEqual(reachable(toggle,app).label,initial)
        shield()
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
            let canvas=node("saved-frame-original",app)
            canvas.coordinate(withNormalizedOffset:CGVector(dx:0.34,dy:0.46)).tap()
            absent("saved-frame-close",app)
            for id in blocked {XCTAssertFalse(node(id,app).exists,id)}
            canvas.coordinate(withNormalizedOffset:CGVector(dx:0.34,dy:0.46)).tap()
            reachable("saved-frame-close",app)
            for id in blocked {XCTAssertFalse(node(id,app).exists,id)}
            tap("saved-frame-close",app)
            XCTAssertEqual(reachable("pick-page",app).label,second)
            XCTAssertEqual(reachable("save-19",app).value as? String,value)
            absent("slot-comment-field",app)
            tap("panel-done",app)
            XCTAssertEqual(reachable("next-line",app).label,line)
        }
    }

    @MainActor func testSettingsInsertZoomReturnsToSameTabAndReadingLine() {
        fixture("-InsertNavigation") { app in
            tap("start",app)
            let line=reachable("next-line",app).label
            tap("reader-menu",app)
            tap("menu-tab-1",app)
            revealInMenu("game-settings",app)
            tap("settings-tab-4",app)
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
