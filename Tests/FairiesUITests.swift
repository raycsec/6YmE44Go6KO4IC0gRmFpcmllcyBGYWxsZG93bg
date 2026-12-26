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
    private struct Screen {
        let app=XCUIApplication()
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
                                 "-SpeechLocalMandarin","NO","-RendererFrameCounter","YES","-RendererCadence","high",
                                 "-RendererResolution","p1080","-RendererMetalFX","YES",
                                 "-RendererFreshCapture",focus ? "YES":"NO",
                                 "-RenderProof","-PhotoProof"]
            if focus { app.launchArguments.append("-FocusDown") }
            if requests { app.launchArguments.append("-RequestCheck") }
            launch(phase:"initial")
        }
        func launch(phase:String = "settings restart") {
            let started=ProcessInfo.processInfo.systemUptime
            func status(_ stage:String) -> String {
                let state=app.state
                let elapsed=Int(ProcessInfo.processInfo.systemUptime-started)
                let base="\(scenario) \(phase) \(stage) after \(elapsed)s state=\(state.rawValue) orientation=\(XCUIDevice.shared.orientation.rawValue)"
                guard state == .runningForeground else { return base }
                return base+" windows=\(app.windows.count) alerts=\(app.alerts.count) keyboard=\(app.keyboards.count) progress=\(app.progressIndicators.count)"
            }
            app.launch()
            guard app.wait(for:.runningForeground,timeout:10) else {
                XCTFail(status("app failed to reach foreground"))
                return
            }
            // A freshly booted tablet can be foreground before the AX window
            // exists. Keep the same process and profile. Do not replay taps.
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
            var item=find(key,file:file,line:line)
            // A title can be replaced when the launch decision is installed.
            // Resolve a unique button afresh. Never tap by coordinate when a
            // control is occluded, or accept existence alone as a successful tap.
            let opening=["start","settings","resume-auto","restart-new"].contains(key)
            let limit=Date().addingTimeInterval(opening ? 12 : 6)
            let title = key == "start" || key == "settings"
            if title {
                guard let fresh=TitleGate.resolve(app,key:key,until:limit) else {
                    XCTFail("Occluded \(key) \(TitleGate.status(app,key:key))",file:file,line:line)
                    return item
                }
                item=fresh
            }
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
            settle(0.9)
            launch(phase:"resume prompt relaunch")
            target("resume-auto")
            target("restart-new")
        }
    }

    // The test process has no photo library API. The app reports clean-*
    // only after Photos accepted the PNG and the geometry oracle checked it.
    @MainActor private func proof(_ ui:Screen,_ value:String,
                                  file:StaticString = #filePath,line:UInt = #line) {
        let predicate=NSPredicate(format:"identifier == %@ AND value CONTAINS %@","scene-surface",value)
        let actual=ui.app.descendants(matching:.any).matching(predicate).firstMatch
        if !actual.waitForExistence(timeout:24) {
            let stage=ui.object("scene-surface")
            let current=stage.exists ? (stage.value as? String ?? "no value") : "stage not accessible"
            XCTFail("Expected \(value), observed \(current), alerts=\(ui.app.alerts.count)",file:file,line:line)
        }
    }

    @MainActor private func hiddenExport(_ ui:Screen) {
        proof(ui,"HUD-off clean-visible")
        for key in ["choice-hide","choice-export","choice-0","choice-1",
                    "reader-menu","export-png","hide","next-line","history","subtitle-text"] {
            ui.absent(key,context:"hidden scene")
        }
        let surface=ui.find("scene-surface")
        XCTAssertFalse(surface.frame.isEmpty)
        let point=surface.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.45))
        point.press(forDuration:0.9)
        proof(ui,"HUD-off clean-hidden")
        XCTAssertFalse(ui.object("choice-0").exists)
        XCTAssertFalse(ui.object("next-line").exists)
        point.tap()
    }

    @MainActor func testReaderExportsOnlySourcePixels() {
        continueAfterFailure=false
        let ui=Screen()
        defer { ui.close() }
        ui.start()
        proof(ui,"HUD-on")
        ui.tap("next-line",minSide:44)
        ui.caption("钟表校准")
        let visible=ui.target("export-png",minSide:44)
        let hide=ui.target("hide",minSide:44)
        ui.separate(["export":visible.frame,"hide":hide.frame],in:ui.app.windows.firstMatch.frame)
        visible.tap()
        proof(ui,"HUD-on clean-visible")
        ui.caption("钟表校准")
        hide.tap()
        hiddenExport(ui)
        proof(ui,"HUD-on clean-hidden")
        ui.caption("钟表校准")
        ui.tap("next-line",minSide:44)
        ui.caption("请选择观测塔")
    }

    @MainActor private func choiceExport(focus:Bool,test:StaticString = #function) {
        continueAfterFailure=false
        let ui=Screen(focus:focus,test:test)
        defer { ui.close() }
        ui.start()
        proof(ui,"HUD-on")
        ui.tap("next-line",minSide:44)
        ui.caption("钟表校准")
        ui.tap("next-line",minSide:44)
        ui.caption("请选择观测塔")
        ui.tap("next-line",minSide:44)
        func checkStops(_ step:String) {
            let first=ui.target("choice-0",minSide:44)
            let second=ui.target("choice-1",minSide:44)
            XCTAssertEqual(first.isSelected,focus,"Focus changed \(step)")
            XCTAssertFalse(second.isSelected,"Unanswered option chosen \(step)")
            XCTAssertTrue(first.label.contains("北塔") && second.label.contains("南塔"),step)
            let hide=ui.target("choice-hide",minSide:44)
            let export=ui.target("choice-export",minSide:44)
            ui.separate(["hide":hide.frame,"export":export.frame,"north":first.frame,
                         "south":second.frame],in:ui.app.windows.firstMatch.frame)
            ui.absent("next-line",context:step)
        }
        checkStops("before saving")
        ui.tap("choice-export",minSide:44)
        // While a modal choice is visible the underlying stage is deliberately
        // excluded from accessibility. Confirm the non-hidden PNG on hide.
        let ready=NSPredicate(format:"identifier == %@ AND enabled == YES","choice-export")
        let button=ui.app.descendants(matching:.any).matching(ready).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout:24),"Choice export did not finish")
        checkStops("after saving")
        ui.tap("choice-hide",minSide:44)
        hiddenExport(ui)
        checkStops("after first reveal")
        ui.tap("choice-hide",minSide:44)
        proof(ui,"HUD-off clean-hidden")
        ui.find("scene-surface").coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.45)).tap()
        checkStops("after second reveal")
        ui.tap(focus ? "choice-1":"choice-0",minSide:44)
        ui.caption(focus ? "南塔见海面":"北塔见日出")
        ui.absent("choice-0")
        proof(ui,"HUD-on clean-hidden")
    }

    @MainActor func testChoiceExportsDoNotAnswer() {
        choiceExport(focus:false)
    }

    @MainActor func testFocusedChoiceSurvivesHideAndExport() {
        choiceExport(focus:true)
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
