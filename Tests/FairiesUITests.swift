#if os(iOS) && targetEnvironment(simulator) && DEBUG
import XCTest
import UIKit

/// A clean process and profile per test. Do not issue terminate(), expect a
/// failure, dismiss arbitrary system alerts or suppress an XCTest issue.
final class FairiesUITests: XCTestCase {
    // Test-host memory only. A fresh host has no predecessor evidence.
    // The previous checkpoint is not a verdict or a request to kill the app.
    @MainActor private static var lastExitCase="none"
    @MainActor private static var lastCheckpoint="none"
    @MainActor private func inheritedExit(_ name:String) {
        // Before orientation, launch and any AX query. Never touch the
        // preceding case's controls or classify transient states as failures.
        let state=XCUIApplication().state
        let observed:String
        if state == .notRunning { observed="stopped" }
        else if state == .runningForeground { observed="foreground" }
        else if state == .runningBackground { observed="background" }
        else if state == .runningBackgroundSuspended { observed="suspended" }
        else { observed="other" }
        print("EXIT-HISTORY \(name) \(Self.lastExitCase) \(Self.lastCheckpoint) \(observed)")
        Self.lastExitCase=name
        Self.lastCheckpoint="opening"
    }

    @MainActor private func exitTarget(_ action:String,_ id:String,_ site:UInt,_ frame:CGRect) {
        // The actual sampled accessibility bounds, in thousandths of a point.
        // Native tap() selects its hit point. Its return alone is not success.
        let shape=[frame.minX,frame.minY,frame.width,frame.height].map { value in
            value.isFinite && abs(value)<50000 ? String(Int((value*1000).rounded())):"x"
        }.joined(separator:",")
        print("EXIT-TARGET \(Self.lastExitCase) \(Self.lastCheckpoint) \(action) \(id) \(site) \(shape)")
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
            exitTarget("detail",id,line,rect)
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
                           enabled: Bool = true,line:UInt = #line,dispatch:Bool=false) -> XCUIElement {
        let title=id=="settings" || id=="start"
        var element = node(id, app)
        var previous:CGRect?
        let toolbarControl=id=="sheet-back" || id=="panel-done"
        eventually(id,seconds:title ? 28:18,observations:2,failure:{self.detail(id,app,line)}) {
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
        element=uniqueTarget(id,app,item:element,line:line)
        let targetFrame=element.frame
        XCTAssertFalse(targetFrame.isEmpty)
        exitTarget(dispatch ? "dispatch":"reachable",id,line,targetFrame)
        return element
    }

    @MainActor private func tap(_ id: String, _ app: XCUIApplication,line:UInt = #line) {
        let target=reachable(id,app,line:line,dispatch:true)
        target.tap()
        exitTarget("returned",id,line,.zero)
        if id.hasPrefix("menu-tab-") {
            eventually("selected "+id,failure:{self.detail(id,app,line)}) {
                let active=self.node(id,app)
                return active.exists && active.isSelected && self.node("menu-actions",app).exists
            }
        }
    }

    @MainActor private func absent(_ id: String, _ app: XCUIApplication,line:UInt = #line) {
        var misses = 0
        eventually("dismiss " + id,seconds:25,observations:4,failure:{self.detail(id,app,line)}) {
            misses = self.node(id, app).exists ? 0 : misses + 1
            return misses >= 3
        }
    }

    @MainActor private func revealInMenu(_ id: String, _ app: XCUIApplication,
                                          in area: String = "menu-actions",line:UInt = #line) {
        XCTAssertTrue(node(area,app).waitForExistence(timeout:8),detail(area,app,line))
        for _ in 0..<7 {
            // Selecting a group replaces the ScrollView and invalidates the
            // old accessibility snapshot. Query the real scroll host anew.
            let scroll=app.scrollViews.matching(identifier:area).firstMatch
            let region=scroll.exists ? scroll:node(area,app)
            let button=node(id,app)
            guard region.exists else { break }
            let bounds=region.frame.intersection(app.windows.firstMatch.frame)
            if button.exists && button.isEnabled && button.isHittable &&
                bounds.insetBy(dx:-1,dy:-1).contains(button.frame) {
                tap(id,app,line:line)
                return
            }
            if button.exists,bounds.insetBy(dx:-1,dy:-1).contains(button.frame) {
                // Sending a swipe through a stationary and visible control
                // would target the covering element. Require a real hit.
                tap(id,app,line:line)
                return
            } else if button.exists && button.frame.minY < bounds.minY {
                region.swipeDown()
            } else { region.swipeUp() }
        }
        XCTFail("Menu: " + detail(id,app,line) + " " + detail(area,app,line))
    }



    // This disposable template contains only generated geometry and test
    // strings. Keep the frame in memory. Report dimensions and contrast only.
    @MainActor private func restoredFrame(_ app:XCUIApplication) {
        let window=app.windows.firstMatch
        let frame=window.frame
        XCTAssertTrue(app.state == .runningForeground && frame.width>frame.height && frame.height>0)
        let image=window.screenshot().image
        guard let pixels=image.cgImage else { XCTFail("No window pixels after relaunch");return }
        // Simulator screenshots may carry a portrait-oriented backing store
        // and rotate it via metadata. The rendered window must be landscape.
        let width=max(pixels.width,pixels.height),height=min(pixels.width,pixels.height)
        guard height>0, width>height, frame.height>0 else { XCTFail("Invalid restored frame");return }
        XCTAssertGreaterThanOrEqual(CGFloat(height)+2,frame.height)
        XCTAssertEqual(CGFloat(width)/CGFloat(height),frame.width/frame.height,accuracy:0.025)
        let w=64,h=48
        var sample=[UInt8](repeating:0,count:w*h)
        sample.withUnsafeMutableBytes { raw in
            guard let ctx=CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,
                bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue)
                else { XCTFail("No restored screen sampler");return }
            ctx.interpolationQuality = .high
            ctx.draw(pixels,in:CGRect(x:0,y:0,width:w,height:h))
        }
        // Ignore the outer perimeter, especially the temporary exit ticket
        // and home indicator. Neither is evidence that the game was drawn.
        var lower=255,upper=0
        for y in 5..<(h-5) {
            for x in 6..<(w-6) {
                let value=Int(sample[y*w+x])
                lower=min(lower,value)
                upper=max(upper,value)
            }
        }
        XCTAssertGreaterThan(upper-lower,10,"Blank screen after relaunch")
        print("EXIT-FRAME \(width) \(height) \(upper-lower)")
    }

    @MainActor private func boot(work:String,reader:Bool,profile:String,nonce:String,
                                 prior:Int32?=nil) -> (XCUIApplication,Int32) {
        let launcher=XCUIApplication()
        launcher.launchArguments=["-SessionCheck","-ExitReceipt","-TitleNavigation",
                                  "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                                  "-SpeechLocalMandarin","NO"]
        if work=="iii" { launcher.launchArguments.append("-ThirdNavigation") }
        launcher.launchEnvironment=[
            "FAIRIES_SIMULATOR_PROFILE":profile,"FAIRIES_EXIT_NONCE":nonce,
            "FAIRIES_EXIT_WORK":work,"FAIRIES_EXIT_ROUTE":reader ? "reader":"title"
        ]
        if let prior { launcher.launchEnvironment["FAIRIES_EXIT_PREVIOUS"]=String(prior) }
        let pass=prior == nil ? "initial":"restart"
        func bootEvent(_ step:String) {
            print("EXIT-BOOT \(Self.lastExitCase) \(pass) \(step)")
        }
        bootEvent("launch")
        launcher.launch()
        bootEvent("foreground")
        XCTAssertTrue(launcher.wait(for:.runningForeground,timeout:25))
        let app=XCUIApplication()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        bootEvent("window")
        var previous:CGRect?
        let clock=ProcessInfo.processInfo.systemUptime
        let limit=clock+35
        var sample=0
        var next=clock+0.9
        func withinBudget()->Bool { prior == nil || ProcessInfo.processInfo.systemUptime<limit }
        func observe(_ field:String) {
            guard prior != nil else { return }
            let ms=Int((ProcessInfo.processInfo.systemUptime-clock)*1000)
            print("EXIT-WINDOW \(Self.lastExitCase) \(sample) \(field) \(ms)")
        }
        eventually("stable landscape at launch",seconds:35,observations:2) {
            sample+=1
            if prior != nil {
                // Let the new scene mount before the first AX tree request.
                // Charge this and later sample spacing to the existing budget.
                observe("settle")
                guard next<limit else { previous=nil;return false }
                let delay=next-ProcessInfo.processInfo.systemUptime
                if delay>0 { RunLoop.current.run(until:Date().addingTimeInterval(delay)) }
                guard ProcessInfo.processInfo.systemUptime>=next,withinBudget() else { previous=nil;return false }
            }
            defer { if prior != nil { next=ProcessInfo.processInfo.systemUptime+0.4 } }
            observe("state")
            guard app.state == .runningForeground,withinBudget() else { previous=nil;return false }
            observe("proxy")
            let window=app.windows.firstMatch
            guard withinBudget() else { previous=nil;return false }
            observe("exists")
            guard window.exists,withinBudget() else { previous=nil;return false }
            observe("hit")
            guard window.isHittable,withinBudget() else { previous=nil;return false }
            observe("frame")
            let frame=window.frame
            guard withinBudget(),!frame.isEmpty,frame.width>=frame.height,
                  [frame.minX,frame.minY,frame.width,frame.height].allSatisfy({$0.isFinite})
            else { previous=nil;return false }
            if prior != nil {
                observe("active")
                guard app.state == .runningForeground,withinBudget() else { previous=nil;return false }
            }
            defer { previous=frame }
            observe(frame==previous ? "stable":"changed")
            return frame==previous
        }
        bootEvent("receipt")
        let mark=node("exit-proof",app)
        XCTAssertTrue(mark.waitForExistence(timeout:25),"Missing exit receipt on startup")
        let label=mark.label.split(separator:"/")
        guard label.count==2, label[0]==(prior == nil ? "armed":"verified"),
              let pid=Int32(label[1]),pid>0,pid != prior else {
            XCTFail("Exit receipt absent, invalid, reused or from the wrong process")
            return (app,0)
        }
        XCTAssertTrue(app.windows.firstMatch.frame.width>=app.windows.firstMatch.frame.height)
        bootEvent("ready")
        return (app,pid)
    }

    @MainActor private func openExit(_ app:XCUIApplication,reader:Bool) {
        if reader {
            tap("reader-menu",app)
            tap("menu-tab-1",app)
            revealInMenu("finish-session",app)
        } else {
            let button=node("exit",app)
            XCTAssertTrue(button.waitForExistence(timeout:12),"Missing title Exit control")
            let rail=app.scrollViews.containing(.button,identifier:"exit").firstMatch
            if rail.exists {
                for _ in 0..<6 {
                    let box=rail.frame.insetBy(dx:-1,dy:-1)
                    if button.isHittable && box.contains(button.frame) { break }
                    if box.width>box.height {
                        if button.frame.midX<box.midX {rail.swipeRight()} else {rail.swipeLeft()}
                    } else {
                        if button.frame.midY<box.midY {rail.swipeDown()} else {rail.swipeUp()}
                    }
                }
                XCTAssertTrue(rail.frame.insetBy(dx:-1,dy:-1).contains(button.frame),"Exit must be fully exposed")
            }
            tap("exit",app)
        }
        reachable("confirm",app)
        reachable("cancel",app)
    }

    @MainActor private func afterRefusal(_ app:XCUIApplication,reader:Bool,checkpoint:String,site:UInt = #line) {
        XCTAssertEqual(app.state,.runningForeground)
        absent("confirm",app)
        if reader {
            XCTAssertTrue(reachable("menu-tab-1",app).isSelected,"return to the same menu")
            revealInMenu("panel-done",app)
            XCTAssertEqual(reachable("next-line",app).label,checkpoint)
        } else {
            reachable("start",app,line:site)
            absent("reader-menu",app)
        }
    }

    @MainActor private func verifyExit(_ work:String,reader:Bool,name:String = #function) {
        continueAfterFailure=false
        let profile=UUID().uuidString
        let nonce=UUID().uuidString
        inheritedExit(name)
        XCUIDevice.shared.orientation = .landscapeLeft
        let (app,pid)=boot(work:work,reader:reader,profile:profile,nonce:nonce)
        reachable("start",app)
        absent("resume",app)
        Self.lastCheckpoint="armed"
        print("EXIT-PROBE armed")
        var checkpoint=""
        if reader {
            tap("start",app)
            let initial=reachable("next-line",app).label
            XCTAssertTrue(initial.contains("清晨到站"))
            tap("next-line",app)
            eventually("advanced before testing exit") {
                self.node("next-line",app).label.contains("钟表校准")
            }
            checkpoint=reachable("next-line",app).label
            XCTAssertNotEqual(initial,checkpoint)
        }
        // 1. Cancel, leave the menu normally, and require the original route.
        openExit(app,reader:reader)
        tap("cancel",app)
        afterRefusal(app,reader:reader,checkpoint:checkpoint)
        Self.lastCheckpoint="cancelled"
        print("EXIT-PROBE cancelled")
        // 2. The first confirmed request receives a synthetic write error.
        openExit(app,reader:reader)
        tap("confirm",app)
        let failure=app.alerts.firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout:12),"missing explicit save failure")
        XCTAssertTrue(failure.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","已取消退出"))
            .firstMatch.waitForExistence(timeout:5),"an unrelated alert cannot prove failed saving")
        let acknowledge=failure.buttons.matching(identifier:"知道了").firstMatch
        XCTAssertTrue(acknowledge.exists && acknowledge.isEnabled && acknowledge.isHittable)
        let acknowledgement=acknowledge.frame
        XCTAssertFalse(acknowledgement.isEmpty)
        let alertSite:UInt = #line
        exitTarget("dispatch","acknowledge",alertSite,acknowledgement)
        acknowledge.tap()
        exitTarget("returned","acknowledge",alertSite,.zero)
        afterRefusal(app,reader:reader,checkpoint:checkpoint)
        Self.lastCheckpoint="write-refused"
        print("EXIT-PROBE write-refused")
        // 3. Reconfirm, require a real process termination, then launch the
        // same sandbox with a fresh app proxy. The atexit ticket is single-use.
        openExit(app,reader:reader)
        Self.lastCheckpoint="committing"
        print("EXIT-PROBE committing")
        tap("confirm",app)
        guard app.wait(for:.notRunning,timeout:18) else {
            XCTFail("Application did not finish the committed exit")
            return
        }
        Self.lastCheckpoint="terminated"
        print("EXIT-PROBE terminated")
        let (restored,newPID)=boot(work:work,reader:reader,profile:profile,nonce:nonce,prior:pid)
        XCTAssertNotEqual(pid,newPID)
        Self.lastCheckpoint="verified"
        print("EXIT-PROBE verified")
        if reader {
            reachable("archive-list",restored)
            tap("resume-auto",restored)
            XCTAssertEqual(reachable("next-line",restored).label,checkpoint)
            restoredFrame(restored)
            tap("previous-line",restored)
            eventually("prior reader cursor restored") {
                self.node("next-line",restored).label.contains("清晨到站")
            }
        } else {
            reachable("start",restored)
            absent("resume",restored)
            absent("resume-auto",restored)
            restoredFrame(restored)
        }
        Self.lastCheckpoint="restored"
        print("EXIT-PROBE restored")
    }

    @MainActor func testFirstTitleExit() { verifyExit("first",reader:false) }
    @MainActor func testFirstReaderExit() { verifyExit("first",reader:true) }
    @MainActor func testIITitleExit() { verifyExit("ii",reader:false) }
    @MainActor func testIIReaderExit() { verifyExit("ii",reader:true) }
    @MainActor func testWindTitleExit() { verifyExit("wind",reader:false) }
    @MainActor func testWindReaderExit() { verifyExit("wind",reader:true) }
    @MainActor func testIIITitleExit() { verifyExit("iii",reader:false) }
    @MainActor func testIIIReaderExit() { verifyExit("iii",reader:true) }
}
#endif
