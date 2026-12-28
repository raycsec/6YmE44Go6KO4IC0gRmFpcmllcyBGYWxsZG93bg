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
    @MainActor private func tap(_ id: String, _ app: XCUIApplication) {
        ready(id,app).tap()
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

    @MainActor func testR8GalleryLayerRoundTrip() throws {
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
        tap("catalogue-options",app)
        ready("catalogue-option-9993",app)
        let initial = try XCTUnwrap(el("catalogue-option-9993",app).value as? String)
        XCTAssertFalse(initial.isEmpty)
        // R8-step 5 catalogue-option-9993
        tap("catalogue-option-9993",app)
        expect("switch changed") { (self.el("catalogue-option-9993",app).value as? String).map { !$0.isEmpty && $0 != initial } == true }
        let changed = try XCTUnwrap(el("catalogue-option-9993",app).value as? String)
        // R8-step 6 catalogue-options-close
        tap("catalogue-options-close",app)
        ready("gallery-item-0",app)
        absent(["catalogue-options-close"],app)
        // R8-step 7 catalogue-options
        tap("catalogue-options",app)
        ready("catalogue-option-9993",app)
        XCTAssertEqual(el("catalogue-option-9993",app).value as? String,changed)
        // R8-step 8 catalogue-option-9993
        tap("catalogue-option-9993",app)
        expect("switch restored") { self.el("catalogue-option-9993",app).value as? String == initial }
        // R8-step 9 catalogue-options-close
        tap("catalogue-options-close",app)
        ready("gallery-item-0",app)
        absent(["catalogue-options-close"],app)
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
    @MainActor func testR8FlatStaffChrome() throws {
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
        tap("staff-messages",app)
        ready("staff-item-1",app)
        // R8-step 3 staff-item-1
        tap("staff-item-1",app)
        ready("staff-sheet",app)
        ready("staff-original-export",app)
        absent(["staff-list-back","staff-text","staff-export"],app)
        let title = el("staff-sheet",app).label
        // R8-step 4 staff-hide
        tap("staff-hide",app)
        ready("staff-sheet",app)
        absent(["staff-hide","staff-page-back","staff-item-1","staff-original-export"],app)
        // R8-step 5 staff-sheet
        tap("staff-sheet",app)
        ready("staff-page-back",app)
        XCTAssertEqual(el("staff-sheet",app).label,title)
        ready("staff-original-export",app)
        absent(["staff-text","staff-export"],app)
        // R8-step 6 staff-page-back
        tap("staff-page-back",app)
        ready("staff-item-1",app)
        absent(["staff-sheet","staff-messages"],app)
        // R8-step 7 staff-list-back
        tap("staff-list-back",app)
        ready("staff-messages",app)
        absent(["staff-list-back"],app)
    }
    @MainActor func testR8StaffOptionalNote() throws {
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
        tap("staff-item-0",app)
        ready("staff-sheet",app)
        ready("staff-original-export",app)
        XCTAssertTrue(el("staff-note",app).waitForExistence(timeout:5))
        absent(["staff-export"],app)
        // R8-step 4 staff-text
        tap("staff-text",app)
        ready("staff-original-export",app)
        absent(["staff-note","staff-export"],app)
        // R8-step 5 staff-hide
        tap("staff-hide",app)
        ready("staff-sheet",app)
        absent(["staff-note","staff-original-export","staff-page-back"],app)
        // R8-step 6 staff-sheet
        tap("staff-sheet",app)
        ready("staff-text",app)
        absent(["staff-note","staff-export"],app)
        // R8-step 7 staff-text
        tap("staff-text",app)
        ready("staff-original-export",app)
        XCTAssertTrue(el("staff-note",app).waitForExistence(timeout:5))
        absent(["staff-export"],app)
        // R8-step 8 staff-page-back
        tap("staff-page-back",app)
        ready("staff-item-0",app)
        absent(["staff-note"],app)
        // R8-step 9 staff-list-back
        tap("staff-list-back",app)
        ready("staff-messages",app)
    }
    @MainActor func testR8TipsPlateChrome() throws {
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
        tap("chronicle-tips",app)
        ready("chronicle-tips-sheet",app)
        let initial = ready("chronicle-tips-text",app).label
        // R8-step 3 chronicle-tips-text
        tap("chronicle-tips-text",app)
        ready("chronicle-tips-export",app)
        expect("tips hidden") { self.el("chronicle-tips-text",app).label != initial }
        let hidden = ready("chronicle-tips-text",app).label
        // R8-step 4 chronicle-tips-hide
        tap("chronicle-tips-hide",app)
        ready("chronicle-tips-sheet",app)
        absent(["chronicle-tips-back","chronicle-tips-text","chronicle-tips-export"],app)
        // R8-step 5 chronicle-tips-sheet
        tap("chronicle-tips-sheet",app)
        ready("chronicle-tips-back",app)
        XCTAssertEqual(ready("chronicle-tips-text",app).label,hidden)
        // R8-step 6 chronicle-tips-text
        tap("chronicle-tips-text",app)
        ready("chronicle-tips-export",app)
        expect("tips restored") { self.el("chronicle-tips-text",app).label == initial }
        // R8-step 7 chronicle-tips-back
        tap("chronicle-tips-back",app)
        ready("chronicle-tips",app)
        absent(["chronicle-tips-sheet"],app)
    }
    @MainActor func testR8ManagementDemoGuard() throws {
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
        tap("manage-works",app)
        ready("panel-done",app)
        for id in ["update-pack","export-saves","import-saves","read-settings"] {
            let item = el(id,app)
            XCTAssertTrue(item.waitForExistence(timeout:5))
            XCTAssertFalse(item.isEnabled,id)
        }
        // R8-step 3 panel-done
        tap("panel-done",app)
        ready("manage-works",app)
        absent(["read-settings","import-saves"],app)
        // R8-step 4 manage-works
        tap("manage-works",app)
        ready("panel-done",app)
        XCTAssertTrue(el("read-settings",app).waitForExistence(timeout:5))
        XCTAssertFalse(el("read-settings",app).isEnabled)
        // R8-step 5 panel-done
        tap("panel-done",app)
        ready("manage-works",app)
        absent(["read-settings","export-saves"],app)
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
    @MainActor private func item(_ id:String)->XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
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
    @MainActor private func tap(_ id:String) {
        let rail=["portrait-order","portrait-clear","actor-previous","portrait-setup"]
        let grid=id.hasPrefix("portrait-home-") || id.hasPrefix("portrait-background-")
        let box=rail.contains(id) ? "@first":grid ? "@scroll":""
        let e=Interaction9.ready(app,id,box:box,line:#line)
        XCTAssertTrue(e.waitForExistence(timeout:20),id)
        let w=XCTNSPredicateExpectation(predicate:NSPredicate(format:"hittable == true AND enabled == true"),object:e)
        XCTAssertEqual(XCTWaiter.wait(for:[w],timeout:8),.completed,id)
        XCTAssertTrue(e.isEnabled,id)
        e.tap()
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
        tap("Neutral BG")
        _ = ready("standing_next_2")
        XCTAssertTrue(item("standing_next_2").isEnabled)
        tap("standing_next_2")
        _ = ready("setup-confirm")
        tap("setup-confirm")
        _ = ready("portrait-result-close")
        tap("portrait-result")
        _ = ready("portrait-result")
        gone("portrait-result-close")
        tap("portrait-result")
        _ = ready("portrait-result-close")
        tap("portrait-result-close")
        _ = ready("setup-confirm")
        tap("setup-confirm")
        _ = ready("portrait-result-close")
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
}
#endif
