import XCTest
import UIKit

/// Device controls and identifiers follow the neutral reader smoke suite.
/// All screen changes below use the real hit target and verify a new state.
final class FairiesUITests: XCTestCase {
    // XCTest can abort the current method before Swift's defer runs. Register
    // cleanup before launch so a failed tap cannot poison the next case.
    override func setUp() {
        super.setUp()
        addTeardownBlock {
            await MainActor.run {
                let app = XCUIApplication()
                guard app.state != .notRunning else { return }
                app.terminate()
                XCTAssertTrue(app.wait(for:.notRunning,timeout:10),"Fixture failed to terminate after test")
            }
        }
    }

    @MainActor
    private final class Screen {
        private(set) var app=XCUIApplication()
        private var session: (arguments:[String], environment:[String:String])?
        let scenario:String
        init(focus:Bool=false, portrait:Bool=false, requests:Bool=false,
             test:StaticString = #function) {
            scenario=String(describing:test)
            let orientation:UIDeviceOrientation = portrait ? .portrait:.landscapeLeft
            // Start an independent iPad scene with a completed rotation. Do not
            // change orientation inside a running game or bypass a blocked key.
            if UIDevice.current.userInterfaceIdiom == .pad && !portrait {
                if app.state != .notRunning { app.terminate() }
                guard app.wait(for:.notRunning,timeout:10) else {
                    XCTFail("\(scenario) initial cleanup: previous iPad fixture still running")
                    return
                }
                if XCUIDevice.shared.orientation == .landscapeLeft {
                    XCUIDevice.shared.orientation = .portrait
                    settle(0.9)
                }
            }
            if XCUIDevice.shared.orientation != orientation {
                XCUIDevice.shared.orientation = orientation
                // Do not launch while the previous system rotation is in flight.
                settle(0.9)
            }
            app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
            app.launchArguments=["-SessionCheck","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                                 "-SpeechLocalMandarin","NO","-RendererFrameCounter","NO"]
            if focus { app.launchArguments.append("-FocusDown") }
            if requests { app.launchArguments.append("-RequestCheck") }
            launch(phase:"initial")
        }
        func launch(phase:String = "settings restart") {
            let started=ProcessInfo.processInfo.systemUptime
            func stage(_ value:String) {
                let elapsed=Int(ProcessInfo.processInfo.systemUptime-started)
                print("Reader phase \(scenario) \(phase) \(value) \(elapsed)s")
            }
            func status(_ stage:String) -> String {
                let state=app.state
                let elapsed=Int(ProcessInfo.processInfo.systemUptime-started)
                return "\(scenario) \(phase) \(stage) after \(elapsed)s state=\(state.rawValue) orientation=\(XCUIDevice.shared.orientation.rawValue)"
            }
            if let saved=session {
                // Rebind AX to the new process. Keep the profile and every
                // launch argument; never retry a failed launch or a user tap.
                guard app.wait(for:.notRunning,timeout:10) else {
                    XCTFail(status("restart requested while old process still active"))
                    return
                }
                settle(0.9)
                let fresh=XCUIApplication()
                fresh.launchEnvironment=saved.environment
                fresh.launchArguments=saved.arguments
                app=fresh
                XCTAssertEqual(app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"],
                               saved.environment["FAIRIES_SIMULATOR_PROFILE"])
                XCTAssertEqual(app.launchArguments,saved.arguments)
            } else {
                session=(app.launchArguments,app.launchEnvironment)
            }
            stage("launch")
            app.launch()
            guard app.wait(for:.runningForeground,timeout:10) else {
                XCTFail(status("app failed to reach foreground"))
                return
            }
            // A freshly booted tablet can be foreground before the AX window
            // exists. Keep the same process and profile. Do not replay taps.
            stage("foreground")
            settle(UIDevice.current.userInterfaceIdiom == .pad ? 0.9:0.3)
            guard app.state == .runningForeground else {
                XCTFail(status("lost foreground before window query"))
                return
            }
            stage("window query")
            guard app.windows.firstMatch.waitForExistence(timeout:16) else {
                XCTFail(status("foreground but no accessibility window"))
                return
            }
            // Wait out the launch transition. On a busy simulator the AX
            // window can precede its first active, nonzero geometry.
            let limit=Date().addingTimeInterval(10)
            var stable=false
            while Date() < limit {
                let before=app.windows.firstMatch.frame
                settle(0.4)
                if !before.isEmpty, app.windows.firstMatch.frame == before,
                   app.state == .runningForeground {
                    stable=true
                    break
                }
            }
            XCTAssertTrue(stable,status("unstable launch geometry"))
            stage("geometry checked")
            // A second activation during the first layout can race the
            // launch window. Only reassert focus if the opening button is blocked.
            guard app.state == .runningForeground else {
                XCTFail(status("lost foreground before focus"))
                return
            }
            XCTAssertTrue(app.wait(for:.runningForeground,timeout:10),status("foreground lost after layout"))
        }
        func close() {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:10))
        }
        func object(_ key:String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:key).firstMatch
        }
        @discardableResult
        func find(_ key:String,timeout:TimeInterval=10,
                  file:StaticString = #filePath,line:UInt = #line) -> XCUIElement {
            let item=object(key)
            XCTAssertTrue(item.waitForExistence(timeout:timeout),"Missing \(key)",file:file,line:line)
            return item
        }
        func absent(_ key:String,context:String = "",file:StaticString = #filePath,line:UInt = #line) {
            let item=object(key)
            let limit=Date().addingTimeInterval(3)
            var visible=item.exists
            while visible && Date() < limit {
                settle(0.1)
                visible=item.exists
            }
            XCTAssertFalse(visible,"Stale or underlying control \(key) \(context)",file:file,line:line)
        }
        func settle(_ seconds:TimeInterval) {
            RunLoop.current.run(until:Date().addingTimeInterval(seconds))
        }
        // Use frames already obtained from actual hit targets. This is a
        // local comparison, with no additional AX traversal per pair.
        func separate(_ controls:[String:CGRect], in viewport:CGRect,
                      file:StaticString = #filePath,line:UInt = #line) {
            let items=Array(controls)
            let window=viewport.insetBy(dx:-0.5,dy:-0.5)
            for (i,item) in items.enumerated() {
                let (name,frame)=item
                XCTAssertFalse(frame.isEmpty,name,file:file,line:line)
                XCTAssertTrue(window.contains(frame),"\(name) outside \(viewport): \(frame)",file:file,line:line)
                for other in items.dropFirst(i+1) {
                    let overlap=frame.intersection(other.value)
                    XCTAssertTrue(overlap.isEmpty || min(overlap.width,overlap.height)<=0.5,
                                  "\(name) overlaps \(other.key) by \(overlap)",file:file,line:line)
                }
            }
        }
        func settingsPages() {
            // Visit every subsection, explicitly tapping selectors that were
            // not the page default. No settings, cloud permissions or media change.
            for (page,tabs) in [(0,[0,3]),(1,[1,2,4]),(2,[5,6])] {
                let pageID="third-settings-page-\(page)"
                let action=target(pageID,minSide:44)
                if !action.isSelected { action.tap() }
                XCTAssertTrue(find(pageID).isSelected,pageID)
                var areas=[pageID:action.frame]
                for item in tabs {
                    let tabID="settings-tab-\(item)"
                    let tab=target(tabID,minSide:44)
                    areas[tabID]=tab.frame
                    if !tab.isSelected { tab.tap() }
                    XCTAssertTrue(find(tabID).isSelected,tabID)
                }
                separate(areas,in:app.windows.firstMatch.frame)
            }
            let status=find("cloud-sync-status")
            XCTAssertFalse(status.label.isEmpty)
            XCTAssertFalse(find("cloud-sync-now").isEnabled,"Unsigned neutral build must never sync")
        }
        func nestedMenuChecks() {
            tap("menu-chronicle",minSide:44)
            tap("manage-works",minSide:44)
            find("files-report")
            absent("manage-works")
            tap("panel-done")
            target("manage-works",minSide:44)
            tap("panel-done")
            checkMenu()
            let help=object("menu-help")
            if !help.exists || !help.isHittable { find("menu-actions").swipeUp() }
            tap("menu-help",minSide:44)
            tap("help-opacity",minSide:44)
            let move=target("live-opacity-move",minSide:44)
            let before=move.frame
            let back=target("live-opacity-back",minSide:44)
            let reset=target("live-opacity-reset",minSide:44)
            separate(["move":before,"back":back.frame,"reset":reset.frame],in:app.windows.firstMatch.frame)
            move.tap()
            let moved=target("live-opacity-move",minSide:44)
            XCTAssertEqual(moved.label,"移到顶部")
            XCTAssertGreaterThan(abs(moved.frame.midY-before.midY)+abs(moved.frame.midX-before.midX),12)
            tap("live-opacity-back",minSide:44)
            absent("live-opacity-move")
            tap("help-done",minSide:44)
            if !object("menu-saves").isHittable { find("menu-actions").swipeDown() }
            checkMenu()
        }
        @discardableResult
        func target(_ key:String,minSide:CGFloat=0,
                    file:StaticString = #filePath,line:UInt = #line) -> XCUIElement {
            let opening=["start","settings","resume-auto","restart-new"].contains(key)
            let title = key == "start" || key == "settings"
            var item:XCUIElement
            if title {
                // A launch decision can replace the title tree. The previous two
                // waits (10 + 12 seconds) stopped at a stale firstMatch before
                // the fresh, unique and hittable query ever ran on a cold phone.
                let deadline=Date().addingTimeInterval(22)
                guard let fresh=TitleGate.resolve(app,key:key,until:deadline) else {
                    XCTFail("Missing or occluded \(key) \(TitleGate.status(app,key:key))",file:file,line:line)
                    return object(key)
                }
                item=fresh
            } else {
                item=find(key,file:file,line:line)
            }
            let limit=Date().addingTimeInterval(opening ? 12 : 6)
            var hittable=item.isHittable
            var assertedFocus=false
            while !title && !hittable && Date() < limit {
                if opening && !assertedFocus && app.state == .runningForeground {
                    assertedFocus=true
                    app.activate()
                    XCTAssertTrue(app.wait(for:.runningForeground,timeout:10))
                }
                settle(0.2)
                let query=app.buttons.matching(identifier:key)
                item=query.count == 1 ? query.element:object(key)
                hittable=item.isHittable
            }
            let frame=item.frame
            XCTAssertFalse(frame.isEmpty,"Empty target \(key)",file:file,line:line)
            XCTAssertTrue(item.isEnabled,"Disabled \(key)",file:file,line:line)
            if !hittable {
                let diagnostics = item.value as? String ?? "-"
                let matches = app.descendants(matching:.any).matching(identifier:key).count
                let window=app.windows.firstMatch
                let viewport=window.exists ? window.frame:.zero
                let state=app.state.rawValue, angle=XCUIDevice.shared.orientation.rawValue
                let windows=app.windows.count
                let ids=["start","settings","resume-auto","restart-new","panel-done","next-line"]
                let controls=ids.map { id -> String in
                    let button=app.buttons[id]
                    if !button.exists { return "-" }
                    return button.isHittable ? "+" : "x"
                }.joined()
                let active=window.exists && window.isHittable
                let keyboard=app.keyboards.count
                let progress=app.progressIndicators.count
                let sheets=app.sheets.count
                if key == "rename-done" || key == "page-jump-go" || key == "file-edit-cancel" {
                    // Restrict diagnostics to geometry and known neutral prompts.
                    // Never print arbitrary input values or system alert text.
                    let alert=app.alerts.firstMatch
                    let kind:String
                    if !alert.exists { kind="none" }
                    else if alert.buttons.matching(identifier:key).firstMatch.exists { kind="editor" }
                    else if alert.staticTexts["无法完成操作"].exists { kind="file-error" }
                    else if alert.staticTexts["存档备注"].exists { kind="note" }
                    else { kind="external" }
                    let keyArea=keyboard==0 ? CGRect.zero:app.keyboards.firstMatch.frame
                    let input=app.textFields.firstMatch
                    let inputArea=input.exists ? input.frame:CGRect.zero
                    let overlap=frame.intersection(keyArea)
                    XCTFail("Editor \(key) blocked at \(frame) field=\(inputArea) keyboard=\(keyArea) overlap=\(overlap) alert=\(kind) windows=\(windows) window=\(viewport) type=\(item.elementType.rawValue) matches=\(matches)",file:file,line:line)
                    return item
                }
                XCTFail("Occluded \(key) \(frame) controls=\(controls) windows=\(windows) active=\(active) alerts=\(app.alerts.count) key=\(keyboard) load=\(progress) sheets=\(sheets) type=\(item.elementType.rawValue) matches=\(matches) \(diagnostics) window=\(viewport) orientation=\(angle) state=\(state)",file:file,line:line)
            }
            XCTAssertGreaterThanOrEqual(min(frame.width,frame.height)+0.1,minSide,key,file:file,line:line)
            return item
        }
        func tap(_ key:String,minSide:CGFloat=0, file:StaticString = #filePath,line:UInt = #line) {
            target(key,minSide:minSide,file:file,line:line).tap()
        }
        func answer(_ key:String,file:StaticString = #filePath,line:UInt = #line) {
            let button = target(key,minSide:44,file:file,line:line)
            for id in ["confirm","cancel"] {
                let options = app.descendants(matching:.any).matching(identifier:id)
                XCTAssertEqual(options.count,1,"Expected a single \(id) action",file:file,line:line)
            }
            button.tap()
            absent("cancel",file:file,line:line)
            absent("confirm",file:file,line:line)
        }
        func caption(_ word:String,file:StaticString = #filePath,line:UInt = #line) {
            let test=NSPredicate(format:"identifier == %@ AND label CONTAINS %@","next-line",word)
            let item=app.descendants(matching:.any).matching(test).firstMatch
            if !item.waitForExistence(timeout:10) {
                let current=object("next-line")
                let plate=object("subtitle-text").exists ? object("subtitle-text") : object("history")
                let visible=current.exists ? current.label : "hidden"
                let bounds=plate.exists ? String(describing:plate.frame) : "absent"
                let input=plate.exists ? (plate.value as? String ?? "none") : "missing"
                XCTFail("Expected caption \(word) observed=\(visible) input=\(input) plate=\(bounds) transcript=\(object("current-transcript").exists)",file:file,line:line)
            }
        }
        func start() {
            tap("start")
            caption("清晨到站")
        }
        func checkMenu() {
            target("game-settings")
            target("menu-saves")
            absent("next-line")
        }
        func continueFromMenu() {
            let menu=object("menu-actions")
            if !object("panel-done").isHittable && menu.exists { menu.swipeUp() }
            tap("panel-done")
        }
        func relaunch() {
            close()
            launch(phase:"resume prompt relaunch")
            target("resume-auto")
            target("restart-new")
        }
    }

    @MainActor
    func testParentMenuAndDirectButtons() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        ui.tap("settings")
        ui.settingsPages()
        ui.tap("third-settings-page-1")
        XCTAssertTrue(ui.find("settings-tab-1").isSelected)
        ui.tap("panel-done")
        ui.absent("game-settings")
        ui.start()
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("reader-menu")
        ui.checkMenu()
        for (key,inside) in [("game-settings","third-settings-page-0"),("menu-history","current-transcript"),
                             ("menu-speakers","settings-tab-3"),
                             ("menu-saves","switch-slots"),("menu-load","load-1"),("menu-library","chapter-search")] {
            let entry=ui.target(key,minSide:44)
            let before=entry.frame
            entry.tap()
            if !ui.object(inside).waitForExistence(timeout:10) {
                let checks=["menu-saves","menu-load","game-settings","panel-done","next-line",
                            "third-settings-page-0","settings-tab-0","current-transcript","cancel","confirm"]
                let visible=checks.filter { ui.object($0).exists }
                XCTFail("Menu \(key) at \(before) expected \(inside); active identifiers \(visible)")
                return
            }
            ui.absent("menu-saves",context:inside)
            ui.absent("menu-load",context:inside)
            ui.absent("next-line",context:inside)
            if key=="menu-speakers" { XCTAssertTrue(ui.find("settings-tab-3").isSelected) }
            ui.tap("panel-done")
            ui.checkMenu()
        }
        ui.nestedMenuChecks()
        ui.continueFromMenu()
        ui.caption("钟表校准")
        ui.tap("classic-save")
        ui.find("save-1")
        ui.tap("panel-done")
        ui.caption("钟表校准")
        ui.absent("game-settings")
        ui.tap("reader-menu")
        ui.tap("game-settings")
        ui.tap("panel-done")
        ui.checkMenu()
        ui.app.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.043,dy:0.16)).tap()
        ui.caption("钟表校准")
        ui.absent("game-settings")

        // First margin tap cancels only the pending prompt, second closes
        // the menu. Neither tap should advance the session or make a save.
        let window=ui.app.windows.firstMatch
        let w=window.frame.width, h=window.frame.height
        let horizontal=(w-h*16/9)/2
        let vertical=(h-w*9/16)/2
        XCTAssertTrue(horizontal>50 || vertical>58)
        let margin=horizontal>50
            ? CGVector(dx:1-0.64*horizontal/w,dy:0.19)
            : CGVector(dx:0.43,dy:0.71*vertical/h)
        ui.tap("reader-menu")
        ui.tap("quick-save")
        ui.target("cancel",minSide:44)
        window.coordinate(withNormalizedOffset:margin).tap()
        ui.absent("cancel")
        ui.absent("confirm")
        ui.checkMenu()
        XCTAssertFalse(ui.find("quick-load").isEnabled)
        window.coordinate(withNormalizedOffset:margin).tap()
        ui.caption("钟表校准")
        ui.absent("game-settings")
    }

    @MainActor
    func testLandscapeOnPortraitLaunchAndRotation() {
        continueAfterFailure=false
        let ui=Screen(portrait:true)
        defer { ui.close() }
        ui.start()
        ui.tap("next-line")
        ui.caption("钟表校准")
        let window=ui.app.windows.firstMatch
        let tablet=min(window.frame.width,window.frame.height)>700
        var prior:CGFloat?
        for direction in [UIDeviceOrientation.portrait, .landscapeLeft, .portraitUpsideDown, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation=direction
            ui.settle(0.9)
            let keys=["classic-save","classic-load","automatic","hide","reader-menu","previous-line","next-line",
                      "export-png","playback-rate"]
            var areas=[String:CGRect]()
            for key in keys { areas[key]=ui.target(key,minSide:44).frame }
            ui.separate(areas,in:window.frame)
            let back=areas["previous-line"]!,next=areas["next-line"]!
            let dx=abs(next.midX-back.midX),dy=abs(next.midY-back.midY)
            let span=max(dx,dy)
            if tablet {
                // A resizable iPad window can expose rotated screen axes. Prove
                // the controls still span its long side and do not letterbox.
                let save=areas["classic-save"]!,menu=areas["reader-menu"]!
                let length=max(abs(menu.midX-save.midX),abs(menu.midY-save.midY))
                let depth=max(abs(back.midX-save.midX),abs(back.midY-save.midY))
                XCTAssertGreaterThan(length,1000)
                XCTAssertGreaterThan(depth,705)
                XCTAssertGreaterThan(length/depth,1.3)
                XCTAssertEqual(span,length,accuracy:30)
                XCTAssertLessThan(min(dx,dy),2.5)
            } else {
                XCTAssertGreaterThan(window.frame.width,window.frame.height)
                XCTAssertGreaterThan(dx,window.frame.width*0.65)
            }
            if let prior { XCTAssertEqual(prior,span,accuracy:4) }
            prior=span
            ui.caption("钟表校准")
        }
        ui.tap("previous-line")
        ui.caption("清晨到站")
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("reader-menu")
        ui.checkMenu()
    }

    @MainActor
    func testTapSwipesAndAutomaticStopsAtChoice() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        ui.start()
        let window=ui.app.windows.firstMatch
        let middle=window.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.42))
        middle.tap()
        ui.caption("钟表校准")
        window.swipeRight()
        ui.caption("清晨到站")
        window.swipeLeft()
        ui.caption("钟表校准")
        let plateKey=ui.object("subtitle-text").exists ? "subtitle-text" : "history"
        // Text-only profile has no picture. Test the real export button and
        // its safe rejection. Pixel and Photos checks run on a separate fixture.
        let noArt=ui.app.staticTexts["当前没有可保存的场景图。"]
        ui.tap("export-png",minSide:44)
        XCTAssertTrue(noArt.waitForExistence(timeout:3),"Empty scene export must be explained")
        XCTAssertFalse(ui.app.alerts.firstMatch.exists,"An empty scene requested photo access")
        let plate=ui.target(plateKey,minSide:44)
        XCTAssertEqual(plate.elementType,.button)
        XCTAssertTrue(plate.label.contains("钟表校准"))
        let blank=plate.coordinate(withNormalizedOffset:CGVector(dx:0.6,dy:0.78))
        blank.tap()
        ui.find("current-transcript")
        ui.tap("panel-done")
        ui.caption("钟表校准")
        ui.target(plateKey).swipeRight()
        ui.caption("清晨到站")
        ui.absent("current-transcript")
        ui.target(plateKey).swipeLeft()
        ui.caption("钟表校准")
        ui.absent("current-transcript")
        // Also exercise slow short strokes entirely inside the plate. On
        // phones these leave very little travel after the pan threshold.
        for right in [true,false] {
            let lane=ui.target(plateKey,minSide:44)
            let span=min(0.72,48/lane.frame.width)
            let dx=right ? span/2 : -span/2
            let from=lane.coordinate(withNormalizedOffset:CGVector(dx:0.5-dx,dy:0.5))
            let to=lane.coordinate(withNormalizedOffset:CGVector(dx:0.5+dx,dy:0.5))
            from.press(forDuration:0.08,thenDragTo:to)
            ui.caption(right ? "清晨到站" : "钟表校准")
            ui.absent("current-transcript")
        }
        let side=ui.target(plateKey,minSide:44)
        if side.frame.width <= 112 && window.frame.maxX - side.frame.maxX < 14 {
            // Start inside the button, between the outer bezel and the
            // broader scene exclusion. Turn once in each direction.
            ui.tap("previous-line")
            ui.caption("清晨到站")
            let lane=ui.target(plateKey,minSide:44)
            let from=lane.coordinate(withNormalizedOffset:CGVector(dx:0.94,dy:0.50))
            let to=lane.coordinate(withNormalizedOffset:CGVector(dx:0.27,dy:0.52))
            from.press(forDuration:0.08,thenDragTo:to)
            ui.caption("钟表校准")
            ui.absent("current-transcript")
        }
        ui.tap("hide")
        ui.absent("reader-menu")
        ui.absent("export-png")
        ui.absent(plateKey)
        middle.tap()
        ui.caption("钟表校准")
        ui.target("export-png",minSide:44)
        ui.target(plateKey,minSide:44)
        ui.tap("automatic")
        ui.find("choice-0",timeout:18)
        ui.settle(1.8)
        XCTAssertFalse(ui.target("choice-0",minSide:44).isSelected)
        XCTAssertFalse(ui.target("choice-1",minSide:44).isSelected)
        ui.tap("choice-0")
        ui.caption("北塔见日出")
        XCTAssertEqual(ui.target("automatic").label,"自动")
        ui.settle(1.6)
        ui.caption("北塔见日出")
    }

    @MainActor
    func testFocusedChoiceDoesNotOverrideTouch() {
        continueAfterFailure=false
        // Only the first Down event is injected into the normal key handler.
        // No option, subpanel, or navigation action is dispatched by the shim.
        let ui=Screen(focus:true)
        defer { ui.close() }
        ui.start()
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("next-line")
        ui.caption("请选择观测塔")
        ui.tap("next-line")
        let first=ui.target("choice-0",minSide:44)
        let other=ui.target("choice-1",minSide:44)
        XCTAssertTrue(first.isSelected)
        XCTAssertFalse(other.isSelected)
        XCTAssertTrue(first.frame.intersection(other.frame).isEmpty)
        XCTAssertTrue(first.label.contains("北塔") && other.label.contains("南塔"))
        other.tap()
        ui.caption("南塔见海面")
        ui.absent("choice-0")
    }

    @MainActor
    func testRouteReplayRestoresCatalogueAndOriginalLine() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        ui.start()
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("reader-menu")
        ui.tap("menu-library")
        let search=ui.app.textFields["chapter-search"]
        XCTAssertTrue(search.waitForExistence(timeout:8))
        let backFrame=ui.target("panel-done").frame
        let term="785239154"
        search.tap()
        search.typeText(term)
        let empty=ui.target("chapter-search-empty")
        XCTAssertEqual(search.value as? String,term)
        let keyboard=ui.app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout:3),"Software keyboard was not exercised")
        let during=ui.target("panel-done").frame
        XCTAssertEqual(during.midX,backFrame.midX,accuracy:2)
        XCTAssertEqual(during.midY,backFrame.midY,accuracy:2)
        XCTAssertEqual(during.height,backFrame.height,accuracy:2)
        XCTAssertEqual(during.width,backFrame.width,accuracy:2)
        XCTAssertTrue(search.frame.intersection(keyboard.frame).isEmpty)
        XCTAssertTrue(during.intersection(keyboard.frame).isEmpty)
        empty.tap()
        let stop=Date().addingTimeInterval(4)
        while keyboard.exists && Date() < stop { ui.settle(0.1) }
        XCTAssertFalse(keyboard.exists,"Tapping outside search left the keyboard visible")
        XCTAssertEqual(search.value as? String,term,"Dismissing input cleared the search")
        ui.tap("chapter-search-clear",minSide:44)
        ui.tap("chapter-scenes-station",minSide:44)
        ui.absent("chapter-search")
        XCTAssertTrue(ui.target("chapter-route-catalog-north",minSide:44).label.contains("NORTH"))
        XCTAssertTrue(ui.target("chapter-route-catalog-south",minSide:44).label.contains("SOUTH"))
        ui.tap("chapter-scenes-back")
        ui.find("chapter-search")
        ui.tap("chapter-scenes-station")
        for (route,ending) in [("chapter-route-catalog-north","北塔见日出"),("chapter-route-catalog-south","南塔见海面")] {
            ui.tap(route)
            ui.caption("清晨到站")
            ui.tap("next-line")
            ui.caption("钟表校准")
            ui.tap("next-line")
            ui.caption("请选择观测塔")
            ui.tap("next-line")
            ui.caption(ending)
            ui.absent("choice-0")
            ui.tap("next-line")
            ui.target(route)
            ui.target("chapter-scenes-back")
        }
        ui.tap("chapter-scenes-back")
        ui.tap("panel-done")
        ui.checkMenu()
        ui.continueFromMenu()
        ui.caption("钟表校准")
    }

    @MainActor
    func testNormalAndQuickSaveIsolation() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        ui.start()
        ui.tap("reader-menu")
        XCTAssertFalse(ui.find("quick-load").isEnabled)
        ui.tap("quick-save")
        ui.answer("cancel")
        XCTAssertFalse(ui.find("quick-load").isEnabled)
        ui.tap("quick-save")
        ui.answer("confirm")
        ui.caption("清晨到站")
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("classic-save")
        func enterPage(_ page:String) {
            ui.tap("pick-page")
            let entry=ui.app.descendants(matching:.any).matching(NSPredicate(
                format:"identifier == %@ OR label == %@","type-page","输入页码…")).firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout:6) && entry.isHittable)
            entry.tap()
            let editor=ui.app.textFields["page-jump-field"]
            XCTAssertTrue(editor.waitForExistence(timeout:6))
            editor.tap()
            let go=ui.find("page-jump-go")
            XCTAssertFalse(go.isEnabled,"Blank page must not travel")
            let cancel=ui.target("file-edit-cancel",minSide:44)
            let keyboard=ui.app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout:3),"Numeric software keyboard did not appear")
            let buttons=["field":editor.frame,"go":go.frame,"cancel":cancel.frame]
            let keyArea=keyboard.frame
            ui.separate(buttons,in:ui.app.windows.firstMatch.frame)
            for (name,frame) in buttons {
                XCTAssertTrue(frame.intersection(keyArea).isEmpty,"Software keyboard covers "+name)
            }
            editor.typeText(page)
            XCTAssertEqual(editor.value as? String,page)
            ui.absent("save-1")
            ui.absent("save-19")
        }
        enterPage("0")
        XCTAssertFalse(ui.find("page-jump-go").isEnabled)
        ui.tap("file-edit-cancel",minSide:44)
        ui.absent("page-jump-field")
        ui.target("save-1")
        enterPage("２")
        ui.tap("page-jump-go",minSide:44)
        ui.absent("page-jump-field")
        ui.target("save-19")
        ui.tap("previous-page")
        ui.tap("save-1")
        let note=ui.app.textFields["slot-comment-field"]
        XCTAssertTrue(note.waitForExistence(timeout:10))
        ui.absent("save-1")
        ui.absent("save-2")
        note.tap()
        // On iPad the note moves above the keyboard when it obtains focus.
        // Wait for this actual layout transition, never replay the keystrokes.
        let keyboard=ui.app.keyboards.firstMatch
        let count=ui.find("slot-comment-length")
        let keep=ui.target("save-and-stay",minSide:44)
        XCTAssertTrue(keyboard.waitForExistence(timeout:5),"No keyboard after focusing the note")
        let readyBy=Date().addingTimeInterval(5)
        var settled=false
        while Date() < readyBy {
            let row=note.frame, keys=keyboard.frame, button=keep.frame
            ui.settle(0.12)
            if !keys.isEmpty, !row.isEmpty, note.isHittable, keep.isHittable,
               keyboard.frame == keys, note.frame == row, keep.frame == button,
               row.intersection(keys).isEmpty, button.intersection(keys).isEmpty {
                settled=true
                break
            }
        }
        XCTAssertTrue(settled,"Note and keyboard did not settle: field=\(note.frame) keep=\(keep.frame) keyboard=\(keyboard.frame)")
        XCTAssertEqual(count.label,"0/84","A fresh slot must start empty")
        let text="726489"
        note.typeText(text)
        // The field's AX snapshot and the SwiftUI draft are independent.
        // Require both to agree exactly before exercising the real save path.
        let initial=note.value as? String
        let initialCount=count.label
        var current=initial, bound=initialCount
        let deliveredBy=Date().addingTimeInterval(4)
        while (current != text || bound != "6/84") && Date() < deliveredBy {
            ui.settle(0.08)
            current=note.value as? String
            bound=count.label
        }
        let trace="firstAX=\(initial?.count ?? -1) firstDraft=\(initialCount) lastAX=\(current?.count ?? -1) lastDraft=\(bound) keyboard=\(keyboard.exists) field=\(note.isHittable)"
        XCTAssertEqual(current,text,"Single burst was not reflected by the field. "+trace)
        XCTAssertEqual(bound,"6/84","Actual save draft did not receive six digits. "+trace)
        XCTAssertTrue(keyboard.exists,"Focus left the note during the burst. "+trace)
        XCTAssertTrue(keep.frame.intersection(keyboard.frame).isEmpty,"Soft keyboard covers the save button")
        keep.tap()
        ui.absent("slot-comment-field")
        let slot=ui.target("save-1",minSide:44)
        XCTAssertTrue((slot.value as? String ?? "").contains(text))
        XCTAssertFalse((ui.find("save-2").value as? String ?? "").contains(text))
        ui.tap("save-1")
        XCTAssertTrue(note.waitForExistence(timeout:8))
        XCTAssertEqual(note.value as? String,text)
        ui.tap("cancel",minSide:44)
        ui.absent("slot-comment-field")
        ui.tap("save-1")
        XCTAssertTrue(note.waitForExistence(timeout:8))
        XCTAssertEqual(note.value as? String,text)
        ui.tap("confirm")
        ui.caption("钟表校准")
        ui.tap("next-line")
        ui.caption("请选择观测塔")
        ui.tap("reader-menu")
        ui.tap("quick-load")
        ui.answer("cancel")
        ui.checkMenu()
        ui.tap("quick-load")
        ui.answer("confirm")
        ui.caption("清晨到站")
        ui.tap("classic-load")
        ui.tap("load-1")
        ui.target("confirm",minSide:44)
        ui.absent("load-1")
        ui.tap("confirm")
        ui.caption("钟表校准")
    }

    @MainActor
    func testResumeAndRestartBothArchiveProgress() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        ui.start()
        ui.tap("next-line")
        ui.caption("钟表校准")
        ui.tap("history",minSide:44)
        ui.find("current-transcript")
        ui.tap("panel-done")
        ui.caption("钟表校准")
        ui.relaunch()
        ui.tap("resume-auto")
        ui.caption("钟表校准")
        ui.tap("next-line")
        ui.caption("请选择观测塔")
        ui.settle(0.4)
        ui.relaunch()
        ui.tap("restart-new")
        ui.caption("清晨到站")
        ui.tap("classic-load")
        let first=ui.target("load-1")
        ui.target("load-2")
        let details=first.value as? String ?? ""
        let stamp=#"[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}"#
        XCTAssertTrue(details.contains("钟楼"),"Archived location missing")
        guard let time=details.range(of:stamp,options:.regularExpression) else {
            XCTFail("Archived timestamp missing")
            return
        }
        let savedClock=String(details[time])
        ui.tap("rename-mode",minSide:44)
        let marked=NSPredicate(format:"identifier == %@ AND label CONTAINS %@", "rename-mode","取消")
        let mode=ui.app.buttons.matching(marked).firstMatch
        guard mode.waitForExistence(timeout:8) else {
            XCTFail("Rename mode not entered after tapping the header")
            return
        }
        ui.tap("load-1")
        // The inline editor owns all actions until cancel or commit.
        let field=ui.app.textFields["save-name"]
        XCTAssertTrue(field.waitForExistence(timeout:10))
        XCTAssertEqual(field.value as? String,savedClock)
        ui.absent("load-1")
        ui.absent("rename-mode")
        ui.tap("file-edit-cancel",minSide:44)
        ui.absent("save-name")
        XCTAssertTrue(mode.waitForExistence(timeout:8),"Cancel left rename mode")
        XCTAssertEqual(ui.target("load-1").value as? String,details,"Cancel changed the archived slot")
        ui.tap("load-1")
        guard field.waitForExistence(timeout:12) else {
            let title=ui.app.staticTexts["修改存档名称"].exists
            let confirm=ui.object("confirm").exists
            let role=ui.object("save-name").exists
            let card=ui.object("load-1")
            let available=card.exists && card.isHittable
            XCTFail("Rename field missing mode=\(mode.exists) title=\(title) alerts=\(ui.app.alerts.count) sheets=\(ui.app.sheets.count) role=\(role) load=\(confirm) card=\(available) windows=\(ui.app.windows.count)")
            return
        }
        XCTAssertEqual(ui.app.textFields.count,1)
        XCTAssertTrue(field.isHittable && field.isEnabled,"Rename field is unavailable")
        XCTAssertEqual(field.value as? String,savedClock,"Wrong slot name before typing")
        field.tap()
        let renameKeyboard=ui.app.keyboards.firstMatch
        XCTAssertTrue(renameKeyboard.waitForExistence(timeout:3),"Rename keyboard not visible")
        let beforeTyping=ui.target("rename-done",minSide:44).frame
        let cancelArea=ui.target("file-edit-cancel",minSide:44).frame
        let tag="964285"
        field.typeText(tag)
        XCTAssertTrue((field.value as? String ?? "").contains(tag),"Name did not reach the input")
        let finish=ui.target("rename-done",minSide:44)
        XCTAssertTrue(finish.isHittable && finish.isEnabled,"Rename confirmation is unavailable")
        let keyboardArea=renameKeyboard.frame
        let editing=["rename":field.frame,"ok":finish.frame,"cancel":cancelArea]
        ui.separate(editing,in:ui.app.windows.firstMatch.frame)
        for (id,rect) in editing {
            XCTAssertTrue(rect.intersection(keyboardArea).isEmpty,"Rename keyboard covers "+id)
        }
        XCTAssertEqual(finish.frame.minX,beforeTyping.minX,accuracy:1)
        XCTAssertEqual(finish.frame.minY,beforeTyping.minY,accuracy:1)
        finish.tap()
        ui.absent("save-name")
        ui.absent("rename-done")
        let key=NSPredicate(format:"identifier == %@ AND label CONTAINS %@", "load-1",tag)
        let named=ui.app.descendants(matching:.any).matching(key).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout:10),"Rename did not reach the card")
        ui.tap("panel-done")
        ui.caption("清晨到站")
        ui.tap("classic-load")
        XCTAssertTrue(named.waitForExistence(timeout:10),"Name lost when returning to load")
        let renamed=named.value as? String ?? ""
        XCTAssertTrue(renamed.contains(savedClock) && renamed.contains("钟楼"))
        ui.tap("panel-done")
        ui.caption("清晨到站")
        ui.relaunch()
        ui.tap("resume-auto")
        ui.caption("清晨到站")
        ui.tap("classic-load")
        XCTAssertTrue(named.waitForExistence(timeout:10),"Renamed slot missing after restart")
        XCTAssertEqual(named.value as? String,renamed,"Restart changed the archived card")
        ui.tap("delete-mode")
        ui.tap("load-2")
        ui.target("cancel",minSide:44)
        ui.absent("load-2")
        ui.answer("cancel")
        ui.target("load-2")
        ui.tap("load-2")
        ui.answer("confirm")
        let cleared=ui.find("load-2")
        XCTAssertFalse(cleared.isEnabled,"Deleted slot still loadable")
        XCTAssertTrue(cleared.label.contains("空白"))
        XCTAssertTrue(named.exists && named.isEnabled)
        ui.tap("load-1")
        ui.tap("confirm")
        ui.caption("钟表校准")
    }

    @MainActor
    func testReplayHistoryAndAutomaticRequestMissingClips() {
        continueAfterFailure=false
        let ui=Screen(requests:true)
        defer { ui.close() }
        // The sample has two known keys, and intentionally no playable files.
        // Observe the actual failed lookup, never a simulated success or sound.
        func received(_ event:String, history:Bool=false,
                      file:StaticString = #filePath,line:UInt = #line) {
            let key=history ? "history-feedback" : "playback-rate"
            let check=NSPredicate(format:"identifier == %@ AND value CONTAINS %@",key,"|"+event+"!")
            let item=ui.app.descendants(matching:.any).matching(check).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:9),"Missing playback callback "+event,
                          file:file,line:line)
            if history {
                XCTAssertTrue(item.label.contains("没有可播放的语音文件"),file:file,line:line)
            }
        }
        ui.start()
        received("1-probeA-page-100")
        ui.tap("replay",minSide:44)
        received("2-probeA-page-100")
        ui.tap("next-line")
        ui.caption("钟表校准")
        received("3-probeB-page-100")
        ui.tap("history",minSide:44)
        ui.tap("history-replay-current",minSide:44)
        received("4-probeB-history-100",history:true)
        ui.tap("history-line-0",minSide:44)
        received("5-probeA-history-100",history:true)
        ui.tap("history-replay-0",minSide:44)
        received("6-probeA-history-100",history:true)
        ui.tap("panel-done")
        ui.caption("钟表校准")
        ui.tap("playback-rate",minSide:44)
        ui.tap("replay",minSide:44)
        received("7-probeB-page-125")
        ui.tap("automatic",minSide:44)
        ui.find("choice-0",timeout:18)
        ui.tap("choice-0")
        ui.caption("北塔见日出")
        received("8-probeB-auto-125")
    }

    @MainActor
    func testDialogueLayoutHideRestoreAndReset() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        // Both placements must act on the same live line. An inactive
        // subtitle or a hidden panel must not intercept taps.
        func selected(_ margin:Bool, file:StaticString = #filePath, line:UInt = #line) {
            let outside=ui.target("layout-margin",minSide:44,file:file,line:line)
            let overlay=ui.target("layout-overlay",minSide:44,file:file,line:line)
            XCTAssertEqual(outside.isSelected,margin,file:file,line:line)
            XCTAssertEqual(overlay.isSelected,!margin,file:file,line:line)
            XCTAssertTrue(outside.frame.intersection(overlay.frame).isEmpty,file:file,line:line)
        }
        ui.tap("settings")
        ui.tap("third-settings-page-1")
        selected(true)
        ui.tap("layout-overlay")
        selected(false)
        ui.tap("settings-revert")
        ui.answer("cancel")
        selected(false)
        ui.tap("settings-revert")
        ui.answer("confirm")
        selected(true)
        ui.tap("layout-overlay")
        selected(false)
        ui.tap("panel-done")
        ui.absent("panel-done",context:"closed title settings")
        ui.absent("layout-overlay",context:"closed title settings")
        ui.start()
        ui.tap("next-line")
        ui.caption("钟表校准")
        let plate=ui.target("history",minSide:44)
        let cover=plate.frame
        let surface=ui.find("scene-surface").frame
        XCTAssertFalse(surface.isEmpty)
        XCTAssertTrue(surface.intersection(cover).isEmpty,"Continue action covers the dialogue")
        XCTAssertTrue(plate.label.contains("钟表校准"))
        let toggle=ui.target("toggle-dialogue",minSide:44)
        let toggleFrame=toggle.frame
        let exportFrame=ui.target("export-png",minSide:44).frame
        ui.separate(["plate":cover,"toggle":toggle.frame,"export":exportFrame],in:ui.app.windows.firstMatch.frame)
        XCTAssertTrue(toggle.frame.intersection(cover).isEmpty)
        XCTAssertTrue(toggle.label.contains("隐字"))
        toggle.tap()
        ui.absent("history")
        ui.absent("subtitle-text")
        ui.target("reader-menu",minSide:44)
        let restore=ui.target("toggle-dialogue",minSide:44)
        XCTAssertEqual(restore.frame.midX,toggleFrame.midX,accuracy:1)
        XCTAssertEqual(restore.frame.midY,toggleFrame.midY,accuracy:1)
        XCTAssertEqual(ui.target("export-png",minSide:44).frame,exportFrame)
        XCTAssertTrue(restore.label.contains("显字"))
        restore.tap()
        ui.caption("钟表校准")
        ui.tap("history",minSide:44)
        ui.find("current-transcript")
        ui.tap("panel-done")
        ui.caption("钟表校准")
        ui.tap("reader-menu")
        ui.tap("game-settings")
        ui.tap("third-settings-page-1")
        selected(false)
        ui.tap("settings-reset")
        ui.answer("confirm")
        selected(true)
        ui.tap("panel-done")
        ui.checkMenu()
        ui.continueFromMenu()
        ui.caption("钟表校准")
        let key=ui.object("subtitle-text").exists ? "subtitle-text" : "history"
        let outer=ui.target(key,minSide:44)
        XCTAssertTrue(outer.label.contains("钟表校准"))
        // The phone's narrow strip and the tablet's bottom strip both
        // lie outside the old dialogue body even on rotated screen axes.
        XCTAssertFalse(outer.frame.contains(CGPoint(x:cover.midX,y:cover.midY)))
        outer.tap()
        ui.find("current-transcript")
        ui.tap("panel-done")
        ui.caption("钟表校准")
    }

    @MainActor
    func testTimingLevelsAndRestart() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        func open() {
            ui.tap("settings")
            ui.tap("third-settings-page-1")
            XCTAssertTrue(ui.find("settings-tab-1").isSelected)
        }
        func number(_ field:String, _ level:Int, file:StaticString = #filePath,line:UInt = #line) -> XCUIElement {
            let key="\(field)-interval-preset-\(level)"
            let pane=ui.find("subtitle-controls",file:file,line:line)
            // Scroll the correct pane gradually. The grid has a different
            // number of columns on each device, and rows are created lazily.
            for attempt in 0...12 {
                let target=ui.object(key)
                let viewport=pane.frame.intersection(ui.app.windows.firstMatch.frame)
                if target.exists && target.isHittable &&
                    viewport.insetBy(dx:-1,dy:-1).contains(target.frame) {
                    return ui.target(key,minSide:44,file:file,line:line)
                }
                guard attempt < 12 else { break }
                let up=target.exists && !target.frame.isEmpty && target.frame.midY<viewport.midY
                let start=pane.coordinate(withNormalizedOffset:CGVector(dx:0.4,dy:up ? 0.21:0.79))
                let end=pane.coordinate(withNormalizedOffset:CGVector(dx:0.4,dy:up ? 0.79:0.21))
                start.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.15)
                ui.settle(0.1)
            }
            XCTFail("Numbered control unreachable \(key)",file:file,line:line)
            return ui.object(key)
        }
        open()
        for field in ["text","auto"] {
            XCTAssertTrue(number(field,7).isSelected)
            let fastest=number(field,10)
            XCTAssertFalse(fastest.isSelected)
            fastest.tap()
            XCTAssertTrue(number(field,10).isSelected)
            XCTAssertFalse(number(field,7).isSelected)
        }
        ui.tap("panel-done")
        ui.target("start")
        ui.settle(0.6)
        ui.close()
        ui.launch()
        open()
        XCTAssertTrue(number("text",10).isSelected)
        XCTAssertTrue(number("auto",10).isSelected)
        // The automatic timer and text clock occupy independent profile keys.
        number("auto",7).tap()
        XCTAssertTrue(number("auto",7).isSelected)
        XCTAssertTrue(number("text",10).isSelected)
        ui.tap("settings-reset")
        ui.answer("confirm")
        XCTAssertTrue(number("text",7).isSelected)
        XCTAssertTrue(number("auto",7).isSelected)
        ui.tap("panel-done")
        ui.target("start")
    }

    @MainActor
    func testSettingsOptionsPersistAndFeedPreview() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        let captions="subtitle-controls", touch="touch-controls", confirm="confirmation-controls"
        func open() {
            ui.tap("settings")
            ui.tap("third-settings-page-1",minSide:44)
            XCTAssertTrue(ui.find("settings-tab-1").isSelected)
            XCTAssertFalse(ui.find("settings-revert").isEnabled)
        }
        func row(_ key:String, in group:String, file:StaticString = #filePath,line:UInt = #line) -> XCUIElement {
            let pane=ui.find(group,file:file,line:line)
            let bounds=pane.frame.intersection(ui.app.windows.firstMatch.frame)
            for _ in 0..<9 {
                let target=ui.object(key)
                if target.exists && target.isHittable && bounds.insetBy(dx:-1,dy:-1).contains(target.frame) {
                    return ui.target(key,minSide:44,file:file,line:line)
                }
                let higher=target.exists && !target.frame.isEmpty && target.frame.midY<bounds.midY
                // Drag the leading margin, not a slider thumb.
                let start=pane.coordinate(withNormalizedOffset:CGVector(dx:0.08,dy:higher ? 0.26:0.74))
                let end=pane.coordinate(withNormalizedOffset:CGVector(dx:0.08,dy:higher ? 0.74:0.26))
                start.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.12)
            }
            XCTFail("Unreachable setting \(key) in \(group)",file:file,line:line)
            return ui.object(key)
        }
        func change(_ key:String, in group:String) -> Bool {
            let target=row(key,in:group)
            let before=target.isSelected
            target.tap()
            XCTAssertEqual(ui.find(key).isSelected,!before,key)
            return !before
        }
        func checkPair() {
            XCTAssertEqual(ui.find("settings-preview-primary").label,"清晨到站。")
            XCTAssertEqual(ui.find("settings-preview-secondary").label,"早朝、駅に着いた。")
        }
        func prompts() {
            ui.tap("third-settings-page-2",minSide:44)
            ui.tap("settings-tab-6",minSide:44)
        }
        open()
        ui.absent("settings-preview-secondary")
        row("settings-language-ja",in:captions).tap()
        XCTAssertEqual(ui.find("settings-preview-primary").label,"早朝、駅に着いた。")
        row("settings-language-both",in:captions).tap()
        checkPair()
        row("font-rounded",in:captions).tap()
        XCTAssertTrue(ui.find("font-rounded").isSelected)
        let bold=change("setting-option-bold",in:captions)
        checkPair()
        ui.tap("settings-tab-2",minSide:44)
        let swipe=change("setting-option-swipes",in:touch)
        let choice=change("setting-option-resumeAutomatic",in:touch)
        ui.tap("settings-tab-4",minSide:44)
        let motion=change("setting-option-reducedMotion",in:"visual-controls")
        prompts()
        XCTAssertTrue(row("confirm-option-save",in:confirm).isSelected)
        XCTAssertFalse(change("setting-option-quickSave",in:confirm))
        XCTAssertTrue(row("confirm-option-save",in:confirm).isSelected)
        ui.tap("panel-done")
        ui.target("start")
        ui.close()
        ui.launch(phase:"settings option readback")
        open()
        checkPair()
        XCTAssertTrue(row("settings-language-both",in:captions).isSelected)
        XCTAssertTrue(row("font-rounded",in:captions).isSelected)
        XCTAssertEqual(row("setting-option-bold",in:captions).isSelected,bold)
        ui.tap("settings-tab-2",minSide:44)
        XCTAssertEqual(row("setting-option-swipes",in:touch).isSelected,swipe)
        XCTAssertEqual(row("setting-option-resumeAutomatic",in:touch).isSelected,choice)
        ui.tap("settings-tab-4",minSide:44)
        XCTAssertEqual(row("setting-option-reducedMotion",in:"visual-controls").isSelected,motion)
        prompts()
        XCTAssertTrue(row("confirm-option-save",in:confirm).isSelected)
        XCTAssertFalse(row("setting-option-quickSave",in:confirm).isSelected)
        ui.tap("settings-reset")
        ui.answer("confirm")
        XCTAssertTrue(row("setting-option-quickSave",in:confirm).isSelected)
        ui.tap("third-settings-page-1",minSide:44)
        XCTAssertTrue(row("settings-language-zh",in:captions).isSelected)
        ui.absent("settings-preview-secondary")
        ui.tap("panel-done")
        ui.target("start")
    }

    // Standalone neutral case. The collecting runner supplies a new nonce for this one test.
    @MainActor
    func testQ01HomePrompt() { checkQ01(parentHelp:false) }

    @MainActor
    func testQ01HelpParent() { checkQ01(parentHelp:true) }

    @MainActor
    private func checkQ01(parentHelp: Bool) {
        continueAfterFailure = false
        guard let nonce = ProcessInfo.processInfo.environment["Q01_RUN_NONCE"],
              nonce.utf8.count == 32, nonce.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            XCTFail("Q01 missing run binding")
            return
        }
        let family: String
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: family = "iPhone"
        case .pad: family = "iPad"
        default: XCTFail("Q01 device family"); return
        }
        var sequence = 0
        func note(_ step: String, _ phase: String, _ data: [String:Any] = [:]) {
            sequence += 1
            let row: [String:Any] = ["nonce":nonce,"family":family,"sequence":sequence,
                                     "step":step,"phase":phase,"data":data]
            guard let bytes = try? JSONSerialization.data(withJSONObject:row,options:[.sortedKeys]),
                  let json = String(data:bytes,encoding:.utf8) else { XCTFail("Q01 encoding"); return }
            print((parentHelp ? "Q01-HELP-2 " : "Q01-HOME-2 ") + json)
        }
        func stop(_ step: String, _ reason: String, _ data: [String:Any] = [:]) -> Bool {
            note(step,"blocked",["reason":reason,"sample":data])
            XCTFail("Q01 " + step + " " + reason)
            return false
        }
        let app = XCUIApplication()
        app.launchArguments = ["-SessionCheck","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                               "-SpeechLocalMandarin","NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        let prior = XCUIDevice.shared.orientation
        defer {
            if app.state != .notRunning { app.terminate() }
            if prior.isPortrait || prior.isLandscape { XCUIDevice.shared.orientation = prior }
        }
        note("launch","enter")
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        guard app.wait(for:.runningForeground,timeout:25),
              app.windows.firstMatch.waitForExistence(timeout:16) else {
            _ = stop("launch","inactive"); return
        }
        note("launch","foreground")
        var first = "", saved = ""
        func box(_ rect: CGRect) -> [Int] {
            // Round both endpoints once. Separate rounding of origin and
            // width can put coincident edges one thousandth of a point apart.
            let limits = [rect.minX,rect.minY,rect.maxX,rect.maxY]
            guard limits.allSatisfy({ $0.isFinite && abs($0)<100000 }) else { return [0,0,0,0] }
            let edges = limits.map { Int(($0*1000).rounded()) }
            return [edges[0],edges[1],edges[2]-edges[0],edges[3]-edges[1]]
        }
        func observe(_ step: String, _ target: String, also: [String] = [], missing: [String],
                     cursor: String = "", selected: Bool = false, reveal: Bool = false,
                     tap: Bool = true) -> Bool {
            note(step,"enter")
            let inspectTitle = !parentHelp && family == "iPad" && step == "start" && target == "start"
            func milestone(_ number: Int) {
                if inspectTitle { print("QH137 \(number)") }
            }
            var existenceBudget: TimeInterval = step == "start" ? 32:12
            var titlePair: [CGRect]?
            if inspectTitle {
                milestone(1)
                // Read a single immutable AX tree for each sample. Do not bind a button
                // query to the temporary title hierarchy during launch or rotation.
                @MainActor func stableCandidate() -> [CGRect]? {
                    guard let root = try? app.snapshot() else { return nil }
                    var visits = 0, invalid = false
                    var pair: [CGRect]?
                    @MainActor func visit(_ node: any XCUIElementSnapshot, _ owner: CGRect?, _ depth: Int) {
                        guard !invalid, depth < 96, visits < 4096 else { invalid = true; return }
                        visits += 1
                        let frame = node.elementType == .window ? node.frame : owner
                        if node.identifier == target {
                            guard pair == nil, node.elementType == .button, node.isEnabled,
                                  let window = frame, window.width > window.height, !window.isEmpty,
                                  !node.frame.isEmpty, window.contains(node.frame),
                                  [window,node.frame].allSatisfy({ rect in
                                      [rect.minX,rect.minY,rect.width,rect.height].allSatisfy { $0.isFinite }
                                  }) else { invalid = true; return }
                            pair = [window,node.frame]
                        }
                        for child in node.children {
                            if invalid { return }
                            visit(child,frame,depth+1)
                        }
                    }
                    visit(root,nil,0)
                    return invalid ? nil : pair
                }
                let started = Date()
                var priorPair: [CGRect]?, consecutive = 0
                while true {
                    guard app.state == .runningForeground else { return stop(step,"inactive") }
                    let next = stableCandidate()
                    existenceBudget = 32 - Date().timeIntervalSince(started)
                    guard existenceBudget > 0 else { return stop(step,"rebound") }
                    if let next {
                        consecutive = next == priorPair ? consecutive+1 : 1
                        priorPair = next
                        if consecutive >= 3 { titlePair = next; break }
                    } else { priorPair = nil; consecutive = 0 }
                    RunLoop.current.run(until:Date().addingTimeInterval(min(0.12,existenceBudget)))
                }
                milestone(2)
            }
            let item = app.buttons.matching(identifier:target).firstMatch
            var viewport: CGRect?
            if reveal {
                for pass in 0...6 {
                    let scroll = app.scrollViews.matching(identifier:"menu-actions")
                    guard scroll.firstMatch.waitForExistence(timeout:6), scroll.count == 1 else {
                        return stop(step,"scroll")
                    }
                    let role = scroll.firstMatch
                    let bounds = role.frame.intersection(app.windows.firstMatch.frame)
                    if item.exists, bounds.contains(item.frame) { viewport = bounds; break }
                    guard pass < 6 else { return stop(step,"clipped") }
                    if item.exists && item.frame.minY < bounds.minY { role.swipeDown() }
                    else { role.swipeUp() }
                }
            }
            milestone(3)
            guard item.waitForExistence(timeout:existenceBudget) else {
                return stop(step,"missing")
            }
            milestone(4)
            var previous: CGRect?
            let deadline = Date().addingTimeInterval(step == "start" ? 28:8)
            repeat {
                guard app.state == .runningForeground else { return stop(step,"inactive") }
                let window = app.windows.firstMatch.frame
                if window.width > window.height, item.exists, item.isEnabled, item.isHittable {
                    let area = item.frame
                    if !area.isEmpty && window.contains(area) && (step != "start" || previous == area) { break }
                    previous = area
                } else { previous = nil }
                if Date() >= deadline {
                    var sample: [String:Any] = ["window":box(window)]
                    if item.exists {
                        sample["buttons"] = [target:[app.buttons.matching(identifier:target).count,
                                                    item.isEnabled ? 1:0,item.isHittable ? 1:0] + box(item.frame)]
                    }
                    return stop(step,"unreachable",sample)
                }
                RunLoop.current.run(until:Date().addingTimeInterval(0.12))
            } while true
            milestone(5)
            var capturedTarget: CGRect?
            var samples: [String:[Int]] = [:], hidden: [String:Int] = [:]
            let bounds = app.windows.firstMatch.frame
            for name in [target] + also {
                let query = app.buttons.matching(identifier:name)
                let count = query.count
                guard count == 1 else { return stop(step,"count",["id":name,"count":count]) }
                let matches = app.descendants(matching:.any).matching(identifier:name).count
                guard matches == 1 else { return stop(step,"ambiguous",["id":name,"count":matches]) }
                let element = query.firstMatch
                let area = element.frame
                let flags = [count,element.isEnabled ? 1:0,element.isHittable ? 1:0]
                if name == target { capturedTarget = area }
                samples[name] = flags + box(area)
                guard element.identifier == name, flags == [1,1,1], bounds.contains(area), !area.isEmpty,
                      (name != "confirm" && name != "cancel") || (area.width >= 44 && area.height >= 44) else {
                    return stop(step,"button",["buttons":samples])
                }
            }
            milestone(6)
            for id in missing {
                hidden[id] = app.descendants(matching:.any).matching(identifier:id).count
                if hidden[id] != 0 { return stop(step,"occlusion",["hidden":hidden]) }
            }
            var proof: [String:Any] = ["target":target,"window":box(bounds),"buttons":samples,"absent":hidden]
            if selected || step == "extras-tab" || step == "cancel-tab" {
                let groupID = selected ? (parentHelp ? "menu-tab-3":"menu-tab-1") : "menu-tab-0"
                let group = app.buttons.matching(identifier:groupID)
                guard group.count == 1, group.firstMatch.isSelected,
                      group.firstMatch.identifier == groupID,
                      selected || !item.isSelected else { return stop(step,"menu-group") }
                proof["tab"] = group.firstMatch.identifier
                if selected { proof["selected"] = 1 }
            }
            if let viewport {
                guard let capturedTarget, bounds.contains(viewport), viewport.contains(capturedTarget),
                      capturedTarget == item.frame else { return stop(step,"clipped") }
                proof["viewport"] = box(viewport)
            }
            if target == "cancel" || target == "confirm" {
                let other = app.buttons.matching(identifier:target == "cancel" ? "confirm":"cancel").firstMatch
                guard !item.frame.intersects(other.frame) else { return stop(step,"overlap",["buttons":samples]) }
            }
            if !cursor.isEmpty {
                let text = app.buttons.matching(identifier:"next-line").firstMatch.label
                guard !text.isEmpty else { return stop(step,"cursor") }
                switch cursor {
                case "first": first = text
                case "advance":
                    guard !first.isEmpty && text != first else { return stop(step,"unchanged") }
                    saved = text
                case "resume":
                    guard !saved.isEmpty && text == saved else { return stop(step,"lost") }
                default: return stop(step,"cursor")
                }
                // Only local equality bits cross the process boundary, never a line or a label.
                proof["cursor"] = [text.isEmpty ? 0:1,text == first ? 1:0,text == saved ? 1:0]
            }
            milestone(7)
            if let titlePair {
                guard bounds == titlePair[0], samples[target] == [1,1,1] + box(titlePair[1])
                else { return stop(step,"rebound") }
            }
            guard app.state == .runningForeground, bounds == app.windows.firstMatch.frame,
                  item.exists, item.isEnabled, item.isHittable, samples[target] == [1,1,1] + box(item.frame)
            else { return stop(step,"rebound") }
            if tap {
                milestone(8)
                note(step,"dispatch",proof)
                item.tap()
                milestone(9)
                note(step,"returned")
            } else { note(step,"observed",proof) }
            return true
        }
        let noPrompt = ["cancel","confirm"]
        let reading = noPrompt + ["start","return-home","menu-actions"]
        let menu = noPrompt + ["start","next-line"]
        let basic = menu + ["menu-help","menu-speakers","help-done"]
        let prompt = ["return-home","menu-actions","next-line","start"]
        guard observe("start","start",missing:noPrompt+["resume","next-line"]),
              observe("advance","next-line",missing:reading,cursor:"first"),
              observe("menu","reader-menu",also:["next-line"],missing:reading,cursor:"advance")
        else { return }
        if parentHelp {
            let extras = menu + ["help-done","help-opacity","menu-load","return-home"]
            let child = menu + ["reader-menu","return-home","menu-actions","menu-tab-3","menu-help","panel-done"]
            guard observe("extras-tab","menu-tab-3",missing:menu),
                  observe("help-entry","menu-help",missing:extras,selected:true,reveal:true),
                  observe("help-close","help-done",also:["help-opacity"],missing:child),
                  observe("help-restored","menu-help",missing:extras,selected:true,tap:false),
                  observe("help-dismiss","panel-done",missing:extras,selected:true,reveal:true),
                  observe("help-progress","reader-menu",also:["next-line"],
                          missing:reading+["help-done","help-opacity"],cursor:"resume",tap:false)
            else { return }
        } else {
            guard observe("cancel-tab","menu-tab-1",missing:menu),
              observe("cancel-entry","return-home",missing:basic,selected:true,reveal:true),
              observe("cancel","cancel",also:["confirm"],missing:prompt),
              observe("cancel-menu","return-home",missing:basic,selected:true,tap:false),
              observe("dismiss","panel-done",missing:basic,selected:true,reveal:true),
              observe("cancel-progress","reader-menu",also:["next-line"],missing:reading,cursor:"resume"),
              observe("confirm-tab","menu-tab-1",missing:menu),
              observe("confirm-entry","return-home",missing:basic,selected:true,reveal:true),
              observe("confirm","confirm",also:["cancel"],missing:prompt),
              observe("title","resume",also:["start"],missing:noPrompt+["reader-menu","next-line","return-home","menu-actions"]),
              observe("confirm-progress","reader-menu",also:["next-line"],missing:reading,cursor:"resume",tap:false)
            else { return }
        }
        note("shutdown","enter")
        app.terminate()
        guard app.wait(for:.notRunning,timeout:12) else { _ = stop("shutdown","process"); return }
        note("shutdown","finished")
    }
}

// In the two neutral XCUI runners only. Never synthesize a tap.
@MainActor
private enum TitleGate {
    static func resolve(_ app:XCUIApplication, key:String, until deadline:Date) -> XCUIElement? {
        var previous:CGRect?
        while Date() < deadline {
            // Avoid retaining the first launch AX node across a replacement.
            let buttons=app.buttons.matching(identifier:key)
            var current:CGRect?
            if app.state == .runningForeground && buttons.count == 1 {
                let item=buttons.element
                if item.exists && item.isEnabled && item.isHittable {
                    let frame=item.frame
                    if !frame.isEmpty {
                        if previous == frame && Date() < deadline { return item }
                        current=frame
                    }
                }
            }
            previous=current
            RunLoop.current.run(until:min(deadline,Date().addingTimeInterval(0.12)))
        }
        return nil
    }

    static func status(_ app:XCUIApplication, key:String) -> String {
        // Order: start, load, settings, chapters, exit, manage, show-guide.
        // x = no AX hit, d = disabled, ! = duplicate, - = absent.
        let ids=["start","load","settings","chapters","exit","manage","show-guide"]
        let bank=ids.map { id -> String in
            let query=app.buttons.matching(identifier:id)
            let count=query.count
            if count == 0 { return "-" }
            if count > 1 { return "!" }
            let button=query.element
            if !button.exists { return "?" }
            if !button.isEnabled { return "d" }
            return button.isHittable ? "+" : "x"
        }.joined()
        let matches=app.descendants(matching:.any).matching(identifier:key)
        let node=matches.firstMatch
        let type=node.exists ? node.elementType.rawValue : 0
        let frame=node.exists ? node.frame : .zero
        let window=app.windows.firstMatch
        let visible=window.exists && window.isHittable
        let size=window.exists ? window.frame.size : .zero
        return "bank=\(bank) matches=\(matches.count) type=\(type) windows=\(app.windows.count) winHit=\(visible) state=\(app.state.rawValue) angle=\(XCUIDevice.shared.orientation.rawValue) alerts=\(app.alerts.count) progress=\(app.progressIndicators.count) keyboard=\(app.keyboards.count) sheets=\(app.sheets.count) frame=\(frame) size=\(size)"
    }
}
