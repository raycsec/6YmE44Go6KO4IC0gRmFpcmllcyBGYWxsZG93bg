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
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let old = device.orientation
        let app = XCUIApplication()
        defer {
            app.terminate()
            if old.isLandscape || old.isPortrait { device.orientation = old }
        }
        device.orientation = .landscapeLeft
        app.launchArguments = ["-ClassicDemo","-R8Controls","-AppleLanguages","(zh-Hans)",
                               "-AppleLocale","zh_CN","-SpeechLocalMandarin","NO"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launch()
        Interaction9.title(app)
        run(app)
    }

    @MainActor private func node(_ app:XCUIApplication, _ id:String) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }

    @MainActor private func until(_ reason:String, _ check:@MainActor ()->Bool) {
        let limit = ProcessInfo.processInfo.systemUptime + (reason=="background" ? 30 : 16)
        repeat {
            if check() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.1))
        } while ProcessInfo.processInfo.systemUptime < limit
        XCTFail(reason)
    }

    @MainActor @discardableResult private func hit(_ app:XCUIApplication,_ id:String) -> XCUIElement {
        let preview=id=="settings-speed-frame" || id=="settings-speed-replay"
        let e=Interaction9.ready(app,id,box:preview ? "@scroll":"",line:#line)
        until(id) { e.exists && e.isHittable && e.isEnabled && !e.frame.isEmpty }
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:id).count,1,id)
        return e
    }

    @MainActor private func tap(_ app:XCUIApplication,_ id:String) {
        let wasLibrary=id=="panel-done" && node(app,"chapter-search").exists
        hit(app,id).tap()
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

    @MainActor private func cycle(_ app:XCUIApplication, restart:Bool = false) {
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:14))
        XCUIDevice.shared.press(.home)
        until("background") { app.state == .runningBackground || app.state == .runningBackgroundSuspended }
        if restart {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            XCTAssertEqual(app.state,.notRunning)
            app.launch()
            Interaction9.title(app)
        } else {
            app.activate()
            XCTAssertTrue(app.wait(for:.runningForeground,timeout:10))
        }
    }

    @MainActor func testInactiveFontPickerThenTextIntervalSurvivesRestart() {
        fixture { app in
            tap(app,"settings")
            tap(app,"settings-tab-1")
            reveal(app,"font-installed","subtitle-controls").tap()
            hit(app,"font-refresh")
            let thumb=node(app,"font-thumb"), list=node(app,"font-list")
            let originText=thumb.exists ? thumb.value as? String : nil
            if let originText {
                guard let path=Motion9.scroll(in:list.frame,window:app.frame,down:false) else {
                    XCTFail("Font scroll route unavailable")
                    return
                }
                let origin=app.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.start))
                let end=app.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.end))
                origin.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.18)
                until("font scrolled") { thumb.exists && thumb.value as? String != originText }
            }
            tap(app,"font-refresh")
            until("refresh completed") { self.node(app,"font-refresh").isEnabled && list.exists }
            if let originText { until("reset to first font") { thumb.exists && thumb.value as? String==originText } }
            cycle(app)
            hit(app,"font-refresh")
            let underlying = node(app,"settings-tab-1")
            XCTAssertFalse(underlying.exists && underlying.isHittable)
            tap(app,"font-back")
            XCTAssertTrue(hit(app,"settings-tab-1").isSelected)
            let display = node(app,"text-interval-value")
            reveal(app,"text-interval-max","subtitle-controls").tap()
            until("slow") { display.exists && display.label == "100 ms" }
            let slow = display.label
            tap(app,"text-interval-min")
            until("instant") { display.exists && display.label == "立即" }
            let fast = display.label
            XCTAssertNotEqual(slow,fast)
            tap(app,"panel-done")
            cycle(app,restart:true)
            tap(app,"settings")
            tap(app,"settings-tab-1")
            let maxButton = reveal(app,"text-interval-max","subtitle-controls")
            XCTAssertTrue(display.exists)
            XCTAssertEqual(display.label,fast)
            maxButton.tap()
            until("changed after restart") { display.label == slow }
            tap(app,"panel-done")
            hit(app,"start")
        }
    }

    @MainActor func testManualFrameStepWrapAndHintAfterReactivation() {
        fixture { app in
            tap(app,"settings")
            tap(app,"settings-tab-4")
            let effect = reveal(app,"setting-option-graphicEffect","visual-controls")
            let initial = effect.isSelected
            effect.tap()
            until("changed") { effect.isSelected != initial }
            tap(app,"settings-help")
            XCTAssertTrue(node(app,"help-row-graphicEffect").waitForExistence(timeout:8))
            cycle(app)
            XCTAssertTrue(node(app,"help-row-graphicEffect").exists)
            tap(app,"settings-help-close")
            XCTAssertNotEqual(hit(app,"setting-option-graphicEffect").isSelected,initial)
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
            hit(app,"settings-speed-frame").tap()
            let index = node(app,"settings-speed-label")
            until("first") { index.exists && index.label == "1 / 5" }
            let prev = node(app,"settings-speed-prev")
            XCTAssertTrue(prev.exists && !prev.isEnabled)
            tap(app,"settings-speed-next")
            until("second") { index.label == "2 / 5" }
            cycle(app)
            XCTAssertEqual(index.label,"2 / 5")
            tap(app,"settings-speed-prev")
            until("return") { index.label == "1 / 5" }
            tap(app,"settings-speed-close")
            XCTAssertEqual(hit(app,"settings-speed-frame").label,"预览帧 1")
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

    @MainActor func testHelpOverlayPlacementAfterSuspensionThenRewind() {
        fixture { app in
            tap(app,"start")
            let first = hit(app,"next-line").label
            XCTAssertGreaterThan(first.count,3)
            tap(app,"next-line")
            until("new line") { self.node(app,"next-line").label != first }
            let second = hit(app,"next-line").label
            XCTAssertNotEqual(second,first)
            tap(app,"reader-menu")
            tap(app,"menu-tab-3")
            reveal(app,"menu-help","menu-actions").tap()
            hit(app,"help-original")
            tap(app,"help-original")
            XCTAssertTrue(node(app,"desktop-sheet").waitForExistence(timeout:10))
            tap(app,"original-help-opacity")
            let move = hit(app,"live-opacity-move")
            let y = move.frame.midY
            move.tap()
            until("moved down") { move.frame.midY > y + 30 }
            cycle(app)
            XCTAssertGreaterThan(hit(app,"live-opacity-move").frame.midY,y+30)
            move.tap()
            until("moved up") { abs(move.frame.midY-y)<3 }
            tap(app,"live-opacity-back")
            XCTAssertTrue(node(app,"desktop-sheet").waitForExistence(timeout:8))
            tap(app,"original-help-back")
            tap(app,"help-done")
            XCTAssertTrue(hit(app,"menu-tab-3").isSelected)
            reveal(app,"panel-done","menu-actions").tap()
            XCTAssertEqual(hit(app,"next-line").label,second)
            tap(app,"reader-menu")
            tap(app,"menu-tab-2")
            reveal(app,"menu-history","menu-actions").tap()
            hit(app,"rewind-0")
            cycle(app)
            tap(app,"rewind-0")
            XCTAssertEqual(hit(app,"next-line").label,first)
            XCTAssertFalse(node(app,"rewind-0").exists)
            XCTAssertFalse(node(app,"menu-history").exists)
        }
    }

    // Opt-in only on a disposable, offline simulator. The three Settings values
    // belong to the installed app, independent of the demo's UUID.
    @MainActor func testSystemDeviceSwitchesReloadAndSearchKeepsSubmit() {
        let owner=ProcessInfo.processInfo.environment
        guard let device=owner["SIMULATOR_UDID"]?.uppercased(),UUID(uuidString:device) != nil,
              owner["INPUT8_DISPOSABLE_SIMULATOR"] == device else {
            XCTFail("A dedicated offline simulator is required"); return
        }
        fixture { app in
            let prefs = XCUIApplication(bundleIdentifier:"com.apple.Preferences")
            let labels = ["键盘快捷键","鼠标操作","手柄操作"]
            let link = "cloud-open-system-settings"
            @MainActor func settings() {
                tap(app,"settings")
                tap(app,"settings-tab-6")
            }
            @MainActor func expect(_ value:String) {
                let e = reveal(app,link,"confirmation-controls")
                until("active input snapshot " + value) { (e.value as? String) == value }
            }
            @MainActor func open() -> Bool {
                guard app.state == .runningForeground, prefs.state != .runningForeground else { return false }
                let e = node(app,link)
                guard e.exists && e.isHittable && e.isEnabled else { return false }
                e.tap()
                return prefs.wait(for:.runningForeground,timeout:10)
            }
            @MainActor func find(_ label:String) -> XCUIElement? {
                guard labels.contains(label),prefs.state == .runningForeground,
                      app.state != .runningForeground else { return nil }
                let rows=prefs.switches.matching(NSPredicate(format:"label == %@",label))
                for i in 0...16 {
                    guard prefs.state == .runningForeground,app.state != .runningForeground else { return nil }
                    let screen=prefs.frame
                    let containers=[prefs.collectionViews,prefs.tables,prefs.scrollViews]
                    let frames=containers.flatMap { $0.allElementsBoundByIndex }.compactMap {
                        $0.exists ? $0.frame : nil
                    }
                    guard let area=Pane8.detail(frames,in:screen) else {
                        Interaction9.pause()
                        continue
                    }
                    let count=rows.count
                    guard count<=1 else { return nil }
                    var reverse=i>=12
                    if count==1 {
                        let e=rows.firstMatch
                        if e.exists && !e.frame.isEmpty {
                            let position=e.frame
                            if area.contains(CGPoint(x:position.midX,y:position.midY)),
                               position.minY>=area.minY,position.maxY<=area.maxY {
                                if e.isHittable && e.isEnabled && e.label==label { return e }
                                Interaction9.pause()
                                continue
                            }
                            reverse=position.minY<area.minY
                        }
                    }
                    guard i<16,let path=Pane8.motion(area,in:screen,down:reverse) else { return nil }
                    let origin=prefs.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.start))
                    let end=prefs.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.end))
                    guard prefs.state == .runningForeground,app.state != .runningForeground,
                          area.contains(origin.screenPoint),area.contains(end.screenPoint) else { return nil }
                    origin.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.18)
                }
                return nil
            }

            @MainActor func flip(_ label:String, from:String) -> Bool {
                guard let sw = find(label), (sw.value as? String) == from else { return false }
                guard prefs.state == .runningForeground,app.state != .runningForeground,
                      labels.contains(label),sw.label==label,sw.isEnabled,sw.isHittable else { return false }
                sw.tap()
                let limit = ProcessInfo.processInfo.systemUptime+5
                repeat {
                    if sw.exists && (sw.value as? String) == (from == "1" ? "0":"1") { return true }
                    RunLoop.current.run(until:Date().addingTimeInterval(0.1))
                } while ProcessInfo.processInfo.systemUptime < limit
                return false
            }

            settings()
            expect("111")
            guard open(), labels.allSatisfy({ (find($0)?.value as? String) == "1" }) else {
                XCTFail("Missing exact app input switches or nondefault state"); return
            }
            var changed = [String]()
            defer {
                if !changed.isEmpty && (prefs.state == .runningForeground || open()) {
                    for name in changed.reversed() {
                        if (find(name)?.value as? String) == "0" { _ = flip(name,from:"0") }
                    }
                }
            }
            for i in 0..<3 {
                if i != 0 && !open() { XCTFail("failed to reopen Settings"); return }
                changed.append(labels[i])
                guard flip(labels[i],from:"1") else { XCTFail("input switch did not turn off"); return }
                app.activate()
                XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
                expect(["011","001","000"][i])
            }
            tap(app,"panel-done")
            cycle(app,restart:true)
            settings()
            expect("000")
            tap(app,"panel-done")
            tap(app,"start")
            let first = hit(app,"next-line").label
            XCTAssertGreaterThan(first.count,3)
            tap(app,"reader-menu")
            reveal(app,"menu-library","menu-actions").tap()
            let field = hit(app,"chapter-search")
            field.tap()
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout:6))
            field.typeText("830417")
            until("draft") { (field.value as? String) == "830417" && self.node(app,"chapter-search-empty").exists }
            field.typeText("\n")
            until("native submit retained filter") { !keyboard.exists && (field.value as? String) == "830417" }
            tap(app,"chapter-search-clear")
            hit(app,"chapter-start-demo-a")
            tap(app,"panel-done")
            reveal(app,"panel-done","menu-actions").tap()
            XCTAssertEqual(hit(app,"next-line").label,first)
            cycle(app,restart:true)
            settings()
            expect("000")
            guard open() else { XCTFail("restore page"); return }
            while let name = changed.last {
                guard flip(name,from:"0") else { XCTFail("restore failed"); return }
                changed.removeLast()
            }
            app.activate()
            XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
            expect("111")
            tap(app,"panel-done")
            hit(app,"start")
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
        launch.launch()
        XCTAssertTrue(launch.wait(for:.runningForeground,timeout:25))
        // A preceding method might have rotated then terminated its scene.
        // Get a fresh AX proxy after foreground entry and wait for the real
        // title before inspecting windows. Never launch a second time.
        let app=XCUIApplication()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        XCTAssertTrue(app.buttons.matching(identifier:"start").firstMatch.waitForExistence(timeout:32))
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout:16))
        // The startup surface and the selected title can expose different
        // elements at the same identifier. Wait for two real landscape frames.
        var previousTitle:CGRect?
        eventually("stable title",seconds:40,failure:{self.detail("start",app,#line)}) {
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

    @MainActor private func openInsert(_ app:XCUIApplication,id:String="settings-insert-open") {
        let button=node(id,app)
        XCTAssertTrue(button.waitForExistence(timeout:6))
        // The phone's right-hand preview column can be shorter than its
        // paragraph plus the artwork. Never scroll the adjacent settings list.
        if !button.isHittable {
            XCTAssertTrue(app.scrollViews.containing(.button,identifier:id).firstMatch.exists)
            _ = Interaction9.ready(app,id,box:"@scroll",line:#line)
        }
        tap(id,app)
    }

    // Append inside the neutral-navigation FairiesUITests, alongside FrameControls.
    @MainActor private func layeredFrameReturn(_ id:String, parent:String, _ app:XCUIApplication) {
        let toggle=id+"-text", label=id+"-label", back="fixture-frame-escape"
        let caption=visibleCaption(label,app)
        let initial=reachable(toggle,app).label
        tap(toggle,app)
        absent(label,app)
        let hiddenLabel=reachable(toggle,app).label
        XCTAssertNotEqual(hiddenLabel,initial)
        tap(id+"-hide",app)
        absent(toggle,app)
        absent(parent,app)
        tap(back,app)
        XCTAssertEqual(reachable(toggle,app).label,hiddenLabel)
        absent(label,app)
        absent(parent,app)
        tap(toggle,app)
        XCTAssertEqual(visibleCaption(label,app),caption)
        tap(back,app)
        absent(back,app)
        absent(toggle,app)
        reachable(parent,app)
    }

    @MainActor func testMemoryFrameReturnsWithoutSlotWrite() {
        fixture("-FrameEscapeDemo") { app in
            tap("start",app)
            XCTAssertTrue(reachable("classic-load",app).isHittable)
            tap("classic-load",app)
            let page=reachable("pick-page",app).label
            tap("pick-page",app)
            menuEntry("saved-pictures","查看存档画面",in:app)
            menuEntry("saved-picture-1","存档 1",in:app)
            layeredFrameReturn("saved-frame",parent:"pick-page",app)
            XCTAssertEqual(reachable("pick-page",app).label,page)
            absent("slot-comment-field",app)
            absent("next-line",app)
        }
    }

    @MainActor func testInsertLayeredEscapeKeepsTab() {
        fixture("-InsertNavigation",extra:["-FrameEscapeDemo"]) { app in
            tap("start",app)
            XCTAssertTrue(reachable("reader-menu",app).isHittable)
            tap("reader-menu",app)
            XCTAssertTrue(reachable("menu-tab-1",app).isHittable)
            tap("menu-tab-1",app)
            XCTAssertTrue(reachable("menu-tab-1",app).isSelected)
            revealInMenu("game-settings",app)
            XCTAssertTrue(reachable("settings-tab-4",app).isHittable)
            tap("settings-tab-4",app)
            XCTAssertTrue(reachable("settings-tab-4",app).isSelected)
            openInsert(app)
            layeredFrameReturn("settings-insert",parent:"settings-tab-4",app)
            XCTAssertTrue(reachable("settings-tab-4",app).isSelected)
            absent("next-line",app)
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
#endif
