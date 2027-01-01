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
            let down=present && !rect.isEmpty && rect.minY<clip.minY
            guard let motion=Motion9.scroll(in:visible,window:viewport,down:down) else {
                XCTFail("unsafe scroll "+details(app,id,line:line)); return node
            }
            let origin=app.coordinate(withNormalizedOffset:CGVector(dx:motion.x,dy:motion.start))
            let end=app.coordinate(withNormalizedOffset:CGVector(dx:motion.x,dy:motion.end))
            origin.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.16)
            drags+=1
        } while attempts<3 || drags==attempts || ProcessInfo.processInfo.systemUptime<deadline
        XCTFail("unreachable after \(drags) drags "+details(app,id,line:line))
        return app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
}

/// Keep contact points on the actual scrolling surface. Settings can use
/// split columns on a tablet even when the application itself is full screen.
private enum Pane8 {
    static func detail(_ available:[CGRect],in screen:CGRect)->CGRect? {
        guard !screen.isEmpty,screen.width.isFinite,screen.height.isFinite else { return nil }
        let content=CGRect(x:screen.minX+8,y:screen.minY+92,
                           width:screen.width-16,height:screen.height-112)
        let choices=available.compactMap { value -> CGRect? in
            guard !value.isEmpty,value.width.isFinite,value.height.isFinite else { return nil }
            let r=value.intersection(content)
            guard r.width>=min(screen.width*0.34,310),r.height>=96,
                  r.midX>=screen.midX-1,r.maxX>screen.minX+0.76*screen.width else { return nil }
            return r
        }
        return choices.max { first,second in
            first.minX==second.minX ? first.height<second.height : first.minX<second.minX
        }
    }

    static func motion(_ area:CGRect,in window:CGRect,down:Bool)->(x:CGFloat,start:CGFloat,end:CGFloat)? {
        guard let path=Motion9.scroll(in:area,window:window,down:down) else { return nil }
        let x=max(window.midX+8,area.minX+area.width*0.39)
        guard x>area.minX+18,x<area.maxX-80 else { return nil }
        return ((x-window.minX)/window.width,path.start,path.end)
    }

    static func horizontal(_ area:CGRect,in window:CGRect)->(y:CGFloat,start:CGFloat,end:CGFloat)? {
        guard !window.isEmpty,window.width.isFinite,window.height.isFinite else { return nil }
        let box=area.intersection(window.insetBy(dx:20,dy:12))
        guard box.width>=96,box.height>=32 else { return nil }
        let left=(box.minX+box.width*0.22-window.minX)/window.width
        let right=(box.maxX-box.width*0.22-window.minX)/window.width
        return ((box.midY-window.minY)/window.height,right,left)
    }
}

final class IndependentInput8: XCTestCase {
    @MainActor private func fixture(_ run: @MainActor (XCUIApplication) -> Void) {
        Control8.step(247); continueAfterFailure = false
        let device = XCUIDevice.shared
        let old = device.orientation
        let app = XCUIApplication()
        defer {
            app.terminate()
            if old.isLandscape || old.isPortrait { device.orientation = old }
        }
        Control8.step(255); device.orientation = .landscapeLeft
        app.launchArguments = ["-ClassicDemo","-R8Controls","-QuietTrace16","-AppleLanguages","(zh-Hans)",
                               "-AppleLocale","zh_CN","-SpeechLocalMandarin","NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        Control8.step(259); app.launch()
        Control8.step(260); Interaction9.title(app)
        Control8.step(261); run(app)
    }

    @MainActor private func node(_ app:XCUIApplication, _ id:String) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }

    @MainActor private func until(_ reason:String, missed:@MainActor () -> Void = {}, _ check:@MainActor ()->Bool) {
        let limit = ProcessInfo.processInfo.systemUptime + (reason=="background" ? 30 : 16)
        repeat {
            if check() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.1))
        } while ProcessInfo.processInfo.systemUptime < limit
        missed(); XCTFail(reason)
    }

    @MainActor @discardableResult private func hit(_ app:XCUIApplication,_ id:String) -> XCUIElement {
        let preview=id=="settings-speed-frame" || id=="settings-speed-replay"
        let e=Interaction9.ready(app,id,box:preview ? "@scroll":"",line:#line)
        until(id) { e.exists && e.isHittable && e.isEnabled && !e.frame.isEmpty }
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:id).count,1,id)
        return e
    }

    @MainActor private func tap(_ app:XCUIApplication,_ id:String,nt1:Int=0) {
        let wasLibrary=id=="panel-done" && node(app,"chapter-search").exists
        let nt1Target=hit(app,id); NT1.mark(nt1,"before"); nt1Target.tap(); NT1.mark(nt1,"action")
        if id.hasPrefix("settings-tab-") || id.hasPrefix("menu-tab-") {
            until("selected "+id) { self.node(app,id).isSelected }
        } else if id=="panel-done" {
            hit(app,wasLibrary ? "menu-tab-0":"start")
        } else if id=="settings" {
            hit(app,"settings-tab-0")
        } else if id=="reader-menu" {
            hit(app,"menu-tab-0")
        } else if id=="original-help-back" {
            hit(app,"help-done")
        }
    }
    @MainActor private func reveal(_ app:XCUIApplication,_ id:String,_ box:String) -> XCUIElement {
        let s=node(app,box)
        XCTAssertTrue(s.waitForExistence(timeout:12))
        let e=Interaction9.ready(app,id,box:box,line:#line)
        XCTAssertTrue(s.frame.insetBy(dx:-1,dy:-1).contains(e.frame),id)
        return hit(app,id)
    }

    @MainActor private func cycle(_ app:XCUIApplication, restart:Bool = false, observation:Int=0) {
        Control8.step(309); XCTAssertTrue(app.wait(for:.runningForeground,timeout:14)); Control8.phase(observation,1,app,true)
        Control8.step(310); XCUIDevice.shared.press(.home)
        Control8.step(311); if observation==0 { until("background") { app.state == .runningBackground || app.state == .runningBackgroundSuspended } } else { let limit=ProcessInfo.processInfo.systemUptime+75; Control8.life(observation,5,75000,0,0,0); var suspended=false
            var atHome:XCUIApplication.State?
            until("background") {
                let state=app.state
                guard state == .runningBackground || state == .runningBackgroundSuspended else { return false }
                atHome=state
                suspended = state == .runningBackgroundSuspended
                return true
            }
            Control8.phase(observation,2,app,suspended,atHome); if !suspended { suspended=observeHelpSuspension(app,deadline:limit,slot:observation) }; Control8.phase(observation,3,app,suspended) }
        if restart {
            Control8.step(313); app.terminate()
            Control8.step(314); XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            XCTAssertEqual(app.state,.notRunning)
            Control8.step(316); app.launch()
            Control8.step(317); Interaction9.title(app)
        } else {
            Control8.step(319); app.activate()
            Control8.step(320); let resumed=app.wait(for:.runningForeground,timeout:10); Control8.phase(observation,4,app,resumed); XCTAssertTrue(resumed)
        }
    }

    @MainActor func testInactiveFontPickerThenTextIntervalSurvivesRestart() { NT1.begin(1); defer { NT1.end(1) }
        fixture { app in
            Control8.step(326); tap(app,"settings")
            Control8.step(327); tap(app,"settings-tab-1")
            Control8.step(328); reveal(app,"font-installed","subtitle-controls").tap()
            Control8.step(329); hit(app,"font-refresh")
            let thumb=node(app,"font-thumb"), list=node(app,"font-list")
            Control8.step(331); let originText=thumb.exists ? thumb.value as? String : nil
            if let originText {
                Control8.step(333); guard let path=Motion9.scroll(in:list.frame,window:app.frame,down:false) else {
                    XCTFail("Font scroll route unavailable")
                    return
                }
                let origin=app.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.start))
                let end=app.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.end))
                Control8.step(339); origin.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.18)
                Control8.step(340); until("font scrolled") { thumb.exists && thumb.value as? String != originText }
            }
            Control8.step(342); tap(app,"font-refresh")
            Control8.step(343); until("refresh completed") { self.node(app,"font-refresh").isEnabled && list.exists }
            Control8.step(344); if let originText { until("reset to first font") { thumb.exists && thumb.value as? String==originText } }
            Control8.step(345); cycle(app)
            Control8.step(346); hit(app,"font-refresh")
            let underlying = node(app,"settings-tab-1")
            Control8.step(348); XCTAssertFalse(underlying.exists && underlying.isHittable)
            Control8.step(349); guard node(app,"font-refresh").exists else { XCTFail("NT1 state 109"); return }; tap(app,"font-back",nt1:109)
            Control8.step(350); XCTAssertTrue(hit(app,"settings-tab-1").isSelected); guard !node(app,"font-refresh").exists else { XCTFail("NT1 state 109"); return }; NT1.mark(109,"result")
            let display = node(app,"text-interval-value")
            Control8.step(352); reveal(app,"text-interval-max","subtitle-controls").tap()
            Control8.step(353); until("slow") { display.exists && display.label == "100 ms" }
            let slow = display.label
            Control8.step(355); tap(app,"text-interval-min")
            Control8.step(356); until("instant") { display.exists && display.label == "立即" }
            let fast = display.label
            Control8.step(358); XCTAssertNotEqual(slow,fast)
            Control8.step(359); tap(app,"panel-done")
            Control8.step(360); cycle(app,restart:true)
            Control8.step(361); tap(app,"settings")
            Control8.step(362); tap(app,"settings-tab-1")
            Control8.step(363); let maxButton = reveal(app,"text-interval-max","subtitle-controls")
            Control8.step(364); XCTAssertTrue(display.exists)
            Control8.step(365); XCTAssertEqual(display.label,fast)
            Control8.step(366); maxButton.tap()
            Control8.step(367); until("changed after restart") { display.label == slow }
            Control8.step(368); tap(app,"panel-done")
            Control8.step(369); hit(app,"start")
        }
    }

    @MainActor func testManualFrameStepWrapAndHintAfterReactivation() { NT1.begin(2); defer { NT1.end(2) }
        fixture { app in
            tap(app,"settings")
            guard node(app,"settings-tab-4").exists && !node(app,"settings-tab-4").isSelected else { XCTFail("NT1 state 202"); return }; tap(app,"settings-tab-4",nt1:202)
            let effect = reveal(app,"setting-option-graphicEffect","visual-controls")
            let initial = effect.isSelected; guard node(app,"settings-tab-4").isSelected else { XCTFail("NT1 state 202"); return }; NT1.mark(202,"result")
            effect.tap()
            until("changed") { effect.isSelected != initial }
            guard !node(app,"help-row-graphicEffect").exists else { XCTFail("NT1 state 205"); return }; tap(app,"settings-help",nt1:205)
            XCTAssertTrue(node(app,"help-row-graphicEffect").waitForExistence(timeout:8)); guard node(app,"help-row-graphicEffect").exists else { XCTFail("NT1 state 205"); return }; NT1.mark(205,"result")
            cycle(app)
            XCTAssertTrue(node(app,"help-row-graphicEffect").exists)
            guard node(app,"help-row-graphicEffect").exists else { XCTFail("NT1 state 208"); return }; tap(app,"settings-help-close",nt1:208)
            XCTAssertNotEqual(hit(app,"setting-option-graphicEffect").isSelected,initial); guard !node(app,"help-row-graphicEffect").exists else { XCTFail("NT1 state 208"); return }; NT1.mark(208,"result")
            let reduced = reveal(app,"setting-option-reducedMotion","visual-controls")
            XCTAssertFalse(reduced.isSelected)
            reduced.tap()
            until("manual") { reduced.isSelected }
            let step = hit(app,"settings-speed-replay")
            XCTAssertEqual(step.label,"下一帧")
            let preview = hit(app,"settings-speed-frame")
            for _ in 0..<5 {
                if preview.label == "预览帧 5" { break }
                let before = preview.label
                hit(app,"settings-speed-replay").tap()
                until("new frame") { preview.label != before }
            }
            XCTAssertEqual(preview.label,"预览帧 5")
            hit(app,"settings-speed-replay").tap()
            until("wrap") { preview.label == "预览帧 1" }
            guard !node(app,"settings-speed-label").exists else { XCTFail("NT1 state 212"); return }; let nt1Input212=hit(app,"settings-speed-frame"); NT1.mark(212,"before"); nt1Input212.tap(); NT1.mark(212,"action")
            let index = node(app,"settings-speed-label")
            until("first") { index.exists && index.label == "1 / 5" }
            let prev = node(app,"settings-speed-prev")
            XCTAssertTrue(prev.exists && !prev.isEnabled); guard node(app,"settings-speed-label").exists else { XCTFail("NT1 state 212"); return }; NT1.mark(212,"result")
            guard index.label == "1 / 5" else { XCTFail("NT1 state 213"); return }; tap(app,"settings-speed-next",nt1:213)
            until("second") { index.label == "2 / 5" }; guard index.label == "2 / 5" else { XCTFail("NT1 state 213"); return }; NT1.mark(213,"result")
            cycle(app)
            XCTAssertEqual(index.label,"2 / 5")
            guard index.label == "2 / 5" else { XCTFail("NT1 state 217"); return }; tap(app,"settings-speed-prev",nt1:217)
            until("return") { index.label == "1 / 5" }; guard index.label == "1 / 5" else { XCTFail("NT1 state 217"); return }; NT1.mark(217,"result")
            guard node(app,"settings-speed-label").exists else { XCTFail("NT1 state 218"); return }; tap(app,"settings-speed-close",nt1:218)
            XCTAssertEqual(hit(app,"settings-speed-frame").label,"预览帧 1"); guard !node(app,"settings-speed-label").exists else { XCTFail("NT1 state 218"); return }; NT1.mark(218,"result")
            tap(app,"panel-done")
            cycle(app,restart:true)
            tap(app,"settings")
            tap(app,"settings-tab-4")
            XCTAssertNotEqual(reveal(app,"setting-option-graphicEffect","visual-controls").isSelected,initial)
            XCTAssertTrue(reveal(app,"setting-option-reducedMotion","visual-controls").isSelected)
            XCTAssertEqual(hit(app,"settings-speed-replay").label,"下一帧")
            tap(app,"panel-done")
            hit(app,"start")
        }
    }

    @MainActor func testHelpOverlayPlacementAfterSuspensionThenRewind() { NT1.begin(3); defer { NT1.end(3) }
        fixture { app in
            Control8.step(430); tap(app,"start")
            @MainActor func pageState() -> [Int]? {
                let button=node(app,"next-line")
                guard button.exists,let text=button.value as? String else { return nil }
                let parts=text.split(separator:"/",omittingEmptySubsequences:false); guard parts.count==4 else { return nil }; let a=parts.compactMap { Int($0) }
                guard a.count==4, a[3]==1, (1...32).contains(a[1]), a[0]>=1, a[0]<=a[1], (0...1).contains(a[2]) else { return nil }
                return a
            }
            var sample:String?
            var since:TimeInterval?
            until("first line ready") {
                let b=self.node(app,"next-line")
                guard b.exists,b.isHittable,b.isEnabled,let state=pageState(),!b.label.isEmpty else {
                    sample=nil; since=nil; return false
                }
                let identity=b.label+String(describing:state)+String(describing:b.frame)
                let now=ProcessInfo.processInfo.systemUptime
                if sample != identity { sample=identity; since=now; return false }
                return now-(since ?? now)>=0.18
            }
            Control8.step(431); let first = hit(app,"next-line").label
            Control8.step(432); XCTAssertGreaterThan(first.count,3)
            for _ in 0..<64 {
                let before=hit(app,"next-line")
                if before.label != first { break }
                guard let p=pageState() else { XCTFail("no dialogue page"); return }
                Control8.step(433); Control8.turn(0,p); tap(app,"next-line")
                Control8.step(434); var snapshot=[Int](); until("page moved \(p[0]) of \(p[1])", missed:{ Control8.retry(3,1,p[0],p[1]); if snapshot.count==2 { Control8.retry(3,2,snapshot[0],snapshot[1]) } }) {
                    let b=self.node(app,"next-line")
                    guard b.exists, !b.label.isEmpty else { return false }
                    if b.label != first { if p[0]==p[1] { Control8.turn(2,p) }; return p[0]==p[1] }
                    guard let next=pageState() else { return false }; snapshot=[next[0],next[1]]; guard next[1]==p[1] else { return false }
                    let moved = next[0]==p[0]+1 || (next[0]==p[0] && p[2]==0 && next[2]==1); if moved { Control8.turn(1,next) }; return moved
                }
            }
            until("new line", missed:{ Control8.retry(3,3) }) { self.node(app,"next-line").label != first }
            Control8.step(435); let second = hit(app,"next-line").label
            Control8.step(436); XCTAssertNotEqual(second,first)
            Control8.step(437); tap(app,"reader-menu")
            Control8.step(438); tap(app,"menu-tab-3")
            Control8.step(439); reveal(app,"menu-help","menu-actions").tap()
            Control8.step(440); hit(app,"help-original")
            Control8.step(441); guard !node(app,"desktop-sheet").exists else { XCTFail("NT1 state 307"); return }; tap(app,"help-original",nt1:307)
            Control8.step(442); XCTAssertTrue(node(app,"desktop-sheet").waitForExistence(timeout:10)); guard node(app,"desktop-sheet").exists else { XCTFail("NT1 state 307"); return }; NT1.mark(307,"result")
            Control8.step(443); guard !node(app,"live-opacity-move").exists else { XCTFail("NT1 state 308"); return }; tap(app,"original-help-opacity",nt1:308)
            Control8.step(444); let move = hit(app,"live-opacity-move")
            Control8.step(445); guard let top=Control8.placement(1,app,move) else { XCTFail("control8 top"); return }; var y = top.item.midY; guard node(app,"live-opacity-move").exists else { XCTFail("NT1 state 308"); return }; NT1.mark(308,"result")
            Control8.step(446); guard abs(move.frame.midY-y)<3 else { XCTFail("NT1 state 309"); return }; NT1.mark(309,"before"); move.tap(); NT1.mark(309,"action")
            Control8.step(447); until("moved down") { move.frame.midY > y + 30 }; guard move.frame.midY > y + 30 else { XCTFail("NT1 state 309"); return }; NT1.mark(309,"result")
            Control8.step(448); guard let down=Control8.placement(2,app,move) else { XCTFail("control8 down"); return }; cycle(app,observation:1)
            Control8.step(449)
            let restoredMove=hit(app,"live-opacity-move")
            guard let restored=Control8.placement(3,app,restoredMove) else { XCTFail("control8 restore"); return }
            y=restored.screen.minY+top.top
            XCTAssertGreaterThan(restored.item.midY,y+30)
            XCTAssertTrue(down.restored(restored),"control8 overlay drift")
            Control8.step(450)
            guard restoredMove.frame.midY > y + 30 else { XCTFail("NT1 state 312"); return }
            NT1.mark(312,"before"); restoredMove.tap(); NT1.mark(312,"action")
            Control8.step(451)
            // Keep the sole physical tap. Resolve the action again after the state transition.
            @MainActor func placementCode(_ frame:CGRect) -> Int {
                guard !frame.isEmpty,frame.midY.isFinite else { return 0 }
                if abs(frame.midY-y)<3 { return 1 }
                return frame.midY>y+30 ? 2 : 0
            }
            @MainActor func moveMiss(_ base:Int) {
                let q=app.descendants(matching:.any).matching(identifier:"live-opacity-move")
                let n=q.count
                guard n==1 else { Control8.step(base+(n==0 ? 0 : 1),0); return }
                let current=q.firstMatch
                guard current.exists else { Control8.step(base+2,0); return }
                let label=current.label
                var mask=3
                if current.isEnabled { mask+=4 }
                if current.isHittable { mask+=8 }
                if label=="移到底部" { mask+=16 }
                if label=="移到顶部" { mask+=32 }
                Control8.step(base+mask,placementCode(current.frame))
            }
            var firstMoveSample=true
            var observedMove:XCUIElement?
            until("moved up", missed:{ moveMiss(7400) }) {
                let current=self.node(app,"live-opacity-move")
                let frame=current.exists ? current.frame : .zero
                if firstMoveSample {
                    Control8.step(7300,placementCode(frame))
                    firstMoveSample=false
                }
                guard !frame.isEmpty,abs(frame.midY-y)<3,
                      app.descendants(matching:.any).matching(identifier:"live-opacity-move").count==1 else { return false }
                observedMove=current
                return true
            }
            guard let landedMove=observedMove else { return } // until has already failed
            guard abs(landedMove.frame.midY-y)<3 else { moveMiss(7500); XCTFail("NT1 state 312"); return }
            guard let up=Control8.placement(4,app,landedMove),abs(up.top-top.top)<3 else { moveMiss(7600); XCTFail("control8 up"); return }
            NT1.mark(312,"result")
            Control8.step(452); guard node(app,"live-opacity-move").exists else { XCTFail("NT1 state 313"); return }; tap(app,"live-opacity-back",nt1:313)
            Control8.step(453); XCTAssertTrue(node(app,"desktop-sheet").waitForExistence(timeout:8)); guard !node(app,"live-opacity-move").exists else { XCTFail("NT1 state 313"); return }; NT1.mark(313,"result")
            Control8.step(454); guard node(app,"desktop-sheet").exists else { XCTFail("NT1 state 314"); return }; tap(app,"original-help-back",nt1:314); guard !node(app,"desktop-sheet").exists else { XCTFail("NT1 state 314"); return }; NT1.mark(314,"result")
            Control8.step(455); tap(app,"help-done")
            Control8.step(456); XCTAssertTrue(hit(app,"menu-tab-3").isSelected)
            Control8.step(457); reveal(app,"panel-done","menu-actions").tap()
            Control8.step(458); XCTAssertEqual(hit(app,"next-line").label,second)
            Control8.step(459); tap(app,"reader-menu")
            Control8.step(460); tap(app,"menu-tab-2")
            Control8.step(461); guard !node(app,"rewind-0").exists else { XCTFail("NT1 state 321"); return }; let nt1Input321=reveal(app,"menu-history","menu-actions"); NT1.mark(321,"before"); nt1Input321.tap(); NT1.mark(321,"action")
            Control8.step(462); hit(app,"rewind-0"); guard node(app,"rewind-0").exists else { XCTFail("NT1 state 321"); return }; NT1.mark(321,"result")
            Control8.step(463); cycle(app,observation:2)
            Control8.step(464); guard node(app,"rewind-0").exists else { XCTFail("NT1 state 324"); return }; tap(app,"rewind-0",nt1:324)
            Control8.step(465); XCTAssertEqual(hit(app,"next-line").label,first)
            Control8.step(466); XCTAssertFalse(node(app,"rewind-0").exists)
            Control8.step(467); XCTAssertFalse(node(app,"menu-history").exists); guard !node(app,"rewind-0").exists else { XCTFail("NT1 state 324"); return }; NT1.mark(324,"result")
        }
    }

    // Opt-in only on a disposable, offline simulator. The three Settings values
    // belong to the installed app, independent of the demo's UUID.
    @MainActor func testSystemDeviceSwitchesReloadAndSearchKeepsSubmit() { NT1.begin(4); defer { NT1.end(4) }
        let owner=ProcessInfo.processInfo.environment
        Control8.step(475); guard let device=owner["SIMULATOR_UDID"]?.uppercased(),UUID(uuidString:device) != nil,
              owner["INPUT8_DISPOSABLE_SIMULATOR"] == device else {
            XCTFail("A dedicated offline simulator is required"); return
        }
        fixture { app in
            let prefs = XCUIApplication(bundleIdentifier:"com.apple.Preferences")
            let labels = ["键盘快捷键","鼠标操作","手柄操作"]
            let switchPairs=["键盘快捷键":["键盘快捷键","キーボードショートカット"],"鼠标操作":["鼠标操作","マウス操作"],"手柄操作":["手柄操作","コントローラ操作"]]
            let link = "cloud-open-system-settings"
            @MainActor func settings() {
                Control8.step(484); tap(app,"settings")
                Control8.step(485); tap(app,"settings-tab-6")
            }
            @MainActor func expect(_ value:String) {
                Control8.step(488); let e = reveal(app,link,"confirmation-controls")
                Control8.step(489); until("active input snapshot " + value) { (e.value as? String) == value }
            }
            @MainActor func open() -> Bool {
                Control8.step(492); guard app.state == .runningForeground, prefs.state != .runningForeground else { return false }
                let e = node(app,link)
                guard e.exists && e.isHittable && e.isEnabled else { return false }
                Control8.step(495); e.tap()
                Control8.step(496); return prefs.wait(for:.runningForeground,timeout:10) && AppSettings8.reach(app,prefs,4)
            }
            @MainActor func find(_ label:String) -> XCUIElement? {
                guard labels.contains(label),prefs.state == .runningForeground,
                      app.state != .runningForeground else { return nil }
                guard let names=switchPairs[label] else { return nil }

                for i in 0...16 {
                    Control8.step(503); guard prefs.state == .runningForeground,app.state != .runningForeground else { Control8.retry(4,1,i,0); return nil }
                    let screen=prefs.frame
                    let containers=[prefs.collectionViews,prefs.tables,prefs.scrollViews]
                    let frames=containers.flatMap { $0.allElementsBoundByIndex }.compactMap {
                        $0.exists ? $0.frame : nil
                    }
                    Control8.step(509); guard let area=Pane8.detail(frames,in:screen) else {
                        Interaction9.pause()
                        if i==16 { Control8.retry(4,2,i,0) }; continue
                    }
                    let match=PreferenceRow8.resolve(prefs,names); let count=match.count
                    Control8.step(514); guard count<=1 else { Control8.retry(4,3,i,min(count,64)); return nil }
                    var reverse=count==0 && (i==0 || i>=12) && i<16 && Pane8.searchUp(prefs,area:area,wanted:names)
                    if count==1 {
                        guard let e=match.item else { return nil }
                        if e.exists && !e.frame.isEmpty {
                            let position=e.frame
                            if area.contains(CGPoint(x:position.midX,y:position.midY)),
                               position.minY>=area.minY,position.maxY<=area.maxY {
                                if e.isHittable && e.isEnabled && PreferenceRow8.verified(prefs,e,names) { return e }
                                Interaction9.pause()
                                if i==16 { Control8.retry(4,4,i,0) }; continue
                            }
                            reverse=position.minY<area.minY
                        }
                    }
                    Control8.step(529); guard i<16 else { PreferenceRow8.report(prefs,names,4); Control8.retry(4,5,i,count); return nil }; guard let path=Pane8.motion(area,in:screen,down:reverse) else { Control8.retry(4,6,i,count); return nil }
                    Control8.step(530); guard WindowGate.scroll(prefs,app,screen:screen,area:area,path:path,unchanged:{
                        let live=containers.flatMap { $0.allElementsBoundByIndex }
                            .compactMap { $0.exists ? $0.frame : nil }
                        return Pane8.detail(live,in:screen)==area && PreferenceRow8.resolve(prefs,names).count==count
                    }) else { Control8.retry(4,7,i,count); return nil }
                }
                return nil
            }

            @MainActor func flip(_ label:String, from:String) -> Bool {
                Control8.step(540); guard let sw = find(label), (sw.value as? String) == from else { return false }
                Control8.step(541); guard prefs.state == .runningForeground,app.state != .runningForeground,
                      let names=switchPairs[label],labels.contains(label),
                      PreferenceRow8.verified(prefs,sw,names),
                      sw.isEnabled,sw.isHittable else { return false }
                Control8.step(543); guard let n=labels.firstIndex(of:label),SwitchContact34.press(app,prefs,sw,names,from,4,n) else {return false}
                Control8.step(544); let limit = ProcessInfo.processInfo.systemUptime+5;var result=2
                repeat {
                    result=SwitchContact34.fresh(app,prefs,names);if result==(from=="1" ? 0:1) { Control8.point34(4,n,4,SwitchContact34.value(sw),result);return true }
                    RunLoop.current.run(until:Date().addingTimeInterval(0.1))
                } while ProcessInfo.processInfo.systemUptime < limit
                Control8.point34(4,n,5,SwitchContact34.value(sw),result);return false
            }

            Control8.step(552); settings()
            Control8.step(553); expect("111")
            Control8.step(554)
            guard open() else { XCTFail("Input8 step 1"); return }
            guard prefs.windows.firstMatch.waitForExistence(timeout:8) else { XCTFail("Input8 step 2"); return }
            let settle=ProcessInfo.processInfo.systemUptime+10
            while (!WindowGate.currentPane(prefs) || app.state == .runningForeground || (prefs.switches.count==0 && prefs.cells.count==0)) && ProcessInfo.processInfo.systemUptime<settle { Interaction9.pause() }
            guard WindowGate.currentPane(prefs), app.state != .runningForeground, (prefs.switches.count>0 || prefs.cells.count>0) else { XCTFail("Input8 step 3 "+WindowGate.numbers(prefs)); return }
            for (idx,name) in labels.enumerated() {
                guard let target=find(name) else { Control8.retry(4,8,idx,0)
                        let available=prefs.switches.matching(NSPredicate(format:"label IN %@",argumentArray:[switchPairs[name] ?? [name]])).count
                        XCTFail("Input8 step \(4+idx) "+WindowGate.numbers(prefs)+" matches=\(available)")
                        return
                    }
                guard (target.value as? String)=="1" else { XCTFail("Input8 step \(7+idx)"); return }
            }
            guard WindowGate.currentPane(prefs) else { XCTFail("Input8 step 10"); return }
            var changed = [String]()
            defer {
                Control8.step(559); if !changed.isEmpty && (prefs.state == .runningForeground || open()) {
                    for name in changed.reversed() {
                        if (find(name)?.value as? String) == "0" { _ = flip(name,from:"0") }
                    }
                }
            }
            for i in 0..<3 {
                Control8.step(566,i); if i != 0 && !open() { XCTFail("failed to reopen Settings"); return }
                changed.append(labels[i])
                Control8.step(568,i); guard flip(labels[i],from:"1") else { XCTFail("input switch did not turn off"); return }
                Control8.step(569,i); app.activate()
                Control8.step(570,i); XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
                Control8.step(571,i); expect(["011","001","000"][i])
            }
            Control8.step(573); tap(app,"panel-done")
            Control8.step(574); cycle(app,restart:true)
            Control8.step(575); settings()
            Control8.step(576); expect("000")
            Control8.step(577); tap(app,"panel-done")
            Control8.step(578); tap(app,"start")
            Control8.step(579); let first = hit(app,"next-line").label
            Control8.step(580); XCTAssertGreaterThan(first.count,3)
            Control8.step(581); tap(app,"reader-menu")
            Control8.step(582); reveal(app,"menu-library","menu-actions").tap()
            Control8.step(583); let field = hit(app,"chapter-search")
            Control8.step(584); guard app.keyboards.count==0 else { XCTFail("NT1 state 433"); return }; NT1.mark(433,"before"); field.tap(); NT1.mark(433,"action")
            let keyboard = app.keyboards.firstMatch
            Control8.step(586); XCTAssertTrue(keyboard.waitForExistence(timeout:6)); NT1.mark(433,"result")
            Control8.step(587); guard keyboard.exists && (field.value as? String) != "830417" else { XCTFail("NT1 state 434"); return }; NT1.mark(434,"before"); field.typeText("830417"); NT1.mark(434,"action")
            Control8.step(588); until("draft") { (field.value as? String) == "830417" && self.node(app,"chapter-search-empty").exists }; NT1.mark(434,"result")
            Control8.step(589); guard keyboard.exists && (field.value as? String)=="830417" else { XCTFail("NT1 state 435"); return }; NT1.mark(435,"before"); field.typeText("\n"); NT1.mark(435,"action")
            Control8.step(590); until("native submit retained filter") { !keyboard.exists && (field.value as? String) == "830417" }; NT1.mark(435,"result")
            Control8.step(591); guard node(app,"chapter-search-empty").exists else { XCTFail("NT1 state 436"); return }; tap(app,"chapter-search-clear",nt1:436)
            Control8.step(592); hit(app,"chapter-start-demo-a"); guard !node(app,"chapter-search-empty").exists else { XCTFail("NT1 state 436"); return }; NT1.mark(436,"result")
            Control8.step(593); tap(app,"panel-done")
            Control8.step(594); reveal(app,"panel-done","menu-actions").tap()
            Control8.step(595); XCTAssertEqual(hit(app,"next-line").label,first)
            Control8.step(596); cycle(app,restart:true)
            Control8.step(597); settings()
            Control8.step(598); expect("000")
            Control8.step(599); guard open() else { XCTFail("restore page"); return }
            while let name = changed.last {
                Control8.step(601); guard flip(name,from:"0") else { XCTFail("restore failed"); return }
                changed.removeLast()
            }
            Control8.step(604); app.activate()
            Control8.step(605); XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
            Control8.step(606); expect("111")
            Control8.step(607); tap(app,"panel-done")
            Control8.step(608); hit(app,"start")
        }
    }
}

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
        Control8.step(625); continueAfterFailure = false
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
        Control8.step(640); if device.orientation != .landscapeLeft {
            device.orientation = .landscapeLeft
            eventually("initial landscape") { device.orientation == .landscapeLeft }
        }
        Control8.step(644); launch.launch()
        Control8.step(645); XCTAssertTrue(launch.wait(for:.runningForeground,timeout:25))
        // A preceding method might have rotated then terminated its scene.
        // Get a fresh AX proxy after foreground entry and wait for the real
        // title before inspecting windows. Never launch a second time.
        let app=XCUIApplication()
        Control8.step(650); XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        Control8.step(651); XCTAssertTrue(app.buttons.matching(identifier:"start").firstMatch.waitForExistence(timeout:32))
        Control8.step(652); XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout:16))
        // The startup surface and the selected title can expose different
        // elements at the same identifier. Wait for two real landscape frames.
        var previousTitle:CGRect?
        Control8.step(656); eventually("stable title",seconds:40,failure:{self.detail("start",app,#line)}) {
            let window=app.windows.firstMatch
            let buttons=app.buttons.matching(identifier:"start")
            guard app.state == .runningForeground,window.exists,window.frame.width>=window.frame.height,
                  buttons.count==1 else { previousTitle=nil; return false }
            let start=buttons.firstMatch
            guard start.exists,start.isEnabled,start.isHittable,!start.frame.isEmpty
            else { previousTitle=nil; return false }
            let frame=start.frame
            defer { previousTitle=frame }
            return previousTitle == frame
        }
        Control8.step(668); run(app)
    }

    @MainActor private func node(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    // Failures carry only known identifiers, state and geometry. No labels,
    // typed values, accessibility dumps, screenshots or device paths.
    @MainActor private func detail(_ id:String,_ app:XCUIApplication,_ line:UInt) -> String { Control8.frame8(id,app,line)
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
        XCTAssertFalse(element.frame.isEmpty)
        return element
    }

    @MainActor private func tap(_ id: String, _ app: XCUIApplication,line:UInt = #line) {
        reachable(id, app,line:line).tap()
        if id.hasPrefix("menu-tab-") {
            eventually("selected "+id,failure:{self.detail(id,app,line)}) {
                let active=self.node(id,app)
                return active.exists && active.isSelected && self.node("menu-actions",app).exists
            }
        }
    }

    @MainActor private func absent(_ id: String, _ app: XCUIApplication,line:UInt = #line) {
        var misses = 0; let observations = (line==865 || line==869) && (id=="pick-page" || id=="settings-tab-4") ? Control8.Absence():nil
        eventually("dismiss " + id,seconds:25,observations:4,failure:{observations?.report(line); return self.detail(id,app,line)}) {
            misses = self.node(id, app).exists ? 0 : misses + 1; observations?.count(misses); if misses==3 { observations?.report(line) }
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
            }
            let reverse=button.exists && button.frame.minY<bounds.minY
            guard let path=Motion9.scroll(in:region.frame,window:app.frame,down:reverse) else {
                XCTFail("Invalid menu bounds "+id)
                return
            }
            let origin=app.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.start))
            let finish=app.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.end))
            origin.press(forDuration:0.08,thenDragTo:finish,withVelocity:.slow,thenHoldForDuration:0.18)
        }
        XCTFail("Menu: " + detail(id,app,line) + " " + detail(area,app,line))
    }

    @MainActor private func menuEntry(_ id:String,_ fallback:String,in app:XCUIApplication) {
        let identified=node(id,app)
        // Some system menu presentations retain only the localized title.
        // Never match the identically titled slot in the obscured file grid.
        let named=app.buttons.matching(NSPredicate(format:"label == %@",fallback)).firstMatch
        var selected:XCUIElement?
        Control8.step(823); eventually("native submenu "+id) {
            selected=[identified,named].first { $0.exists && $0.isHittable && $0.isEnabled }
            return selected != nil
        }
        Control8.step(827); selected?.tap()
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

    @MainActor private func openInsert(_ app:XCUIApplication,id:String="settings-insert-open") {
        let button=node(id,app)
        Control8.step(844); XCTAssertTrue(button.waitForExistence(timeout:6))
        // The phone's right-hand preview column can be shorter than its
        // paragraph plus the artwork. Never scroll the adjacent settings list.
        if !button.isHittable {
            XCTAssertTrue(app.scrollViews.containing(.button,identifier:id).firstMatch.exists)
            Control8.step(849); _ = Interaction9.ready(app,id,box:"@scroll",line:#line)
        }
        Control8.step(851); tap(id,app)
    }

    // Append inside the neutral-navigation FairiesUITests, alongside FrameControls.
    @MainActor private func layeredFrameReturn(_ id:String, parent:String, _ app:XCUIApplication) {
        let toggle=id+"-text", label=id+"-label", back="fixture-frame-escape"
        Control8.step(857); let caption=visibleCaption(label,app)
        Control8.step(858); let initial=reachable(toggle,app).label
        Control8.step(859); tap(toggle,app)
        Control8.step(860); absent(label,app)
        Control8.step(861); let hiddenLabel=reachable(toggle,app).label
        Control8.step(862); XCTAssertNotEqual(hiddenLabel,initial)
        Control8.step(863); tap(id+"-hide",app)
        Control8.step(864); absent(toggle,app)
        Control8.step(865); absent(parent,app)
        Control8.step(866); tap(back,app)
        Control8.step(867); XCTAssertEqual(reachable(toggle,app).label,hiddenLabel)
        Control8.step(868); absent(label,app)
        Control8.step(869); absent(parent,app)
        Control8.step(870); tap(toggle,app)
        Control8.step(871); XCTAssertEqual(visibleCaption(label,app),caption)
        Control8.step(872); tap(back,app)
        Control8.step(873); absent(back,app)
        Control8.step(874); absent(toggle,app)
        Control8.step(875); reachable(parent,app)
    }

    @MainActor func testMemoryFrameReturnsWithoutSlotWrite() {
        fixture("-FrameEscapeDemo") { app in
            Control8.step(880); tap("start",app)
            Control8.step(881); XCTAssertTrue(reachable("classic-load",app).isHittable)
            Control8.step(882); tap("classic-load",app)
            Control8.step(883); let page=reachable("pick-page",app).label
            Control8.step(884); tap("pick-page",app)
            Control8.step(885); menuEntry("saved-pictures","查看存档画面",in:app)
            Control8.step(886); menuEntry("saved-picture-1","存档 1",in:app)
            Control8.step(887); layeredFrameReturn("saved-frame",parent:"pick-page",app)
            Control8.step(888); XCTAssertEqual(reachable("pick-page",app).label,page)
            Control8.step(889); absent("slot-comment-field",app)
            Control8.step(890); absent("next-line",app)
        }
    }

    @MainActor func testInsertLayeredEscapeKeepsTab() {
        fixture("-InsertNavigation",extra:["-FrameEscapeDemo"]) { app in
            Control8.step(896); tap("start",app)
            Control8.step(897); XCTAssertTrue(reachable("reader-menu",app).isHittable)
            Control8.step(898); tap("reader-menu",app)
            Control8.step(899); XCTAssertTrue(reachable("menu-tab-1",app).isHittable)
            Control8.step(900); tap("menu-tab-1",app)
            Control8.step(901); XCTAssertTrue(reachable("menu-tab-1",app).isSelected)
            Control8.step(902); revealInMenu("game-settings",app)
            Control8.step(903); XCTAssertTrue(reachable("settings-tab-4",app).isHittable)
            Control8.step(904); tap("settings-tab-4",app)
            Control8.step(905); XCTAssertTrue(reachable("settings-tab-4",app).isSelected)
            Control8.step(906); openInsert(app)
            Control8.step(907); layeredFrameReturn("settings-insert",parent:"settings-tab-4",app)
            Control8.step(908); XCTAssertTrue(reachable("settings-tab-4",app).isSelected)
            Control8.step(909); absent("next-line",app)
        }
    }

}

// Test-only types scoped inside this file. Do not import the application.
private enum StorageRequest:Hashable {
    case caches, models, saves
    @MainActor static var receipts:[Set<StorageRequest>] = []
    @MainActor static func acknowledge(_ request:Set<StorageRequest>) { receipts.append(request) }
}
private enum StorageInventory { struct Snapshot {} }
private struct SpeechStorageReport {}
private struct Prefs:Equatable {
    var textSize=14,marginText=0,font="",installedFont="",bold=false,subtitles=true
}
private struct ReadFailure:LocalizedError {
    var errorDescription:String? { "fixture failed" }
}
@MainActor private final class MemoryFile {
    var fail=false,opens=0
    func open(_ prefs:Prefs) async throws -> Prefs {
        opens += 1
        if fail { throw ReadFailure() }
        var result=prefs
        result.textSize=22
        return result
    }
}
@MainActor private final class Shelf {
    var finishes=0,flushes=0,applications=0,notes=[String]()
    var settingsFile:MemoryFile?=MemoryFile(),loading=false,progress:Int?=nil
    var prefs=Prefs(),readingFile=false,pageCount=4,subpage=2,pageLengths=[1,2]
    var alert:String?
    func finishStorageReview(){ finishes += 1 }
    func flushSettings(){ flushes += 1 }
    func applyStorySettings(){ applications += 1 }
    private var noteTask:Task<Void,Never>?
    private var note:String?
    func showNote(_ message: String) {
        noteTask?.cancel()
        notes.append(message)
        note = message
        noteTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 2_200_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }
    private var settingsReceipt: UInt64 = 0
    private var explicitRead: ObjectIdentifier?
    private var settingsBanner: Task<Void, Never>?

    // The same message can be reused by other services. A task identifies
    // one presentation, even if the text or the preferences have reverted.
    private func clearSettingsBanner() {
        guard let timer=settingsBanner else { return }
        settingsBanner=nil
        guard noteTask == timer else { return }
        timer.cancel()
        noteTask=nil
        note=nil
    }

    private func showSettingsBanner(_ message:String) {
        guard alert == nil else { clearSettingsBanner(); return }
        guard note == nil || (settingsBanner != nil && settingsBanner == noteTask) else { return }
        showNote(message)
        settingsBanner=noteTask
    }

    func readSettings(explicit: Bool = true) {
        guard let file = settingsFile, !loading, progress == nil else { return }
        flushSettings()
        let current = prefs
        settingsReceipt &+= 1
        let receipt = settingsReceipt
        // A foreground refresh can replace pending work on the same file,
        // but the user who requested a read must still receive its result.
        let identity = ObjectIdentifier(file)
        let report = explicit || explicitRead == identity
        explicitRead = report ? identity : nil
        Task {
            guard settingsReceipt == receipt else { return }
            defer { if settingsReceipt == receipt { explicitRead = nil } }
            do {
                let updated = try await file.open(current)
                guard settingsReceipt == receipt, settingsFile === file, prefs == current else { return }
                if updated != current {
                    readingFile = true
                    prefs = updated
                    readingFile = false
                    if current.marginText != updated.marginText || current.textSize != updated.textSize ||
                       current.font != updated.font || current.installedFont != updated.installedFont ||
                       current.bold != updated.bold || current.subtitles != updated.subtitles {
                        pageCount = 1
                        subpage = 0
                        pageLengths = []
                    }
                    applyStorySettings()
                    showSettingsBanner("已读取「文件」中的设置")
                } else if report { showSettingsBanner("设置已是最新版本") }
                else { clearSettingsBanner() }
            } catch {
                guard settingsReceipt == receipt, settingsFile === file, prefs == current else { return }
                if report {
                    clearSettingsBanner()
                    if alert == nil { alert = error.localizedDescription }
                } else { showSettingsBanner("设置.json 未生效，请检查文件") }
            }
        }
    }


}
@MainActor private final class Review {
    enum Phase {case idle,reviewing,complete,measuring}
    var phase=Phase.reviewing,token=UUID(),holdCleanup=false
    var active:Bool { phase != .idle }
    var requested:Set<StorageRequest>=[.caches,.models]
    var inventory:Int?=1,picker:Int?=nil,staged:Int?=nil,delivered:Bool?=false
    var works=Set(["demo"]),report="check"
    var info=StorageInventory.Snapshot(),speech=SpeechStorageReport()
    func cancel(_ shelf:Shelf) {
        guard phase == .reviewing || phase == .complete else { return }
        close(shelf,acknowledge:true)
    }

    private func close(_ shelf:Shelf,acknowledge:Bool) {
        guard active else { return }
        token=UUID()
        if acknowledge {
            if requested == [.saves] { holdCleanup=true }
            StorageRequest.acknowledge(requested)
        }
        inventory=nil
        requested=[]
        picker=nil
        staged=nil
        delivered=nil
        works=[]
        report=""
        info=StorageInventory.Snapshot()
        speech=SpeechStorageReport()
        phase = .idle
        shelf.finishStorageReview()
    }


}
final class NeutralManagementRoutesTests:XCTestCase {
    @MainActor func testStorageCancelInMemory() {
        StorageRequest.receipts=[]
        defer {StorageRequest.receipts=[]}
        let shelf=Shelf(),flow=Review(),token=flow.token
        flow.phase = .measuring
        flow.cancel(shelf)
        XCTAssertTrue(flow.active)
        XCTAssertEqual(shelf.finishes,0)
        flow.phase = .reviewing
        flow.cancel(shelf)
        XCTAssertFalse(flow.active)
        XCTAssertNotEqual(flow.token,token)
        XCTAssertNil(flow.inventory)
        XCTAssertNil(flow.delivered)
        XCTAssertTrue(flow.works.isEmpty && flow.requested.isEmpty && flow.report.isEmpty)
        flow.cancel(shelf)
        XCTAssertEqual(StorageRequest.receipts,[[.caches,.models]])
        XCTAssertEqual(shelf.finishes,1)
        let saves=Review()
        saves.requested=[.saves]
        saves.cancel(shelf)
        XCTAssertTrue(saves.holdCleanup && !saves.active)
        XCTAssertEqual(StorageRequest.receipts.last,[.saves])
        XCTAssertEqual(shelf.finishes,2)
    }
    @MainActor func testManagementReadSettingsInMemory() async {
        let shelf=Shelf()
        shelf.loading=true
        shelf.readSettings()
        shelf.loading=false
        shelf.progress=1
        shelf.readSettings()
        XCTAssertEqual(shelf.flushes,0)
        shelf.progress=nil
        shelf.readSettings()
        for _ in 0..<100 where shelf.notes.isEmpty { await Task.yield() }
        XCTAssertEqual(shelf.prefs.textSize,22)
        XCTAssertTrue(!shelf.readingFile && shelf.pageLengths.isEmpty)
        XCTAssertEqual(shelf.pageCount,1)
        XCTAssertEqual(shelf.subpage,0)
        XCTAssertEqual(shelf.notes.count,1)
        shelf.readSettings()
        for _ in 0..<100 where shelf.notes.count<2 { await Task.yield() }
        XCTAssertEqual(shelf.notes.count,2)
        XCTAssertEqual(shelf.applications,1)
        shelf.settingsFile?.fail=true
        shelf.readSettings()
        for _ in 0..<100 where shelf.alert==nil { await Task.yield() }
        XCTAssertEqual(shelf.alert,"fixture failed")
        XCTAssertEqual(shelf.prefs.textSize,22)
        XCTAssertEqual(shelf.settingsFile?.opens,3)
        XCTAssertEqual(shelf.applications,1)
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
private extension WindowGate {
    static func numbers(_ prefs:XCUIApplication) -> String {
        let full=prefs.windows.firstMatch.exists && prefs.windows.firstMatch.frame==prefs.frame
        return "windows=\(prefs.windows.count) fills=\(full) alerts=\(prefs.alerts.count) keyboard=\(prefs.keyboards.count) switches=\(prefs.switches.count) cells=\(prefs.cells.count) lists=\(prefs.collectionViews.count+prefs.tables.count) bars=\(prefs.navigationBars.count)"
    }
    static func currentPane(_ prefs:XCUIApplication) -> Bool {
        sample(prefs,landscape:false)?.frame==prefs.frame
    }

    static func containsSwitch(_ prefs:XCUIApplication,_ sw:XCUIElement,_ label:String) -> Bool {
        guard let current=sample(prefs,landscape:false),current.frame==prefs.frame else { return false }
        return current.frame.contains(sw.frame) &&
            prefs.switches.matching(NSPredicate(format:"label == %@",label)).count==1
    }

    static func scroll(_ prefs:XCUIApplication,_ app:XCUIApplication,screen:CGRect,area:CGRect,
                       path:(x:CGFloat,start:CGFloat,end:CGFloat),unchanged:()->Bool) -> Bool {
        guard let original=sample(prefs,landscape:false),original.frame==screen else { return false }
        let window=original.window
        let origin=window.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.start))
        let end=window.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.end))
        guard let mapping=axes(window,screen) else { return false }
        let a=origin.screenPoint,b=end.screenPoint
        if mapping == .direct {
            guard area.contains(origin.screenPoint),area.contains(end.screenPoint) else { return false }
        }
        guard prefs.state == .runningForeground,app.state != .runningForeground,
              WindowGate.drag(a,b,axes:mapping,screen:screen,area:area,path:path),unchanged(),
              sample(prefs,landscape:false)?.frame==screen,
              prefs.frame==screen,window.frame==screen,origin.screenPoint==a,end.screenPoint==b,
              app.state != .runningForeground else { return false }
        origin.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.18)
        return true
    }
}

@MainActor private enum Control8 {
    private static func send(_ raw:String) {
        _ = fflush(nil)
        FileHandle.standardOutput.write(Data((raw+"\n").utf8))
    }
    static func step(_ line:Int,_ index:Int?=nil) {
        send("CONTROL8V1 \(line)"+(index.map { " \($0)" } ?? ""))
    }
    final class Absence {
        private var present=0, missing=0, reappeared=0, longest=0, tail=0
        func count(_ misses:Int) {
            if misses==0 {
                present+=1
                if tail>0 { reappeared+=1 }
            } else {
                missing+=1
                longest=max(longest,misses)
            }
            tail=misses
        }
        @MainActor func report(_ line:UInt) {
            Control8.send("CONTROL8AX \(line) \(present) \(missing) \(reappeared) \(longest) \(tail)")
        }
    }
    private static var epoch:TimeInterval = 0
    static func elapsed() -> Int {
        let delta = ProcessInfo.processInfo.systemUptime-epoch
        return Int(max(0,min(3600000,(delta*1000).rounded())))
    }
    static func life(_ slot:Int,_ phase:Int,_ a:Int,_ b:Int,_ c:Int,_ d:Int) {
        guard slot != 0 else { return }
        send("CONTROL8LIFE \(slot) \(phase) \(elapsed()) \(a) \(b) \(c) \(d)")
    }
    static func named(_ state:XCUIApplication.State) -> Int {
        if state == .runningBackgroundSuspended { return 2 }
        if state == .runningBackground { return 3 }
        if state == .runningForeground { return 4 }
        if state == .notRunning { return 1 }
        return 0
    }
    static func phase(_ slot:Int,_ number:Int,_ app:XCUIApplication,_ observed:Bool,_ captured:XCUIApplication.State?=nil) {
        guard slot != 0 else { return }
        if number==1 {
            epoch=ProcessInfo.processInfo.systemUptime
            life(slot,0,Int(XCUIApplication.State.runningForeground.rawValue),
                 Int(XCUIApplication.State.runningBackground.rawValue),
                 Int(XCUIApplication.State.runningBackgroundSuspended.rawValue),
                 Int(XCUIApplication.State.notRunning.rawValue))
        }
        // Read once to bind the named state and the original raw marker to the same instant.
        let state=captured ?? app.state
        send("CONTROL8ST \(slot) \(number) \(Int(state.rawValue)) \(observed ? 1:0)")
        life(slot,number,Int(state.rawValue),named(state),observed ? 1:0,0)
    }
    struct Sample {
        let screen:CGRect
        let item:CGRect
        var x:CGFloat { item.midX-screen.midX }
        var bottom:CGFloat { screen.maxY-item.midY }
        var top:CGFloat { item.midY-screen.minY }
        func restored(_ other:Sample)->Bool {
            abs(x-other.x)<3 && abs(bottom-other.bottom)<3
        }
    }
    static func placement(_ number:Int,_ app:XCUIApplication,_ item:XCUIElement)->Sample? {
        guard let window=WindowGate.sample(app,"live-opacity-move") else {
            send("CONTROL8G \(number) 0")
            return nil
        }
        let r=item.frame, s=window.frame
        let values=[s.minX,s.minY,s.width,s.height,r.minX,r.minY,r.width,r.height]
        guard values.allSatisfy({ $0.isFinite && abs($0)<50000 }), !r.isEmpty,
              s.contains(r),item.isHittable,item.isEnabled else {
            send("CONTROL8G \(number) 1")
            return nil
        }
        let points=values.map { String(Int(($0*1000).rounded())) }.joined(separator:" ")
        send("CONTROL8G \(number) 2 "+points)
        return Sample(screen:s,item:r)
    }
}

// This case runs only inside a newly created disposable simulator. Its
// activation snapshot is distinct from the original three-bit input case.
final class IndependentMapping8: XCTestCase {
    private let pairs = [
        ["键盘互换 A 和 F","キーボードの A と F を入れ替える"],
        ["反转阅读滚轮方向","読書中のホイール操作を反転"],
        ["手柄互换 A 和 B","コントローラの A と B を入れ替える"]
    ]
    @MainActor private func eventually9(_ predicate:()->Bool)->Bool {
        let limit=ProcessInfo.processInfo.systemUptime+12
        repeat {
            if predicate() { return true }
            Interaction9.pause()
        } while ProcessInfo.processInfo.systemUptime<limit
        return false
    }
    @MainActor private func ready(_ app:XCUIApplication,_ id:String,_ box:String="",_ line:UInt = #line)->XCUIElement {
        let item=Interaction9.ready(app,id,box:box,line:line)
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:id).count,1)
        XCTAssertEqual(item.identifier,id)
        XCTAssertTrue(item.isEnabled && item.isHittable && !item.frame.isEmpty)
        return item
    }
    @MainActor private func settings(_ app:XCUIApplication) {
        ready(app,"settings").tap()
        XCTAssertTrue(ready(app,"settings-tab-0").exists)
        ready(app,"settings-tab-6").tap()
        XCTAssertTrue(ready(app,"settings-tab-6").isSelected)
    }
    @MainActor private func expect(_ app:XCUIApplication,_ pattern:String) {
        let link=ready(app,"cloud-open-system-settings","confirmation-controls")
        XCTAssertTrue(eventually9 { (link.value as? String) == pattern })
        XCTAssertTrue(ready(app,"settings-tab-6").isSelected)
    }
    @MainActor private func open(_ app:XCUIApplication,_ prefs:XCUIApplication)->Bool {
        guard app.state == .runningForeground,prefs.state != .runningForeground else { return false }
        let item=ready(app,"cloud-open-system-settings","confirmation-controls")
        guard item.isEnabled,item.isHittable else { return false }
        item.tap()
        guard prefs.wait(for:.runningForeground,timeout:10) else { XCTFail("map handoff"); return false }
        guard prefs.windows.firstMatch.waitForExistence(timeout:8) else { XCTFail("map first window"); return false }
        guard eventually9({ WindowGate.currentPane(prefs) && app.state != .runningForeground && (prefs.switches.count>0 || prefs.cells.count>0) }) else {
            XCTFail("map pane "+WindowGate.numbers(prefs)); return false
        }
        return AppSettings8.reach(app,prefs,9)
    }
    @MainActor private func findMapping(_ app:XCUIApplication,_ prefs:XCUIApplication,_ n:Int)->XCUIElement? {
        guard pairs.indices.contains(n) else { return nil }
        let pair=pairs[n]

        for i in 0...16 {
            guard prefs.state == .runningForeground,app.state != .runningForeground,
                  WindowGate.currentPane(prefs) else { Control8.retry(9,1,i,0); return nil }
            let screen=prefs.frame
            let hosts=[prefs.collectionViews,prefs.tables,prefs.scrollViews]
            let frames=hosts.flatMap { $0.allElementsBoundByIndex }.compactMap { $0.exists ? $0.frame:nil }
            guard let area=Pane8.detail(frames,in:screen) else { Interaction9.pause(); if i==16 { Control8.retry(9,2,i,0) }; continue }
            let match=PreferenceRow8.resolve(prefs,pair); let count=match.count
            guard count<=1 else { Control8.retry(9,3,i,min(count,64)); return nil }
            var reverse=count==0 && (i==0 || i>=12) && i<16 && Pane8.searchUp(prefs,area:area,wanted:pair)
            if count==1 {
                guard let item=match.item else { return nil }
                if item.exists && !item.frame.isEmpty {
                    let rect=item.frame
                    if area.contains(CGPoint(x:rect.midX,y:rect.midY)),
                       rect.minY>=area.minY,rect.maxY<=area.maxY {
                        if item.isHittable && item.isEnabled && PreferenceRow8.verified(prefs,item,pair) { return item }
                        Interaction9.pause()
                        if i==16 { Control8.retry(9,4,i,0) }; continue
                    }
                    reverse=rect.minY<area.minY
                }
            }
            guard i<16 else { PreferenceRow8.report(prefs,pair,9); Control8.retry(9,5,i,count); return nil }; guard let path=Pane8.motion(area,in:screen,down:reverse) else { Control8.retry(9,6,i,count); return nil }; guard
                  WindowGate.scroll(prefs,app,screen:screen,area:area,path:path,unchanged:{
                    let live=hosts.flatMap { $0.allElementsBoundByIndex }.compactMap { $0.exists ? $0.frame:nil }
                    return Pane8.detail(live,in:screen)==area && PreferenceRow8.resolve(prefs,pair).count==count
                  }) else { Control8.retry(9,7,i,count); return nil }
        }
        return nil
    }
    @MainActor private func flip(_ app:XCUIApplication,_ prefs:XCUIApplication,_ n:Int,from:String)->Bool {
        guard let item=findMapping(app,prefs,n) else { Control8.retry(9,8,n,0); return false }; guard PreferenceRow8.verified(prefs,item,pairs[n]),
              let old=item.value as? String,old==from else { Control8.retry(9,9,n,0); return false }; guard
              prefs.state == .runningForeground,app.state != .runningForeground,
              item.isEnabled,item.isHittable,
              PreferenceRow8.verified(prefs,item,pairs[n]),(item.value as? String)==old else { Control8.retry(9,10,n,0); return false }
        Control8.retry(9,11,n,0);guard SwitchContact34.press(app,prefs,item,pairs[n],from,9,n) else {return false}; Control8.retry(9,12,n,0);var result=2
        let observed = eventually9 {
            result=SwitchContact34.fresh(app,prefs,self.pairs[n])
            return result==(from=="0" ? 1:0)
        }; Control8.point34(9,n,observed ? 4:5,SwitchContact34.value(item),result);if !observed { Control8.retry(9,13,n,0) }; return observed
    }
    @MainActor private func returnFromSystem(_ app:XCUIApplication,_ prefs:XCUIApplication,_ pattern:String) {
        app.activate()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        XCTAssertTrue(prefs.state != .runningForeground)
        expect(app,pattern)
    }
    @MainActor private func restart(_ app:XCUIApplication,_ pattern:String) {
        app.terminate()
        XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
        app.launch()
        Interaction9.title(app)
        settings(app)
        expect(app,pattern)
    }
    @MainActor func testNativeInputMappingsRoundTripAndAppReset() {
        continueAfterFailure=false
        let owner=ProcessInfo.processInfo.environment
        guard let device=owner["SIMULATOR_UDID"]?.uppercased(),UUID(uuidString:device) != nil,
              owner["INPUT8_DISPOSABLE_SIMULATOR"] == device else {
            XCTFail("Mapping tests require the disposable simulator"); return
        }
        let app=XCUIApplication()
        let prefs=XCUIApplication(bundleIdentifier:"com.apple.Preferences")
        let previous=XCUIDevice.shared.orientation
        var armed=[Int]()
        defer {
            if !armed.isEmpty && (prefs.state == .runningForeground || open(app,prefs)) {
                for n in armed.reversed() {
                    if (findMapping(app,prefs,n)?.value as? String)=="1" {
                        XCTAssertTrue(flip(app,prefs,n,from:"1"))
                    }
                }
                app.activate()
            }
            app.terminate()
            if previous.isLandscape || previous.isPortrait { XCUIDevice.shared.orientation=previous }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments=["-ClassicDemo","-R8Controls","-MappingInputs8","-AppleLanguages","(zh-Hans)",
                             "-AppleLocale","zh_CN","-SpeechLocalMandarin","NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        Interaction9.title(app)
        // Mapping9 01
        Control8.step(1447); settings(app)
        expect(app,"111000")
        // Mapping9 02
        Control8.step(1450); XCTAssertTrue(open(app,prefs))
        armed.append(0)
        XCTAssertTrue(flip(app,prefs,0,from:"0"), "map flip 0 "+WindowGate.numbers(prefs))
        returnFromSystem(app,prefs,"111100")
        // Mapping9 03
        Control8.step(1455); XCTAssertTrue(open(app,prefs))
        armed.append(1)
        XCTAssertTrue(flip(app,prefs,1,from:"0"))
        returnFromSystem(app,prefs,"111110")
        // Mapping9 04
        Control8.step(1460); XCTAssertTrue(open(app,prefs))
        armed.append(2)
        XCTAssertTrue(flip(app,prefs,2,from:"0"))
        returnFromSystem(app,prefs,"111111")
        // Mapping9 05
        Control8.step(1465); ready(app,"panel-done").tap()
        XCTAssertTrue(ready(app,"start").isHittable)
        restart(app,"111111")
        // Mapping9 06
        Control8.step(1469); ready(app,"settings-tab-1").tap()
        XCTAssertTrue(ready(app,"settings-tab-1").isSelected)
        let maximum=ready(app,"text-interval-max","subtitle-controls")
        let display=app.descendants(matching:.any).matching(identifier:"text-interval-value").firstMatch
        XCTAssertTrue(display.exists && !display.label.isEmpty && display.label != "100 ms")
        let initial=display.label
        maximum.tap()
        XCTAssertTrue(eventually9 { display.exists && display.label=="100 ms" })
        // Mapping9 07
        Control8.step(1478); ready(app,"settings-reset").tap()
        ready(app,"cancel").tap()
        XCTAssertTrue(eventually9 { display.exists && display.label=="100 ms" })
        // Mapping9 08
        Control8.step(1482); ready(app,"settings-reset").tap()
        ready(app,"confirm").tap()
        _ = ready(app,"text-interval-max","subtitle-controls")
        XCTAssertTrue(eventually9 { display.exists && display.label==initial })
        // Mapping9 09
        Control8.step(1487); ready(app,"settings-tab-6").tap()
        expect(app,"111111")
        // Mapping9 10
        Control8.step(1490); XCTAssertTrue(open(app,prefs))
        XCTAssertTrue(flip(app,prefs,2,from:"1"))
        armed.removeLast()
        returnFromSystem(app,prefs,"111110")
        // Mapping9 11
        Control8.step(1495); XCTAssertTrue(open(app,prefs))
        XCTAssertTrue(flip(app,prefs,1,from:"1"))
        armed.removeLast()
        returnFromSystem(app,prefs,"111100")
        // Mapping9 12
        Control8.step(1500); XCTAssertTrue(open(app,prefs))
        XCTAssertTrue(flip(app,prefs,0,from:"1"))
        armed.removeLast()
        returnFromSystem(app,prefs,"111000")
        // Mapping9 13
        Control8.step(1505); ready(app,"panel-done").tap()
        XCTAssertTrue(ready(app,"start").isHittable)
        restart(app,"111000")
        // Mapping9 14
        Control8.step(1509); ready(app,"panel-done").tap()
        XCTAssertTrue(ready(app,"start").isHittable)
        XCTAssertFalse(app.descendants(matching:.any).matching(identifier:"settings-tab-6").firstMatch.exists)
    }
}

// Only evaluated by an already-failing assertion. No taps or alternative success path.
private extension Control8 {
    static func frame8(_ id:String,_ app:XCUIApplication,_ line:UInt) {
        guard (line==858 && id=="saved-frame-text") ||
              ((line==865 || line==869) && id=="settings-tab-4") else { return }
        let role=line==858 ? 1:2
        let screen=app.frame
        let item=app.descendants(matching:.any).matching(identifier:id).firstMatch
        let exists=item.exists
        let rect=exists ? item.frame:CGRect.zero
        let coords=[screen.width,screen.height,rect.minX-screen.minX,rect.minY-screen.minY,
                    rect.width,rect.height]
        guard !screen.isEmpty,coords.allSatisfy({ $0.isFinite && abs($0)<=8192 }) else { return }
        var row=[Int(line)]
        row += coords.map { Int($0.rounded()) }
        var bits=0
        if exists {
            if item.isEnabled { bits |= 1 }
            if item.isHittable { bits |= 2 }
            if item.isSelected { bits |= 4 }
        }
        let frame=role==1 ? "saved-frame":"settings-insert"
        let back="fixture-frame-escape"
        let ids=[frame+"-export",frame+"-text",frame+"-hide",frame+"-close",back,
                 frame+"-picture",role==1 ? "pick-page":"settings-tab-4"]
        var reading=Array(repeating:0,count:16)
        for (position,key) in ids.enumerated() {
            let target=app.descendants(matching:.any).matching(identifier:key).firstMatch
            guard target.exists else { continue }
            if target.isHittable { bits |= 1 << (position+3) }
            if key==back,let tag=target.value as? String,tag.hasPrefix("f8v1:"),tag.utf8.count<=120 {
                let fields=tag.dropFirst(5).split(separator:",",omittingEmptySubsequences:false)
                let numbers=fields.compactMap { Int($0) }
                if fields.count==16,numbers.count==16,numbers.first==role,
                   numbers.allSatisfy({ (-8192...8192).contains($0) }) { reading=numbers }
            }
        }
        if app.state == .runningForeground { bits |= 1024 }
        row.append(bits)
        let enclosing=app.scrollViews.containing(.button,identifier:id)
        for (index,layer) in [app.alerts,app.menus,app.sheets,enclosing].enumerated() {
            let count=min(31,layer.count)
            var conflicts=0
            for i in 0..<min(8,count) {
                let value=layer.element(boundBy:i)
                guard exists,value.exists,!rect.isEmpty else { continue }
                let bounds=value.frame
                if index==3 ? !bounds.contains(rect):bounds.intersects(rect) { conflicts+=1 }
            }
            row += [count,conflicts]
        }
        row += reading
        send("FRAME8V1 "+row.map { String($0) }.joined(separator:","))
    }
}
#endif
#if os(iOS) && targetEnvironment(simulator)

private extension Pane8 {
    // Only use a known, visible later option to reverse a search whose row has
    // not materialized. No neighboring switch is ever eligible as a target.
    static func reverse(anchor:CGRect, in area:CGRect) -> Bool {
        guard !anchor.isEmpty, anchor.width.isFinite, anchor.height.isFinite else { return false }
        return area.contains(CGPoint(x:anchor.midX,y:anchor.midY))
    }
    @MainActor static func searchUp(_ prefs:XCUIApplication, area:CGRect, wanted:[String]) -> Bool {
        let ordered=[
            ["键盘快捷键","キーボードショートカット"],
            ["键盘互换 A 和 F","キーボードの A と F を入れ替える"],
            ["鼠标操作","マウス操作"],
            ["反转阅读滚轮方向","読書中のホイール操作を反転"],
            ["手柄操作","コントローラ操作"],
            ["手柄互换 A 和 B","コントローラの A と B を入れ替える"]
        ]
        guard let position=ordered.firstIndex(of:wanted) else { return false }
        let lower=ordered.dropFirst(position+1).flatMap { $0 }
        guard !lower.isEmpty else { return false }
        let matches=prefs.descendants(matching:.any).matching(NSPredicate(format:"label IN %@",argumentArray:[lower]))
        for item in matches.allElementsBoundByIndex where item.exists {
            if reverse(anchor:item.frame,in:area) { return true }
        }
        return false
    }
}

private extension Control8 {
    static func turn(_ phase:Int,_ p:[Int]) {
        send("HT8V1 \(phase) \(p[0]) \(p[1]) \(p[2])")
    }
    static func retry(_ method:Int,_ phase:Int,_ first:Int=0,_ second:Int=0) {
        guard [3,4,9].contains(method), (1...16).contains(phase),
              (0...64).contains(first), (0...64).contains(second) else { return }
        send("RX8V1 \(method) \(phase) \(first) \(second)")
    }
}

// Exact switch title first. Some panes expose the title on the containing
// cell or on its static text and a separate unlabeled switch. Never tap a
// cell, infer a preference by its position, or read an adjacent switch.
@MainActor private enum PreferenceRow8 {
    struct Match {
        let count:Int
        let item:XCUIElement?
    }
    static func resolve(_ prefs:XCUIApplication,_ names:[String]) -> Match {
        let missing = Match(count:0,item:nil)
        let ambiguous = Match(count:2,item:nil)
        guard names.count==2, !names.contains(""), WindowGate.currentPane(prefs) else { return missing }
        let title=NSPredicate(format:"label IN %@",argumentArray:[names])
        let direct=prefs.switches.matching(title)
        let count=direct.count
        if count != 0 { return Match(count:count,item:count==1 ? direct.firstMatch:nil) }
        let own=prefs.cells.matching(title)
        let byText=prefs.cells.containing(title)
        let a=own.count, b=byText.count
        guard a<=1,b<=1 else { return ambiguous }
        guard a+b>0 else { return missing }
        let cell = a==1 ? own.firstMatch : byText.firstMatch
        guard cell.exists,!cell.frame.isEmpty else { return missing }
        if a==1 && b==1 {
            guard byText.firstMatch.exists, cell.frame==byText.firstMatch.frame else { return ambiguous }
        }
        let text=cell.staticTexts.matching(title)
        let n=text.count
        guard n<=1, cell.switches.count<=1 else { return ambiguous }
        guard (a==1 && names.contains(cell.label)) ||
              (n==1 && cell.label.isEmpty && names.contains(text.firstMatch.label)),
              cell.switches.count==1 else { return missing }
        let child=cell.switches.firstMatch
        guard child.exists,child.label.isEmpty,!child.frame.isEmpty,cell.frame.contains(child.frame),
              prefs.switches.matching(title).count==0 else { return missing }
        return Match(count:1,item:child)
    }
    static func verified(_ prefs:XCUIApplication,_ item:XCUIElement,_ names:[String]) -> Bool {
        guard item.exists, !item.frame.isEmpty, WindowGate.currentPane(prefs),
              prefs.frame.contains(item.frame) else { return false }
        if names.contains(item.label) {
            return WindowGate.containsSwitch(prefs,item,item.label) &&
                prefs.switches.matching(NSPredicate(format:"label IN %@",argumentArray:[names])).count==1
        }
        guard item.label.isEmpty,let again=resolve(prefs,names).item else { return false }
        return again.exists && again.label.isEmpty && again.frame==item.frame &&
               again.identifier==item.identifier && WindowGate.currentPane(prefs)
    }
    static func report(_ prefs:XCUIApplication,_ names:[String],_ method:Int) {
        let title=NSPredicate(format:"label IN %@",argumentArray:[names])
        Control8.retry(method,14,min(prefs.switches.count,64),min(prefs.cells.count,64))
        Control8.retry(method,15,min(prefs.cells.matching(title).count,64),min(prefs.staticTexts.matching(title).count,64))
        let known=["键盘快捷键","キーボードショートカット","外接设备","外部機器","键盘互换 A 和 F","キーボードの A と F を入れ替える"]
        let found=prefs.descendants(matching:.any).matching(NSPredicate(format:"label IN %@",argumentArray:[known]))
        Control8.retry(method,16,min(found.count,64),min(prefs.navigationBars.matching(identifier:"Fairies").count,64))
    }
}
#endif
#if os(iOS) && targetEnvironment(simulator)
private extension Control8 {
    static func landing(_ test:Int,_ branch:Int,_ before:Int,_ after:Int) {
        send("LAND8V1 \(test) \(branch) \(before) \(after)")
    }
}

// Application handoff is still mandatory. A generic Settings list is not proof
// of arrival at our app. Navigate only identified, non-switch rows on that list.
@MainActor private enum AppSettings8 {
    private static let appName=["Fairies"]
    private static let apps=["Apps","应用","应用程序","應用程式","App","アプリ"]
    private static let root=["Settings","设置","設定","設置"]
    private static let anchors=["General","Accessibility","Display & Brightness","通用","辅助功能",
                                "显示与亮度","一般","アクセシビリティ","画面表示と明るさ"]
    private static let own=["渲染分辨率","描画解像度","MetalFX 色彩处理","MetalFX の色処理",
        "预读下一场景","次のシーンを先読み","本地中文试配","端末で中国語ボイスを試す",
        "语音预生成条数","音声の事前生成数","键盘快捷键","キーボードショートカット",
        "键盘互换 A 和 F","キーボードの A と F を入れ替える","手柄互换 A 和 B","コントローラの A と B を入れ替える"]
    private static func predicate(_ names:[String])->NSPredicate {
        NSPredicate(format:"label IN %@",argumentArray:[names])
    }
    private static func header(_ p:XCUIApplication,_ names:[String])->Bool {
        p.navigationBars.matching(NSPredicate(format:"identifier IN %@ OR label IN %@",argumentArray:[names,names])).count>0
    }
    private static func find(_ p:XCUIApplication,_ names:[String])->XCUIElementQuery {
        p.cells.matching(predicate(names))
    }
    private static func row(_ p:XCUIApplication,_ names:[String])->XCUIElement? {
        let direct=find(p,names),nested=p.cells.containing(predicate(names))
        let a=direct.count,b=nested.count
        guard a<=1,b<=1 else { return nil }
        if a+b==0 {
            let buttons=p.buttons.matching(predicate(names))
            guard buttons.count==1 else { return nil }
            let button=buttons.firstMatch
            return button.exists && names.contains(button.label) ? button:nil
        }
        let cell=a==1 ? direct.firstMatch:nested.firstMatch
        guard cell.exists,!cell.frame.isEmpty,cell.switches.count==0 else { return nil }
        if a==1 && b==1 && nested.firstMatch.frame != cell.frame { return nil }
        let text=cell.staticTexts.matching(predicate(names))
        guard names.contains(cell.label) || (cell.label.isEmpty && text.count==1 && names.contains(text.firstMatch.label)) else { return nil }
        return cell
    }
    private static func front(_ p:XCUIApplication,_ app:XCUIApplication)->Bool {
        app.state != .runningForeground && WindowGate.currentPane(p)
    }
    // 1 app title, 2 app-only setting, 4 Apps title, 8 Settings title or
    // primary category, 16 app row, 32 Apps row. No user labels leave the UI.
    static func flags(_ p:XCUIApplication)->Int {
        if header(p,appName) { return 1 }
        if p.descendants(matching:.any).matching(predicate(own)).count>0 { return 2 }
        var bits=header(p,apps) ? 4:0
        if header(p,root) || p.descendants(matching:.any).matching(predicate(anchors)).count>0 { bits |= 8 }
        if row(p,appName) != nil { bits |= 16 }
        if row(p,apps) != nil { bits |= 32 }
        return bits
    }
    static func next(_ bits:Int,enteredApps:Bool)->Int {
        if bits & 3 != 0 { return 0 }
        if bits & 16 != 0 || bits & 4 != 0 || enteredApps { return 2 }
        return bits & (8|32) == 0 ? -1:1
    }
    private static func list(_ p:XCUIApplication,_ screen:CGRect,_ detail:Bool)->CGRect? {
        let frames=[p.tables,p.collectionViews,p.scrollViews].flatMap { $0.allElementsBoundByIndex }
            .compactMap { $0.exists ? $0.frame:nil }
        if detail { return Pane8.detail(frames,in:screen) }
        let body=CGRect(x:screen.minX+8,y:screen.minY+92,width:screen.width-16,height:screen.height-112)
        return frames.map{$0.intersection(body)}.filter{ !$0.isEmpty && $0.width>=140 && $0.height>=96 }
            .min { a,b in a.minX==b.minX ? a.width<b.width:a.minX<b.minX }
    }
    static func reach(_ app:XCUIApplication,_ p:XCUIApplication,_ test:Int)->Bool {
        var initial=0,bits=0,code=8
        defer { Control8.landing(test,code,initial,bits) }
        let until=ProcessInfo.processInfo.systemUptime+5
        repeat {
            if front(p,app) {
                bits=flags(p)
                if bits & 3 != 0 { initial=bits; code=1; return true }
            }
            Interaction9.pause()
        } while ProcessInfo.processInfo.systemUptime<until
        initial=bits
        var entered=false,rootDrags=0,appDrags=0
        while front(p,app) {
            bits=flags(p)
            let action=next(bits,enteredApps:entered)
            if action==0 { code=entered ? 3:1; return true }
            guard action>0 else { code=4; return false }
            let names=action==1 ? apps:appName
            let screen=p.frame
            let target=row(p,names)
            if let e=target,e.isHittable && e.isEnabled {
                let box=e.frame
                guard !box.isEmpty,screen.contains(CGPoint(x:box.midX,y:box.midY)),front(p,app),
                      let again=row(p,names),again.frame==box,again.identifier==e.identifier,
                      p.frame==screen,again.isHittable,again.isEnabled else { code=5; return false }
                again.tap()
                let finish=ProcessInfo.processInfo.systemUptime+8
                repeat {
                    Interaction9.pause()
                    guard front(p,app) else { continue }
                    bits=flags(p)
                    if bits & 3 != 0 { code=entered || action==1 ? 3:2; return true }
                    if action==1 && bits & (4|16) != 0 { entered=true; break }
                } while ProcessInfo.processInfo.systemUptime<finish
                if action==2 || !entered { code=action==1 ? 6:7; return false }
                continue
            }
            if action==1 { rootDrags+=1 } else { appDrags+=1 }
            guard rootDrags<=10,appDrags<=10 else { code=action==1 ? 9:10; return false }
            let detail=action==2
            guard let area=list(p,screen,detail) else { code=11; return false }
            let down=target.map { !$0.frame.isEmpty && $0.frame.midY<area.minY } ?? false
            guard let path=Motion9.scroll(in:area,window:screen,down:down),
                  WindowGate.scroll(p,app,screen:screen,area:area,path:path,unchanged:{
                      list(p,screen,detail)==area && next(flags(p),enteredApps:entered)==action
                  }) else { code=12; return false }
        }
        return false
    }
}
#endif
#if os(iOS) && targetEnvironment(simulator)
private extension Control8 {
    static func point34(_ method:Int,_ index:Int,_ phase:Int,_ first:Int,_ second:Int) {
        send("SX34V1 \(method) \(index) \(phase) \(first) \(second)")
    }
}

// Settings may represent a complete LTR preference row as an AX switch.
// Send one contact to the switch track, never to the title or a neighbor.
private enum SwitchGeometry34 {
    static func offset(_ frame:CGRect)->CGFloat? {
        guard !frame.isEmpty,frame.width.isFinite,frame.height.isFinite,
              frame.width>=24,frame.height>=20,frame.width<=4096,frame.height<=512 else { return nil }
        return frame.width>=96 ? 36:frame.width/2
    }
    static func contains(_ p:CGPoint,_ target:CGPoint,_ frame:CGRect)->Bool {
        frame.insetBy(dx:2,dy:2).contains(p) && abs(p.x-target.x)<=1.5 && abs(p.y-target.y)<=1.5
    }
}
@MainActor private enum SwitchContact34 {
    static func value(_ item:XCUIElement)->Int {
        guard item.exists else {return 2}
        switch item.value as? String {case "0":return 0;case "1":return 1;default:return 3}
    }
    static func press(_ app:XCUIApplication,_ prefs:XCUIApplication,_ sw:XCUIElement,
                      _ names:[String],_ from:String,_ m:Int,_ n:Int)->Bool {
        func reject(_ code:Int)->Bool { Control8.point34(m,n,3,code,0);return false }
        guard let pane=WindowGate.sample(prefs,landscape:false),pane.frame==prefs.frame,
              app.state != .runningForeground,sw.exists else {return reject(1)}
        let frame=sw.frame,owner=pane.frame,window=pane.window
        guard owner.contains(frame),let offset=SwitchGeometry34.offset(frame) else {return reject(2)}
        Control8.point34(m,n,0,Int(frame.width.rounded()),Int(frame.height.rounded()))
        guard let axes=WindowGate.axes(window,owner) else {return reject(3)}
        let expected=CGPoint(x:frame.maxX-offset,y:frame.midY)
        let touch=sw.coordinate(withNormalizedOffset:CGVector(dx:1-offset/frame.width,dy:0.5))
        let point=touch.screenPoint
        guard SwitchGeometry34.contains(axes.local(point,in:owner),expected,frame) else {return reject(4)}
        let check=PreferenceRow8.resolve(prefs,names)
        guard check.count==1,let current=check.item,current.exists,current.frame==frame,
              current.identifier==sw.identifier,PreferenceRow8.verified(prefs,current,names),
              current.isHittable,current.isEnabled,(current.value as? String)==from else {return reject(5)}
        guard sw.exists,sw.frame==frame,sw.isEnabled,sw.isHittable,(sw.value as? String)==from,
              WindowGate.currentPane(prefs),prefs.frame==owner,window.frame==owner,
              app.state != .runningForeground,touch.screenPoint==point else {return reject(6)}
        Control8.point34(m,n,1,Int(offset.rounded()),from=="1" ? 1:0)
        touch.tap()
        Control8.point34(m,n,2,0,0)
        return true
    }
    static func fresh(_ app:XCUIApplication,_ prefs:XCUIApplication,_ names:[String])->Int {
        guard prefs.state == .runningForeground,app.state != .runningForeground else {return 6}
        let current=PreferenceRow8.resolve(prefs,names)
        if current.count==0 {return 2}
        guard current.count==1,let item=current.item else {return 4}
        guard PreferenceRow8.verified(prefs,item,names) else {return 5}
        return value(item)
    }
}
#endif

#if os(iOS) && targetEnvironment(simulator)
private extension IndependentInput8 {
    @MainActor func observeHelpSuspension(_ app:XCUIApplication,deadline:TimeInterval,slot:Int)->Bool {
        Control8.step(311,1)
        let clock=ProcessInfo.processInfo
        // No XCTest state waiter and no process query until the final six seconds.
        for sample in 1...3 {
            let quiet=deadline-Double(3-sample)*3
            while clock.systemUptime<quiet {
                let delay=max(0.0,min(0.4,quiet-clock.systemUptime))
                RunLoop.current.run(until:Date().addingTimeInterval(delay))
            }
            let state=app.state
            let left=Int((max(0,deadline-clock.systemUptime)*1000).rounded())
            Control8.life(slot,6,left,Int(state.rawValue),Control8.named(state),sample)
            if state == .runningBackgroundSuspended { return true }
            if clock.systemUptime>=deadline { break }
        }
        Control8.step(311,2)
        return false
    }

}
#endif

// Same XCTest class and exact same cycle() with separate test invocation.
// No NT1 events. UIKit-only measurements never count as product observations.
#if os(iOS) && targetEnvironment(simulator)
extension IndependentInput8 {
    @MainActor func testUIKitOnlyBackground17() {
        continueAfterFailure=false
        let device=XCUIDevice.shared
        let old=device.orientation
        let app=XCUIApplication()
        defer {
            app.terminate()
            if old.isLandscape || old.isPortrait { device.orientation=old }
        }
        device.orientation = .landscapeLeft
        app.launchArguments=["-ClassicDemo","-R8Controls","-QuietTrace16","-UIKitReference17",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","-SpeechLocalMandarin","NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        let blank=app.staticTexts["reference-screen-17"]
        guard blank.waitForExistence(timeout:14) else { XCTFail("Reference did not launch");return }
        cycle(app,observation:1)
        XCTAssertTrue(app.staticTexts["reference-screen-17"].waitForExistence(timeout:14))
        cycle(app,observation:2)
        XCTAssertTrue(app.staticTexts["reference-screen-17"].waitForExistence(timeout:14))
    }
}
#endif
