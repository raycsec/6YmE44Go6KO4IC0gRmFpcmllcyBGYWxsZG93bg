#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

/// Project measured points into the same XCUICoordinate space used by the
/// application. Keep drags inside the current list, clear of navigation bars.
private enum Motion9 {
    static func scroll(in bounds:CGRect,window:CGRect,down:Bool) -> (x:CGFloat,start:CGFloat,end:CGFloat)? {
        guard window.width.isFinite,window.height.isFinite,!window.isEmpty else { return nil }
        let box=bounds.intersection(window.insetBy(dx:8,dy:18))
        guard box.width>=28,box.height>=36 else { return nil }
        let x=(box.minX+min(35,box.width*0.16)-window.minX)/window.width
        let high=(box.minY+box.height*0.24-window.minY)/window.height
        let low=(box.maxY-box.height*0.24-window.minY)/window.height
        guard high<low,high>0,low<1,x>0,x<1 else { return nil }
        return (x,down ? high:low,down ? low:high)
    }

    // Read the displayed units. Native SwiftUI sliders commonly announce
    // percent even when the adjacent readout is in milliseconds or points.
    static func position(_ raw:String,id:String) -> CGFloat? {
        let text=raw.filter { !$0.isWhitespace }.replacingOccurrences(of:"％",with:"%")
            .replacingOccurrences(of:"−",with:"-")
        let value:Double
        if text.hasSuffix("%"), let percent=Double(text.dropLast()) {
            value=percent/100
        } else if id=="settings-文字大小",text.hasSuffix("pt"),let size=Double(text.dropLast(2)) {
            value=(size-16)/16
        } else if id.hasPrefix("inspector-pitch-"),let pitch=Double(text.replacingOccurrences(of:"半音",with:"")) {
            value=(pitch+4)/8
        } else {
            let bounds:ClosedRange<Double>
            switch id {
            case "text-interval": bounds=0...100
            case "auto-interval": bounds=500...8500
            case "insert-interval": bounds=500...2000
            default: return nil
            }
            if text=="立即" && bounds.lowerBound==0 { return 1 }
            guard text.hasSuffix("ms") || text.hasSuffix("毫秒"),
                  let duration=Double(text.dropLast(2)) else { return nil }
            value=(bounds.upperBound-duration)/(bounds.upperBound-bounds.lowerBound)
        }
        guard value.isFinite,(0...1).contains(value) else { return nil }
        return CGFloat(value)
    }

    static func thumb(_ position:CGFloat,width:CGFloat) -> CGFloat? {
        guard (0...1).contains(position),width.isFinite,width>=44 else { return nil }
        // UISlider's thumb centre remains inset even at the two endpoints.
        let inset=min(16,width/4)
        return (inset+position*(width-2*inset))/width
    }
}

/// Exercise the mounted, visible control. Never scroll the sheet itself to
/// find one of its toolbar buttons, or let a drag start in the Home area.
@MainActor private enum Interaction9 {
    static func title(_ app:XCUIApplication) {
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:32),"foreground after launch")
        let current=XCUIApplication()
        XCTAssertTrue(current.wait(for:.runningForeground,timeout:16),"current application")
        let buttons=current.buttons.matching(identifier:"start")
        let window=current.windows.containing(.button,identifier:"start").firstMatch
        guard buttons.firstMatch.waitForExistence(timeout:38),
              window.waitForExistence(timeout:18) else { XCTFail("missing title window"); return }
        var accepted:CGRect?
        var samples=0
        let deadline=ProcessInfo.processInfo.systemUptime+44
        repeat {
            samples+=1
            let button=buttons.firstMatch
            if current.state == .runningForeground && window.exists && buttons.count==1 &&
                button.exists && button.isHittable && button.isEnabled {
                let screen=window.frame, rect=button.frame
                if screen.width>screen.height && !rect.isEmpty && screen.contains(rect) {
                    if accepted==rect { return }
                    accepted=rect
                } else { accepted=nil }
            } else { accepted=nil }
            pause()
        } while samples<3 || ProcessInfo.processInfo.systemUptime<deadline
        XCTFail("unstable title samples=\(samples)")
    }

    static func pause() {
        RunLoop.current.run(until:Date().addingTimeInterval(0.14))
    }

    static func details(_ app:XCUIApplication,_ id:String,line:UInt) -> String {
        // Only synthetic identifiers and geometry. Do not emit labels, input,
        // accessibility dumps, device identifiers or file paths on failure.
        let matches=app.descendants(matching:.any).matching(identifier:id)
        let count=matches.count
        var text="line=\(line) \(id) matches=\(count) keyboard=\(app.keyboards.count)"
        for i in 0..<min(2,count) {
            let node=matches.element(boundBy:i)
            if !node.exists { continue }
            let frame=node.frame
            let coords=[frame.minX,frame.minY,frame.width,frame.height].map {
                $0.isFinite && abs($0)<50000 ? String(Int($0.rounded())) : "?"
            }
            text += " [\(coords.joined(separator:","))] enabled=\(node.isEnabled) hit=\(node.isHittable)"
        }
        return text
    }

    static func unique(_ app:XCUIApplication,_ id:String,line:UInt) -> XCUIElement {
        let matches=app.descendants(matching:.any).matching(identifier:id)
        let count=matches.count
        if count==1 { return matches.firstMatch }
        // On iOS 26 a navigation bar can publish its host and the single
        // actual button. A second button or any differing bounds still fail.
        if count==2, id=="sheet-back" || id=="panel-done" {
            let buttons=app.buttons.matching(identifier:id)
            let hosts=app.otherElements.matching(identifier:id)
            let toolbar=app.navigationBars.buttons.matching(identifier:id)
            if buttons.count==1 && hosts.count==1 && toolbar.count==1 {
                let rect=buttons.firstMatch.frame
                if !rect.isEmpty && rect==hosts.firstMatch.frame && rect==toolbar.firstMatch.frame {
                    return buttons.firstMatch
                }
            }
        }
        XCTFail("ambiguous control "+details(app,id,line:line))
        return matches.firstMatch
    }

    private static func scrollHost(_ app:XCUIApplication,_ box:String,_ id:String) -> XCUIElement {
        switch box {
        case "@form": return app.collectionViews.firstMatch
        case "@scroll","@first":
            let owner=app.scrollViews.containing(.any,identifier:id).firstMatch
            if owner.exists || box=="@scroll" { return owner.exists ? owner : app.scrollViews.firstMatch }
            // The portrait options grid and the tool buttons scroll separately.
            let tools=["portrait-variant-accessory","portrait-export","portrait-close","portrait-hide"]
            let anchor=tools.contains(id) ? "portrait-close":"actor-list"
            return app.scrollViews.containing(.any,identifier:anchor).firstMatch
        default:
            return app.descendants(matching:.any).matching(identifier:box).firstMatch
        }
    }

    static func ready(_ app:XCUIApplication,_ id:String,box:String="",line:UInt) -> XCUIElement {
        let toolbar=id=="sheet-back" || id=="panel-done"
        let area=(toolbar && box=="generic-menu-list") ? "" : box
        let deadline=ProcessInfo.processInfo.systemUptime+22
        var attempts=0,drags=0
        repeat {
            attempts+=1
            let query=app.descendants(matching:.any).matching(identifier:id)
            let node=toolbar ? app.buttons.matching(identifier:id).firstMatch : query.firstMatch
            let present=node.exists
            if area.isEmpty {
                if present && node.isHittable && node.isEnabled && !node.frame.isEmpty {
                    return unique(app,id,line:line)
                }
                pause()
                continue
            }
            let host=scrollHost(app,area,id)
            guard host.exists else {
                if drags>0 { XCTFail("scroll host lost "+details(app,id,line:line)); return node }
                pause()
                continue
            }
            let viewport=app.frame
            var visible=host.frame.intersection(viewport)
            if area=="@form" || area=="@scroll" || area=="generic-menu-list" {
                let bar=app.navigationBars.firstMatch
                if bar.exists {
                    let top=bar.frame.maxY
                    if top>visible.minY && top<visible.maxY {
                        visible=CGRect(x:visible.minX,y:top,width:visible.width,height:visible.maxY-top)
                    }
                }
            }
            guard !visible.isEmpty && visible.height>=44 else {
                XCTFail("no scroll area "+details(app,id,line:line)); return node
            }
            let rect=present ? node.frame : CGRect.null
            let clip=visible.insetBy(dx:-2,dy:-2)
            if present && !rect.isEmpty && clip.contains(rect) {
                if node.isHittable && node.isEnabled { return unique(app,id,line:line) }
                // A covered or disabled visible control cannot be repaired by
                // dragging. Wait for the actual control to become actionable.
                pause()
                continue
            }
            if present && !rect.isEmpty && rect.minY>=clip.minY && rect.maxY<=clip.maxY {
                XCTFail("horizontal clipping "+details(app,id,line:line)); return node
            }
            guard drags<14 else { break }
            let voiceForm = id=="settings-voices" && area=="@form"
            let down:Bool
            if present && !rect.isEmpty { down=rect.minY<clip.minY }
            else if voiceForm {
                let later = ["form-配音","form-背景音乐","form-音效","cloud-sync-now"]
                let rows = host.descendants(matching:.any).matching(NSPredicate(format:"identifier IN %@",later as NSArray))
                down = rows.allElementsBoundByIndex.contains { row in
                    row.exists && !row.frame.isEmpty && visible.intersects(row.frame)
                }
            } else { down=false }
            guard let motion=Motion9.scroll(in:visible,window:viewport,down:down) else {
                XCTFail("unsafe scroll "+details(app,id,line:line)); return node
            }
            let column = (area=="generic-menu-list" || voiceForm) ? (visible.midX-viewport.minX)/viewport.width : motion.x
            let origin=app.coordinate(withNormalizedOffset:CGVector(dx:column,dy:motion.start))
            let end=app.coordinate(withNormalizedOffset:CGVector(dx:column,dy:motion.end))
            origin.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.16)
            drags+=1
        } while attempts<3 || drags==attempts || ProcessInfo.processInfo.systemUptime<deadline
        XCTFail("unreachable after \(drags) drags "+details(app,id,line:line))
        return app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
}

@MainActor private enum SessionStep {
    static let ids=["","start","exit","confirm","settings","third-settings-page-1","settings-tab-1","sheet-back","panel-done","title-settings","settings-voices","inspector-gain","inspector-gain-min","inspector-gain-max","reader-menu","menu-settings","choice-1","ending-history","ending-title","language-selector","demo-speaker","next-line","choice-prompt-primary","ending-scene-title"]
    static func emit(_ route:Int,_ phase:Int,_ id:String="",_ site:UInt = #line) {
        guard let key=ids.firstIndex(of:id) else { XCTFail("Unregistered neutral selector"); return }
        print("S20",route,phase,key,site)
    }
}

final class IndependentSessionRoutes8: XCTestCase {
    @MainActor private func item(_ app:XCUIApplication,_ id:String)->XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func ready(_ app:XCUIApplication,_ id:String) throws -> XCUIElement {
        let e=Interaction9.ready(app,id,line:#line)
        let w=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND hittable == true AND enabled == true"),object:e)
        _ = try XCTUnwrap(XCTWaiter.wait(for:[w],timeout:12) == .completed ? e:nil,id)
        return e
    }
    @MainActor private func session() throws -> XCUIApplication {
        let app=XCUIApplication()
        app.launchArguments=["-SessionCheck","-SpeechLocalMandarin","NO","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        Interaction9.title(app)
        for id in ["start","next-line","history","panel-done"] { try ready(app,id).tap() }
        _ = try ready(app,"next-line")
        app.terminate()
        XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:32))
        return app
    }
    // Simulators receive a unique empty profile on every launch, except for
    // deliberate relaunches in the same test. No prior app state is required.
    @MainActor private func prepared(_ mode:String) throws -> XCUIApplication {
        let app=XCUIApplication()
        let flags:[String]
        switch mode {
        case "Recall": flags=["-ThirdNavigation"]
        case "Opacity","Expand","Silent": flags=[]
        case "IntroChrome","IntroInspect","IntroLast","IntroSkip": flags=["-R8Intro"]
        case "IntroRetry": flags=["-R8Intro","-R8Retry"]
        case "StaffChrome","StaffInspect","StaffLast","StaffSkip": flags=["-R8Staff"]
        case "StaffRetry": flags=["-R8Staff","-R8Retry"]
        default: fatalError("Unregistered neutral precondition")
        }
        app.launchArguments=["-SessionCheck","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                             "-SpeechLocalMandarin","NO","-R8"+mode]+flags
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:30))
        switch mode {
        case "Opacity","Expand","Silent":
            Interaction9.title(app)
            try ready(app,"start").tap()
        case "IntroLast":
            for index in 1...3 {
                let next=try ready(app,"intro-next")
                let end=ProcessInfo.processInfo.systemUptime+8
                @MainActor func available() -> Bool {
                    next.exists && next.isEnabled && next.isHittable && (next.value as? String) == String(index)
                }
                while !available() && ProcessInfo.processInfo.systemUptime<end { Interaction9.pause() }
                guard available() else { XCTFail("intro not ready \(index)"); return app }
                if index<3 { next.tap() }
            }
        default: break
        }
        return app
    }

    @MainActor func testR8Archive() throws { NT1.begin(1); defer { NT1.end(1) }
        continueAfterFailure=false
        let app=try session()
        defer { app.terminate() }
        let e0=try ready(app,"archive-list")
        guard !item(app,"load-0").exists else { XCTFail("NT1 state 101"); return }; NT1.mark(101,"before"); e0.tap(); NT1.mark(101,"action")
        _ = try ready(app,"load-0"); guard item(app,"load-0").exists else { XCTFail("NT1 state 101"); return }; NT1.mark(101,"result")
        let e1=try ready(app,"panel-done")
        e1.tap()
        _ = try ready(app,"resume-title")
    }
    @MainActor func testR8KeepTitle() throws {
        continueAfterFailure=false
        let app=try session()
        defer { app.terminate() }
        let e0=try ready(app,"resume-title")
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e0)],timeout:6),.completed)
        _ = try ready(app,"start")
    }
    @MainActor func testR8ConfirmedExitAndRelaunch() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        let profile=UUID().uuidString
        let old=XCUIDevice.shared.orientation
        defer {
            if app.state != .notRunning { app.terminate() }
            if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments=["-SessionCheck","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                             "-SpeechLocalMandarin","NO","-ThirdNavigation"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=profile
        SessionStep.emit(1,1)
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:30))
        Interaction9.title(app)
        SessionStep.emit(1,2)
        // S20 step 1
        SessionStep.emit(1,10,"exit")
        try ready(app,"exit").tap()
        SessionStep.emit(1,13,"exit")
        let confirmation=try ready(app,"confirm")
        XCTAssertTrue(confirmation.isHittable)
        // S20 step 2
        SessionStep.emit(1,10,"confirm")
        confirmation.tap()
        SessionStep.emit(1,13,"confirm")
        guard app.wait(for:.notRunning,timeout:18),app.state == .notRunning else {
            XCTFail("Application did not finish the committed exit")
            return
        }
        SessionStep.emit(1,21)
        // S20 step 3
        let restored=XCUIApplication()
        defer { if restored.state != .notRunning { restored.terminate() } }
        restored.launchArguments=app.launchArguments
        restored.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=profile
        guard app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]==profile,
              restored.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]==profile,
              restored.state == .notRunning else { XCTFail("Invalid restart precondition");return }
        SessionStep.emit(1,22)
        restored.launch()
        XCTAssertTrue(restored.wait(for:.runningForeground,timeout:32))
        Interaction9.title(restored)
        _ = try ready(restored,"start")
        _ = try ready(restored,"exit")
        XCTAssertFalse(item(restored,"confirm").exists)
        XCTAssertFalse(item(restored,"reader-menu").exists)
        SessionStep.emit(1,23)
    }
    @MainActor func testR8Recall() throws { NT1.begin(4); defer { NT1.end(4) }
        continueAfterFailure=false
        let app=try prepared("Recall")
        defer { app.terminate() }
        let e0=try ready(app,"reader-scene-return")
        guard !item(app,"cancel").exists else { XCTFail("NT1 state 401"); return }; NT1.mark(401,"before"); e0.tap(); NT1.mark(401,"action")
        _ = try ready(app,"cancel"); guard item(app,"cancel").exists else { XCTFail("NT1 state 401"); return }; NT1.mark(401,"result")
        let e1=try ready(app,"cancel")
        e1.tap()
        _ = try ready(app,"reader-scene-return")
        let e2=try ready(app,"reader-scene-return")
        guard !item(app,"confirm").exists else { XCTFail("NT1 state 403"); return }; NT1.mark(403,"before"); e2.tap(); NT1.mark(403,"action")
        _ = try ready(app,"confirm"); guard item(app,"confirm").exists else { XCTFail("NT1 state 403"); return }; NT1.mark(403,"result")
        let e3=try ready(app,"confirm")
        e3.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e3)],timeout:6),.completed)
        _ = try ready(app,"chapter-search")
    }
    @MainActor func testR8Opacity() throws {
        continueAfterFailure=false
        let app=try prepared("Opacity")
        defer { app.terminate() }
        let e0=try ready(app,"restore-controls")
        e0.tap()
        _ = try ready(app,"live-opacity-back")
        let e1=try ready(app,"live-opacity-back")
        e1.tap()
        _ = try ready(app,"restore-controls")
    }
    @MainActor func testR8Expand() throws { NT1.begin(6); defer { NT1.end(6) }
        continueAfterFailure=false
        let app=try prepared("Expand")
        defer { app.terminate() }
        let e0=try ready(app,"expand-dock")
        guard item(app,"expand-dock").exists else { XCTFail("NT1 state 601"); return }; NT1.mark(601,"before"); e0.tap(); NT1.mark(601,"action")
        _ = try ready(app,"reader-menu")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e0)],timeout:6),.completed); guard item(app,"reader-menu").exists else { XCTFail("NT1 state 601"); return }; NT1.mark(601,"result")
    }
    @MainActor func testR8Silent() throws {
        continueAfterFailure=false
        let app=try prepared("Silent")
        defer { app.terminate() }
        let e0=try ready(app,"speaker-history")
        e0.tap()
        _ = try ready(app,"current-transcript")
        let e1=try ready(app,"panel-done")
        e1.tap()
        _ = try ready(app,"speaker-history")
    }
    @MainActor func testR8IntroChrome() throws {
        continueAfterFailure=false
        let app=try prepared("IntroChrome")
        defer { app.terminate() }
        let e0=try ready(app,"intro-text")
        let old0=e0.label
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@",old0),object:e0)],timeout:3),.completed)
        _ = try ready(app,"intro-text")
        let e1=try ready(app,"intro-hide")
        e1.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e1)],timeout:6),.completed)
        _ = try ready(app,"intro-picture")
        let e2=try ready(app,"intro-picture")
        e2.tap()
        _ = try ready(app,"intro-text")
        let e3=try ready(app,"intro-text")
        let old3=e3.label
        e3.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@",old3),object:e3)],timeout:3),.completed)
        _ = try ready(app,"intro-text")
    }
    @MainActor func testR8IntroInspect() throws {
        continueAfterFailure=false
        let app=try prepared("IntroInspect")
        defer { app.terminate() }
        let e0=try ready(app,"intro-inspect")
        let old0=e0.label
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@",old0),object:e0)],timeout:3),.completed)
        _ = try ready(app,"intro-inspect")
        let e1=try ready(app,"intro-inspect")
        let old1=e1.label
        e1.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@",old1),object:e1)],timeout:3),.completed)
        _ = try ready(app,"intro-inspect")
    }
    @MainActor func testR8IntroRetry() throws {
        continueAfterFailure=false
        let app=try prepared("IntroRetry")
        defer { app.terminate() }
        let e0=try ready(app,"intro-retry")
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e0)],timeout:6),.completed)
        _ = try ready(app,"intro-text")
    }
    @MainActor func testR8IntroLast() throws {
        continueAfterFailure=false
        let app=try prepared("IntroLast")
        defer { app.terminate() }
        let e0=try ready(app,"intro-next")
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e0)],timeout:6),.completed)
        _ = try ready(app,"start")
    }
    @MainActor func testR8IntroSkip() throws {
        continueAfterFailure=false
        let app=try prepared("IntroSkip")
        defer { app.terminate() }
        let e0=try ready(app,"skip-intro")
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e0)],timeout:6),.completed)
        _ = try ready(app,"start")
    }
    @MainActor func testR8StaffChrome() throws {
        continueAfterFailure=false
        let app=try prepared("StaffChrome")
        defer { app.terminate() }
        let e0=try ready(app,"staff-slide-text")
        let old0=e0.label
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@",old0),object:e0)],timeout:3),.completed)
        _ = try ready(app,"staff-slide-text")
        let e1=try ready(app,"staff-slide-hide")
        e1.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e1)],timeout:6),.completed)
        _ = try ready(app,"staff-slide-picture")
        let e2=try ready(app,"staff-slide-picture")
        e2.tap()
        _ = try ready(app,"staff-slide-text")
        let e3=try ready(app,"staff-slide-text")
        let old3=e3.label
        e3.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@",old3),object:e3)],timeout:3),.completed)
        _ = try ready(app,"staff-slide-text")
    }
    @MainActor func testR8StaffInspect() throws {
        continueAfterFailure=false
        let app=try prepared("StaffInspect")
        defer { app.terminate() }
        let e0=try ready(app,"staff-slide-inspect")
        let old0=e0.label
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@",old0),object:e0)],timeout:3),.completed)
        _ = try ready(app,"staff-slide-inspect")
        let e1=try ready(app,"staff-slide-inspect")
        let old1=e1.label
        e1.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@",old1),object:e1)],timeout:3),.completed)
        _ = try ready(app,"staff-slide-inspect")
    }
    @MainActor func testR8StaffRetry() throws {
        continueAfterFailure=false
        let app=try prepared("StaffRetry")
        defer { app.terminate() }
        let e0=try ready(app,"staff-slide-retry")
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e0)],timeout:6),.completed)
        _ = try ready(app,"staff-slide-text")
    }
    @MainActor func testR8StaffLast() throws {
        continueAfterFailure=false
        let app=try prepared("StaffLast")
        defer { app.terminate() }
        let e0=try ready(app,"staff-next")
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e0)],timeout:6),.completed)
        _ = try ready(app,"next-line")
    }
    @MainActor func testR8StaffSkip() throws {
        continueAfterFailure=false
        let app=try prepared("StaffSkip")
        defer { app.terminate() }
        let e0=try ready(app,"skip-staff")
        e0.tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e0)],timeout:6),.completed)
        _ = try ready(app,"next-line")
    }
    @MainActor func testR8HomeAndActivate() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        let profile=UUID().uuidString
        let old=XCUIDevice.shared.orientation
        defer {
            if app.state != .notRunning { app.terminate() }
            if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments=["-SessionCheck","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                             "-SpeechLocalMandarin","NO","-ThirdNavigation"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=profile
        SessionStep.emit(2,1)
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:30))
        Interaction9.title(app)
        SessionStep.emit(2,2)
        // S20 step 1
        SessionStep.emit(2,10,"settings")
        try ready(app,"settings").tap()
        SessionStep.emit(2,13,"settings")
        let second=try ready(app,"third-settings-page-1")
        XCTAssertTrue(second.isHittable)
        // S20 step 2
        SessionStep.emit(2,10,"third-settings-page-1")
        second.tap()
        SessionStep.emit(2,13,"third-settings-page-1")
        let selected=try ready(app,"settings-tab-1")
        XCTAssertTrue(selected.isSelected)
        // S20 step 3
        SessionStep.emit(2,24)
        XCUIDevice.shared.press(.home)
        let deadline=ProcessInfo.processInfo.systemUptime+30
        var state=app.state
        while state != .runningBackground && state != .runningBackgroundSuspended &&
              state != .notRunning && ProcessInfo.processInfo.systemUptime<deadline {
            RunLoop.current.run(until:Date().addingTimeInterval(0.09))
            state=app.state
        }
        guard state == .runningBackground || state == .runningBackgroundSuspended else {
            XCTFail("Application did not enter the background");return
        }
        XCTAssertTrue(state == .runningBackground || state == .runningBackgroundSuspended)
        SessionStep.emit(2,state == .runningBackground ? 25:26)
        // S20 step 4
        let actual=app.state
        guard actual == .runningBackground || actual == .runningBackgroundSuspended else {
            XCTFail("Background state lost before activation");return
        }
        SessionStep.emit(2,27)
        app.activate()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:30))
        let active=try ready(app,"settings-tab-1")
        XCTAssertTrue(active.isSelected)
        XCTAssertFalse(item(app,"reader-menu").exists)
        SessionStep.emit(2,28)
        // S20 step 5
        SessionStep.emit(2,10,"panel-done")
        try ready(app,"panel-done").tap()
        SessionStep.emit(2,13,"panel-done")
        Interaction9.title(app)
        _ = try ready(app,"start")
        XCTAssertFalse(item(app,"settings-tab-1").exists)
        SessionStep.emit(2,29)
    }
}

final class IndependentGeneric8: XCTestCase {
    @MainActor private func wait(_ name:String,_ check:@MainActor ()->Bool) {
        let end = ProcessInfo.processInfo.systemUptime + (name=="inactive" ? 30 : 14)
        repeat {
            if check() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.09))
        } while ProcessInfo.processInfo.systemUptime < end
        XCTFail(name)
    }

    @MainActor func testGenericTitleSpeakerGainPersistsAndReturnsOneLevel() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let old = XCUIDevice.shared.orientation
        defer {
            app.terminate()
            if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation = old }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = ["-UITestDemoHome","-AppleLanguages","(zh-Hans)",
                               "-AppleLocale","zh_CN","-SpeechLocalMandarin","NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        @MainActor func lookup(_ id:String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:id).firstMatch
        }
        @MainActor func ready(_ id:String,_ origin:UInt = #line) -> XCUIElement {
            let area=id=="settings-voices" ? "@form" : id.hasPrefix("inspector-gain") ? "@scroll":""
            SessionStep.emit(3,10,id,origin); let e=Interaction9.ready(app,id,box:area,line:origin); SessionStep.emit(3,11,id,origin)
            wait(id) { e.exists && e.isEnabled && e.isHittable && !e.frame.isEmpty }
            if id=="sheet-back" || id=="panel-done" {
                XCTAssertEqual(app.buttons.matching(identifier:id).count,1,id)
            } else {
                XCTAssertEqual(app.descendants(matching:.any).matching(identifier:id).count,1,id)
            }
            SessionStep.emit(3,12,id,origin); return e
        }
        @MainActor func title() {
            SessionStep.emit(3,1); app.launch()
            Interaction9.title(app); SessionStep.emit(3,2)
            XCTAssertTrue(lookup("title-settings").waitForExistence(timeout:30))
            XCTAssertTrue(ready("start").isHittable)
            XCTAssertFalse(lookup("reader-menu").exists)
        }
        @MainActor func speaker() -> XCUIElement {
            // Neutral Demo.swift name. No accessibilityIdentifier is assigned to this row.
            let matches = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "守钟人"))
            wait("unique demo speaker") {
                matches.count == 1 && matches.firstMatch.isEnabled && matches.firstMatch.isHittable
            }
            return matches.firstMatch
        }
        @MainActor func enter() {
            ready("title-settings").tap(); SessionStep.emit(3,13,"title-settings")
            XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout:12))
            ready("settings-voices").tap(); SessionStep.emit(3,13,"settings-voices")
            SessionStep.emit(3,10,"demo-speaker"); speaker().tap(); SessionStep.emit(3,13,"demo-speaker")
            let slider = ready("inspector-gain")
            XCTAssertEqual(slider.elementType,.slider)
            XCTAssertLessThan(ready("inspector-gain-min").frame.midX,ready("inspector-gain-max").frame.midX)
        }
        @MainActor func expect(_ percent:Int) {
            let e = ready("inspector-gain")
            wait("gain \(percent)%") {
                guard let raw = e.value as? String else { return false }
                let normalized = raw.filter { !$0.isWhitespace }.replacingOccurrences(of:"％",with:"%")
                return normalized == "\(percent)%"
            }
        }
        @MainActor func popToTitle() {
            ready("sheet-back").tap(); SessionStep.emit(3,13,"sheet-back")
            XCTAssertTrue(speaker().isHittable)
            XCTAssertFalse(lookup("inspector-gain").exists)
            ready("sheet-back").tap(); SessionStep.emit(3,13,"sheet-back")
            XCTAssertTrue(ready("settings-voices").isHittable)
            XCTAssertFalse(lookup("sheet-back").exists)
            ready("panel-done").tap(); SessionStep.emit(3,13,"panel-done")
            XCTAssertTrue(ready("title-settings").isHittable)
            XCTAssertFalse(lookup("reader-menu").exists)
        }
        @MainActor func relaunch() {
            SessionStep.emit(3,24); XCUIDevice.shared.press(.home)
            wait("inactive") { app.state == .runningBackground || app.state == .runningBackgroundSuspended }
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14)); SessionStep.emit(3,21)
            XCTAssertEqual(app.state,.notRunning)
            title()
        }
        title()
        enter()
        expect(100)
        ready("inspector-gain-min").tap(); SessionStep.emit(3,13,"inspector-gain-min")
        expect(0)
        popToTitle()
        relaunch()
        enter()
        expect(0)
        ready("inspector-gain-max").tap(); SessionStep.emit(3,13,"inspector-gain-max")
        expect(100)
        popToTitle()
        relaunch()
        enter()
        expect(100)
        popToTitle()
    }
}

final class GenericBranchEight: XCTestCase {
    @MainActor
    func testGenericSecondChoiceHistoryAndTitle() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-UITestDemo","-BilingualChoices","-SpeechLocalMandarin","NO","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        let prior = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        SessionStep.emit(4,1); app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:32)); SessionStep.emit(4,2)
        defer { app.terminate(); XCUIDevice.shared.orientation = prior }
        @MainActor func find(_ id:String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:id).firstMatch
        }
        @MainActor func show(_ id:String,_ scroll:String? = nil,_ origin:UInt = #line) throws -> XCUIElement {
            SessionStep.emit(4,9,id,origin); if let scroll { XCTAssertTrue(find(scroll).waitForExistence(timeout:12)) }
            SessionStep.emit(4,10,id,origin); let e=Interaction9.ready(app,id,box:scroll ?? "",line:origin); SessionStep.emit(4,11,id,origin)
            if id=="ending-title" && origin==789 { return try stableTitle20(app,id,origin) }; let started = ProcessInfo.processInfo.systemUptime
            var last: CGRect?, samples = 0
            repeat { samples += 1
                let current = id=="sheet-back" || id=="panel-done" ? app.buttons.matching(identifier:id).firstMatch : find(id)
                if current.exists && current.isEnabled && current.isHittable {
                    let frame=current.frame
                    if !frame.isEmpty, let before=last, abs(before.midY-frame.midY)<1, abs(before.midX-frame.midX)<1 {
                        let action=Interaction9.unique(app,id,line:origin)
                        SessionStep.emit(4,12,id,origin)
                        return action
                    }
                    last=frame.isEmpty ? nil : frame
                } else { last=nil }
                Interaction9.pause()
            } while ProcessInfo.processInfo.systemUptime - started < (samples < 3 ? 30 : 10)
            XCTFail("not stable "+Interaction9.details(app,id,line:origin))
            return e
        }
        @MainActor func advance(_ target:String) { let probe=Prompt134(target)
            for _ in 0..<18 { probe.rounds += 1
                if find(target).waitForExistence(timeout:0.4) { probe.emit(1); return }
                let next = find("next-line")
                if probe.sample(next.waitForExistence(timeout:1),0), probe.sample(next.isHittable,1), probe.sample(next.isEnabled,2), !find(target).exists { probe.label(next.label); next.tap(); probe.taps += 1; SessionStep.emit(4,13,"next-line") }
            }
            let arrived=find(target).waitForExistence(timeout:3); probe.emit(arrived ? 1:0); if !arrived { probe.snapshot(app) }; XCTAssertTrue(arrived,target)
        }
        try show("reader-menu").tap(); SessionStep.emit(4,13,"reader-menu")
        try show("menu-settings","generic-menu-list").tap(); SessionStep.emit(4,13,"menu-settings")
        let both = app.buttons.matching(NSPredicate(format:"label == %@", "双语")).firstMatch
        XCTAssertTrue(both.waitForExistence(timeout:6))
        if !both.isHittable {
            SessionStep.emit(4,10,"language-selector"); _ = Interaction9.ready(app,"language-selector",box:"@form",line:#line)
        }
        XCTAssertTrue(both.isHittable)
        both.tap(); SessionStep.emit(4,13,"language-selector")
        try show("sheet-back").tap(); SessionStep.emit(4,13,"sheet-back")
        XCTAssertTrue(find("generic-menu-list").waitForExistence(timeout:6))
        try show("panel-done").tap(); SessionStep.emit(4,13,"panel-done")
        SessionStep.emit(4,14,"choice-prompt-primary"); advance("choice-prompt-primary"); SessionStep.emit(4,15,"choice-prompt-primary")
        let p = find("choice-prompt-primary"), s = find("choice-prompt-secondary")
        XCTAssertTrue(s.waitForExistence(timeout:5))
        XCTAssertLessThanOrEqual(p.frame.maxY,s.frame.minY+1)
        let option = try show("choice-1","decision-scroll")
        XCTAssertGreaterThanOrEqual(option.frame.height,43.9)
        option.tap(); SessionStep.emit(4,13,"choice-1")
        SessionStep.emit(4,14,"ending-scene-title"); advance("ending-scene-title"); SessionStep.emit(4,15,"ending-scene-title")
        let card = find("ending-scene-title")
        XCTAssertEqual(card.label, "晨渡")
        XCTAssertFalse(find("choice-1").exists)
        try show("ending-history","decision-scroll").tap(); SessionStep.emit(4,13,"ending-history")
        let done = try show("panel-done")
        XCTAssertTrue(app.navigationBars["历史记录 / バックログ"].waitForExistence(timeout:5))
        done.tap(); SessionStep.emit(4,13,"panel-done")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"), object:done)],timeout:6),.completed)
        XCTAssertTrue(card.waitForExistence(timeout:6))
        XCTAssertEqual(card.label, "晨渡")
        XCTAssertFalse(find("choice-1").exists)
        try show("ending-title","decision-scroll").tap(); SessionStep.emit(4,13,"ending-title")
        _ = try show("start")
        XCTAssertFalse(find("resume").exists)
        XCTAssertFalse(find("ending-scene-title").exists)
    }
    private enum TitleGate: Error { case unstable }
    @MainActor private func stableTitle20(_ app: XCUIApplication, _ id: String, _ origin: UInt) throws -> XCUIElement {
        let start = ProcessInfo.processInfo.systemUptime
        var last: CGRect?
        var count = 0
        func units(_ v: CGFloat) -> Int { Int(min(16000000, abs(v) * 1024).rounded(.down)) }
        func elapsed() -> Double { ProcessInfo.processInfo.systemUptime - start }
        while count < 96 {
            let now = elapsed()
            guard now < 30, now < 10 || count < 3 else { break }
            count += 1
            let current = app.descendants(matching:.any).matching(identifier:id).firstMatch
            var state = 0
            var good: CGRect?
            if current.exists {
                state = 1
                if current.isEnabled {
                    state = 3
                    if current.isHittable {
                        state = 7
                        let frame = current.frame
                        if !frame.isEmpty && frame.midX.isFinite && frame.midY.isFinite {
                            state = 15
                            good = frame
                        }
                    }
                }
            }
            var dx = -1, dy = -1
            if let frame = good, let before = last {
                dx = units(before.midX-frame.midX)
                dy = units(before.midY-frame.midY)
            }
            print("CT20", count, state, Int(elapsed()*1000), dx, dy)
            if let frame = good, let before = last,
               abs(before.midY-frame.midY)<1, abs(before.midX-frame.midX)<1 {
                let action = Interaction9.unique(app,id,line:origin)
                SessionStep.emit(4,12,id,origin)
                return action
            }
            last = good
            Interaction9.pause()
        }
        XCTFail("not stable "+Interaction9.details(app,id,line:origin))
        throw TitleGate.unstable
    }
}
#if canImport(Darwin)
import Darwin
#endif
@MainActor private enum NT1 {
    private static var batch:UInt64=0
    static func begin(_ m:Int) {
        batch=UInt64.random(in:1000000000000000...9999999999999999)
        mark(m,"begin")
    }
    static func mark(_ op:Int,_ phase:String) {
        guard op != 0 else { return }
        _ = fflush(nil); FileHandle.standardOutput.write(Data(("NT1 \(batch) \(op) \(phase)\n").utf8))
    }
    static func end(_ m:Int) { mark(m,"end");batch=0 }
}

@MainActor private final class Prompt134 {
    let route:Int
    var rounds=0, taps=0
    private var count=[0,0,0]
    private var previous:String?
    private var changes=0
    init(_ target:String) { route=target=="choice-prompt-primary" ? 1:2 }
    func sample(_ condition:Bool,_ index:Int) -> Bool {
        if condition { count[index] += 1 }
        return condition
    }
    func label(_ current:String) {
        // Only compare within the active call. Never emit words, labels, or hashes.
        if let previous, current != previous { changes += 1 }
        previous=current
    }
    func emit(_ state:Int,_ mask:Int=0) {
        print("RECHECK p134",route,state,rounds,count[0],count[1],count[2],taps,changes,mask)
    }
    func snapshot(_ app:XCUIApplication) {
        let ids=["reader-menu","next-line","panel-done","generic-menu-list",
                 "choice-prompt-primary","choice-prompt-secondary","choice-0","choice-1",
                 "decision-scroll","ending-scene-title","scene-surface","choice-hide"]
        let visible=app.descendants(matching:.any).matching(
            NSPredicate(format:"identifier IN %@",ids as NSArray)).allElementsBoundByIndex
        var bits=0
        for item in visible where item.exists {
            let key=item.identifier
            guard let bit=ids.firstIndex(of:key) else { continue }
            bits |= 1 << bit
            if bit==1 && item.isEnabled { bits |= 4096 }
            if bit==1 && item.isHittable { bits |= 8192 }
        }
        if app.alerts.firstMatch.exists { bits |= 16384 }
        if app.keyboards.firstMatch.exists { bits |= 32768 }
        emit(2,bits)
    }
}

#endif
