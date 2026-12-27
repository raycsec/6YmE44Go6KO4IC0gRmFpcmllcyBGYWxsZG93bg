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

final class IndependentReach9: XCTestCase {
    @MainActor private func item(_ id:String, _ app:XCUIApplication) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func check(_ name:String, _ seconds:TimeInterval = 8, _ predicate:@MainActor ()->Bool) {
        let deadline=Date().addingTimeInterval(seconds)
        while Date()<deadline {
            if predicate() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        }
        XCTFail("Readiness/transition failed \(name)")
    }
    @MainActor @discardableResult
    private func ready(_ id:String,_ app:XCUIApplication,line:UInt = #line)->XCUIElement {
        let rail=["actor-list","actor-next","pose-list","face-list","portrait-variant-accessory",
                  "portrait-export","portrait-close"].contains(id)
        return Interaction9.ready(app,id,box:rail ? "@first":"",line:line)
    }
    @MainActor private func gone(_ id:String,_ app:XCUIApplication) {
        check(id) { !self.item(id,app).exists }
    }
    @MainActor private func openControl(_ id:String,_ app:XCUIApplication,_ scroll:String,
                                        line:UInt = #line) {
        Interaction9.ready(app,id,box:scroll,line:line).tap()
        if id=="reader-menu" {
            XCTAssertTrue(item("menu-actions",app).waitForExistence(timeout:18),"menu after reader tap")
            gone("reader-menu",app)
        }
        if id=="file-edit-cancel" {
            gone("file-edit-cancel",app)
            check("editor keyboard dismissed",16) { !app.keyboards.firstMatch.exists }
        }
    }
    @MainActor private func start(_ flags:[String])->XCUIApplication {
        let app=XCUIApplication()
        app.launchArguments=flags+["-SpeechLocalMandarin","NO","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        Interaction9.title(app)
        return app
    }

    @MainActor func testR9PortraitSlotsAndVariantDoNotBleed() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.01.01 chapters
        openControl("chapters",app,"")
        ready("album",app)
        // reach9.01.02 show-cast
        openControl("show-cast",app,"")
        ready("portrait-export",app)
        let actor=ready("actor-list",app).label
        let original=ready("pose-list",app).label
        let f0=ready("face-list",app).label
        let variant=try XCTUnwrap(ready("portrait-variant-accessory",app).value as? String)
        // reach9.01.03 portrait-variant-accessory
        openControl("portrait-variant-accessory",app,"@first")
        ready("portrait-close",app)
        check("variant on") { self.item("pose-list",app).label != original }
        XCTAssertNotEqual(item("portrait-variant-accessory",app).value as? String,variant)
        XCTAssertEqual(item("face-list",app).label,f0)
        // reach9.01.04 portrait-variant-accessory
        openControl("portrait-variant-accessory",app,"@first")
        ready("portrait-close",app)
        check("variant off") { self.item("pose-list",app).label == original }
        XCTAssertEqual(item("portrait-variant-accessory",app).value as? String,variant)
        // reach9.01.05 pose-next
        openControl("pose-next",app,"@first")
        ready("portrait-close",app)
        gone("portrait-variant-accessory",app)
        let nextPose=item("pose-list",app).label
        XCTAssertNotEqual(original,nextPose)
        // reach9.01.06 pose-previous
        openControl("pose-previous",app,"@first")
        ready("portrait-variant-accessory",app)
        XCTAssertEqual(item("pose-list",app).label,original)
        // reach9.01.07 pose-list
        openControl("pose-list",app,"@first")
        ready("pose-item-1",app)
        // reach9.01.08 pose-item-1
        openControl("pose-item-1",app,"")
        ready("pose-list",app)
        gone("pose-item-1",app)
        XCTAssertEqual(item("pose-list",app).label,nextPose)
        // reach9.01.09 portrait-position-0
        openControl("portrait-position-0",app,"@first")
        ready("actor-next",app)
        gone("pose-list",app)
        // reach9.01.10 actor-next
        openControl("actor-next",app,"@first")
        ready("pose-list",app)
        XCTAssertEqual(item("actor-list",app).label,actor)
        // reach9.01.11 actor-list
        openControl("actor-list",app,"@first")
        ready("actor-item-1",app)
        // reach9.01.12 actor-item-1
        openControl("actor-item-1",app,"")
        ready("actor-list",app)
        gone("actor-item-1",app)
        let left=ready("actor-list",app).label
        XCTAssertNotEqual(actor,left)
        // reach9.01.13 portrait-position-1
        openControl("portrait-position-1",app,"@first")
        ready("pose-list",app)
        XCTAssertEqual(item("actor-list",app).label,actor)
        XCTAssertEqual(item("pose-list",app).label,nextPose)
        // reach9.01.14 face-next
        openControl("face-next",app,"@first")
        ready("face-list",app)
        check("next face") { self.item("face-list",app).label != f0 }
        let f1=item("face-list",app).label
        // reach9.01.15 face-previous
        openControl("face-previous",app,"@first")
        ready("face-list",app)
        XCTAssertEqual(item("face-list",app).label,f0)
        // reach9.01.16 face-list
        openControl("face-list",app,"@first")
        ready("face-item-1",app)
        // reach9.01.17 face-item-1
        openControl("face-item-1",app,"")
        ready("face-list",app)
        gone("face-item-1",app)
        XCTAssertEqual(item("face-list",app).label,f1)
        XCTAssertEqual(item("pose-list",app).label,nextPose)
        // reach9.01.18 portrait-position-2
        openControl("portrait-position-2",app,"@first")
        ready("actor-next",app)
        gone("pose-list",app)
        // reach9.01.19 portrait-position-0
        openControl("portrait-position-0",app,"@first")
        ready("portrait-export",app)
        XCTAssertEqual(item("actor-list",app).label,left)
        // reach9.01.20 portrait-hide
        openControl("portrait-hide",app,"@first")
        ready("portrait-stage",app)
        gone("portrait-close",app)
        gone("portrait-order",app)
        // reach9.01.21 portrait-stage
        openControl("portrait-stage",app,"")
        ready("portrait-close",app)
        XCTAssertEqual(item("actor-list",app).label,left)
        // reach9.01.22 portrait-close
        openControl("portrait-close",app,"@first")
        ready("show-cast",app)
        gone("portrait-stage",app)
        // reach9.01.23 panel-done
        openControl("panel-done",app,"")
        ready("chapters",app)
    }
    @MainActor func testR9AlbumInputThenDetailSetAndRestore() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.02.01 chapters
        openControl("chapters",app,"")
        ready("album",app)
        // reach9.02.02 album
        openControl("album",app,"")
        ready("catalogue-tab",app)
        // reach9.02.03 catalogue-tab
        openControl("catalogue-tab",app,"")
        ready("gallery-item-0",app)
        // reach9.02.04 gallery-count
        openControl("gallery-count",app,"")
        ready("gallery-jump-field",app)
        gone("gallery-viewer",app)
        // reach9.02.05 gallery-jump-cancel
        openControl("gallery-jump-cancel",app,"")
        ready("gallery-item-0",app)
        gone("gallery-jump-field",app)
        // reach9.02.06 gallery-item-0
        openControl("gallery-item-0",app,"")
        ready("gallery-export",app)
        let first=ready("gallery-index",app).label
        // reach9.02.07 gallery-next
        openControl("gallery-next",app,"")
        ready("gallery-export",app)
        check("detail") { self.item("gallery-index",app).label != first }
        let detail=item("gallery-index",app).label
        // reach9.02.08 gallery-viewer
        openControl("gallery-viewer",app,"")
        ready("gallery-viewer",app)
        gone("gallery-index",app)
        gone("gallery-export",app)
        gone("gallery-close",app)
        // reach9.02.09 gallery-viewer
        openControl("gallery-viewer",app,"")
        ready("gallery-index",app)
        XCTAssertEqual(item("gallery-index",app).label,detail)
        // reach9.02.10 gallery-next-set
        openControl("gallery-next-set",app,"")
        ready("gallery-export",app)
        check("second set") { self.item("gallery-index",app).label == "2 / 2" }
        // reach9.02.11 gallery-prev-set
        openControl("gallery-prev-set",app,"")
        ready("gallery-export",app)
        check("first again") { self.item("gallery-index",app).label == first }
        // reach9.02.12 gallery-close
        openControl("gallery-close",app,"")
        ready("gallery-item-0",app)
        gone("gallery-viewer",app)
        // reach9.02.13 panel-done
        openControl("panel-done",app,"")
        ready("album",app)
        // reach9.02.14 panel-done
        openControl("panel-done",app,"")
        ready("chapters",app)
    }
    @MainActor func testR9CreditStopsAtEdgesAcrossReentry() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.03.01 chapters
        openControl("chapters",app,"")
        ready("album",app)
        // reach9.03.02 staff
        openControl("staff",app,"")
        ready("credit-page",app)
        check("last",15) { self.item("credit-page",app).label == "2 / 2" && !self.item("credit-next",app).isEnabled }
        // reach9.03.03 credit-play
        openControl("credit-play",app,"")
        ready("credit-page",app)
        check("start again",3) { self.item("credit-page",app).label == "1 / 2" && !self.item("credit-prev",app).isEnabled }
        // reach9.03.04 credit-play
        openControl("credit-play",app,"")
        ready("credit-next",app)
        XCTAssertEqual(item("credit-page",app).label,"1 / 2")
        // reach9.03.05 credit-next
        openControl("credit-next",app,"")
        ready("credit-prev",app)
        check("last stop") { !self.item("credit-next",app).isEnabled && self.item("credit-page",app).label == "2 / 2" }
        // reach9.03.06 credit-prev
        openControl("credit-prev",app,"")
        ready("credit-next",app)
        XCTAssertFalse(item("credit-prev",app).isEnabled)
        ready("credit-original-export",app)
        // reach9.03.07 panel-done
        openControl("panel-done",app,"")
        ready("staff",app)
        gone("credit-page",app)
        // reach9.03.08 panel-done
        openControl("panel-done",app,"")
        ready("chapters",app)
    }
    @MainActor func testR9ClassicReadOnlySlotsAndMutuallyExclusiveModes() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.04.01 load
        openControl("load",app,"")
        ready("pick-page",app)
        gone("switch-slots",app)
        let first=ready("pick-page",app).label
        // reach9.04.02 next-page
        openControl("next-page",app,"")
        ready("previous-page",app)
        check("second") { self.item("pick-page",app).label != first }
        let second=item("pick-page",app).label
        // reach9.04.03 rename-mode
        openControl("rename-mode",app,"")
        ready("delete-mode",app)
        let rename=ready("rename-mode",app).label
        let eraseInitial=ready("delete-mode",app).label
        // reach9.04.04 delete-mode
        openControl("delete-mode",app,"")
        ready("rename-mode",app)
        check("mode interlock") { self.item("rename-mode",app).label != rename && self.item("delete-mode",app).label != eraseInitial }
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.04.05 delete-mode
        openControl("delete-mode",app,"")
        ready("next-page",app)
        check("safe") { self.item("delete-mode",app).label == eraseInitial }
        // reach9.04.06 page-note
        openControl("page-note",app,"")
        ready("page-note-field",app)
        ready("file-edit-cancel",app)
        // reach9.04.07 file-edit-cancel
        openControl("file-edit-cancel",app,"")
        ready("pick-page",app)
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.04.08 pick-page
        openControl("pick-page",app,"")
        ready("type-page",app)
        // reach9.04.09 type-page
        openControl("type-page",app,"")
        ready("page-jump-field",app)
        // reach9.04.10 file-edit-cancel
        openControl("file-edit-cancel",app,"")
        ready("previous-page",app)
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.04.11 previous-page
        openControl("previous-page",app,"")
        ready("pick-page",app)
        check("first") { self.item("pick-page",app).label == first && !self.item("previous-page",app).isEnabled }
        // reach9.04.12 panel-done
        openControl("panel-done",app,"")
        ready("start",app)
        gone("confirm",app)
        // reach9.04.13 manage
        openControl("manage",app,"")
        ready("panel-done",app)
        XCTAssertTrue(item("read-settings",app).waitForExistence(timeout:5))
        XCTAssertFalse(item("read-settings",app).isEnabled)
        // reach9.04.14 panel-done
        openControl("panel-done",app,"")
        ready("manage",app)
        gone("read-settings",app)
        gone("album",app)
    }
    @MainActor func testR9MenuChildReturnsAndIndependentPageMode() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.05.01 start
        openControl("start",app,"")
        ready("next-line",app)
        let line=ready("next-line",app).label
        // reach9.05.02 reader-menu
        openControl("reader-menu",app,"")
        ready("menu-tab-1",app)
        // reach9.05.03 menu-tab-1
        openControl("menu-tab-1",app,"")
        ready("menu-tab-1",app)
        check("selected") { self.item("menu-tab-1",app).isSelected }
        // reach9.05.04 menu-saves
        openControl("menu-saves",app,"menu-actions")
        ready("switch-slots",app)
        let initial=ready("switch-slots",app).label
        let page=ready("pick-page",app).label
        // reach9.05.05 switch-slots
        openControl("switch-slots",app,"")
        ready("pick-page",app)
        check("switch") { self.item("switch-slots",app).label != initial }
        XCTAssertEqual(item("pick-page",app).label,page)
        gone("confirm",app)
        // reach9.05.06 switch-slots
        openControl("switch-slots",app,"")
        ready("pick-page",app)
        check("switch back") { self.item("switch-slots",app).label == initial }
        gone("slot-comment-field",app)
        // reach9.05.07 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-1",app)
        XCTAssertTrue(item("menu-tab-1",app).isSelected)
        // reach9.05.08 menu-load
        openControl("menu-load",app,"menu-actions")
        ready("switch-slots",app)
        XCTAssertNotEqual(item("switch-slots",app).label,initial)
        // reach9.05.09 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-1",app)
        // reach9.05.10 menu-gallery
        openControl("menu-gallery",app,"menu-actions")
        ready("gallery-count",app)
        gone("gallery-viewer",app)
        // reach9.05.11 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-1",app)
        XCTAssertTrue(item("menu-tab-1",app).isSelected)
        // reach9.05.12 menu-music
        openControl("menu-music",app,"menu-actions")
        ready("music-volume",app)
        ready("panel-done",app)
        // reach9.05.13 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-1",app)
        XCTAssertTrue(item("menu-tab-1",app).isSelected)
        // reach9.05.14 menu-tab-3
        openControl("menu-tab-3",app,"")
        ready("menu-tab-3",app)
        check("selected") { self.item("menu-tab-3",app).isSelected }
        // reach9.05.15 menu-chronicle
        openControl("menu-chronicle",app,"menu-actions")
        ready("album",app)
        // reach9.05.16 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-3",app)
        XCTAssertTrue(item("menu-tab-3",app).isSelected)
        // reach9.05.17 menu-speakers
        openControl("menu-speakers",app,"menu-actions")
        ready("settings-tab-3",app)
        XCTAssertTrue(item("settings-tab-3",app).isSelected)
        // reach9.05.18 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-3",app)
        // reach9.05.19 menu-tab-0
        openControl("menu-tab-0",app,"")
        ready("menu-tab-0",app)
        check("selected") { self.item("menu-tab-0",app).isSelected }
        // reach9.05.20 panel-done
        openControl("panel-done",app,"menu-actions")
        ready("next-line",app)
        XCTAssertEqual(item("next-line",app).label,line)
    }
    @MainActor func testR9GenericTitleSlotPagerWithoutSave() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-UITestDemoHome"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.06.01 title-saves
        openControl("title-saves",app,"")
        ready("next-page",app)
        let first=ready("pick-page",app).label
        XCTAssertFalse(item("previous-page",app).isEnabled)
        // reach9.06.02 next-page
        openControl("next-page",app,"")
        check("page changed by next",18) { self.item("pick-page",app).label != first }
        ready("previous-page",app)
        let second=ready("pick-page",app).label
        // reach9.06.03 pick-page
        openControl("pick-page",app,"")
        ready("type-page",app)
        // reach9.06.04 type-page
        openControl("type-page",app,"")
        ready("page-jump-field",app)
        ready("file-edit-cancel",app)
        // reach9.06.05 file-edit-cancel
        openControl("file-edit-cancel",app,"")
        ready("pick-page",app)
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.06.06 previous-page
        openControl("previous-page",app,"")
        ready("next-page",app)
        check("first") { self.item("pick-page",app).label == first && !self.item("previous-page",app).isEnabled }
        // reach9.06.07 panel-done
        openControl("panel-done",app,"")
        ready("title-saves",app)
        gone("pick-page",app)
    }
    @MainActor func testR9DialogueAcrossMenuAndDock() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.07.01 start
        openControl("start",app,"")
        ready("next-line",app)
        let line=ready("next-line",app).label
        let original=ready("toggle-dialogue",app).label
        // reach9.07.02 toggle-dialogue
        openControl("toggle-dialogue",app,"")
        ready("reader-menu",app)
        check("dialogue hidden") { self.item("toggle-dialogue",app).label != original }
        ready("restore-dialogue",app)
        XCTAssertEqual(item("next-line",app).label,line)
        // reach9.07.03 reader-menu
        openControl("reader-menu",app,"")
        ready("menu-tab-1",app)
        // reach9.07.04 menu-tab-3
        openControl("menu-tab-3",app,"")
        ready("menu-tab-3",app)
        check("selected") { self.item("menu-tab-3",app).isSelected }
        // reach9.07.05 menu-dialogue
        openControl("menu-dialogue",app,"menu-actions")
        ready("toggle-dialogue",app)
        check("dialogue shown") { self.item("toggle-dialogue",app).label == original }
        gone("restore-dialogue",app)
        XCTAssertEqual(item("next-line",app).label,line)
        // reach9.07.06 reader-menu
        openControl("reader-menu",app,"")
        ready("menu-tab-1",app)
        // reach9.07.07 menu-tab-2
        openControl("menu-tab-2",app,"")
        ready("menu-tab-2",app)
        check("selected") { self.item("menu-tab-2",app).isSelected }
        let oldRate=ready("menu-rate",app).label
        // reach9.07.08 menu-rate
        openControl("menu-rate",app,"menu-actions")
        ready("menu-tab-2",app)
        check("rate") { self.item("menu-rate",app).label != oldRate }
        // reach9.07.09 panel-done
        openControl("panel-done",app,"menu-actions")
        ready("next-line",app)
        XCTAssertEqual(item("next-line",app).label,line)
    }
    @MainActor func testR9VoiceHistoryTextAndReplayShareSelection() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-SessionCheck", "-VoiceProof", "-BadVoice", "-LaunchVoiceProof", "-NeutralHistory9"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.08.01 start
        openControl("start",app,"")
        ready("next-line",app)
        let line=ready("next-line",app).label
        // reach9.08.02 replay
        openControl("replay",app,"")
        ready("playback-rate",app)
        XCTAssertEqual(item("next-line",app).label,line)
        // reach9.08.03 next-line
        openControl("next-line",app,"")
        ready("history",app)
        check("changed") { self.item("next-line",app).label != line }
        let second=item("next-line",app).label
        // reach9.08.04 history
        openControl("history",app,"")
        ready("history-replay-current",app)
        ready("history-line-0",app)
        // reach9.08.05 history-line-current
        openControl("history-line-current",app,"")
        ready("history-replay-current",app)
        check("bad text") { self.item("history-feedback",app).exists && self.item("history-feedback",app).label.contains("没有") }
        let bad=item("history-feedback",app).value as? String
        // reach9.08.06 history-replay-0
        openControl("history-replay-0",app,"")
        ready("history-line-0",app)
        check("good button") { let f=self.item("history-feedback",app); return (f.value as? String) != bad && (f.value as? String)?.contains("ja-t0@") == true }
        // reach9.08.07 history-replay-current
        openControl("history-replay-current",app,"")
        ready("history-line-current",app)
        check("bad button") { self.item("history-feedback",app).label.contains("没有") }
        let absent=item("history-feedback",app).value as? String
        // reach9.08.08 history-line-0
        openControl("history-line-0",app,"")
        ready("history-replay-0",app)
        check("good text") { let f=self.item("history-feedback",app); return (f.value as? String) != absent && (f.value as? String)?.contains("ja-t0@") == true }
        // reach9.08.09 panel-done
        openControl("panel-done",app,"")
        ready("next-line",app)
        XCTAssertEqual(item("next-line",app).label,second)
    }
}
#endif
