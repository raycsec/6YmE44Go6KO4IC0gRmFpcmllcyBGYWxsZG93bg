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

/// Geometry shared with the offline tests. Use the mounted Form, not a
/// segmented control's much shorter collection view or a hidden pane.
private enum FormPlan9 {
    static func visible(_ host:CGRect,window:CGRect,bar:CGRect)->CGRect? {
        guard !window.isEmpty,window.width.isFinite,window.height.isFinite,
              !host.isEmpty,host.width.isFinite,host.height.isFinite else { return nil }
        var area=host.intersection(window)
        if !bar.isEmpty,bar.intersects(area),bar.maxY<area.midY {
            let top=min(area.maxY,bar.maxY)
            area=CGRect(x:area.minX,y:top,width:area.width,height:area.maxY-top)
        }
        guard area.height>=112,area.width>=160 else { return nil }
        return area
    }

    static func motion(_ area:CGRect,window:CGRect,down:Bool) -> (x:CGFloat,start:CGFloat,end:CGFloat)? {
        // A wide landscape phone can report a full-width Form behind the
        // camera cutout. Keep both ends clear of either edge and the home bar.
        let safe=window.insetBy(dx:min(82,window.width*0.16),dy:22)
        let strip=area.intersection(safe)
        guard !strip.isEmpty,strip.width>=80,strip.height>=72 else { return nil }
        let x=(strip.minX+min(26,strip.width*0.16)-window.minX)/window.width
        let high=(strip.minY+strip.height*0.24-window.minY)/window.height
        let low=(strip.maxY-strip.height*0.24-window.minY)/window.height
        guard x>0,x<1,high>0,low<1,low>high else { return nil }
        return (x,down ? high:low,down ? low:high)
    }

    static func row(_ id:String) -> Int? {
        let keys=["form-横屏对话框不透明度","form-配音","form-背景音乐","form-音效"]
        return keys.firstIndex { id==$0 || id==$0+"-min" || id==$0+"-max" }
    }
}

@MainActor private enum Form9 {
    static func ready(_ app:XCUIApplication,_ id:String,line:UInt)->XCUIElement {
        let query=app.descendants(matching:.any).matching(identifier:id)
        var gestures=0,drift=0
        var previous:CGRect?
        var direction=false
        let start=ProcessInfo.processInfo.systemUptime
        repeat {
            let target=query.firstMatch
            let window=app.frame
            let top=app.navigationBars.firstMatch
            let bar=top.exists ? top.frame:CGRect.null
            let lists=app.collectionViews.allElementsBoundByIndex+app.tables.allElementsBoundByIndex
            let areas=lists.compactMap { view in
                view.exists ? FormPlan9.visible(view.frame,window:window,bar:bar) : nil
            }
            let rect=target.exists ? target.frame:CGRect.null
            let containing=areas.filter { !$0.intersection(rect).isEmpty }
            guard let area=(containing.isEmpty ? areas:containing).max(by:{
                $0.height*$0.width < $1.height*$1.width
            }) else {
                previous=nil
                Interaction9.pause()
                continue
            }
            let clip=area.insetBy(dx:-2,dy:-2)
            if !rect.isEmpty && clip.contains(rect) {
                if target.isEnabled && target.isHittable {
                    if rect==previous { return Interaction9.unique(app,id,line:line) }
                    previous=rect
                    drift+=1
                } else { previous=nil }
                Interaction9.pause()
                continue
            }
            previous=nil
            if !rect.isEmpty && rect.minY>=clip.minY && rect.maxY<=clip.maxY {
                XCTFail("horizontal Form clip "+Interaction9.details(app,id,line:line))
                return target
            }
            guard gestures<14 else { break }
            if !rect.isEmpty {
                direction=rect.minY<clip.minY
            } else {
                // Cells absent from a virtualized collection have no frame.
                // If a later row is already visible, the missing row is above
                // us. Re-evaluate on every real drag, including a return visit.
                let later=["form-opacity-layout-note","form-配音","form-背景音乐","form-音效"]
                let row=FormPlan9.row(id) ?? 3
                direction=false
                for index in later.indices where index>row || (index==0 && row==0) {
                    let item=app.descendants(matching:.any).matching(identifier:later[index]).firstMatch
                    if item.exists && item.frame.intersects(area) {
                        direction=true
                        break
                    }
                }
            }
            guard let path=FormPlan9.motion(area,window:window,down:direction) else {
                XCTFail("unsafe Form gesture "+Interaction9.details(app,id,line:line))
                return target
            }
            let origin=app.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.start))
            let end=app.coordinate(withNormalizedOffset:CGVector(dx:path.x,dy:path.end))
            guard area.contains(origin.screenPoint),area.contains(end.screenPoint) else {
                XCTFail("Form coordinates outside list "+Interaction9.details(app,id,line:line))
                return target
            }
            origin.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.16)
            gestures+=1
        } while ProcessInfo.processInfo.systemUptime-start < 72
        XCTFail("Form unreachable drags=\(gestures) down=\(direction) drift=\(drift) "+Interaction9.details(app,id,line:line))
        return query.firstMatch
    }
}

final class IndependentControls9: XCTestCase {
    @MainActor private func fixture(_ flags:[String], _ run:@MainActor (XCUIApplication)->Void) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let prior = XCUIDevice.shared.orientation
        defer {
            app.terminate()
            if prior.isPortrait || prior.isLandscape { XCUIDevice.shared.orientation = prior }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launchArguments = flags + ["-SpeechLocalMandarin","NO","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        Interaction9.title(app)
        XCTAssertGreaterThan(app.frame.width,app.frame.height)
        run(app)
    }
    @MainActor private func poll(_ reason:String,_ predicate:@MainActor ()->Bool) {
        let end = ProcessInfo.processInfo.systemUptime + (reason=="background" ? 30 : 18)
        repeat {
            if predicate() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.08))
        } while ProcessInfo.processInfo.systemUptime < end
        XCTFail(reason)
    }
    @MainActor private func node(_ a:XCUIApplication,_ id:String)->XCUIElement {
        a.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func control(_ a:XCUIApplication,_ id:String,_ box:String="",
                                     line:UInt = #line)->XCUIElement {
        if box=="@form" { return Form9.ready(a,id,line:line) }
        return Interaction9.ready(a,id,box:box,line:line)
    }
    @MainActor private func tap(_ a:XCUIApplication,_ id:String,_ box:String="",line:UInt = #line) {
        control(a,id,box,line:line).tap()
    }
    @MainActor private func show(_ a:XCUIApplication,_ id:String) {
        XCTAssertTrue(node(a,id).waitForExistence(timeout:9),id)
    }
    @MainActor private func gone(_ a:XCUIApplication,_ id:String) {
        poll(id) { !self.node(a,id).exists }
    }
    @MainActor private func selected(_ a:XCUIApplication,_ id:String,_ state:Bool,_ box:String="") {
        let e = control(a,id,box)
        poll(id) { e.exists && e.isSelected == state }
    }
    @MainActor private func choose(_ a:XCUIApplication,_ id:String,_ area:String) {
        tap(a,id,area)
        selected(a,id,true)
    }
    @MainActor private func invert(_ a:XCUIApplication,_ id:String,_ box:String) {
        let e = control(a,id,box)
        let before = e.isSelected
        let label = e.value as? String
        XCTAssertFalse((label ?? "").isEmpty)
        e.tap()
        poll(id) { e.exists && e.isSelected != before && !(e.value as? String ?? "").isEmpty && (e.value as? String) != label }
    }
    @MainActor private func value(_ a:XCUIApplication,_ id:String,_ text:String) {
        poll(id) {
            let e = self.node(a,id)
            guard e.exists else { return false }
            let raw = (e.value as? String) ?? e.label
            return raw.filter { !$0.isWhitespace }.replacingOccurrences(of:"％",with:"%") == text.filter { !$0.isWhitespace }
        }
    }
    @MainActor private func sweep(_ a:XCUIApplication,_ id:String,_ area:String,line:UInt = #line) {
        let slider = control(a,id,area,line:line)
        XCTAssertEqual(slider.elementType,.slider,id)
        let separate = area=="subtitle-controls" || area=="visual-controls"
        let readout = separate ? node(a,id+"-value") : slider
        @MainActor func position() -> CGFloat? {
            guard readout.exists else { return nil }
            let text=separate ? readout.label : (readout.value as? String ?? "")
            return Motion9.position(text,id:id)
        }
        @MainActor func drag(_ target:CGFloat) -> CGFloat {
            let frame=slider.frame
            guard let before=position(),slider.exists,slider.isHittable,slider.isEnabled,
                  let x=Motion9.thumb(before,width:frame.width),
                  let y=Motion9.thumb(target,width:frame.width) else {
                XCTFail("no thumb or readout "+Interaction9.details(a,id,line:line))
                return -1
            }
            let start=slider.coordinate(withNormalizedOffset:CGVector(dx:x,dy:0.5))
            let end=slider.coordinate(withNormalizedOffset:CGVector(dx:y,dy:0.5))
            guard frame==slider.frame, frame.contains(start.screenPoint),frame.contains(end.screenPoint),
                  a.frame.contains(start.screenPoint),a.frame.contains(end.screenPoint) else {
                XCTFail("unstable or clipped thumb "+Interaction9.details(a,id,line:line))
                return -1
            }
            start.press(forDuration:0.12,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.20)
            var measured:CGFloat?
            let observed=position() ?? -1
            poll("drag \(id) line=\(line) from=\(before) target=\(target) observed=\(observed) width=\(frame.width)") {
                guard let result=position(),abs(result-target)<=0.12,
                      (target>before ? result>before : result<before) else { return false }
                measured=result
                return true
            }
            return measured ?? -1
        }
        guard let initial=position() else {
            XCTFail("invalid slider units "+Interaction9.details(a,id,line:line))
            return
        }
        if initial<0.32 { _=drag(0.80) }
        // Execute both recorded fractions before any isolation probes.
        let low=drag(0.23)
        let announcedLow=slider.value as? String ?? ""
        XCTAssertFalse(announcedLow.isEmpty,id)
        let upper=drag(0.62)
        let announcedHigh=slider.value as? String ?? ""
        XCTAssertFalse(announcedHigh.isEmpty,id)
        XCTAssertNotEqual(announcedHigh,announcedLow,id)
        XCTAssertGreaterThan(upper-low,0.20,id)
        // Distinct final values detect a shared binding between neighboring
        // audio controls and between the two language-specific pitch sliders.
        switch id {
        case "form-配音","inspector-pitch-zh":
            XCTAssertLessThan(drag(0.38),upper,id)
        case "form-音效","inspector-pitch-ja":
            XCTAssertGreaterThan(drag(0.90),upper,id)
        default: break
        }
        XCTAssertTrue(slider.exists && !(slider.value as? String ?? "").isEmpty,id)
    }

    @MainActor private func segment(_ a:XCUIApplication,_ name:String) {
        let picker = node(a,"language-selector")
        XCTAssertTrue(picker.waitForExistence(timeout:8))
        let choice = picker.buttons[name]
        XCTAssertTrue(choice.waitForExistence(timeout:6))
        XCTAssertTrue(choice.isHittable && choice.isEnabled)
        choice.tap()
        poll("language") { choice.isSelected }
    }
    @MainActor private func enter(_ a:XCUIApplication,_ id:String,_ input:String) {
        let field = control(a,id)
        field.tap()
        XCTAssertTrue(a.keyboards.firstMatch.waitForExistence(timeout:7))
        field.typeText(input)
        poll("draft") { (field.value as? String) == input }
        field.typeText("\n")
        poll("native submit") { !a.keyboards.firstMatch.exists && (field.value as? String) == input }
    }
    @MainActor private func launchAgain(_ app:XCUIApplication) {
        XCTAssertTrue(app.state == .runningForeground,"lost app before Home")
        XCUIDevice.shared.press(.home)
        poll("background") { app.state == .runningBackground || app.state == .runningBackgroundSuspended }
        app.terminate()
        XCTAssertTrue(app.wait(for:.notRunning,timeout:14),"terminate before relaunch")
        app.launch()
        Interaction9.title(app)
    }
    @MainActor private func demoSpeaker(_ a:XCUIApplication)->XCUIElement {
        let found = a.buttons.matching(NSPredicate(format:"label CONTAINS %@", "守钟人"))
        poll("single demo role") { found.count == 1 && found.firstMatch.isHittable }
        return found.firstMatch
    }
    @MainActor private func speaker(_ a:XCUIApplication) {
        demoSpeaker(a).tap()
        show(a,"inspector-gain")
    }
    @MainActor private func replaceDraft(_ a:XCUIApplication) {
        let f = control(a,"chapter-search")
        f.tap()
        XCTAssertTrue(a.keyboards.firstMatch.waitForExistence(timeout:7))
        f.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:11))
        f.typeText("signal76\n")
        poll("replaced draft") { (f.value as? String)=="signal76" && !a.keyboards.firstMatch.exists }
        gone(a,"chapter-search-empty")
        show(a,"chapter-scenes-demo-c")
    }


    @MainActor func testConfirmationMatrixAcrossReopenAndPromptCancellation() {
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-6","")
            tap(a,"confirm-none","confirmation-controls"); value(a,"confirm-none","已选")
            selected(a,"confirm-option-general",false,"confirmation-controls")
            invert(a,"confirm-option-general","confirmation-controls")
            selected(a,"confirm-option-general",true,"confirmation-controls")
            selected(a,"confirm-option-rewind",false,"confirmation-controls")
            invert(a,"confirm-option-rewind","confirmation-controls")
            selected(a,"confirm-option-rewind",true,"confirmation-controls")
            selected(a,"confirm-option-cut",false,"confirmation-controls")
            invert(a,"confirm-option-cut","confirmation-controls")
            selected(a,"confirm-option-cut",true,"confirmation-controls")
            selected(a,"confirm-option-jump",false,"confirmation-controls")
            invert(a,"confirm-option-jump","confirmation-controls")
            selected(a,"confirm-option-jump",true,"confirmation-controls")
            selected(a,"confirm-option-warp",false,"confirmation-controls")
            invert(a,"confirm-option-warp","confirmation-controls")
            selected(a,"confirm-option-warp",true,"confirmation-controls")
            selected(a,"confirm-option-title",false,"confirmation-controls")
            invert(a,"confirm-option-title","confirmation-controls")
            selected(a,"confirm-option-title",true,"confirmation-controls")
            selected(a,"confirm-option-exit",false,"confirmation-controls")
            invert(a,"confirm-option-exit","confirmation-controls")
            selected(a,"confirm-option-exit",true,"confirmation-controls")
            selected(a,"confirm-option-memory",false,"confirmation-controls")
            invert(a,"confirm-option-memory","confirmation-controls")
            selected(a,"confirm-option-memory",true,"confirmation-controls")
            selected(a,"confirm-option-save",false,"confirmation-controls")
            invert(a,"confirm-option-save","confirmation-controls")
            selected(a,"confirm-option-save",true,"confirmation-controls")
            selected(a,"confirm-option-load",false,"confirmation-controls")
            invert(a,"confirm-option-load","confirmation-controls")
            selected(a,"confirm-option-load",true,"confirmation-controls")
            selected(a,"confirm-option-overwrite",false,"confirmation-controls")
            invert(a,"confirm-option-overwrite","confirmation-controls")
            selected(a,"confirm-option-overwrite",true,"confirmation-controls")
            selected(a,"confirm-option-delete",false,"confirmation-controls")
            invert(a,"confirm-option-delete","confirmation-controls")
            selected(a,"confirm-option-delete",true,"confirmation-controls")
            selected(a,"confirm-option-general",true,"confirmation-controls")
            tap(a,"confirm-none","confirmation-controls"); value(a,"confirm-none","已选")
            tap(a,"confirm-all","confirmation-controls"); value(a,"confirm-all","已选")
            tap(a,"panel-done","")
            show(a,"start")
            launchAgain(a)
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-6","")
            selected(a,"confirm-option-general",true,"confirmation-controls")
            selected(a,"confirm-option-rewind",true,"confirmation-controls")
            selected(a,"confirm-option-cut",true,"confirmation-controls")
            selected(a,"confirm-option-jump",true,"confirmation-controls")
            selected(a,"confirm-option-warp",true,"confirmation-controls")
            selected(a,"confirm-option-title",true,"confirmation-controls")
            selected(a,"confirm-option-exit",true,"confirmation-controls")
            selected(a,"confirm-option-memory",true,"confirmation-controls")
            selected(a,"confirm-option-save",true,"confirmation-controls")
            selected(a,"confirm-option-load",true,"confirmation-controls")
            selected(a,"confirm-option-overwrite",true,"confirmation-controls")
            selected(a,"confirm-option-delete",true,"confirmation-controls")
            invert(a,"confirm-option-general","confirmation-controls")
            tap(a,"settings-reset","")
            show(a,"cancel")
            tap(a,"cancel"); gone(a,"cancel")
            selected(a,"confirm-option-general",false,"confirmation-controls")
            tap(a,"settings-revert","")
            show(a,"cancel")
            tap(a,"cancel"); gone(a,"cancel")
            selected(a,"confirm-option-general",false,"confirmation-controls")
            invert(a,"confirm-option-general","confirmation-controls")
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testTouchOptionsRoundTripAcrossTabsAndReopen() {
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-2","")
            var initial = [String:Bool]()
            initial["setting-option-doubleTapAuto"] = control(a,"setting-option-doubleTapAuto","touch-controls").isSelected
            invert(a,"setting-option-doubleTapAuto","touch-controls")
            initial["setting-option-holdSkip"] = control(a,"setting-option-holdSkip","touch-controls").isSelected
            invert(a,"setting-option-holdSkip","touch-controls")
            initial["setting-option-onlyRead"] = control(a,"setting-option-onlyRead","touch-controls").isSelected
            invert(a,"setting-option-onlyRead","touch-controls")
            initial["setting-option-haptics"] = control(a,"setting-option-haptics","touch-controls").isSelected
            invert(a,"setting-option-haptics","touch-controls")
            initial["setting-option-singleClick"] = control(a,"setting-option-singleClick","touch-controls").isSelected
            invert(a,"setting-option-singleClick","touch-controls")
            initial["setting-option-pinCommandBar"] = control(a,"setting-option-pinCommandBar","touch-controls").isSelected
            invert(a,"setting-option-pinCommandBar","touch-controls")
            initial["setting-option-highlightChoices"] = control(a,"setting-option-highlightChoices","touch-controls").isSelected
            invert(a,"setting-option-highlightChoices","touch-controls")
            choose(a,"settings-tab-3","")
            choose(a,"settings-tab-5","")
            choose(a,"settings-tab-0","")
            choose(a,"settings-tab-2","")
            tap(a,"panel-done","")
            show(a,"start")
            launchAgain(a)
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-2","")
            selected(a,"setting-option-doubleTapAuto",initial["setting-option-doubleTapAuto"] == false,"touch-controls")
            invert(a,"setting-option-doubleTapAuto","touch-controls")
            XCTAssertEqual(node(a,"setting-option-doubleTapAuto").isSelected,initial["setting-option-doubleTapAuto"])
            selected(a,"setting-option-holdSkip",initial["setting-option-holdSkip"] == false,"touch-controls")
            invert(a,"setting-option-holdSkip","touch-controls")
            XCTAssertEqual(node(a,"setting-option-holdSkip").isSelected,initial["setting-option-holdSkip"])
            selected(a,"setting-option-onlyRead",initial["setting-option-onlyRead"] == false,"touch-controls")
            invert(a,"setting-option-onlyRead","touch-controls")
            XCTAssertEqual(node(a,"setting-option-onlyRead").isSelected,initial["setting-option-onlyRead"])
            selected(a,"setting-option-haptics",initial["setting-option-haptics"] == false,"touch-controls")
            invert(a,"setting-option-haptics","touch-controls")
            XCTAssertEqual(node(a,"setting-option-haptics").isSelected,initial["setting-option-haptics"])
            selected(a,"setting-option-singleClick",initial["setting-option-singleClick"] == false,"touch-controls")
            invert(a,"setting-option-singleClick","touch-controls")
            XCTAssertEqual(node(a,"setting-option-singleClick").isSelected,initial["setting-option-singleClick"])
            selected(a,"setting-option-pinCommandBar",initial["setting-option-pinCommandBar"] == false,"touch-controls")
            invert(a,"setting-option-pinCommandBar","touch-controls")
            XCTAssertEqual(node(a,"setting-option-pinCommandBar").isSelected,initial["setting-option-pinCommandBar"])
            selected(a,"setting-option-highlightChoices",initial["setting-option-highlightChoices"] == false,"touch-controls")
            invert(a,"setting-option-highlightChoices","touch-controls")
            XCTAssertEqual(node(a,"setting-option-highlightChoices").isSelected,initial["setting-option-highlightChoices"])
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testOverlayGaugesSeparateFromMarginTextAndPersist() {
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-1","")
            let sample = node(a,"settings-preview-primary"); show(a,"settings-preview-primary"); let zh = sample.label; XCTAssertFalse(zh.isEmpty)
            choose(a,"settings-language-ja","subtitle-controls")
            poll("preview") { sample.exists && !sample.label.isEmpty && sample.label != zh }
            choose(a,"settings-language-zh","subtitle-controls")
            poll("preview") { sample.exists && !sample.label.isEmpty && sample.label == zh }
            choose(a,"layout-margin","subtitle-controls")
            var prior = [String:String](), adjusted = [String:String]()
            _ = control(a,"plate-opacity","subtitle-controls"); prior["plate-opacity"] = node(a,"plate-opacity-value").label; XCTAssertFalse(prior["plate-opacity"]!.isEmpty)
            _ = control(a,"border-opacity","subtitle-controls"); prior["border-opacity"] = node(a,"border-opacity-value").label; XCTAssertFalse(prior["border-opacity"]!.isEmpty)
            _ = control(a,"button-opacity","subtitle-controls"); prior["button-opacity"] = node(a,"button-opacity-value").label; XCTAssertFalse(prior["button-opacity"]!.isEmpty)
            choose(a,"layout-overlay","subtitle-controls")
            sweep(a,"settings-文字大小","subtitle-controls")
            adjusted["settings-文字大小"] = node(a,"settings-文字大小-value").label; XCTAssertFalse(adjusted["settings-文字大小"]!.isEmpty)
            sweep(a,"plate-opacity","subtitle-controls")
            adjusted["plate-opacity"] = node(a,"plate-opacity-value").label; XCTAssertFalse(adjusted["plate-opacity"]!.isEmpty)
            sweep(a,"border-opacity","subtitle-controls")
            adjusted["border-opacity"] = node(a,"border-opacity-value").label; XCTAssertFalse(adjusted["border-opacity"]!.isEmpty)
            sweep(a,"button-opacity","subtitle-controls")
            adjusted["button-opacity"] = node(a,"button-opacity-value").label; XCTAssertFalse(adjusted["button-opacity"]!.isEmpty)
            choose(a,"font-hei","subtitle-controls")
            choose(a,"font-rounded","subtitle-controls")
            choose(a,"font-song","subtitle-controls")
            invert(a,"setting-option-bold","subtitle-controls")
            choose(a,"layout-margin","subtitle-controls")
            _ = control(a,"plate-opacity","subtitle-controls"); XCTAssertEqual(node(a,"plate-opacity-value").label,prior["plate-opacity"])
            _ = control(a,"border-opacity","subtitle-controls"); XCTAssertEqual(node(a,"border-opacity-value").label,prior["border-opacity"])
            _ = control(a,"button-opacity","subtitle-controls"); XCTAssertEqual(node(a,"button-opacity-value").label,prior["button-opacity"])
            tap(a,"panel-done","")
            show(a,"start")
            launchAgain(a)
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-1","")
            choose(a,"layout-overlay","subtitle-controls")
            _ = control(a,"plate-opacity","subtitle-controls"); XCTAssertEqual(node(a,"plate-opacity-value").label,adjusted["plate-opacity"])
            _ = control(a,"border-opacity","subtitle-controls"); XCTAssertEqual(node(a,"border-opacity-value").label,adjusted["border-opacity"])
            _ = control(a,"button-opacity","subtitle-controls"); XCTAssertEqual(node(a,"button-opacity-value").label,adjusted["button-opacity"])
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testIntervalDirectionHelpAndPreviewVisibility() {
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-1","")
            sweep(a,"text-interval","subtitle-controls")
            sweep(a,"auto-interval","subtitle-controls")
            tap(a,"auto-interval-min","subtitle-controls"); value(a,"auto-interval-value","500 ms")
            tap(a,"auto-interval-max","subtitle-controls"); value(a,"auto-interval-value","8500 ms")
            choose(a,"settings-tab-0","")
            tap(a,"settings-help","")
            show(a,"settings-help-original")
            value(a,"settings-help-original","已收起")
            tap(a,"settings-help-original"); value(a,"settings-help-original","已展开")
            tap(a,"settings-help-close","")
            show(a,"settings-tab-0")
            tap(a,"settings-help","")
            show(a,"settings-help-original")
            value(a,"settings-help-original","已收起")
            tap(a,"settings-help-original"); value(a,"settings-help-original","已展开")
            tap(a,"settings-help-close","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-4","")
            invert(a,"setting-option-fullscreen","visual-controls")
            invert(a,"setting-option-fullscreen","visual-controls")
            sweep(a,"insert-interval","visual-controls")
            tap(a,"insert-interval-min","visual-controls"); value(a,"insert-interval-value","500 ms")
            tap(a,"insert-interval-max","visual-controls"); value(a,"insert-interval-value","2000 ms")
            show(a,"settings-speed-frame")
            invert(a,"setting-option-previewInserts","visual-controls")
            gone(a,"settings-speed-frame")
            invert(a,"setting-option-previewInserts","visual-controls")
            show(a,"settings-speed-frame")
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testGenericFormEndpointsAndIndependentGainValues() {
        fixture(["-UITestDemoHome"]) { a in
            tap(a,"title-settings","")
            show(a,"language-selector")
            segment(a,"日文")
            segment(a,"双语")
            segment(a,"简体中文")
            var retained=[String:String]()
            tap(a,"form-横屏对话框不透明度-min","@form"); value(a,"form-横屏对话框不透明度","0%")
            tap(a,"form-横屏对话框不透明度-max","@form"); value(a,"form-横屏对话框不透明度","100%")
            sweep(a,"form-横屏对话框不透明度","@form")
            retained["form-横屏对话框不透明度"] = node(a,"form-横屏对话框不透明度").value as? String
            tap(a,"form-配音-min","@form"); value(a,"form-配音","0%")
            tap(a,"form-配音-max","@form"); value(a,"form-配音","100%")
            sweep(a,"form-配音","@form")
            retained["form-配音"] = node(a,"form-配音").value as? String
            tap(a,"form-背景音乐-min","@form"); value(a,"form-背景音乐","0%")
            tap(a,"form-背景音乐-max","@form"); value(a,"form-背景音乐","100%")
            sweep(a,"form-背景音乐","@form")
            retained["form-背景音乐"] = node(a,"form-背景音乐").value as? String
            tap(a,"form-音效-min","@form"); value(a,"form-音效","0%")
            tap(a,"form-音效-max","@form"); value(a,"form-音效","100%")
            sweep(a,"form-音效","@form")
            retained["form-音效"] = node(a,"form-音效").value as? String
            tap(a,"panel-done","")
            show(a,"title-settings")
            XCTAssertEqual(retained.count,4)
            XCTAssertEqual(Set(["form-配音","form-背景音乐","form-音效"].compactMap { retained[$0] }).count,3)
            tap(a,"title-settings")
            show(a,"language-selector")
            for key in ["form-横屏对话框不透明度","form-配音","form-背景音乐","form-音效"] {
                XCTAssertEqual(control(a,key,"@form").value as? String,retained[key],key)
            }
            tap(a,"panel-done")
            show(a,"title-settings")
        }
    }

    @MainActor func testGenericDirectVoicePitchRoundTripAndTitle() {
        fixture(["-UITestDemoHome"]) { a in
            tap(a,"start","")
            show(a,"reader-menu")
            tap(a,"reader-menu","")
            show(a,"generic-menu-list")
            tap(a,"menu-voices","generic-menu-list")
            show(a,"sheet-back")
            speaker(a)
            var remembered = [String:String]()
            sweep(a,"inspector-gain","@scroll")
            remembered["inspector-gain"] = node(a,"inspector-gain").value as? String
            sweep(a,"inspector-pitch-zh","@scroll")
            remembered["inspector-pitch-zh"] = node(a,"inspector-pitch-zh").value as? String
            sweep(a,"inspector-pitch-ja","@scroll")
            remembered["inspector-pitch-ja"] = node(a,"inspector-pitch-ja").value as? String
            tap(a,"sheet-back","")
            show(a,"sheet-back")
            gone(a,"inspector-gain"); _ = demoSpeaker(a)
            tap(a,"sheet-back","")
            show(a,"generic-menu-list")
            tap(a,"menu-voices","generic-menu-list")
            show(a,"sheet-back")
            speaker(a)
            XCTAssertEqual(control(a,"inspector-gain","@scroll").value as? String,remembered["inspector-gain"])
            XCTAssertEqual(control(a,"inspector-pitch-zh","@scroll").value as? String,remembered["inspector-pitch-zh"])
            XCTAssertEqual(control(a,"inspector-pitch-ja","@scroll").value as? String,remembered["inspector-pitch-ja"])
            tap(a,"sheet-back","")
            show(a,"sheet-back")
            gone(a,"inspector-gain"); _ = demoSpeaker(a)
            tap(a,"sheet-back","")
            show(a,"generic-menu-list")
            tap(a,"return-title","generic-menu-list")
            show(a,"title-settings")
            gone(a,"reader-menu")
        }
    }

    @MainActor func testClassicDirectoryScopeRecallAndLocalSearchReset() {
        fixture(["-ClassicDemo", "-RouteProof"]) { a in
            tap(a,"start","")
            show(a,"reader-menu")
            tap(a,"reader-menu","")
            show(a,"menu-actions")
            tap(a,"menu-library","menu-actions")
            show(a,"chapter-search")
            choose(a,"chapter-branches","")
            gone(a,"chapter-start-demo-b")
            choose(a,"chapter-originals","")
            selected(a,"chapter-branches",false,"")
            tap(a,"recall-toggle"); show(a,"recall-groups"); gone(a,"chapter-originals")
            tap(a,"recall-toggle"); gone(a,"recall-groups"); selected(a,"chapter-originals",false); selected(a,"chapter-branches",false)
            enter(a,"chapter-search","signal76")
            tap(a,"chapter-scenes-demo-c"); _ = control(a,"chapter-route-catalog-harbor-76")
            tap(a,"chapter-jump-route-start"); _ = control(a,"chapter-route-catalog-harbor-1")
            enter(a,"route-search","nohits889")
            show(a,"route-search-empty"); gone(a,"chapter-route-catalog-harbor-1")
            tap(a,"route-clear"); gone(a,"route-clear"); gone(a,"route-search-empty"); _ = control(a,"chapter-route-catalog-harbor-1")
            enter(a,"route-search","signal52")
            show(a,"chapter-route-catalog-harbor-52"); gone(a,"chapter-route-catalog-harbor-1")
            tap(a,"route-clear"); gone(a,"route-clear"); gone(a,"route-search-empty"); _ = control(a,"chapter-route-catalog-harbor-1")
            tap(a,"chapter-scenes-back","")
            show(a,"chapter-search")
            value(a,"chapter-search","signal76")
            tap(a,"chapter-search-clear","")
            show(a,"chapter-start-demo-b")
            tap(a,"panel-done","")
            show(a,"menu-library")
            tap(a,"panel-done","menu-actions")
            show(a,"reader-menu")
        }
    }

    @MainActor func testGenericChapterEmptyAndMatchingSubmitBack() {
        fixture(["-UITestDemoHome", "-RouteProof"]) { a in
            tap(a,"start","")
            show(a,"reader-menu")
            tap(a,"reader-menu","")
            show(a,"generic-menu-list")
            tap(a,"menu-chapters","generic-menu-list")
            show(a,"chapter-search")
            enter(a,"chapter-search","missing8127")
            show(a,"chapter-search-empty")
            replaceDraft(a)
            tap(a,"chapter-scenes-demo-c"); show(a,"route-search")
            tap(a,"chapter-scenes-back","")
            show(a,"chapter-search")
            value(a,"chapter-search","signal76")
            tap(a,"sheet-back","")
            show(a,"generic-menu-list")
            tap(a,"panel-done","")
            show(a,"reader-menu")
        }
    }
}
#endif
