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
        let preset=area=="subtitle-controls" && (id.hasPrefix("text-interval-preset-") || id.hasPrefix("auto-interval-preset-"))
        var lastPreset:(CGRect,CGRect)?
        var trailingReads=0
        var lastViewport=CGRect.null
        var lastState=0
        repeat {
            let prior=lastPreset
            lastPreset=nil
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
            if preset {
                lastViewport=visible
                lastState = !present || rect.isEmpty ? 0 : visible.insetBy(dx:-1,dy:-1).contains(rect) ? 2 : 1
                trailingReads=max(0,trailingReads-1)
            }
            let margin:CGFloat = preset ? 1 : 2
            let clip=visible.insetBy(dx:-margin,dy:-margin)
            if present && !rect.isEmpty && clip.contains(rect) {
                if node.isHittable && node.isEnabled {
                    if preset && (prior?.0 != visible || prior?.1 != rect) {
                        if trailingReads == 0 && prior == nil { trailingReads=1 }
                        lastState=3
                        lastPreset=(visible,rect)
                        pause()
                        continue
                    }
                    return unique(app,id,line:line)
                }
                // A covered or disabled visible control cannot be repaired by
                // dragging. Wait for the actual control to become actionable.
                pause()
                continue
            }
            if present && !rect.isEmpty && rect.minY>=clip.minY && rect.maxY<=clip.maxY {
                XCTFail("horizontal clipping "+details(app,id,line:line)); return node
            }
            if preset && (drags >= 14 || ProcessInfo.processInfo.systemUptime >= deadline) {
                if trailingReads > 0 { pause(); continue }
                if attempts >= 3 { break }
            }
            guard drags<14 else { break }
            let down=present && !rect.isEmpty && rect.minY<clip.minY
            guard let motion=Motion9.scroll(in:visible,window:viewport,down:down) else {
                XCTFail("unsafe scroll "+details(app,id,line:line)); return node
            }
            let origin=app.coordinate(withNormalizedOffset:CGVector(dx:motion.x,dy:motion.start))
            var destination=motion.end
            if preset, present, !rect.isEmpty {
                // Near the edge, use the remaining distance to the middle
                // rather than crossing it and hiding the control at the top.
                let gap=Double(abs(visible.midY-rect.midY))
                let travel=max(0.0,Double(abs(motion.start-motion.end)))
                let length=min(travel,(gap+10)/max(1,Double(viewport.height)))
                destination=motion.start+CGFloat(down ? length : -length)
            }
            let end=app.coordinate(withNormalizedOffset:CGVector(dx:motion.x,dy:destination))
            origin.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.16)
            drags+=1
            if preset { trailingReads=3 }
        } while attempts<3 || drags==attempts || trailingReads>0 || ProcessInfo.processInfo.systemUptime<deadline
        if preset, let level = Int(id.split(separator:"-").last ?? ""), (1...10).contains(level) {
            let group = id.hasPrefix("text-") ? 1 : 2
            print("RECHECK preset \(group) \(level) \(drags) \(attempts) \(lastState)")
        }
        var trail=""
        if preset && !lastViewport.isEmpty && lastViewport.minY.isFinite && lastViewport.maxY.isFinite {
            trail=" bounds=\(Int(lastViewport.minY))-\(Int(lastViewport.maxY)) attempt=\(attempts)"
        }
        XCTFail("unreachable after \(drags) drags "+details(app,id,line:line)+trail)
        return app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
}

// Requires the ordinary simulator demo, without a replaced narrative or shared profile.
final class IndependentReader10:XCTestCase {
    @MainActor private func runInDemo(_ flags:[String], _ body:@MainActor (XCUIApplication) throws ->Void) rethrows {
        continueAfterFailure=false
        let a=XCUIApplication(), old=XCUIDevice.shared.orientation
        a.launchArguments=flags+["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","-SpeechLocalMandarin","NO"]
        a.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        defer {
            if a.state != .notRunning { a.terminate() }
            if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old }
        }
        a.launch()
        if flags.contains("-ClassicDemo") { Interaction9.title(a) }
        else { XCTAssertTrue(a.wait(for:.runningForeground,timeout:32)) }
        wait10("landscape",30) { a.state == .runningForeground && a.windows.firstMatch.exists &&
            a.windows.firstMatch.frame.width > a.windows.firstMatch.frame.height }
        try body(a)
    }
    @MainActor private func n(_ id:String,_ a:XCUIApplication)->XCUIElement {
        a.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func wait10(_ description:String,_ limit:TimeInterval=9,_ predicate:@MainActor ()->Bool) {
        let end=ProcessInfo.processInfo.systemUptime+limit
        repeat {
            if predicate(){ return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.08))
        } while ProcessInfo.processInfo.systemUptime<end
        XCTFail("Timed out "+description)
    }
    @MainActor private func visible(_ id:String,_ a:XCUIApplication)->Bool {
        let t=n(id,a)
        return t.exists && t.isEnabled && t.isHittable && !t.frame.isEmpty
    }
    @MainActor @discardableResult private func ready(_ id:String,_ a:XCUIApplication,_ list:String="")->XCUIElement {
        let t=Interaction9.ready(a,id,box:list,line:#line)
        if !list.isEmpty {
            let box=n(list,a)
            XCTAssertTrue(box.waitForExistence(timeout:10),list)
            wait10(id+" within "+list) { self.visible(id,a) && box.frame.insetBy(dx:-2,dy:-2).contains(t.frame) }
        } else { wait10(id,25) { self.visible(id,a) } }
        if id=="panel-done" || id=="sheet-back" {
            XCTAssertEqual(a.buttons.matching(identifier:id).count,1,id)
        } else {
            XCTAssertEqual(a.descendants(matching:.any).matching(identifier:id).count,1,id)
        }
        return t
    }
    @MainActor private func clear(_ id:String,_ a:XCUIApplication) {
        wait10("absent "+id) { !self.n(id,a).exists }
    }
    @MainActor private func shell(_ a:XCUIApplication) {
        let toggle=n("expand-dock",a)
        if !n("hide",a).exists && toggle.waitForExistence(timeout:1) && toggle.isHittable { toggle.tap() }
        ready("hide",a)
    }
    @MainActor private func center(_ a:XCUIApplication) {
        a.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
    }
    @MainActor private func forward(_ a:XCUIApplication,_ target:String) {
        for _ in 0..<18 {
            if n(target,a).waitForExistence(timeout:0.4){ return }
            wait10(target+" or advance") { self.n(target,a).exists || self.visible("next-line",a) }
            if n(target,a).exists {return}
            n("next-line",a).tap()
        }
        if n(target,a).waitForExistence(timeout:0.4) { return }; XCTFail("Unreachable "+target)
    }
    @MainActor private func card(_ a:XCUIApplication)->String {
        let e=n("ending-scene-title",a)
        wait10("ending title") {e.exists && !e.label.isEmpty}
        return e.label
    }
    @MainActor private func line10(_ a:XCUIApplication)->String {
        let v=ready("next-line",a).label
        XCTAssertTrue(v.hasPrefix("下页，") && v.count>3,"Expected a nonempty demo line")
        return v
    }
    @MainActor private func zoom10(_ a:XCUIApplication)->Int? {
        guard let s=n("desktop-sheet",a).value as? String,s.hasSuffix("%"),
              let v=Int(s.dropLast()),v>0 else {return nil}
        return v
    }

    @MainActor func testReader10RateAndHideReturnToPrompt() { NT1.begin(1); defer { NT1.end(1) }
        runInDemo(["-ClassicDemo", "-R8Views"]) { a in
            // rd10.01.01 start
            self.ready("start",a).tap()
            self.ready("next-line",a)
            // rd10.01.02 playback-rate
            self.shell(a)
            let line=self.line10(a)
            let initial=self.ready("playback-rate",a).value as? String
            XCTAssertFalse((initial ?? "").isEmpty)
            self.ready("playback-rate",a).tap()
            var changed=""
            self.wait10("new rate") { guard let v=self.n("playback-rate",a).value as? String, !v.isEmpty, v != initial else {return false}; changed=v; return true }
            self.wait10("unchanged next-line") { self.n("next-line",a).exists && self.n("next-line",a).label == line }
            // rd10.01.03 hide
            self.ready("hide",a).tap()
            self.clear("reader-menu",a)
            self.clear("playback-rate",a)
            self.clear("export-png",a)
            // rd10.01.04 @center
            self.center(a)
            self.wait10("unchanged next-line") { self.n("next-line",a).exists && self.n("next-line",a).label == line }
            self.shell(a)
            XCTAssertEqual(self.ready("playback-rate",a).value as? String,changed)
            // rd10.01.05 automatic
            self.ready("automatic",a).tap()
            self.wait10("stop at choice",35) { self.n("choice-0",a).exists && self.n("choice-1",a).exists }
            self.clear("automatic",a)
            // rd10.01.06 previous-line
            let paused="自动"
            guard self.n("choice-hide",a).exists else { XCTFail("NT1 state 106"); return }; let nt1Input106=self.ready("previous-line",a,"decision-scroll"); NT1.mark(106,"before"); nt1Input106.tap(); NT1.mark(106,"action")
            self.clear("choice-hide",a)
            self.ready("next-line",a)
            self.shell(a)
            XCTAssertEqual(self.ready("automatic",a).label,paused); guard !self.n("choice-hide",a).exists else { XCTFail("NT1 state 106"); return }; NT1.mark(106,"result")
            // rd10.01.07 next-line
            self.forward(a,"choice-1")
            // rd10.01.08 choice-1
            self.ready("choice-1",a,"decision-scroll").tap()
            self.clear("choice-0",a)
            self.ready("next-line",a)
            let tail=self.line10(a)
            self.shell(a)
            XCTAssertEqual(self.ready("automatic",a).label,paused)
            // rd10.01.09 next-line
            self.forward(a,"ending-scene-title")
            // rd10.01.10 previous-line
            let end=self.card(a)
            guard self.n("ending-scene-title",a).exists else { XCTFail("NT1 state 110"); return }; let nt1Input110=self.ready("previous-line",a,"decision-scroll"); NT1.mark(110,"before"); nt1Input110.tap(); NT1.mark(110,"action")
            self.clear("ending-scene-title",a)
            self.wait10("unchanged next-line") { self.n("next-line",a).exists && self.n("next-line",a).label == tail }
            self.clear("choice-0",a); guard !self.n("ending-scene-title",a).exists else { XCTFail("NT1 state 110"); return }; NT1.mark(110,"result")
            // rd10.01.11 next-line
            self.forward(a,"ending-scene-title")
            // rd10.01.12 ending-history
            XCTAssertEqual(self.card(a),end)
            guard !self.n("panel-done",a).exists else { XCTFail("NT1 state 112"); return }; let nt1Input112=self.ready("ending-history",a,"decision-scroll"); NT1.mark(112,"before"); nt1Input112.tap(); NT1.mark(112,"action")
            self.ready("panel-done",a); guard self.n("panel-done",a).exists else { XCTFail("NT1 state 112"); return }; NT1.mark(112,"result")
            // rd10.01.13 panel-done
            guard self.n("panel-done",a).exists else { XCTFail("NT1 state 113"); return }; let nt1Input113=self.ready("panel-done",a); NT1.mark(113,"before"); nt1Input113.tap(); NT1.mark(113,"action")
            XCTAssertEqual(self.card(a),end)
            self.clear("choice-1",a)
            self.clear("panel-done",a); guard !self.n("panel-done",a).exists else { XCTFail("NT1 state 113"); return }; NT1.mark(113,"result")
            // rd10.01.14 ending-title
            guard self.n("ending-scene-title",a).exists else { XCTFail("NT1 state 114"); return }; let nt1Input114=self.ready("ending-title",a,"decision-scroll"); NT1.mark(114,"before"); nt1Input114.tap(); NT1.mark(114,"action")
            self.ready("start",a)
            self.clear("ending-scene-title",a); guard !self.n("resume",a).exists else { XCTFail("NT1 state 114"); return }; NT1.mark(114,"result")
        }
    }


    @MainActor func testReader10GenericFirstChoiceAndDirectory() { NT1.begin(2); defer { NT1.end(2) }
        runInDemo(["-UITestDemo", "-BilingualChoices"]) { a in
            // rd10.02.01 next-line
            self.forward(a,"choice-0")
            // rd10.02.02 choice-hide
            let before=self.ready("choice-0",a,"decision-scroll").label
            guard self.n("choice-0",a).exists else { XCTFail("NT1 state 202"); return }; let nt1Input202=self.ready("choice-hide",a,"decision-scroll"); NT1.mark(202,"before"); nt1Input202.tap(); NT1.mark(202,"action")
            self.clear("choice-0",a)
            self.clear("choice-1",a)
            self.clear("choice-export",a); guard !self.n("choice-0",a).exists else { XCTFail("NT1 state 202"); return }; NT1.mark(202,"result")
            // rd10.02.03 @center
            self.center(a)
            self.wait10("unchanged choice-0") { self.n("choice-0",a).exists && self.n("choice-0",a).label == before }
            self.ready("choice-hide",a)
            // rd10.02.04 choice-0
            self.ready("choice-0",a,"decision-scroll").tap()
            self.clear("choice-0",a)
            self.ready("next-line",a)
            // rd10.02.05 next-line
            self.forward(a,"ending-scene-title")
            // rd10.02.06 choice-hide
            let end=self.card(a)
            guard self.n("ending-scene-title",a).exists else { XCTFail("NT1 state 206"); return }; let nt1Input206=self.ready("choice-hide",a,"decision-scroll"); NT1.mark(206,"before"); nt1Input206.tap(); NT1.mark(206,"action")
            self.clear("ending-history",a)
            self.clear("ending-scene-title",a)
            self.clear("choice-export",a); guard !self.n("ending-scene-title",a).exists else { XCTFail("NT1 state 206"); return }; NT1.mark(206,"result")
            // rd10.02.07 @center
            self.center(a)
            XCTAssertEqual(self.card(a),end)
            self.clear("choice-1",a)
            // rd10.02.08 ending-history
            guard !self.n("panel-done",a).exists else { XCTFail("NT1 state 208"); return }; let nt1Input208=self.ready("ending-history",a,"decision-scroll"); NT1.mark(208,"before"); nt1Input208.tap(); NT1.mark(208,"action")
            self.ready("panel-done",a)
            XCTAssertTrue(a.navigationBars["历史记录"].waitForExistence(timeout:6)); guard self.n("panel-done",a).exists else { XCTFail("NT1 state 208"); return }; NT1.mark(208,"result")
            // rd10.02.09 panel-done
            self.ready("panel-done",a).tap()
            self.clear("panel-done",a)
            XCTAssertEqual(self.card(a),end)
            // rd10.02.10 ending-directory
            guard !self.n("chapter-search",a).exists else { XCTFail("NT1 state 210"); return }; let nt1Input210=self.ready("ending-directory",a,"decision-scroll"); NT1.mark(210,"before"); nt1Input210.tap(); NT1.mark(210,"action")
            self.ready("chapter-search",a)
            self.ready("panel-done",a); guard self.n("chapter-search",a).exists else { XCTFail("NT1 state 210"); return }; NT1.mark(210,"result")
            // rd10.02.11 panel-done
            guard self.n("chapter-search",a).exists else { XCTFail("NT1 state 211"); return }; let nt1Input211=self.ready("panel-done",a); NT1.mark(211,"before"); nt1Input211.tap(); NT1.mark(211,"action")
            self.clear("chapter-search",a)
            XCTAssertEqual(self.card(a),end); guard !self.n("chapter-search",a).exists else { XCTFail("NT1 state 211"); return }; NT1.mark(211,"result")
            // rd10.02.12 ending-title
            guard self.n("ending-history",a).exists else { XCTFail("NT1 state 212"); return }; let nt1Input212=self.ready("ending-title",a,"decision-scroll"); NT1.mark(212,"before"); nt1Input212.tap(); NT1.mark(212,"action")
            self.ready("start",a)
            self.clear("ending-history",a); guard !self.n("resume",a).exists else { XCTFail("NT1 state 212"); return }; NT1.mark(212,"result")
        }
    }


    @MainActor func testReader10HelpTextZoomAndFreshVisit() {
        runInDemo(["-ClassicDemo", "-R8Views", "-R10Wide"]) { a in
            // rd10.03.01 start
            self.ready("start",a).tap()
            self.ready("next-line",a)
            // rd10.03.02 reader-menu
            let line=self.line10(a)
            self.ready("reader-menu",a).tap()
            self.ready("menu-tab-3",a)
            // rd10.03.03 menu-tab-3
            self.ready("menu-tab-3",a).tap()
            self.wait10("selected tab") { self.n("menu-tab-3",a).isSelected }
            // rd10.03.04 menu-help
            self.ready("menu-help",a,"menu-actions").tap()
            self.ready("help-original",a)
            // rd10.03.05 help-original
            self.ready("help-original",a).tap()
            self.ready("original-help-text",a)
            XCTAssertTrue(self.n("original-help-label",a).waitForExistence(timeout:8))
            self.ready("desktop-sheet",a)
            self.wait10("initial zoom") { self.zoom10(a)==100 }
            // rd10.03.06 desktop-sheet
            self.ready("desktop-sheet",a).doubleTap()
            self.wait10("magnification") { (self.zoom10(a) ?? 0)>100 }
            var stableZoom=0
            self.wait10("settled magnification") {
                guard let zoom=self.zoom10(a),zoom>100 else { return false }
                defer { stableZoom=zoom }
                return stableZoom==zoom
            }
            // rd10.03.07 original-help-text
            self.ready("original-help-text",a).tap()
            self.clear("original-help-label",a)
            self.ready("original-help-back",a)
            self.wait10("retained magnification") { self.zoom10(a)==stableZoom }
            // rd10.03.08 original-help-hide
            self.ready("original-help-hide",a).tap()
            self.clear("original-help-back",a)
            self.clear("original-help-text",a)
            self.ready("desktop-sheet",a)
            self.wait10("retained magnification") { self.zoom10(a)==stableZoom }
            // rd10.03.09 desktop-sheet
            self.ready("desktop-sheet",a).tap()
            self.ready("original-help-back",a)
            self.clear("original-help-label",a)
            self.wait10("retained magnification") { self.zoom10(a)==stableZoom }
            // rd10.03.10 original-help-back
            self.ready("original-help-back",a).tap()
            self.clear("desktop-sheet",a)
            self.ready("help-original",a)
            // rd10.03.11 help-original
            self.ready("help-original",a).tap()
            XCTAssertTrue(self.n("original-help-label",a).waitForExistence(timeout:8))
            self.wait10("new visit") { self.zoom10(a)==100 }
            // rd10.03.12 original-help-back
            self.ready("original-help-back",a).tap()
            self.ready("help-done",a)
            // rd10.03.13 help-done
            self.ready("help-done",a).tap()
            XCTAssertTrue(self.ready("menu-tab-3",a).isSelected)
            // rd10.03.14 panel-done
            self.ready("panel-done",a,"menu-actions").tap()
            self.wait10("unchanged next-line") { self.n("next-line",a).exists && self.n("next-line",a).label == line }
        }
    }
}

// The controller verifies every line against the reviewed plan and real XCTest span.
@MainActor private enum SM1 {
    private static var token: UInt64 = 0
    private static var method = 0
    private static var site = 0
    private static var expected = ""
    private static var fired = false
    private static var selection = false
    private static func record(_ phase: String) {
        _ = fflush(nil)
        FileHandle.standardOutput.write(Data("SM1 \(token) \(method) \(site) \(phase)\n".utf8))
    }
    static func open(_ id: Int) {
        precondition(token == 0 && site == 0)
        token = UInt64.random(in: 1000000000000000...9999999999999999)
        method = id
        record("begin")
    }
    static func arm(_ code: Int, _ key: String, select: Bool = false) {
        precondition(token != 0 && site == 0 && !fired && code > 0)
        site = code
        expected = key
        selection = select
    }
    static func press(_ e: XCUIElement, _ key: String) {
        guard site != 0 else { e.tap(); return }
        guard !fired && expected == key && e.exists && e.isEnabled && e.isHittable else {
            XCTFail("SM1 wrong target \(site)")
            return
        }
        let held = selection && e.isSelected
        fired = true
        record(held ? "held" : "before")
        e.tap()
        record("action")
    }
    static func checked() {
        guard site > 0 && fired else { XCTFail("SM1 absent action \(site)"); return }
        record("result")
        site = 0
        fired = false
        expected = ""
        selection = false
    }
    static func close(recordEnd: Bool = true) {
        if recordEnd && site == 0 && !fired { record("end") }
        site = 0
        fired = false
        token = 0
        method = 0
        expected = ""
        selection = false
    }
}

final class IndependentSettings10: XCTestCase {
    @MainActor private func probe(_ flags:[String], direction:UIDeviceOrientation,
                                  run:@MainActor (XCUIApplication)->Void) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        let before = device.orientation
        defer {
            if app.state != .notRunning { app.terminate() }
            if before.isPortrait || before.isLandscape { device.orientation = before }
        }
        app.launchArguments = ["-ClassicDemo","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN",
                               "-SpeechLocalMandarin","NO"] + flags
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        SM1.point(598); device.orientation = direction
        SM1.point(599); app.launch()
        SM1.point(600); run(app)
    }

    @MainActor private func poll(_ label:String, seconds:Double = 10,
                                 check:@MainActor ()->Bool) {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if check() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.07))
        } while ProcessInfo.processInfo.systemUptime < end
        XCTFail(label)
    }
    @MainActor private func node(_ a:XCUIApplication,_ id:String)->XCUIElement {
        a.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor @discardableResult private func ready(_ a:XCUIApplication,_ id:String)->XCUIElement {
        let e = node(a,id)
        poll(id) { e.exists && e.isEnabled && e.isHittable && !e.frame.isEmpty }
        XCTAssertEqual(a.descendants(matching:.any).matching(identifier:id).count,1,id)
        return e
    }
    @MainActor private func tap(_ a:XCUIApplication,_ id:String) { SM1.press(ready(a,id),id) }
    @MainActor private func absent(_ a:XCUIApplication,_ id:String) {
        poll(id) { !self.node(a,id).exists }
    }
    @MainActor private func rail(_ a:XCUIApplication,_ id:String,_ box:String)->XCUIElement {
        let area=node(a,box)
        XCTAssertTrue(area.waitForExistence(timeout:12))
        let e=Interaction9.ready(a,id,box:box,line:#line)
        XCTAssertTrue(area.frame.insetBy(dx:-1,dy:-1).contains(e.frame),id)
        return ready(a,id)
    }

    @MainActor private func enterSettings(_ a:XCUIApplication, stable:Bool, third:Bool) {
        let query=a.buttons.matching(identifier:"settings")
        var prior:CGRect?
        var consecutive=0
        let began=ProcessInfo.processInfo.systemUptime
        poll("cold settings target",seconds:35) {
            guard a.state == .runningForeground, query.count == 1,
                  query.firstMatch.isEnabled,query.firstMatch.isHittable else {
                prior=nil; consecutive=0; return false
            }
            if !stable {return true}
            let window=a.windows.containing(.button,identifier:"settings").firstMatch, button=query.firstMatch
            guard window.exists, window.frame.width > window.frame.height,
                  !button.frame.isEmpty, window.frame.contains(button.frame),
                  a.buttons.matching(identifier:"start").count == 1,
                  self.node(a,"start").isHittable else {
                prior=nil; consecutive=0; return false
            }
            consecutive = prior == button.frame ? consecutive+1 : 1
            prior=button.frame
            return consecutive >= 3
        }
        let ms=Int((ProcessInfo.processInfo.systemUptime-began)*1000)
        print("input10 stable=\(stable) third=\(third) readyMilliseconds=\(ms)")
        query.firstMatch.tap()
        XCTAssertTrue(ready(a,"settings-tab-0").isSelected)
        ready(a,"panel-done")
        absent(a,"reader-menu")
        if third { XCTAssertTrue(ready(a,"third-settings-page-0").isSelected) }
        else { absent(a,"third-settings-page-0") }
    }

    @MainActor private func back(_ a:XCUIApplication) {
        tap(a,"panel-done")
        ready(a,"settings")
        ready(a,"start")
        absent(a,"settings-tab-0")
    }
    @MainActor private func restart(_ a:XCUIApplication) {
        SM1.point(672); XCUIDevice.shared.press(.home)
        poll("background",seconds:30) { a.state == .runningBackground || a.state == .runningBackgroundSuspended }
        a.terminate()
        SM1.point(675); XCTAssertTrue(a.wait(for:.notRunning,timeout:14))
        XCTAssertEqual(a.state,.notRunning)
        SM1.point(677); a.launch()
    }
    @MainActor private func page(_ a:XCUIApplication,_ n:Int,_ tab:Int) {
        let key="third-settings-page-\(n)"
        tap(a,key)
        poll("selected page") {
            (0..<3).allSatisfy { i in
                let e=self.node(a,"third-settings-page-\(i)")
                return e.exists && e.isSelected == (n == i)
            }
        }
        XCTAssertTrue(ready(a,"settings-tab-\(tab)").isSelected)
        let sections=[[0,3],[1,2,4],[5,6]]
        for i in 0..<7 where !sections[n].contains(i) { absent(a,"settings-tab-\(i)") }
    }
    @MainActor private func tab(_ a:XCUIApplication,_ n:Int) {
        let key="settings-tab-\(n)"
        tap(a,key)
        poll("tab") {self.node(a,key).isSelected}
    }
    @MainActor private func preset(_ a:XCUIApplication,_ prefix:String,_ level:Int,_ expected:String,
                                   apply:Bool=true,nt1:Int=0) {
        let k=prefix+"-preset-"+String(level)
        let b=rail(a,k,"subtitle-controls")
        if apply { let matched=b.isSelected; NT1.mark(nt1,matched ? "held":"before"); b.tap(); NT1.mark(nt1,"action") }
        poll(k) { b.exists && b.isSelected }
        // One AX read per observation. Never reuse a result across a tap or a page change.
        let keys = (1...10).map { prefix+"-preset-"+String($0) }
        @MainActor func presetStates() -> [String:[Bool]]? {
            guard let root = try? a.snapshot() else { return nil }
            let wanted = Set(keys)
            var states = [String:[Bool]]()
            var visited = 0
            @MainActor func visit(_ item:any XCUIElementSnapshot, _ depth:Int) -> Bool {
                guard depth < 96, visited < 4096 else { return false }
                visited += 1
                let id = item.identifier
                if wanted.contains(id) { states[id, default:[]].append(item.isSelected) }
                for child in item.children {
                    if !visit(child, depth+1) { return false }
                }
                return true
            }
            guard visit(root, 0), states.count == wanted.count else { return nil }
            return states
        }
        if let states = presetStates() {
            for key in keys {
                let matches = states[key] ?? []
                XCTAssertEqual(matches.count, 1, key)
                if key == k { XCTAssertTrue(matches.first == true, key) }
                else { XCTAssertFalse(matches.contains(true), key) }
            }
        } else {
            for other in 1...10 where other != level {
                let button=node(a,prefix+"-preset-"+String(other))
                if button.exists { XCTAssertFalse(button.isSelected) }
            }
        }
        let heading=prefix+"-value"
        let indicator=node(a,heading)
        XCTAssertTrue(indicator.waitForExistence(timeout:6))
        poll(heading) { indicator.exists && indicator.label == expected }; NT1.mark(nt1,"result")
    }
    @MainActor private func flip(_ a:XCUIApplication,_ k:String,_ box:String) {
        let b=rail(a,k,box)
        let old=b.isSelected, caption=b.value as? String
        XCTAssertFalse((caption ?? "").isEmpty)
        SM1.press(b,k)
        poll(k) { b.exists && b.isSelected != old && !(b.value as? String ?? "").isEmpty && b.value as? String != caption }
    }
    @MainActor private func menu(_ a:XCUIApplication) {
        tap(a,"reader-menu")
        tap(a,"menu-tab-3")
        XCTAssertTrue(ready(a,"menu-tab-3").isSelected)
    }
    @MainActor private func item(_ a:XCUIApplication,_ id:String)->XCUIElement {
        rail(a,id,"menu-actions")
    }

    @MainActor func testColdSettingsFirstHit() {
        probe([], direction:.landscapeLeft) { a in
            enterSettings(a, stable:false, third:false)
            back(a)
            enterSettings(a, stable:true, third:false)
            back(a)
        }
    }
    @MainActor func testColdSettingsStable() {
        probe([], direction:.landscapeLeft) { a in
            enterSettings(a, stable:true, third:false)
            back(a)
            enterSettings(a, stable:true, third:false)
            back(a)
        }
    }
    @MainActor func testThirdColdSettingsPagesAndExitCancellation() {
        SM1.open(6, owner: self); defer { SM1.close() }
        probe(["-ThirdNavigation"], direction:.landscapeRight) { a in
            SM1.point(776); enterSettings(a, stable:false, third:true)
        SM1.point(777); SM1.arm(602,"settings-tab-3",select:true)
            tab(a,3)
        poll("SM1 tab") { self.node(a,"tuning-stop").exists }
        SM1.checked()
        SM1.point(781); SM1.arm(603,"third-settings-page-0",select:true)
            page(a,0,3)
        SM1.checked()
        SM1.point(784); SM1.arm(604,"third-settings-page-2",select:true)
            page(a,2,5)
        SM1.checked()
        SM1.point(787); SM1.arm(605,"settings-tab-6",select:true)
            tab(a,6)
        poll("SM1 tab") { self.node(a,"confirmation-controls").exists }
        SM1.checked()
        SM1.point(791); SM1.arm(606,"third-settings-page-2",select:true)
            page(a,2,6)
        SM1.checked()
        SM1.point(794); SM1.arm(607,"third-settings-page-1",select:true)
            page(a,1,1)
        SM1.checked()
        SM1.point(797); SM1.arm(608,"settings-tab-4",select:true)
            tab(a,4)
        poll("SM1 tab") { self.node(a,"visual-controls").exists }
        SM1.checked()
        SM1.point(801); SM1.arm(609,"third-settings-page-1",select:true)
            page(a,1,4)
        SM1.checked()
        SM1.point(804); SM1.arm(610,"third-settings-page-0",select:true)
            page(a,0,0)
        SM1.checked()
            SM1.point(807); back(a)
            SM1.point(808); tap(a,"exit"); ready(a,"cancel"); ready(a,"confirm")
            SM1.point(809); tap(a,"cancel"); absent(a,"confirm"); ready(a,"settings")
            SM1.point(810); enterSettings(a, stable:true, third:true)
            SM1.point(811); back(a)
        }
    }
    @MainActor func testThirdTwentyPresetsRestoreWithoutCrossTalk() { NT1.begin(7); defer { NT1.end(7) }
        probe(["-ThirdNavigation"], direction:.landscapeLeft) { a in
            enterSettings(a, stable:true, third:true)
            page(a,1,1)
            preset(a,"text-interval",1,"原作 1 档",apply:true,nt1:703)
            preset(a,"text-interval",2,"原作 2 档",apply:true,nt1:704)
            preset(a,"text-interval",3,"原作 3 档",apply:true,nt1:705)
            preset(a,"text-interval",4,"原作 4 档",apply:true,nt1:706)
            preset(a,"text-interval",5,"原作 5 档",apply:true,nt1:707)
            preset(a,"text-interval",6,"原作 6 档",apply:true,nt1:708)
            preset(a,"text-interval",7,"原作 7 档",apply:true,nt1:709)
            preset(a,"text-interval",8,"原作 8 档",apply:true,nt1:710)
            preset(a,"text-interval",9,"原作 9 档",apply:true,nt1:711)
            preset(a,"text-interval",10,"10 档 · 立即",apply:true,nt1:712)
            preset(a,"auto-interval",10,"立即",apply:true,nt1:713)
            preset(a,"auto-interval",9,"500 ms",apply:true,nt1:714)
            preset(a,"auto-interval",8,"750 ms",apply:true,nt1:715)
            preset(a,"auto-interval",7,"1000 ms",apply:true,nt1:716)
            preset(a,"auto-interval",6,"1250 ms",apply:true,nt1:717)
            preset(a,"auto-interval",5,"1500 ms",apply:true,nt1:718)
            preset(a,"auto-interval",4,"1750 ms",apply:true,nt1:719)
            preset(a,"auto-interval",3,"2000 ms",apply:true,nt1:720)
            preset(a,"auto-interval",2,"2500 ms",apply:true,nt1:721)
            preset(a,"auto-interval",1,"3000 ms",apply:true,nt1:722)
            preset(a,"auto-interval",1,"3000 ms",apply:true,nt1:723)
            preset(a,"text-interval",10,"10 档 · 立即",apply:false)
            preset(a,"text-interval",2,"原作 2 档",apply:true,nt1:725)
            preset(a,"auto-interval",4,"1750 ms",apply:true,nt1:726)
            page(a,2,5)
            page(a,1,1)
            preset(a,"text-interval",2,"原作 2 档",apply:false)
            preset(a,"auto-interval",4,"1750 ms",apply:false)
            back(a)
            restart(a)
            enterSettings(a, stable:true, third:true)
            page(a,1,1)
            preset(a,"text-interval",2,"原作 2 档",apply:false)
            preset(a,"auto-interval",4,"1750 ms",apply:false)
            back(a)
        }
    }
    @MainActor func testThirdFeatureGatesPersistAndQuickPromptsStayIndependent() {
        SM1.open(8, owner: self); defer { SM1.close() }
        probe(["-ThirdNavigation"], direction:.landscapeLeft) { a in
            var values=[String:Bool]()
            SM1.point(859); enterSettings(a, stable:true, third:true)
        SM1.point(860); SM1.arm(802,"third-settings-page-1",select:true)
            page(a,1,1)
        SM1.checked()
        SM1.point(863); SM1.arm(803,"settings-tab-2",select:true)
            tab(a,2)
        poll("SM1 tab") { self.node(a,"touch-controls").exists }
        SM1.checked()
            values["highlightReadText"]=rail(a,"setting-option-highlightReadText","touch-controls").isSelected
        SM1.point(868); SM1.arm(805,"setting-option-highlightReadText")
            flip(a,"setting-option-highlightReadText","touch-controls")
        SM1.checked()
            values["resumeAutomatic"]=rail(a,"setting-option-resumeAutomatic","touch-controls").isSelected
        SM1.point(872); SM1.arm(807,"setting-option-resumeAutomatic")
            flip(a,"setting-option-resumeAutomatic","touch-controls")
        SM1.checked()
            values["resumeSkip"]=rail(a,"setting-option-resumeSkip","touch-controls").isSelected
        SM1.point(876); SM1.arm(809,"setting-option-resumeSkip")
            flip(a,"setting-option-resumeSkip","touch-controls")
        SM1.checked()
        SM1.point(879); SM1.arm(810,"settings-tab-4",select:true)
            tab(a,4)
        poll("SM1 tab") { self.node(a,"visual-controls").exists }
        SM1.checked()
            values["fades"]=rail(a,"setting-option-fades","visual-controls").isSelected
        SM1.point(884); SM1.arm(812,"setting-option-fades")
            flip(a,"setting-option-fades","visual-controls")
        SM1.checked()
        SM1.point(887); SM1.arm(813,"third-settings-page-2",select:true)
            page(a,2,5)
        SM1.checked()
        SM1.point(890); SM1.arm(814,"settings-tab-6",select:true)
            tab(a,6)
        poll("SM1 tab") { self.node(a,"confirmation-controls").exists }
        SM1.checked()
            values["quickSave"]=rail(a,"setting-option-quickSave","confirmation-controls").isSelected
        SM1.point(895); SM1.arm(816,"setting-option-quickSave")
            flip(a,"setting-option-quickSave","confirmation-controls")
            XCTAssertTrue(rail(a,"confirm-option-save","confirmation-controls").isSelected)
        SM1.checked()
            values["quickLoad"]=rail(a,"setting-option-quickLoad","confirmation-controls").isSelected
        SM1.point(900); SM1.arm(819,"setting-option-quickLoad")
            flip(a,"setting-option-quickLoad","confirmation-controls")
            XCTAssertTrue(rail(a,"confirm-option-load","confirmation-controls").isSelected)
        SM1.checked()
            SM1.point(904); back(a)
            SM1.point(905); restart(a)
            SM1.point(906); enterSettings(a, stable:true, third:true)
        SM1.point(907); SM1.arm(824,"third-settings-page-1",select:true)
            page(a,1,1)
        SM1.checked()
        SM1.point(910); SM1.arm(825,"settings-tab-2",select:true)
            tab(a,2)
        poll("SM1 tab") { self.node(a,"touch-controls").exists }
        SM1.checked()
            XCTAssertNotEqual(rail(a,"setting-option-highlightReadText","touch-controls").isSelected,values["highlightReadText"])
        SM1.point(915); SM1.arm(827,"setting-option-highlightReadText")
            flip(a,"setting-option-highlightReadText","touch-controls")
        SM1.checked()
            XCTAssertEqual(node(a,"setting-option-highlightReadText").isSelected,values["highlightReadText"])
            XCTAssertNotEqual(rail(a,"setting-option-resumeAutomatic","touch-controls").isSelected,values["resumeAutomatic"])
        SM1.point(920); SM1.arm(830,"setting-option-resumeAutomatic")
            flip(a,"setting-option-resumeAutomatic","touch-controls")
        SM1.checked()
            XCTAssertEqual(node(a,"setting-option-resumeAutomatic").isSelected,values["resumeAutomatic"])
            XCTAssertNotEqual(rail(a,"setting-option-resumeSkip","touch-controls").isSelected,values["resumeSkip"])
        SM1.point(925); SM1.arm(833,"setting-option-resumeSkip")
            flip(a,"setting-option-resumeSkip","touch-controls")
        SM1.checked()
            XCTAssertEqual(node(a,"setting-option-resumeSkip").isSelected,values["resumeSkip"])
        SM1.point(929); SM1.arm(835,"settings-tab-4",select:true)
            tab(a,4)
        poll("SM1 tab") { self.node(a,"visual-controls").exists }
        SM1.checked()
            XCTAssertNotEqual(rail(a,"setting-option-fades","visual-controls").isSelected,values["fades"])
        SM1.point(934); SM1.arm(837,"setting-option-fades")
            flip(a,"setting-option-fades","visual-controls")
        SM1.checked()
            XCTAssertEqual(node(a,"setting-option-fades").isSelected,values["fades"])
        SM1.point(938); SM1.arm(839,"third-settings-page-2",select:true)
            page(a,2,5)
        SM1.checked()
        SM1.point(941); SM1.arm(840,"settings-tab-6",select:true)
            tab(a,6)
        poll("SM1 tab") { self.node(a,"confirmation-controls").exists }
        SM1.checked()
            XCTAssertNotEqual(rail(a,"setting-option-quickSave","confirmation-controls").isSelected,values["quickSave"])
        SM1.point(946); SM1.arm(842,"setting-option-quickSave")
            flip(a,"setting-option-quickSave","confirmation-controls")
        SM1.checked()
            XCTAssertEqual(node(a,"setting-option-quickSave").isSelected,values["quickSave"])
            XCTAssertTrue(rail(a,"confirm-option-save","confirmation-controls").isSelected)
            XCTAssertNotEqual(rail(a,"setting-option-quickLoad","confirmation-controls").isSelected,values["quickLoad"])
        SM1.point(952); SM1.arm(846,"setting-option-quickLoad")
            flip(a,"setting-option-quickLoad","confirmation-controls")
        SM1.checked()
            XCTAssertEqual(node(a,"setting-option-quickLoad").isSelected,values["quickLoad"])
            XCTAssertTrue(rail(a,"confirm-option-load","confirmation-controls").isSelected)
            SM1.point(957); back(a)
        }
    }
    @MainActor private func dragBorder(_ a:XCUIApplication,_ slider:XCUIElement,_ target:CGFloat) {
        let level=node(a,"live-opacity-border-value")
        let plate=node(a,"live-opacity-plate-value")
        let buttons=node(a,"live-opacity-buttons-value")
        XCTAssertTrue(level.waitForExistence(timeout:8))
        XCTAssertEqual(level.label,"200/255")
        XCTAssertEqual(slider.elementType,.slider)
        let oldPlate=plate.label,oldButtons=buttons.label
        guard slider.isHittable,slider.isEnabled,a.frame.contains(slider.frame),
              let x=Motion9.thumb(200.0/255,width:slider.frame.width),
              let y=Motion9.thumb(target,width:slider.frame.width) else {
            XCTFail("Opacity thumb is inaccessible")
            return
        }
        let start=slider.coordinate(withNormalizedOffset:CGVector(dx:x,dy:0.5))
        let finish=slider.coordinate(withNormalizedOffset:CGVector(dx:y,dy:0.5))
        start.press(forDuration:0.12,thenDragTo:finish,withVelocity:.slow,thenHoldForDuration:0.2)
        poll("visible opacity follows thumb") {
            guard level.exists,level.label.hasSuffix("/255"),let n=Int(level.label.dropLast(4)) else {return false}
            return abs(CGFloat(n)/255-target)<0.1
        }
        XCTAssertEqual(plate.label,oldPlate)
        XCTAssertEqual(buttons.label,oldButtons)
    }

    @MainActor func testCutinAndTextPlacementResetOnlyCurrentLayer() {
        probe(["-R8Views"], direction:.landscapeLeft) { a in
            Interaction9.title(a)
            tap(a,"start"); let initial=ready(a,"next-line").label; XCTAssertGreaterThan(initial.count,3)
            tap(a,"reader-menu"); ready(a,"menu-tab-3")
            tap(a,"menu-tab-3"); XCTAssertTrue(ready(a,"menu-tab-3").isSelected)
            rail(a,"menu-cutin","menu-actions").tap(); poll("cutin") { self.node(a,"menu-cutin").value as? String == "关" }
            rail(a,"menu-cutin","menu-actions").tap(); poll("cutin") { self.node(a,"menu-cutin").value as? String == "开" }
            let placement0=item(a,"text-placement").label; item(a,"text-placement").tap(); XCTAssertEqual(ready(a,"next-line").label,initial)
            tap(a,"reader-menu"); ready(a,"menu-tab-3")
            tap(a,"menu-tab-3"); XCTAssertTrue(ready(a,"menu-tab-3").isSelected)
            rail(a,"live-opacity","menu-actions").tap(); let slider0=ready(a,"live-opacity-border")
            dragBorder(a,slider0,0.22); poll("adjust") { let n=self.node(a,"live-opacity-border-value"); return n.exists && !n.label.isEmpty && n.label != "200/255" }
            tap(a,"live-opacity-reset"); poll("reset") { self.node(a,"live-opacity-border-value").label == "200/255" }
            dragBorder(a,slider0,0.5)
            let saved=node(a,"live-opacity-border-value").label
            tap(a,"live-opacity-back"); XCTAssertTrue(ready(a,"menu-tab-3").isSelected)
            rail(a,"panel-done","menu-actions").tap(); XCTAssertEqual(ready(a,"next-line").label,initial)
            tap(a,"reader-menu"); ready(a,"menu-tab-3")
            tap(a,"menu-tab-3"); XCTAssertTrue(ready(a,"menu-tab-3").isSelected)
            let placement1=item(a,"text-placement").label; item(a,"text-placement").tap(); XCTAssertEqual(ready(a,"next-line").label,initial)
            XCTAssertNotEqual(placement0,placement1)
            tap(a,"reader-menu"); ready(a,"menu-tab-3")
            tap(a,"menu-tab-3"); XCTAssertTrue(ready(a,"menu-tab-3").isSelected)
            rail(a,"live-opacity","menu-actions").tap(); let slider1=ready(a,"live-opacity-border")
            dragBorder(a,slider1,0.22); poll("adjust") { let n=self.node(a,"live-opacity-border-value"); return n.exists && !n.label.isEmpty && n.label != "200/255" }
            tap(a,"live-opacity-reset"); poll("reset") { self.node(a,"live-opacity-border-value").label == "200/255" }
            tap(a,"live-opacity-back"); XCTAssertTrue(ready(a,"menu-tab-3").isSelected)
            rail(a,"panel-done","menu-actions").tap(); XCTAssertEqual(ready(a,"next-line").label,initial)
            // Resetting the second layout must not reset the first.
            menu(a)
            XCTAssertEqual(item(a,"text-placement").label,placement0)
            item(a,"text-placement").tap()
            XCTAssertEqual(ready(a,"next-line").label,initial)
            menu(a)
            item(a,"live-opacity").tap()
            ready(a,"live-opacity-border")
            poll("first layout retained") { self.node(a,"live-opacity-border-value").label==saved }
            tap(a,"live-opacity-reset")
            poll("reset first layout") { self.node(a,"live-opacity-border-value").label=="200/255" }
            tap(a,"live-opacity-back")
            item(a,"panel-done").tap()
            XCTAssertEqual(ready(a,"next-line").label,initial)
        }
    }
    @MainActor private func fontWindow(_ a:XCUIApplication,_ visit:Int) {
        print("RECHECK font \(visit)")
        let deadline=ProcessInfo.processInfo.systemUptime+10
        repeat {
            let e=node(a,"font-thumb")
            if e.exists && e.isEnabled && e.isHittable && !e.frame.isEmpty {
                XCTAssertEqual(a.descendants(matching:.any).matching(identifier:"font-thumb").count,1,"font-thumb")
                return
            }
            RunLoop.current.run(until:Date().addingTimeInterval(0.07))
        } while ProcessInfo.processInfo.systemUptime<deadline
        let thumb=node(a,"font-thumb")
        let list=node(a,"font-list")
        let ids=["font-back","font-loading","font-empty","font-list","font-thumb"]
        let bits=ids.map{ node(a,$0).exists ? "1":"0" }.joined()
        let faces=a.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "local-font-")).count
        let height=list.exists ? Int(list.frame.height.rounded()):0
        let active=thumb.exists && thumb.isEnabled
        XCTFail("font-thumb visit \(visit) state \(bits) rows \(faces) height \(height) enabled \(active)")
    }
    @MainActor func testFontScrollThumbSelectionAndDefault() {
        var fit=0
        @MainActor func visit(_ a:XCUIApplication, constrained:Bool) {
            enterSettings(a, stable:true, third:false)
            tab(a,1)
            rail(a,"font-installed","subtitle-controls").tap()
            let panel=node(a,"font-list")
            guard panel.waitForExistence(timeout:15) else { XCTFail("font-list not loaded");return }
            let rowsQuery=a.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "local-font-"))
            let total=(panel.value as? String).flatMap { Int($0.filter { $0.isNumber }) }
            guard let count=total,count>0 else { XCTFail("No font count");return }
            if !constrained && !node(a,"font-thumb").exists {
                let bounds=panel.frame
                guard count>=3 && count<=6 && abs(bounds.height-CGFloat(count)*44)<1.01,
                      rowsQuery.count==count, rowsQuery.allElementsBoundByIndex.allSatisfy({ row in
                         row.exists && row.isHittable && row.isEnabled &&
                         bounds.insetBy(dx:-1,dy:-1).contains(row.frame)
                      }) else { XCTFail("font list or thumb missing \(count)");return }
                fit=count
                tap(a,"font-back")
                absent(a,"font-list")
                XCTAssertTrue(ready(a,"settings-tab-1").isSelected)
                back(a)
                return
            }
            if constrained {
                XCTAssertEqual(count,fit)
                XCTAssertEqual(panel.frame.height,88,accuracy:1)
            }
            fontWindow(a,1)
            let thumb=ready(a,"font-thumb"), list=node(a,"font-list")
            let baseline=thumb.value as? String; XCTAssertFalse((baseline ?? "").isEmpty); guard thumb.exists, let baseline, !baseline.isEmpty else { XCTFail("font-baseline-unavailable"); return }
            guard let path=Motion9.scroll(in:list.frame,window:a.frame,down:false) else {
                XCTFail("Font list is not scrollable")
                return
            }
            let area=list.frame
            XCTAssertTrue(a.frame.insetBy(dx:-1,dy:-1).contains(area))
            guard area.width>24,area.height>=87,path.start>path.end else {
                XCTFail("Font list is not scrollable")
                return
            }
            let inset=min(16.0/area.height,0.14)
            let from=list.coordinate(withNormalizedOffset:CGVector(dx:0.50,dy:1-inset))
            let to=list.coordinate(withNormalizedOffset:CGVector(dx:0.50,dy:inset))
            // Follow a stable identity. Index zero can be rebound after a lazy row is evicted.
            let anchor=rowsQuery.allElementsBoundByIndex.last { $0.isHittable && area.contains($0.frame) }
            let anchorID=anchor?.identifier
            let y0=anchor?.frame.minY
            from.press(forDuration:0.08,thenDragTo:to,withVelocity:.slow,thenHoldForDuration:0.18)
            let dy:Int
            let identified=anchorID.map { a.buttons.matching(identifier:$0) }
            if let matches=identified, matches.count == 1, let y0, y0.isFinite {
                let rect=matches.firstMatch.frame
                dy = rect.isEmpty || !rect.minY.isFinite ? -999 : Int((y0-rect.minY).rounded())
            } else {dy = -999}
            print("RECHECK fontShift \(Int(area.height.rounded())) \(count) \(dy)")
            let note="list moved height=\(Int(area.height)) rows=\(count) shift=\(dy)"
            var moved:String?; poll(note) { guard thumb.exists, let value=thumb.value as? String, !value.isEmpty, value != baseline else { return false }; moved=value; return true }; guard let moved, moved != baseline else { XCTFail("font-move-unavailable"); return }
            let bottom=thumb.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.88)); let top=thumb.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.01)); bottom.press(forDuration:0.15,thenDragTo:top,withVelocity:.slow,thenHoldForDuration:0.18); poll("return top") { guard thumb.exists, let value=thumb.value as? String else { return false }; return value == baseline && value != moved }
            let rows=a.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "local-font-")); guard let font=rows.allElementsBoundByIndex.first(where:{ $0.isHittable && list.frame.contains($0.frame) }) else { XCTFail("no local row"); return }; let fontID=font.identifier; font.tap(); absent(a,"font-back"); ready(a,"settings-tab-1")
            rail(a,"font-installed","subtitle-controls").tap(); fontWindow(a,2)
            XCTAssertTrue(ready(a,fontID).isSelected); ready(a,"font-default")
            tap(a,"font-default"); absent(a,"font-back"); ready(a,"settings-tab-1")
            rail(a,"font-installed","subtitle-controls").tap(); fontWindow(a,3)
            let restored=node(a,"font-default"); XCTAssertTrue(restored.exists && !restored.isEnabled)
            tap(a,"font-back"); XCTAssertTrue(ready(a,"settings-tab-1").isSelected)
            back(a)
        }
        probe([],direction:.landscapeLeft) { a in visit(a,constrained:false) }
        if fit>0 { probe(["-TestCompactFontViewport"],direction:.landscapeLeft) { a in visit(a,constrained:true) } }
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

// XCTest can abort a method without unwinding a Swift defer. Never count
// teardown as a finished observation or let a stale teardown clear a new one.
private extension SM1 {
    static func open(_ id: Int, owner: XCTestCase) {
        open(id)
        let visit = token
        owner.addTeardownBlock {
            await MainActor.run {
                if token == visit { close(recordEnd: false) }
            }
        }
    }
}

private extension SM1 {
    static func point(_ line: Int) {
        guard method == 6 || method == 8 else { return }
        FileHandle.standardOutput.write(Data("RP10 \(method) \(line)\n".utf8))
    }
}
#endif
