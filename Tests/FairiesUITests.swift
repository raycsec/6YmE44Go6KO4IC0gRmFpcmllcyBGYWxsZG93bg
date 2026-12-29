#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest
import CryptoKit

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
        let current=app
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
        if ["蓝","绿","Neutral BG"].contains(id) {
            let buttons=app.buttons.matching(NSPredicate(format:"label == %@",id))
            let labels=app.staticTexts.matching(NSPredicate(format:"label == %@",id))
            if buttons.count==1, app.windows.containing(.button,identifier:id).count==1 {
                let button=buttons.firstMatch
                let rect=button.frame
                if button.isEnabled && button.isHittable && button.label==id &&
                    rect.width>=44 && rect.height>=44 && button.exists {
                    if count==1 && matches.firstMatch.elementType == .button && matches.firstMatch.frame==rect {
                        return button
                    }
                    if count==2 && labels.count==1 && app.buttons.matching(identifier:id).count==1 &&
                        app.staticTexts.matching(identifier:id).count==1 {
                        let child=labels.firstMatch
                        if !child.frame.isEmpty && child.frame.height<rect.height &&
                           rect.insetBy(dx:-1,dy:-1).contains(child.frame) &&
                           child.label==id && button.frame==rect { return button }
                    }
                }
            }
            XCTFail("invalid named tile "+details(app,id,line:line))
            return matches.firstMatch
        }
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

final class IndependentExtras8: XCTestCase {
    @MainActor private func el(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    @MainActor private func expect(_ description: String, _ seconds: TimeInterval = 7,
                                   _ check: @MainActor () -> Bool) {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            if check() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        }
        XCTFail("IndependentExtras8 timeout \(description)")
    }
    @MainActor @discardableResult
    private func ready(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        let entries=["album","staff","staff-messages","chronicle-tips","manage-works"]
        var area=""
        if entries.contains(id) {
            let node=el(id,app)
            XCTAssertTrue(node.waitForExistence(timeout:12))
            if app.scrollViews.containing(.any,identifier:id).firstMatch.exists { area="@scroll" }
        }
        let target=Interaction9.ready(app,id,box:area,line:#line)
        expect(id) { target.exists && target.isHittable && target.isEnabled }
        return target
    }
    @MainActor private func tap(_ id: String, _ app: XCUIApplication,nt1:Int=0) {
        let nt1Target=ready(id,app); NT1.mark(nt1,"before"); nt1Target.tap(); NT1.mark(nt1,"action")
    }
    @MainActor private func absent(_ ids: [String], _ app: XCUIApplication) {
        expect(ids.joined(separator:"/")) { ids.allSatisfy { !self.el($0,app).exists } }
    }
    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launchArguments = ["-ClassicDemo","-R8Views","-SpeechLocalMandarin","NO","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"] + extra
        app.launch()
        if extra.contains("-R8NeutralStorage") {
            XCTAssertTrue(app.wait(for:.runningForeground,timeout:32))
        } else {
            Interaction9.title(app)
        }
        return app
    }

    @MainActor func testR8GalleryLayerRoundTrip() throws { NT1.begin(1); defer { NT1.end(1) }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previous = device.orientation
        device.orientation = .landscapeLeft
        let app = launch()
        defer {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            if previous.isPortrait || previous.isLandscape { device.orientation=previous }
        }
        // R8-step 1 chapters
        tap("chapters",app)
        ready("album",app)
        // R8-step 2 album
        tap("album",app)
        ready("catalogue-tab",app)
        // R8-step 3 catalogue-tab
        tap("catalogue-tab",app)
        ready("gallery-item-0",app)
        for _ in 0..<3 {
            let e = el("catalogue-options",app)
            if e.exists && e.isHittable { break }
            let strip=el("gallery-filters",app)
            guard strip.waitForExistence(timeout:8),let path=Pane8.horizontal(strip.frame,in:app.frame) else {
                XCTFail("Gallery toolbar is not visible")
                return
            }
            let origin=app.coordinate(withNormalizedOffset:CGVector(dx:path.start,dy:path.y))
            let finish=app.coordinate(withNormalizedOffset:CGVector(dx:path.end,dy:path.y))
            origin.press(forDuration:0.08,thenDragTo:finish,withVelocity:.slow,thenHoldForDuration:0.18)
        }
        ready("catalogue-options",app)
        // R8-step 4 catalogue-options
        guard !el("catalogue-option-9993",app).exists else { XCTFail("NT1 state 104"); return }; tap("catalogue-options",app,nt1:104)
        ready("catalogue-option-9993",app)
        let initial = try XCTUnwrap(el("catalogue-option-9993",app).value as? String)
        XCTAssertFalse(initial.isEmpty); guard el("catalogue-option-9993",app).exists else { XCTFail("NT1 state 104"); return }; NT1.mark(104,"result")
        // R8-step 5 catalogue-option-9993
        guard el("catalogue-option-9993",app).value as? String == initial else { XCTFail("NT1 state 105"); return }; tap("catalogue-option-9993",app,nt1:105)
        expect("switch changed") { (self.el("catalogue-option-9993",app).value as? String).map { !$0.isEmpty && $0 != initial } == true }
        let changed = try XCTUnwrap(el("catalogue-option-9993",app).value as? String); guard changed != initial else { XCTFail("NT1 state 105"); return }; NT1.mark(105,"result")
        // R8-step 6 catalogue-options-close
        guard el("catalogue-options-close",app).exists else { XCTFail("NT1 state 106"); return }; tap("catalogue-options-close",app,nt1:106)
        ready("gallery-item-0",app)
        absent(["catalogue-options-close"],app); guard !el("catalogue-options-close",app).exists else { XCTFail("NT1 state 106"); return }; NT1.mark(106,"result")
        // R8-step 7 catalogue-options
        guard !el("catalogue-option-9993",app).exists else { XCTFail("NT1 state 107"); return }; tap("catalogue-options",app,nt1:107)
        ready("catalogue-option-9993",app)
        XCTAssertEqual(el("catalogue-option-9993",app).value as? String,changed); guard el("catalogue-option-9993",app).exists else { XCTFail("NT1 state 107"); return }; NT1.mark(107,"result")
        // R8-step 8 catalogue-option-9993
        guard el("catalogue-option-9993",app).value as? String == changed else { XCTFail("NT1 state 108"); return }; tap("catalogue-option-9993",app,nt1:108)
        expect("switch restored") { self.el("catalogue-option-9993",app).value as? String == initial }; guard el("catalogue-option-9993",app).value as? String == initial else { XCTFail("NT1 state 108"); return }; NT1.mark(108,"result")
        // R8-step 9 catalogue-options-close
        guard el("catalogue-options-close",app).exists else { XCTFail("NT1 state 109"); return }; tap("catalogue-options-close",app,nt1:109)
        ready("gallery-item-0",app)
        absent(["catalogue-options-close"],app); guard !el("catalogue-options-close",app).exists else { XCTFail("NT1 state 109"); return }; NT1.mark(109,"result")
        // R8-step 10 panel-done
        tap("panel-done",app)
        ready("album",app)
    }
    @MainActor func testR8LastCreditChrome() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previous = device.orientation
        device.orientation = .landscapeLeft
        let app = launch()
        defer {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            if previous.isPortrait || previous.isLandscape { device.orientation=previous }
        }
        // R8-step 1 chapters
        tap("chapters",app)
        ready("album",app)
        // R8-step 2 staff
        tap("staff",app)
        ready("credit-hide",app)
        expect("last credit",15) { self.el("credit-page",app).label == "2 / 2" && !self.el("credit-next",app).isEnabled }
        ready("credit-original-export",app)
        absent(["credit-text","credit-export"],app)
        // R8-step 3 credit-hide
        tap("credit-hide",app)
        ready("credit-picture",app)
        absent(["credit-next","credit-text","credit-original-export","credit-hide","panel-done"],app)
        // R8-step 4 credit-picture
        tap("credit-picture",app)
        ready("credit-original-export",app)
        absent(["credit-text","credit-export"],app)
        XCTAssertEqual(el("credit-page",app).label,"2 / 2")
        // R8-step 5 panel-done
        tap("panel-done",app)
        ready("staff",app)
        absent(["credit-page"],app)
    }
    @MainActor func testR8FlatStaffChrome() throws { NT1.begin(3); defer { NT1.end(3) }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previous = device.orientation
        device.orientation = .landscapeLeft
        let app = launch()
        defer {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            if previous.isPortrait || previous.isLandscape { device.orientation=previous }
        }
        // R8-step 1 chapters
        tap("chapters",app)
        ready("album",app)
        // R8-step 2 staff-messages
        guard !el("staff-item-1",app).exists else { XCTFail("NT1 state 302"); return }; tap("staff-messages",app,nt1:302)
        ready("staff-item-1",app); guard el("staff-item-1",app).exists else { XCTFail("NT1 state 302"); return }; NT1.mark(302,"result")
        // R8-step 3 staff-item-1
        guard !el("staff-sheet",app).exists else { XCTFail("NT1 state 303"); return }; tap("staff-item-1",app,nt1:303)
        ready("staff-sheet",app)
        ready("staff-original-export",app)
        absent(["staff-list-back","staff-text","staff-export"],app)
        let title = el("staff-sheet",app).label; guard el("staff-sheet",app).exists else { XCTFail("NT1 state 303"); return }; NT1.mark(303,"result")
        // R8-step 4 staff-hide
        guard el("staff-original-export",app).exists else { XCTFail("NT1 state 304"); return }; tap("staff-hide",app,nt1:304)
        ready("staff-sheet",app)
        absent(["staff-hide","staff-page-back","staff-item-1","staff-original-export"],app); guard !el("staff-original-export",app).exists else { XCTFail("NT1 state 304"); return }; NT1.mark(304,"result")
        // R8-step 5 staff-sheet
        guard !el("staff-original-export",app).exists else { XCTFail("NT1 state 305"); return }; tap("staff-sheet",app,nt1:305)
        ready("staff-page-back",app)
        XCTAssertEqual(el("staff-sheet",app).label,title)
        ready("staff-original-export",app)
        absent(["staff-text","staff-export"],app); guard el("staff-original-export",app).exists else { XCTFail("NT1 state 305"); return }; NT1.mark(305,"result")
        // R8-step 6 staff-page-back
        guard el("staff-sheet",app).exists else { XCTFail("NT1 state 306"); return }; tap("staff-page-back",app,nt1:306)
        ready("staff-item-1",app)
        absent(["staff-sheet","staff-messages"],app); guard !el("staff-sheet",app).exists else { XCTFail("NT1 state 306"); return }; NT1.mark(306,"result")
        // R8-step 7 staff-list-back
        guard el("staff-list-back",app).exists else { XCTFail("NT1 state 307"); return }; tap("staff-list-back",app,nt1:307)
        ready("staff-messages",app)
        absent(["staff-list-back"],app); guard !el("staff-list-back",app).exists else { XCTFail("NT1 state 307"); return }; NT1.mark(307,"result")
    }
    @MainActor func testR8StaffOptionalNote() throws { NT1.begin(4); defer { NT1.end(4) }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previous = device.orientation
        device.orientation = .landscapeLeft
        let app = launch(["-ExtrasTips8"])
        defer {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            if previous.isPortrait || previous.isLandscape { device.orientation=previous }
        }
        // R8-step 1 chapters
        tap("chapters",app)
        ready("album",app)
        // R8-step 2 staff-messages
        tap("staff-messages",app)
        ready("staff-item-0",app)
        // R8-step 3 staff-item-0
        guard !el("staff-sheet",app).exists else { XCTFail("NT1 state 403"); return }; tap("staff-item-0",app,nt1:403)
        ready("staff-sheet",app)
        ready("staff-original-export",app)
        XCTAssertTrue(el("staff-note",app).waitForExistence(timeout:5))
        absent(["staff-export"],app); guard el("staff-note",app).exists else { XCTFail("NT1 state 403"); return }; NT1.mark(403,"result")
        // R8-step 4 staff-text
        guard el("staff-note",app).exists else { XCTFail("NT1 state 404"); return }; tap("staff-text",app,nt1:404)
        ready("staff-original-export",app)
        absent(["staff-note","staff-export"],app); guard !el("staff-note",app).exists else { XCTFail("NT1 state 404"); return }; NT1.mark(404,"result")
        // R8-step 5 staff-hide
        guard el("staff-original-export",app).exists else { XCTFail("NT1 state 405"); return }; tap("staff-hide",app,nt1:405)
        ready("staff-sheet",app)
        absent(["staff-note","staff-original-export","staff-page-back"],app); guard !el("staff-original-export",app).exists else { XCTFail("NT1 state 405"); return }; NT1.mark(405,"result")
        // R8-step 6 staff-sheet
        guard !el("staff-text",app).exists else { XCTFail("NT1 state 406"); return }; tap("staff-sheet",app,nt1:406)
        ready("staff-text",app)
        absent(["staff-note","staff-export"],app); guard el("staff-text",app).exists else { XCTFail("NT1 state 406"); return }; NT1.mark(406,"result")
        // R8-step 7 staff-text
        guard !el("staff-note",app).exists else { XCTFail("NT1 state 407"); return }; tap("staff-text",app,nt1:407)
        ready("staff-original-export",app)
        XCTAssertTrue(el("staff-note",app).waitForExistence(timeout:5))
        absent(["staff-export"],app); guard el("staff-note",app).exists else { XCTFail("NT1 state 407"); return }; NT1.mark(407,"result")
        // R8-step 8 staff-page-back
        tap("staff-page-back",app)
        ready("staff-item-0",app)
        absent(["staff-note"],app)
        // R8-step 9 staff-list-back
        tap("staff-list-back",app)
        ready("staff-messages",app)
    }
    @MainActor func testR8TipsPlateChrome() throws { NT1.begin(5); defer { NT1.end(5) }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previous = device.orientation
        device.orientation = .landscapeLeft
        let app = launch(["-ExtrasTips8"])
        defer {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            if previous.isPortrait || previous.isLandscape { device.orientation=previous }
        }
        // R8-step 1 chapters
        tap("chapters",app)
        ready("album",app)
        // R8-step 2 chronicle-tips
        guard !el("chronicle-tips-sheet",app).exists else { XCTFail("NT1 state 502"); return }; tap("chronicle-tips",app,nt1:502)
        ready("chronicle-tips-sheet",app)
        let initial = ready("chronicle-tips-text",app).label; guard el("chronicle-tips-sheet",app).exists else { XCTFail("NT1 state 502"); return }; NT1.mark(502,"result")
        // R8-step 3 chronicle-tips-text
        guard el("chronicle-tips-text",app).label == initial else { XCTFail("NT1 state 503"); return }; tap("chronicle-tips-text",app,nt1:503)
        ready("chronicle-tips-export",app)
        expect("tips hidden") { self.el("chronicle-tips-text",app).label != initial }
        let hidden = ready("chronicle-tips-text",app).label; guard hidden != initial else { XCTFail("NT1 state 503"); return }; NT1.mark(503,"result")
        // R8-step 4 chronicle-tips-hide
        guard el("chronicle-tips-text",app).exists else { XCTFail("NT1 state 504"); return }; tap("chronicle-tips-hide",app,nt1:504)
        ready("chronicle-tips-sheet",app)
        absent(["chronicle-tips-back","chronicle-tips-text","chronicle-tips-export"],app); guard !el("chronicle-tips-text",app).exists else { XCTFail("NT1 state 504"); return }; NT1.mark(504,"result")
        // R8-step 5 chronicle-tips-sheet
        guard !el("chronicle-tips-back",app).exists else { XCTFail("NT1 state 505"); return }; tap("chronicle-tips-sheet",app,nt1:505)
        ready("chronicle-tips-back",app)
        XCTAssertEqual(ready("chronicle-tips-text",app).label,hidden); guard el("chronicle-tips-back",app).exists else { XCTFail("NT1 state 505"); return }; NT1.mark(505,"result")
        // R8-step 6 chronicle-tips-text
        guard el("chronicle-tips-text",app).label == hidden else { XCTFail("NT1 state 506"); return }; tap("chronicle-tips-text",app,nt1:506)
        ready("chronicle-tips-export",app)
        expect("tips restored") { self.el("chronicle-tips-text",app).label == initial }; guard el("chronicle-tips-text",app).label == initial else { XCTFail("NT1 state 506"); return }; NT1.mark(506,"result")
        // R8-step 7 chronicle-tips-back
        guard el("chronicle-tips-sheet",app).exists else { XCTFail("NT1 state 507"); return }; tap("chronicle-tips-back",app,nt1:507)
        ready("chronicle-tips",app)
        absent(["chronicle-tips-sheet"],app); guard !el("chronicle-tips-sheet",app).exists else { XCTFail("NT1 state 507"); return }; NT1.mark(507,"result")
    }
    @MainActor func testR8ManagementDemoGuard() throws { NT1.begin(6); defer { NT1.end(6) }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previous = device.orientation
        device.orientation = .landscapeLeft
        let app = launch()
        defer {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            if previous.isPortrait || previous.isLandscape { device.orientation=previous }
        }
        // R8-step 1 chapters
        tap("chapters",app)
        ready("album",app)
        // R8-step 2 manage-works
        guard !el("read-settings",app).exists else { XCTFail("NT1 state 602"); return }; tap("manage-works",app,nt1:602)
        ready("panel-done",app)
        for id in ["update-pack","export-saves","import-saves","read-settings"] {
            let item = el(id,app)
            XCTAssertTrue(item.waitForExistence(timeout:5))
            XCTAssertFalse(item.isEnabled,id)
        }; guard el("read-settings",app).exists else { XCTFail("NT1 state 602"); return }; NT1.mark(602,"result")
        // R8-step 3 panel-done
        guard el("read-settings",app).exists else { XCTFail("NT1 state 603"); return }; tap("panel-done",app,nt1:603)
        ready("manage-works",app)
        absent(["read-settings","import-saves"],app); guard !el("read-settings",app).exists else { XCTFail("NT1 state 603"); return }; NT1.mark(603,"result")
        // R8-step 4 manage-works
        guard !el("read-settings",app).exists else { XCTFail("NT1 state 604"); return }; tap("manage-works",app,nt1:604)
        ready("panel-done",app)
        XCTAssertTrue(el("read-settings",app).waitForExistence(timeout:5))
        XCTAssertFalse(el("read-settings",app).isEnabled); guard el("read-settings",app).exists else { XCTFail("NT1 state 604"); return }; NT1.mark(604,"result")
        // R8-step 5 panel-done
        guard el("read-settings",app).exists else { XCTFail("NT1 state 605"); return }; tap("panel-done",app,nt1:605)
        ready("manage-works",app)
        absent(["read-settings","export-saves"],app); guard !el("read-settings",app).exists else { XCTFail("NT1 state 605"); return }; NT1.mark(605,"result")
    }
    @MainActor func testR8SyntheticStorageDoesNotClear() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previous = device.orientation
        device.orientation = .landscapeLeft
        let app = launch(["-R8NeutralStorage"])
        defer {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            if previous.isPortrait || previous.isLandscape { device.orientation=previous }
        }
        let marker = el("storage-neutral8",app)
        guard marker.waitForExistence(timeout:10) else { XCTFail("Missing neutral marker"); return }
        XCTAssertTrue(el("storage-confirm",app).exists)
        XCTAssertFalse(el("storage-confirm",app).isEnabled)
        // R8-step 1 storage-caches
        tap("storage-caches",app)
        ready("storage-confirm",app)
        // R8-step 2 storage-caches
        tap("storage-caches",app)
        expect("no action") { self.el("storage-confirm",app).exists && !self.el("storage-confirm",app).isEnabled }
        // R8-step 3 storage-cancel
        tap("storage-cancel",app)
        ready("chapters",app)
        absent(["storage-neutral8","storage-cancel","storage-confirm"],app)
    }
}

final class IndependentPortraitRoutes: XCTestCase {
    // Test runner sandbox only. Retain unmodified pixels from this app's own AX window.
    @MainActor private func windowProof12(_ code:Int,_ anchor:String) {
        func report(_ reason:Int,_ size:Int=0,_ digest:String="-",_ w:Int=0,_ h:Int=0) {
            let row="E12WIN \(code) \(reason) \(size) \(digest) \(w) \(h)\n"
            _ = fflush(nil)
            FileHandle.standardOutput.write(Data(row.utf8))
        }
        let keys=[1002:"portrait-setup",1008:"portrait-result-close",
                  1303:"setup-position-1",1311:"setup-background"]
        guard keys[code]==anchor,
              Bundle(for:IndependentPortraitRoutes.self).bundleIdentifier=="local.fairies.reader.uitests",
              app.launchArguments.contains("-R8Views"),app.launchArguments.contains("-ClassicDemo"),
              app.launchEnvironment["PORTRAIT_ROUTE"]=="guided",
              UUID(uuidString:app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] ?? "") != nil
            else { report(1); return }
        // The game's own modal containers are exposed as alerts on iOS.
        // Reject every alert that does not actually own this precise game action.
        let companions=[1002:"portrait-order",1008:"portrait-result-hide",
                        1303:"standing_next_0",1311:"standing_back_1"]
        guard let peer=companions[code] else { report(1); return }
        let owners=app.windows.containing(.button,identifier:anchor)
        let buttons=app.buttons.matching(identifier:anchor)
        @MainActor func checkedWindow() -> (XCUIElement,CGRect)? {
            guard app.state == .runningForeground else { report(2);return nil }
            guard app.keyboards.count==0 else { report(15);return nil }
            guard owners.count==1,buttons.count==1 else { report(3);return nil }
            let window=owners.firstMatch,button=buttons.firstMatch
            let frame=window.frame
            guard frame.width.isFinite,frame.height.isFinite,
                  frame.width>=600,frame.width<=1100,frame.height>=300,frame.height<=530,
                  frame.width>frame.height*1.7,
                  app.frame.insetBy(dx:-1,dy:-1).contains(frame),
                  !button.frame.isEmpty,frame.intersects(button.frame) else { report(4);return nil }
            // A second identifier must be present in the very same application window.
            guard window.descendants(matching:.any).matching(identifier:peer).count==1
                else { report(16);return nil }
            let dialogs=app.alerts.count
            guard dialogs<=3,
                  dialogs==0 || app.alerts.containing(.any,identifier:anchor).count==dialogs
                else { report(17);return nil }
            guard app.state == .runningForeground else { report(2);return nil }
            return (window,frame)
        }
        guard let (window,frame)=checkedWindow() else { return }
        let bytes=window.screenshot().pngRepresentation
        guard let (_,after)=checkedWindow() else { return }
        guard after==frame else { report(5);return }
        guard bytes.count>1024,bytes.count<=8_000_000,
              bytes.prefix(8).elementsEqual([137,80,78,71,13,10,26,10])
            else { report(6); return }
        let digest=SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        let fm=FileManager.default
        guard let cache=fm.urls(for:.cachesDirectory,in:.userDomainMask).first
            else { report(7); return }
        let folder=cache.appendingPathComponent("EarlyViews12",isDirectory:true)
        do {
            try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            try bytes.write(to:folder.appendingPathComponent("e12-\(code).png"),options:.atomic)
            report(0,bytes.count,digest,Int(frame.width.rounded()),Int(frame.height.rounded()))
        } catch { report(8) }
    }


    @MainActor private func optionKey(_ key:String)->String {
        switch key {
        case "蓝": return "setup-option-pose-0"
        case "绿": return "setup-option-expression-0"
        case "Neutral BG": return "setup-option-background-0"
        default: return key
        }
    }
    private func viewProbe(_ method:Int,_ step:Int,_ phase:Int) {
        _ = fflush(nil); FileHandle.standardOutput.write(Data(("V139 \(method) \(step) \(phase)\n").utf8))
    }
    // Only public test identifiers 1..4 and integer geometry leave this runner.
    @MainActor private func focusCode10(_ key:String) -> Int {
        switch key {
        case "portrait-result":return 1
        case "standing_back_1":return 2
        case "standing_back_2":return 3
        case "setup-background":return 4
        default:return 0
        }
    }
    // On this 3x phone, both edges must still coincide with physical pixels.
    // Never round a smaller tap area up to 44 pt or change any other route.
    @MainActor private func tallEnough11(_ key:String,_ rect:CGRect) -> Bool {
        if rect.height>=44 { return true }
        let lo=rect.minY, hi=rect.maxY
        guard key=="standing_back_1", lo.isFinite, hi.isFinite,
              lo>=0, hi<=1100, rect.size.height>0,
              44-rect.height<=2*max(lo.ulp,hi.ulp) else { return false }
        let a=lo*3, b=hi*3
        return abs(a-a.rounded())<=2*a.ulp && abs(b-b.rounded())<=2*b.ulp &&
               b.rounded()-a.rounded()==132
    }
    @MainActor private func sample10(_ key:String,_ phase:Int,_ stable:CGRect?=nil) -> CGRect? {
        let code=focusCode10(key)
        guard code>0 else { return nil }
        let any=app.descendants(matching:.any).matching(identifier:key)
        let buttons=app.buttons.matching(identifier:key)
        let owners=app.windows.containing(.button,identifier:key)
        let counts=[any.count,buttons.count,owners.count]
        var rect=CGRect.zero, window=CGRect.zero, mask=0
        if counts==[1,1,1] {
            let target=any.firstMatch
            if target.exists {
                rect=target.frame
                window=owners.firstMatch.frame
                if target.identifier==key { mask |= 1 }
                if target.isEnabled { mask |= 2 }
                if target.isHittable { mask |= 4 }
                if rect.width>=44 && tallEnough11(key,rect) { mask |= 8 }
                if window.width.isFinite && window.width>=window.height &&
                   window.height>0 && window.contains(rect) { mask |= 16 }
                if buttons.firstMatch.frame==rect && rect==target.frame { mask |= 32 }
                if stable==rect { mask |= 64 }
            }
        }
        let good=mask==127
        if phase==0 || phase==2 || good {
            let coords=[rect.minX,rect.minY,rect.width,rect.height,window.width,window.height].map {
                $0.isFinite && abs($0)<50000 ? Int(($0*1000).rounded()) : -50000000
            }
            let nums=[code,phase,mask]+counts+coords
            let line="FX10 "+nums.map { String($0) }.joined(separator:" ")+"\n"
            _ = fflush(nil)
            FileHandle.standardOutput.write(Data(line.utf8))
        }
        return mask & 63 == 63 ? rect:nil
    }
    @MainActor private func stable10(_ key:String) {
        guard (1...3).contains(focusCode10(key)) else { return }
        let deadline=ProcessInfo.processInfo.systemUptime+5
        var prior:CGRect?
        repeat {
            let rect=sample10(key,1,prior)
            if let rect,rect==prior { return }
            prior=rect
            Interaction9.pause()
        } while ProcessInfo.processInfo.systemUptime<deadline
        _ = sample10(key,2)
        XCTFail("Unstable or obscured portrait button \(focusCode10(key))")
    }

    @MainActor private func item(_ id:String)->XCUIElement {
        app.descendants(matching:.any).matching(identifier:optionKey(id)).firstMatch
    }
    @MainActor private lazy var app=XCUIApplication()
    @MainActor private func open(_ route:String) throws {
        continueAfterFailure=false
        XCTAssertTrue(["base","guided","index"].contains(route))
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments=["-ClassicDemo","-R8Views","-SpeechLocalMandarin","NO","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launchEnvironment["PORTRAIT_ROUTE"]=route
        app.launch()
        Interaction9.title(app)

    }
    @MainActor private func ready(_ id:String)->XCUIElement {
        let e=item(id)
        XCTAssertTrue(e.waitForExistence(timeout:20),id)
        return e
    }
    private func pv12(_ code:Int) {
        FileHandle.standardOutput.write(Data(("PV12 gate \(code)\n").utf8))
    }
    @MainActor private func pv12Flags(_ stage:Int) {
        let flags=previewCodes(["portrait-result","portrait-result-close","portrait-result-export",
                                "portrait-result-hide","picture-retry","picture-pending-restore",
                                "picture-restore-controls","setup-confirm","media-restore-controls"])
        FileHandle.standardOutput.write(Data(("PV12 preview \(stage) \(flags)\n").utf8))
    }
    @MainActor private func tap(_ id:String) {
        pv12(1)
        _ = sample10(id,0)
        if id=="portrait-result" { pv12Flags(1) }
        let rail=["portrait-order","portrait-clear","actor-previous","portrait-setup"]
        let grid=id.hasPrefix("portrait-home-") || id.hasPrefix("portrait-background-")
        let box=rail.contains(id) ? "@first":grid ? "@scroll":""
        if id=="portrait-result" && !item(id).waitForExistence(timeout:14) {
            let flags=previewCodes(["portrait-result","portrait-result-close","portrait-result-export",
                                    "portrait-result-hide","picture-retry","picture-pending-restore",
                                    "picture-restore-controls","setup-confirm","media-restore-controls"])
            FileHandle.standardOutput.write(Data(("PV12 preview 2 \(flags)\n").utf8))
            XCTFail("preview flags \(flags)")
            return
        }
        let e=Interaction9.ready(app,optionKey(id),box:box,line:#line)
        pv12(2)
        if id=="setup-background" { _ = sample10(id,2) }
        stable10(id)
        pv12(3)
        XCTAssertTrue(e.waitForExistence(timeout:20),id)
        let limit=ProcessInfo.processInfo.systemUptime+8
        while !(e.exists && e.isHittable && e.isEnabled && !e.frame.isEmpty) &&
            ProcessInfo.processInfo.systemUptime<limit { Interaction9.pause() }
        guard e.exists && e.isHittable && e.isEnabled && !e.frame.isEmpty else {
            XCTFail("not actionable "+Interaction9.details(app,id,line:#line)); return
        }
        let key=optionKey(id)
        if key != id {
            let owners=app.windows.containing(.button,identifier:key)
            let bounds=e.frame
            guard e.identifier==key, e.label==id, app.buttons.matching(identifier:key).count==1,
                  owners.count==1, bounds.width>=44, bounds.height>=44,
                  owners.firstMatch.frame.contains(bounds), bounds==e.frame else {
                XCTFail("option identity or bounds"); return
            }
        }
        pv12(4)
        e.tap()
        pv12(5)
    }
    @MainActor private func gone(_ id:String) {
        let e=item(id)
        let check=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false OR hittable == false"),object:e)
        XCTAssertEqual(XCTWaiter.wait(for:[check],timeout:5),.completed,id)
    }
    @MainActor func testPortraitOrderClearAndRecover() throws {
        try open("base")
        defer { app.terminate() }
        tap("chapters")
        _ = ready("show-cast")
        tap("show-cast")
        _ = ready("portrait-order")
        let old=ready("portrait-order").label; tap("portrait-order")
        _ = ready("portrait-order")
        XCTAssertNotEqual(item("portrait-order").label,old)
        tap("portrait-order")
        _ = ready("portrait-order")
        XCTAssertEqual(item("portrait-order").label,old)
        tap("portrait-clear")
        _ = ready("portrait-clear")
        XCTAssertFalse(item("portrait-clear").isEnabled); gone("pose-list")
        tap("actor-previous")
        _ = ready("pose-list")
        XCTAssertTrue(ready("portrait-clear").isEnabled)
    }
    @MainActor func testPortraitSetupCancelAndBack() throws {
        try open("guided")
        defer { app.terminate() }
        tap("chapters")
        _ = ready("show-cast")
        tap("show-cast")
        _ = ready("portrait-order")
        tap("portrait-setup")
        _ = ready("standing_next_0")
        tap("standing_next_0")
        _ = ready("setup-background")
        XCTAssertFalse(ready("standing_next_2").isEnabled)
        tap("setup-background")
        _ = ready("Neutral BG")
        tap("setup-close")
        _ = ready("setup-background")
        XCTAssertFalse(ready("standing_next_2").isEnabled)
        tap("standing_back_1")
        _ = ready("standing_next_0")
        tap("setup-close")
        _ = ready("portrait-setup")
    }
    @MainActor func testPortraitResultBarRoundTrip() throws {
        viewProbe(10,0,0)
        try open("guided")
        defer { app.terminate() }
        viewProbe(10,1,1)
        tap("chapters")
        viewProbe(10,1,2)
        _ = ready("show-cast")
        viewProbe(10,2,1)
        tap("show-cast")
        viewProbe(10,2,2)
        _ = ready("portrait-order")
        windowProof12(1002,"portrait-setup")
        viewProbe(10,3,1)
        tap("portrait-setup")
        viewProbe(10,3,2)
        _ = ready("standing_next_0")
        viewProbe(10,4,1)
        tap("standing_next_0")
        viewProbe(10,4,2)
        _ = ready("setup-background")
        XCTAssertFalse(ready("standing_next_2").isEnabled)
        viewProbe(10,5,1)
        tap("setup-background")
        viewProbe(10,5,2)
        _ = ready("Neutral BG")
        viewProbe(10,6,1)
        tap("Neutral BG")
        viewProbe(10,6,2)
        _ = ready("standing_next_2")
        XCTAssertTrue(item("standing_next_2").isEnabled)
        viewProbe(10,7,1)
        tap("standing_next_2")
        viewProbe(10,7,2)
        _ = ready("setup-confirm")
        viewProbe(10,8,1)
        tap("setup-confirm")
        viewProbe(10,8,2)
        pv12Flags(0)
        _ = ready("portrait-result-close")
        windowProof12(1008,"portrait-result-close")
        viewProbe(10,9,1)
        tap("portrait-result")
        viewProbe(10,9,2)
        _ = ready("portrait-result")
        gone("portrait-result-close")
        gone("portrait-result-export")
        gone("portrait-result-hide")
        viewProbe(10,10,1)
        tap("portrait-result")
        viewProbe(10,10,2)
        _ = ready("portrait-result-close")
        viewProbe(10,11,1)
        tap("portrait-result-close")
        viewProbe(10,11,2)
        _ = ready("setup-confirm")
        viewProbe(10,12,1)
        tap("setup-confirm")
        viewProbe(10,12,2)
        _ = ready("portrait-result-close")
        viewProbe(10,13,3)
    }
    @MainActor func testIndexedDraftAndCombinedReturn() throws {
        try open("index")
        defer { app.terminate() }
        tap("chapters")
        _ = ready("show-cast")
        tap("show-cast")
        _ = ready("portrait-home-0")
        tap("portrait-home-0")
        _ = ready("portrait-variant")
        let old=ready("portrait-variant").label; tap("portrait-variant")
        _ = ready("portrait-variant")
        XCTAssertNotEqual(item("portrait-variant").label,old)
        tap("portrait-back")
        _ = ready("portrait-home-3")
        tap("portrait-home-3")
        _ = ready("portrait-background-0")
        tap("portrait-background-0")
        _ = ready("portrait-preview-close")
        tap("portrait-preview-close")
        _ = ready("portrait-home-4")
        tap("portrait-home-4")
        _ = ready("portrait-preview-close")
        tap("portrait-stage")
        _ = ready("portrait-home-4")
    }
    private enum GuidedIssue: Error { case state, control }

    @MainActor private func observe(_ state: @autoclosure () throws -> Bool,_ event: Int = 0, line: UInt = #line) throws {
        let deadline=ProcessInfo.processInfo.systemUptime+4
        var accepted=try state()
        while !accepted && ProcessInfo.processInfo.systemUptime<deadline {
            Interaction9.pause()
            accepted=try state()
        }
        guard accepted else { XCTFail("guided state \(line)"); throw GuidedIssue.state }
        NT1.mark(event,"result")
    }
    @MainActor private func tap(_ key: String,_ event: Int,line: UInt = #line) throws {
        pv12(1)
        _ = sample10(key,0)
        let box=key=="portrait-setup" ? "@first" : ""
        let target=Interaction9.ready(app,optionKey(key),box:box,line:line)
        pv12(2)
        if key=="setup-background" { _ = sample10(key,2) }
        stable10(key)
        pv12(3)
        let owners=app.windows.containing(.button,identifier:optionKey(key))
        guard owners.count==1 else {
            XCTFail("guided owner \(line)"); throw GuidedIssue.control
        }
        let bounds=target.frame
        let window=owners.firstMatch.frame
        let named=["蓝","绿","Neutral BG"].contains(key)
        guard target.exists, target.isHittable, target.isEnabled,
              target.identifier==optionKey(key),
              named ? target.label==key : target.identifier==key,
              window.width>=window.height, window.height>0, window.width.isFinite,
              bounds.width>=44, tallEnough11(key,bounds), window.contains(bounds),
              bounds==target.frame else {
            XCTFail("guided target \(line)"); throw GuidedIssue.control
        }
        if key.hasPrefix("setup-position-") {
            let fields=[bounds.minX,bounds.minY,bounds.width,bounds.height,window.width,window.height]
            let numbers=fields.map { Int(($0*1000).rounded()) }
            let line="PV12 rect "+numbers.map(String.init).joined(separator:" ")+"\n"
            FileHandle.standardOutput.write(Data(line.utf8))
        }
        pv12(4)
        NT1.mark(event,"before")
        target.tap()
        NT1.mark(event,"action")
        pv12(5)
    }
    @MainActor private func mainPlacement() throws -> [String] {
        try observe(item("portrait-setup").waitForExistence(timeout:8) && !item("setup-close").exists)
        let ids=["portrait-position-0","portrait-position-1","portrait-position-2","actor-list","pose-list"]
        let names=ids.map { item($0).label }
        try observe(!names.contains("") && !names[0].contains("◆") && names[1].contains("◆") &&
                    !names[2].contains("◆") && names[3].contains("海港"))
        return names
    }
    @MainActor private func placementLabels() -> [String] {
        (0..<3).map { item("setup-position-\($0)").label }
    }
    @MainActor private func emptyPlacement() throws -> [String] {
        try observe(item("standing_next_0").waitForExistence(timeout:8))
        let labels=placementLabels()
        try observe(Set(labels).count==3 && !labels.contains("") && !labels.contains { $0.contains("海港") })
        try observe(placement(labels,0))
        return labels
    }
    @MainActor private func placement(_ original: [String],_ mask: Int,
                                      faces: Bool = false, complete: Bool = false) -> Bool {
        let next=faces ? "standing_next_1":"standing_next_0"
        guard item(next).waitForExistence(timeout:8),
              item(next).isEnabled == (!faces || complete),
              item("standing_back_0").exists == faces, !item("standing_clear").exists else { return false }
        let names=placementLabels()
        for i in 0..<3 {
            let filled = mask & (1 << i) != 0
            guard item("setup-position-\(i)").isEnabled == (!faces || filled) else { return false }
            if filled {
                guard names[i] != original[i] && names[i].contains("海港") else { return false }
                if faces && names[i].contains("绿") != complete { return false }
            } else if names[i] != original[i] { return false }
        }
        return true
    }
    @MainActor private func panel(_ marker: String,_ hidden: String) -> Bool {
        item(marker).waitForExistence(timeout:8) && item(marker).isEnabled && !item(hidden).exists
    }
    @MainActor private func previewCodes(_ keys:[String]) -> String {
        var states=[app.state == .runningForeground ? 1 : 0,app.alerts.count,app.keyboards.count]
        for key in keys {
            let nodes=app.descendants(matching:.any).matching(identifier:optionKey(key))
            let count=nodes.count
            if count==0 { states.append(0);continue }
            if count>1 { states.append(4);continue }
            let control=nodes.firstMatch
            states.append(!control.isEnabled ? 1 : control.isHittable ? 3:2)
        }
        return states.map(String.init).joined(separator:",")
    }
    @MainActor private func poseOptions() -> Bool {
        let limit=ProcessInfo.processInfo.systemUptime+14
        repeat {
            if item("standing_clear").exists && item("standing_clear").isEnabled &&
                !item("standing_next_0").exists && !item("setup-position-1").exists &&
                item("蓝").exists {
                return true
            }
            Interaction9.pause()
        } while ProcessInfo.processInfo.systemUptime<limit
        let flags=previewCodes(["standing_clear","standing_next_0","setup-position-1",
                                "蓝","setup-group-0","standing_type_normal","setup-close"])
        let buttons=app.buttons.matching(NSPredicate(format:"label == %@", "蓝")).count
        FileHandle.standardOutput.write(Data(("PV12 chooser \(flags) \(buttons)\n").utf8))
        XCTFail("chooser flags \(flags) labels \(buttons)")
        return false
    }
    @MainActor private func backdrop(_ selected: Bool) -> Bool {
        panel("setup-background","setup-confirm") && item("standing_back_1").isEnabled &&
        item("standing_next_2").exists && item("standing_next_2").isEnabled==selected
    }

    @MainActor func testGuidedPositionsRemainIndependent() throws {
        NT1.begin(12); defer { NT1.end(12) }
        try open("guided")
        defer { app.terminate() }
        try tap("chapters",0)
        try observe(item("show-cast").waitForExistence(timeout:8))
        try tap("show-cast",0)
        let main=try mainPlacement()
        try observe(!item("standing_next_0").exists)
        try tap("portrait-setup",0)
        let original=try emptyPlacement()
        try observe(!item("portrait-setup").exists)
        try tap("setup-position-0",1204)
        try observe(poseOptions(),1204)
        try tap("蓝",0)
        try observe(placement(original,1))
        let left=item("setup-position-0").label
        try tap("setup-position-1",1206)
        try observe(poseOptions(),1206)
        try tap("蓝",0)
        try observe(placement(original,3) && item("setup-position-0").label==left)
        let middle=item("setup-position-1").label
        try tap("setup-position-2",1208)
        try observe(poseOptions(),1208)
        try tap("蓝",0)
        try observe(placement(original,7) && item("setup-position-0").label==left &&
                    item("setup-position-1").label==middle)
        let right=item("setup-position-2").label
        try tap("setup-position-1",0)
        try observe(poseOptions())
        try tap("standing_clear",1211)
        try observe(placement(original,5) && placementLabels()==[left,original[1],right],1211)
        try tap("setup-close",0)
        try observe(try mainPlacement()==main)
        try tap("portrait-setup",0)
        try observe(try emptyPlacement()==original)
        try tap("setup-close",0)
        try observe(try mainPlacement()==main)
    }

    @MainActor func testGuidedStepBackKeepsFaceAndBackdrop() throws {
        NT1.begin(13); defer { NT1.end(13) }
        viewProbe(13,0,0)
        try open("guided")
        defer { app.terminate() }
        viewProbe(13,1,1)
        try tap("chapters",0)
        viewProbe(13,1,2)
        try observe(item("show-cast").waitForExistence(timeout:8))
        viewProbe(13,2,1)
        try tap("show-cast",0)
        viewProbe(13,2,2)
        let main=try mainPlacement()
        try observe(!item("standing_next_0").exists)
        viewProbe(13,3,1)
        try tap("portrait-setup",0)
        viewProbe(13,3,2)
        let original=try emptyPlacement()
        try observe(!item("portrait-setup").exists)
        windowProof12(1303,"setup-position-1")
        viewProbe(13,4,1)
        try tap("setup-position-1",0)
        viewProbe(13,4,2)
        try observe(poseOptions())
        viewProbe(13,5,1)
        try tap("蓝",0)
        viewProbe(13,5,2)
        try observe(placement(original,2))
        let poses=placementLabels()
        viewProbe(13,6,1)
        try tap("standing_next_0",0)
        viewProbe(13,6,2)
        try observe(placement(original,2,faces:true))
        viewProbe(13,7,1)
        try tap("standing_back_0",1307)
        viewProbe(13,7,2)
        try observe(placement(original,2) && placementLabels()==poses,1307)
        viewProbe(13,8,1)
        try tap("standing_next_0",0)
        viewProbe(13,8,2)
        try observe(placement(original,2,faces:true))
        viewProbe(13,9,1)
        try tap("setup-position-1",0)
        viewProbe(13,9,2)
        try observe(panel("绿","standing_next_1") && !item("standing_clear").exists)
        viewProbe(13,10,1)
        try tap("绿",0)
        viewProbe(13,10,2)
        try observe(placement(original,2,faces:true,complete:true))
        let faces=placementLabels()
        viewProbe(13,11,1)
        try tap("standing_next_1",1311)
        viewProbe(13,11,2)
        try observe(backdrop(false) && !item("standing_next_1").exists,1311)
        windowProof12(1311,"setup-background")
        viewProbe(13,12,1)
        try tap("standing_back_1",0)
        viewProbe(13,12,2)
        try observe(placement(original,2,faces:true,complete:true) && placementLabels()==faces)
        viewProbe(13,13,1)
        try tap("standing_next_1",0)
        viewProbe(13,13,2)
        try observe(backdrop(false))
        let old=item("setup-background").label
        viewProbe(13,14,1)
        try tap("setup-background",0)
        viewProbe(13,14,2)
        try observe(panel("Neutral BG","setup-background"))
        viewProbe(13,15,1)
        try tap("Neutral BG",0)
        viewProbe(13,15,2)
        try observe(backdrop(true))
        let chosen=item("setup-background").label
        try observe(!chosen.isEmpty && old != chosen)
        viewProbe(13,16,1)
        try tap("standing_next_2",0)
        viewProbe(13,16,2)
        try observe(panel("standing_back_2","setup-background") && item("setup-confirm").isEnabled)
        viewProbe(13,17,1)
        try tap("standing_back_2",1317)
        viewProbe(13,17,2)
        try observe(backdrop(true) && item("setup-background").label==chosen,1317)
        viewProbe(13,18,1)
        try tap("standing_next_2",0)
        viewProbe(13,18,2)
        try observe(panel("standing_back_2","setup-background") && item("setup-confirm").isEnabled)
        viewProbe(13,19,1)
        try tap("setup-close",0)
        viewProbe(13,19,2)
        try observe(try mainPlacement()==main)
        viewProbe(13,20,1)
        try tap("portrait-setup",0)
        viewProbe(13,20,2)
        try observe(try emptyPlacement()==original)
        viewProbe(13,21,1)
        try tap("setup-close",0)
        viewProbe(13,21,2)
        try observe(try mainPlacement()==main)
        viewProbe(13,22,3)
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
#endif
