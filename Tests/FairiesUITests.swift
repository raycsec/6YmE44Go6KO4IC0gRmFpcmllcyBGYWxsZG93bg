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

/// Use the window containing the live target. A missing row can scroll only
/// inside its named list or when the application exposes just one window.
@MainActor private enum Target9 {
    static func box(_ r:CGRect)->String {
        describe([r.minX,r.minY,r.width,r.height])
    }
    static func describe(_ values:[CGFloat])->String {
        values.map {
            $0.isFinite && abs($0)<50000 ? String(Int($0.rounded())) : "?"
        }.joined(separator:",")
    }
    static func owner(_ a:XCUIApplication,_ id:String)->XCUIElement? {
        locatedWindow(a,id)?.0
    }
    static func locatedWindow(_ a:XCUIApplication,_ id:String)->(XCUIElement,CGRect)? {
        let windows=id.isEmpty ? a.windows : a.windows.containing(.any,identifier:id)
        guard windows.count==1 else { return nil }
        let w=windows.firstMatch
        guard w.exists else { return nil }
        let r=w.frame
        guard !r.isEmpty,r.minX.isFinite,r.minY.isFinite,r.width.isFinite,r.height.isFinite,
              r.width>r.height else { return nil }
        return (w,r)
    }
    static func geometry(_ a:XCUIApplication,_ id:String)->String {
        let windows=id.isEmpty ? a.windows : a.windows.containing(.any,identifier:id)
        let count=windows.count
        let frame=count==1 && windows.firstMatch.exists ? windows.firstMatch.frame : CGRect.null
        return " app=\(box(a.frame)) owners=\(count) owner=\(box(frame))"
    }
    static func title(_ app:XCUIApplication,_ phase:Int) {
        if phase==6 { print("PAGER9 foreground") }
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:32),"foreground after launch")
        let current=XCUIApplication()
        if phase==6 { print("PAGER9 proxy") }
        XCTAssertTrue(current.wait(for:.runningForeground,timeout:16),"current application")
        let buttons=current.buttons.matching(identifier:"start")
        let windows=current.windows.containing(.button,identifier:"start")
        if phase==6 { print("PAGER9 button") }
        guard buttons.firstMatch.waitForExistence(timeout:38) else {
            XCTFail("missing title window phase=\(phase)"); return
        }
        if phase==6 { print("PAGER9 owner") }
        guard windows.firstMatch.waitForExistence(timeout:18) else {
            XCTFail("missing title window phase=\(phase)"); return
        }
        if phase==6 { print("PAGER9 frames") }
        var lastScreen=CGRect.null,lastButton=CGRect.null,accepted=false
        var samples=0,miss=Array(repeating:0,count:11)
        let deadline=ProcessInfo.processInfo.systemUptime+44
        repeat {
            samples+=1
            let button=buttons.firstMatch, window=windows.firstMatch
            let reason:Int
            if current.state != .runningForeground { reason=0 }
            else if windows.count != 1 { reason=1 }
            else if !window.exists { reason=2 }
            else if buttons.count != 1 { reason=3 }
            else if !button.exists { reason=4 }
            else if !button.isHittable { reason=5 }
            else if !button.isEnabled { reason=6 }
            else {
                let screen=window.frame,rect=button.frame
                if !(screen.width>screen.height) { reason=7 }
                else if rect.isEmpty { reason=8 }
                else if !screen.contains(rect) { reason=9 }
                else if accepted && lastScreen==screen && lastButton==rect { return }
                else { reason=10 }
                lastScreen=screen;lastButton=rect
            }
            accepted=reason==10
            miss[reason]+=1
            Interaction9.pause()
        } while samples<3 || ProcessInfo.processInfo.systemUptime<deadline
        let counts=miss.map(String.init).joined(separator:",")
        let live=buttons.count==1 && buttons.firstMatch.exists ? buttons.firstMatch.frame:lastButton
        XCTFail("unstable title samples=\(samples) phase=\(phase) gates=\(counts)"+geometry(current,"start")+" button="+box(live))
    }

    static func towardTop(_ owner:XCUIElement,_ id:String,_ area:String,_ visible:CGRect) -> Bool {
        guard id=="menu-voices" && area=="generic-menu-list" else { return false }
        func onScreen(_ name:String)->Bool {
            let rows=owner.descendants(matching:.any).matching(identifier:name)
            guard rows.count==1 else { return false }
            let frame=rows.firstMatch.frame
            return !frame.isEmpty && visible.intersects(frame)
        }
        return !onScreen("menu-help") && (onScreen("menu-settings") || onScreen("return-title"))
    }

    static func fits(_ p:CGPoint,_ expected:CGPoint,_ visible:CGRect)->Bool {
        visible.contains(p) && abs(p.x-expected.x)<=1.5 && abs(p.y-expected.y)<=1.5
    }
    // Some landscape runners report screenPoint in the fixed screen axes.
    // Verify three independent points on THIS window without sending input.
    // Only convert measurements. The original normalized drag is unchanged.
    enum Axes:CaseIterable {
        case direct, quarterLeft, quarterRight
        func local(_ point:CGPoint,in box:CGRect)->CGPoint {
            switch self {
            case .direct: return point
            case .quarterLeft: return CGPoint(x:point.y,y:box.height-point.x)
            case .quarterRight: return CGPoint(x:box.width-point.y,y:point.x)
            }
        }
    }
    static func axes(_ window:XCUIElement,_ screen:CGRect)->Axes? {
        guard screen.width.isFinite,screen.height.isFinite,screen.width>screen.height,screen.height>=44 else { return nil }
        // A nonzero window origin is not sufficient to infer the size of its
        // containing display. Do not infer a rotation for such a window.
        var candidates:[Axes]=screen.origin == .zero ? Axes.allCases:[.direct]
        for vector in [CGVector(dx:0.25,dy:0.25),CGVector(dx:0.75,dy:0.25),CGVector(dx:0.25,dy:0.75)] {
            let fixed=window.coordinate(withNormalizedOffset:vector).screenPoint
            let expected=CGPoint(x:screen.minX+screen.width*vector.dx,y:screen.minY+screen.height*vector.dy)
            candidates.removeAll { !fits($0.local(fixed,in:screen),expected,screen) }
            if candidates.isEmpty { return nil }
        }
        return candidates.count==1 ? candidates.first:nil
    }
    static func exposed(_ app:XCUIApplication,_ id:String)->Bool {
        let n=app.alerts.count
        return n==0 || (!id.isEmpty && app.alerts.containing(.any,identifier:id).count==n)
    }
    static func scroll(_ window:XCUIElement,_ screen:CGRect,_ visible:CGRect,
                       _ motion:(x:CGFloat,start:CGFloat,end:CGFloat),_ app:XCUIApplication,
                       _ id:String,_ host:XCUIElement,_ bounds:CGRect,_ label:@autoclosure ()->String)->Bool {
        let x=screen.minX+screen.width*motion.x
        let start=CGPoint(x:x,y:screen.minY+screen.height*motion.start)
        let end=CGPoint(x:x,y:screen.minY+screen.height*motion.end)
        let a=window.coordinate(withNormalizedOffset:CGVector(dx:motion.x,dy:motion.start))
        let b=window.coordinate(withNormalizedOffset:CGVector(dx:motion.x,dy:motion.end))
        guard let mapping=axes(window,screen) else {
            XCTFail("\(label()) gate=axes owner=\(box(screen))")
            return false
        }
        let fixedA=a.screenPoint,fixedB=b.screenPoint
        let p=mapping.local(fixedA,in:screen),q=mapping.local(fixedB,in:screen)
        var gate=0; func acceptedGate(_ ok:Bool)->Bool { gate += 1; return ok }; guard acceptedGate(app.state == .runningForeground),acceptedGate(app.keyboards.count==0),acceptedGate(exposed(app,id)),
              acceptedGate(window.exists),acceptedGate(window.frame==screen),acceptedGate(owner(app,id)?.frame==screen),
              acceptedGate(host.exists),acceptedGate(host.frame==bounds),acceptedGate(bounds.contains(p)),acceptedGate(bounds.contains(q)),
              acceptedGate(fits(p,start,visible)),acceptedGate(fits(q,end,visible)),acceptedGate(screen.contains(p)),acceptedGate(screen.contains(q)),
              acceptedGate(abs(p.x-q.x)<=2),acceptedGate(abs(p.y-q.y)>10),acceptedGate((p.y<q.y)==(start.y<end.y)),
              acceptedGate(a.screenPoint==fixedA),acceptedGate(b.screenPoint==fixedB) else {
            XCTFail("\(label()) stage=\(gate) app=\(box(app.frame)) owner=\(box(screen)) visible=\(box(visible)) actual=\(describe([p.x,p.y,q.x,q.y]))")
            return false
        }
        a.press(forDuration:0.08,thenDragTo:b,withVelocity:.slow,thenHoldForDuration:0.16)
        return true
    }

    static func sliderArea(_ w:XCUIElement,_ id:String,_ area:String)->CGRect? {
        let hosts:[XCUIElement]
        switch area {
        case "@form":
            hosts=w.collectionViews.containing(.any,identifier:id).allElementsBoundByIndex
                + w.tables.containing(.any,identifier:id).allElementsBoundByIndex
        case "@scroll":
            hosts=w.scrollViews.containing(.any,identifier:id).allElementsBoundByIndex
        default:
            let query=w.descendants(matching:.any).matching(identifier:area)
            guard query.count==1 else { return nil }
            hosts=[query.firstMatch]
        }
        guard !hosts.isEmpty else { return nil }
        var visible=w.frame
        for host in hosts {
            guard host.exists else { return nil }
            visible=visible.intersection(host.frame)
        }
        if area=="@form" || area=="@scroll" {
            let bar=w.navigationBars.firstMatch
            if bar.exists {
                let top=bar.frame.maxY
                guard top<visible.maxY else { return nil }
                if top>visible.minY {
                    visible=CGRect(x:visible.minX,y:top,width:visible.width,height:visible.maxY-top)
                }
            }
        }
        return visible.isEmpty ? nil:visible
    }

    // Recheck the AX owner and the field under the original identifier before
    // activating. Never send text without a stable, visible software keyboard.
    struct Field:Equatable {let rect,screen:CGRect}
    static func field(_ a:XCUIApplication,_ item:XCUIElement,_ id:String)->Field? {
        let fields=a.textFields.matching(identifier:id)
        guard a.state == .runningForeground,exposed(a,id),fields.count==1,
              a.descendants(matching:.any).matching(identifier:id).count==1,
              item.exists,item.isEnabled,item.isHittable,let w=owner(a,id) else { return nil }
        let frame=item.frame
        guard !frame.isEmpty,w.frame.contains(frame),frame==fields.firstMatch.frame else { return nil }
        return Field(rect:frame,screen:w.frame)
    }
    static func keyboard(_ a:XCUIApplication,_ item:XCUIElement,_ id:String,_ origin:Field,_ phase:Int)->Bool {
        var attempts=0
        for attempt in 1...2 {
            attempts=attempt
            let keyboard=a.keyboards.firstMatch
            if keyboard.waitForExistence(timeout:7) || keyboard.exists {
                var frame=CGRect.null
                for _ in 0..<5 {
                    guard a.keyboards.count==1,keyboard.exists else { break }
                    let next=keyboard.frame
                    if !next.isEmpty,frame==next,let target=field(a,item,id),!frame.intersects(target.rect),
                       target.screen==origin.screen,frame.intersects(target.screen) { return true }
                    frame=next
                    Interaction9.pause()
                }
                XCTFail("keyboard unstable \(id) phase=\(phase) attempt=\(attempt) frame=\(box(frame))")
                return false
            }
            guard attempt==1,a.keyboards.count==0,let frame=field(a,item,id),frame==origin,
                  a.keyboards.count==0 else { break }
            item.tap()
        }
        XCTFail("keyboard absent \(id) phase=\(phase) attempts=\(attempts) count=\(a.keyboards.count) app=\(box(a.frame))")
        return false
    }
}

/// Exercise the mounted, visible control. Never scroll the sheet itself to
/// find one of its toolbar buttons, or let a drag start in the Home area.
@MainActor private enum Interaction9 {
    static func title(_ app:XCUIApplication,_ phase:Int=0) { Target9.title(app,phase) }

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
            if owner.exists { return owner }
            if box=="@scroll" { return owner.exists ? owner : app.scrollViews.firstMatch }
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
                if present && node.isHittable && node.isEnabled,
                   let (window,screen)=Target9.locatedWindow(app,id) {
                    let rect=node.frame
                    if !rect.isEmpty && screen.contains(rect) && Target9.exposed(app,id) && window.frame==screen {
                        return unique(app,id,line:line)
                    }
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
            let anchor=present ? id:host.identifier
            guard let (owner,viewport)=Target9.locatedWindow(app,anchor) else { pause();continue }
            let bounds=host.frame
            var visible=bounds.intersection(viewport)
            if area=="@form" || area=="@scroll" || area=="generic-menu-list" || area=="chapter-list" {
                let bar=owner.navigationBars.firstMatch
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
                if node.isHittable && node.isEnabled,viewport.contains(rect),Target9.exposed(app,id),
                   owner.frame==viewport { return unique(app,id,line:line) }
                // A covered or disabled visible control cannot be repaired by
                // dragging. Wait for the actual control to become actionable.
                pause()
                continue
            }
            if present && !rect.isEmpty && rect.minY>=clip.minY && rect.maxY<=clip.maxY {
                XCTFail("horizontal clipping "+details(app,id,line:line)); return node
            }
            guard drags<14 else { break }
            let down=present && !rect.isEmpty ? rect.minY<clip.minY :
                Target9.towardTop(owner,id,area,visible)
            guard let motion=Motion9.scroll(in:visible,window:viewport,down:down) else {
                XCTFail("unsafe scroll "+details(app,id,line:line)); return node
            }
            guard Target9.scroll(owner,viewport,visible,motion,app,anchor,host,bounds,
                                 "unsafe scroll "+details(app,id,line:line)) else { return node }
            drags+=1
        } while attempts<3 || drags==attempts || ProcessInfo.processInfo.systemUptime<deadline
        XCTFail("unreachable after \(drags) drags "+details(app,id,line:line)+Target9.geometry(app,id))
        return app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
}

final class IndependentReach9: XCTestCase {
    @MainActor private func item(_ id:String, _ app:XCUIApplication) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func check(_ name:String, _ seconds:TimeInterval = 8, line:UInt = #line, _ predicate:@MainActor ()->Bool) {
        let deadline=Date().addingTimeInterval(seconds)
        while Date()<deadline {
            if predicate() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        }
        XCTFail("Readiness/transition failed \(name) line=\(line)")
    }
    @MainActor @discardableResult
    private func ready(_ id:String,_ app:XCUIApplication,line:UInt = #line)->XCUIElement {
        let rail=["actor-list","actor-next","pose-list","face-list","portrait-variant-accessory",
                  "portrait-export","portrait-close"].contains(id)
        let direct=["portrait-variant-accessory","portrait-export","portrait-close"].contains(id)
        let nested=app.scrollViews.containing(.any,identifier:"portrait-close").firstMatch.exists
        return Interaction9.ready(app,id,box:rail && (!direct || nested) ? "@first":"",line:line)
    }
    @MainActor private func gone(_ id:String,_ app:XCUIApplication) {
        check(id) { !self.item(id,app).exists }
    }
    @MainActor private func openControl(_ id:String,_ app:XCUIApplication,_ scroll:String,
                                        line:UInt = #line,nt1:Int=0) {
        let nt1Target=Interaction9.ready(app,id,box:scroll,line:line); NT1.mark(nt1,"before"); nt1Target.tap(); NT1.mark(nt1,"action")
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
        Interaction9.title(app,flags==["-UITestDemoHome"] ? 6:0)
        return app
    }

    @MainActor func testR9PortraitSlotsAndVariantDoNotBleed() throws { NT1.begin(1); defer { NT1.end(1) }
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.01.01 chapters
        guard !item("album",app).exists else { XCTFail("NT1 state 101"); return }; openControl("chapters",app,"",nt1:101)
        ready("album",app); guard item("album",app).exists else { XCTFail("NT1 state 101"); return }; NT1.mark(101,"result")
        // reach9.01.02 show-cast
        guard !item("portrait-export",app).exists else { XCTFail("NT1 state 102"); return }; openControl("show-cast",app,"",nt1:102)
        ready("portrait-export",app)
        let actor=ready("actor-list",app).label
        let original=ready("pose-list",app).label
        let f0=ready("face-list",app).label
        let variant=try XCTUnwrap(ready("portrait-variant-accessory",app).value as? String); guard item("portrait-export",app).exists else { XCTFail("NT1 state 102"); return }; NT1.mark(102,"result")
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
        guard !item("pose-item-1",app).exists else { XCTFail("NT1 state 107"); return }; openControl("pose-list",app,"@first",nt1:107)
        let poseItem=ready("pose-item-1",app); guard item("pose-item-1",app).exists else { XCTFail("NT1 state 107"); return }; NT1.mark(107,"result")
        // reach9.01.08 pose-item-1
        guard poseItem.identifier=="pose-item-1" else { XCTFail("changed picker entry"); return }
        guard item("pose-item-1",app).exists else { XCTFail("NT1 state 108"); return }; NT1.mark(108,"before"); poseItem.tap(); NT1.mark(108,"action")
        ready("pose-list",app)
        gone("pose-item-1",app)
        XCTAssertEqual(item("pose-list",app).label,nextPose); guard !item("pose-item-1",app).exists else { XCTFail("NT1 state 108"); return }; NT1.mark(108,"result")
        // reach9.01.09 portrait-position-0
        openControl("portrait-position-0",app,"@first")
        ready("actor-next",app)
        gone("pose-list",app)
        // reach9.01.10 actor-next
        openControl("actor-next",app,"@first")
        ready("pose-list",app)
        XCTAssertEqual(item("actor-list",app).label,actor)
        // reach9.01.11 actor-list
        guard !item("actor-item-1",app).exists else { XCTFail("NT1 state 111"); return }; openControl("actor-list",app,"@first",nt1:111)
        let actorItem=ready("actor-item-1",app); guard item("actor-item-1",app).exists else { XCTFail("NT1 state 111"); return }; NT1.mark(111,"result")
        // reach9.01.12 actor-item-1
        guard actorItem.identifier=="actor-item-1" else { XCTFail("changed picker entry"); return }
        guard item("actor-item-1",app).exists else { XCTFail("NT1 state 112"); return }; NT1.mark(112,"before"); actorItem.tap(); NT1.mark(112,"action")
        ready("actor-list",app)
        gone("actor-item-1",app)
        let left=ready("actor-list",app).label
        XCTAssertNotEqual(actor,left); guard !item("actor-item-1",app).exists else { XCTFail("NT1 state 112"); return }; NT1.mark(112,"result")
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
        guard !item("face-item-1",app).exists else { XCTFail("NT1 state 116"); return }; openControl("face-list",app,"@first",nt1:116)
        let faceItem=ready("face-item-1",app); guard item("face-item-1",app).exists else { XCTFail("NT1 state 116"); return }; NT1.mark(116,"result")
        // reach9.01.17 face-item-1
        guard faceItem.identifier=="face-item-1" else { XCTFail("changed picker entry"); return }
        guard item("face-item-1",app).exists else { XCTFail("NT1 state 117"); return }; NT1.mark(117,"before"); faceItem.tap(); NT1.mark(117,"action")
        ready("face-list",app)
        gone("face-item-1",app)
        XCTAssertEqual(item("face-list",app).label,f1)
        XCTAssertEqual(item("pose-list",app).label,nextPose); guard !item("face-item-1",app).exists else { XCTFail("NT1 state 117"); return }; NT1.mark(117,"result")
        // The centre still has the second pose and the new face. Return to pose one
        // after selection, then reselect the second item with the same actor.
        let qx = Probe136(app:app)
        try qx.tap(1101,259,"pose-previous","@first",
            { qx.label("pose-list") == nextPose && qx.label("actor-list") == actor },
            { qx.label("pose-list") == original && qx.label("face-list") == f1 && qx.label("actor-list") == actor })
        try qx.tap(1102,260,"pose-list","@first",
            { qx.label("pose-list") == original && qx.gone("pose-item-1") },
            { qx.ready("pose-item-1") && qx.label("pose-item-1") == nextPose })
        try qx.tap(1103,893,"pose-item-1","",
            { qx.label("pose-item-1") == nextPose },
            { qx.gone("pose-item-1") && qx.label("pose-list") == nextPose && qx.label("face-list") == f1 })
        try qx.tap(1104,247,"portrait-position-0","@first",
            { qx.label("actor-list") == actor && qx.label("face-list") == f1 },
            { qx.label("actor-list") == left })
        try qx.tap(1105,252,"actor-previous","@first",
            { !left.isEmpty && qx.label("actor-list") == left },
            { qx.label("actor-list") == actor && qx.label("pose-list") == original })
        try qx.tap(1106,251,"actor-next","@first",
            { qx.label("actor-list") == actor },
            { qx.label("actor-list") == left })
        let qxOrder = Interaction9.ready(app,"portrait-order",box:"@first",line:#line).label
        try qx.tap(1107,246,"portrait-order","@first",
            { !qxOrder.isEmpty && qx.label("portrait-order") == qxOrder },
            { qx.changed("portrait-order",qxOrder) && qx.label("actor-list") == left })
        try qx.tap(1108,246,"portrait-order","@first",
            { qx.changed("portrait-order",qxOrder) },
            { qx.label("portrait-order") == qxOrder && qx.label("actor-list") == left })
        try qx.tap(1109,245,"portrait-clear","@first",
            { qx.label("actor-list") == left && qx.has("pose-list") },
            { qx.gone("pose-list") && qx.has("portrait-clear") && !qx.enabled("portrait-clear") && qx.changed("actor-list",left) })
        try qx.tap(1110,251,"actor-next","@first",
            { qx.gone("pose-list") },
            { qx.label("actor-list") == actor && qx.label("pose-list") == original })
        try qx.tap(1111,251,"actor-next","@first",
            { qx.label("actor-list") == actor },
            { qx.label("actor-list") == left })
        try qx.tap(1112,248,"portrait-position-1","@first",
            { qx.label("actor-list") == left },
            { qx.label("actor-list") == actor && qx.label("pose-list") == nextPose && qx.label("face-list") == f1 })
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
        guard item("portrait-stage",app).exists else { XCTFail("NT1 state 122"); return }; openControl("portrait-close",app,"@first",nt1:122)
        ready("show-cast",app)
        gone("portrait-stage",app); guard !item("portrait-stage",app).exists else { XCTFail("NT1 state 122"); return }; NT1.mark(122,"result")
        // reach9.01.23 panel-done
        guard item("show-cast",app).exists else { XCTFail("NT1 state 123"); return }; openControl("panel-done",app,"",nt1:123)
        ready("chapters",app); guard !item("show-cast",app).exists else { XCTFail("NT1 state 123"); return }; NT1.mark(123,"result")
    }
    @MainActor func testR9AlbumInputThenDetailSetAndRestore() throws { NT1.begin(2); defer { NT1.end(2) }
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.02.01 chapters
        openControl("chapters",app,"")
        ready("album",app)
        // reach9.02.02 album
        guard !item("catalogue-tab",app).exists else { XCTFail("NT1 state 202"); return }; openControl("album",app,"",nt1:202)
        ready("catalogue-tab",app); guard item("catalogue-tab",app).exists else { XCTFail("NT1 state 202"); return }; NT1.mark(202,"result")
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
        let qx = Probe136(app:app)
        let qxCount = ready("gallery-count",app).label
        let qxTile = ready("gallery-item-0",app)
        let qxRow = qxTile.frame.midY
        let qxName = qxTile.label
        try qx.wait(2001) { !qxCount.isEmpty && !qxName.isEmpty && qxRow.isFinite }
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
        try qx.tap(2101,235,"gallery-prev","",
            { qx.label("gallery-index") == detail && first != detail },
            { qx.label("gallery-index") == first && qx.enabled("gallery-export") })
        try qx.tap(2102,234,"gallery-next","",
            { qx.label("gallery-index") == first },
            { qx.label("gallery-index") == detail && qx.enabled("gallery-export") })
        try qx.tap(2103,230,"gallery-index","",
            { qx.label("gallery-index") == detail && qx.gone("gallery-jump-field") },
            { qx.has("gallery-jump-field") && qx.ready("gallery-jump-cancel") })
        try qx.tap(2104,349,"gallery-jump-cancel","",
            { qx.has("gallery-jump-field") },
            { qx.gone("gallery-jump-field") && qx.label("gallery-index") == detail && qx.ready("gallery-close") })
        let qxZoom = ready("gallery-inspect",app).label
        try qx.tap(2105,971,"gallery-inspect","",
            { !qxZoom.isEmpty && qx.label("gallery-index") == detail },
            { qx.changed("gallery-inspect",qxZoom) && qx.label("gallery-index") == detail })
        try qx.tap(2106,971,"gallery-inspect","",
            { qx.changed("gallery-inspect",qxZoom) },
            { qx.label("gallery-inspect") == qxZoom && qx.label("gallery-index") == detail })
        try qx.tap(2107,232,"gallery-hide-text","",
            { qx.has("gallery-close") && qx.label("gallery-index") == detail },
            { qx.gone("gallery-index") && qx.gone("gallery-close") && qx.gone("gallery-export") && qx.has("gallery-viewer") })
        try qx.tap(2108,555,"gallery-viewer","",
            { qx.gone("gallery-hide-text") && qx.gone("gallery-close") },
            { qx.ready("gallery-close") && qx.label("gallery-index") == detail && qx.label("gallery-inspect") == qxZoom })
        // reach9.02.10 gallery-next-set
        openControl("gallery-next-set",app,"")
        ready("gallery-export",app)
        check("second set") { self.item("gallery-index",app).label == "2 / 2" }
        // reach9.02.11 gallery-prev-set
        openControl("gallery-prev-set",app,"")
        ready("gallery-export",app)
        check("first again") { self.item("gallery-index",app).label == first }
        // reach9.02.12 gallery-close
        guard item("gallery-viewer",app).exists else { XCTFail("NT1 state 212"); return }; openControl("gallery-close",app,"",nt1:212)
        ready("gallery-item-0",app)
        gone("gallery-viewer",app); guard !item("gallery-viewer",app).exists else { XCTFail("NT1 state 212"); return }; NT1.mark(212,"result")
        try qx.wait(2201) {
            qx.gone("gallery-viewer") && qx.label("gallery-count") == qxCount &&
            qx.label("gallery-item-0") == qxName && abs(qx.mid("gallery-item-0") - qxRow) <= 2
        }
        // reach9.02.13 panel-done
        guard item("catalogue-tab",app).exists else { XCTFail("NT1 state 213"); return }; openControl("panel-done",app,"",nt1:213)
        ready("album",app); guard !item("catalogue-tab",app).exists else { XCTFail("NT1 state 213"); return }; NT1.mark(213,"result")
        // reach9.02.14 panel-done
        openControl("panel-done",app,"")
        ready("chapters",app)
    }
    @MainActor func testR9CreditStopsAtEdgesAcrossReentry() throws { NT1.begin(3); defer { NT1.end(3) }
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.03.01 chapters
        openControl("chapters",app,"")
        ready("album",app)
        // reach9.03.02 staff
        guard !item("credit-page",app).exists else { XCTFail("NT1 state 302"); return }; openControl("staff",app,"",nt1:302)
        ready("credit-page",app)
        check("last",15) { self.item("credit-page",app).label == "2 / 2" && !self.item("credit-next",app).isEnabled }; guard item("credit-page",app).exists else { XCTFail("NT1 state 302"); return }; NT1.mark(302,"result")
        // reach9.03.03 credit-play
        // The first page advances four seconds after the picture appears.
        // Observe restart and pause together so a slow AX query between the
        // two real touches cannot consume the entire page interval.
        let playback=ready("credit-play",app)
        let stoppedLabel=playback.label
        XCTAssertFalse(stoppedLabel.isEmpty)
        playback.tap()
        // reach9.03.04 credit-play
        playback.tap()
        ready("credit-page",app)
        check("start again",3) { self.item("credit-page",app).label == "1 / 2" && !self.item("credit-prev",app).isEnabled }
        XCTAssertEqual(ready("credit-play",app).label,stoppedLabel,"must be paused on page one")
        ready("credit-next",app)
        XCTAssertEqual(item("credit-page",app).label,"1 / 2")
        let hold=ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime-hold < 4.25 {
            RunLoop.current.run(until:Date().addingTimeInterval(0.10))
        }
        XCTAssertEqual(item("credit-page",app).label,"1 / 2","paused across the full interval")
        XCTAssertFalse(item("credit-prev",app).isEnabled)
        XCTAssertEqual(ready("credit-play",app).label,stoppedLabel)
        ready("credit-next",app)
        // reach9.03.05 credit-next
        guard item("credit-page",app).label == "1 / 2" else { XCTFail("NT1 state 305"); return }; openControl("credit-next",app,"",nt1:305)
        ready("credit-prev",app)
        check("last stop") { !self.item("credit-next",app).isEnabled && self.item("credit-page",app).label == "2 / 2" }; guard item("credit-page",app).label == "2 / 2" else { XCTFail("NT1 state 305"); return }; NT1.mark(305,"result")
        // reach9.03.06 credit-prev
        guard item("credit-page",app).label == "2 / 2" else { XCTFail("NT1 state 306"); return }; openControl("credit-prev",app,"",nt1:306)
        ready("credit-next",app)
        XCTAssertFalse(item("credit-prev",app).isEnabled)
        ready("credit-original-export",app); guard item("credit-page",app).label == "1 / 2" else { XCTFail("NT1 state 306"); return }; NT1.mark(306,"result")
        let qx = Probe136(app:app)
        try qx.tap(3101,211,"credit-hide","",
            { qx.label("credit-page") == "1 / 2" && qx.label("credit-play") == stoppedLabel },
            { qx.gone("credit-page") && qx.gone("credit-play") && qx.gone("credit-hide") && qx.has("credit-picture") })
        try qx.tap(3102,572,"credit-picture","",
            { qx.gone("credit-page") && qx.gone("credit-play") },
            { qx.label("credit-page") == "1 / 2" && qx.label("credit-play") == stoppedLabel && qx.ready("credit-next") })
        try qx.tap(3103,207,"credit-play","",
            { qx.label("credit-play") == stoppedLabel && qx.label("credit-page") == "1 / 2" },
            { qx.changed("credit-play",stoppedLabel) && qx.label("credit-page") == "1 / 2" })
        try qx.tap(3104,207,"credit-play","",
            { qx.changed("credit-play",stoppedLabel) && qx.label("credit-page") == "1 / 2" },
            { qx.label("credit-play") == stoppedLabel && qx.label("credit-page") == "1 / 2" })
        try qx.tap(3105,206,"credit-next","",
            { qx.label("credit-page") == "1 / 2" },
            { qx.label("credit-page") == "2 / 2" && qx.has("credit-next") && !qx.enabled("credit-next") })
        try qx.tap(3106,205,"credit-prev","",
            { qx.label("credit-page") == "2 / 2" },
            { qx.label("credit-page") == "1 / 2" && qx.has("credit-prev") && !qx.enabled("credit-prev") && qx.label("credit-play") == stoppedLabel })
        // reach9.03.07 panel-done
        guard item("credit-page",app).exists else { XCTFail("NT1 state 307"); return }; openControl("panel-done",app,"",nt1:307)
        ready("staff",app)
        gone("credit-page",app); guard !item("credit-page",app).exists else { XCTFail("NT1 state 307"); return }; NT1.mark(307,"result")
        // reach9.03.08 panel-done
        openControl("panel-done",app,"")
        ready("chapters",app)
    }
    @MainActor func testR9ClassicReadOnlySlotsAndMutuallyExclusiveModes() throws { NT1.begin(4); defer { NT1.end(4) }
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.04.01 load
        guard !item("pick-page",app).exists else { XCTFail("NT1 state 401"); return }; openControl("load",app,"",nt1:401)
        ready("pick-page",app)
        gone("switch-slots",app)
        let first=ready("pick-page",app).label; guard item("pick-page",app).exists else { XCTFail("NT1 state 401"); return }; NT1.mark(401,"result")
        // reach9.04.02 next-page
        guard item("pick-page",app).label == first else { XCTFail("NT1 state 402"); return }; openControl("next-page",app,"",nt1:402)
        ready("previous-page",app)
        check("second") { self.item("pick-page",app).label != first }
        let second=item("pick-page",app).label; guard second != first else { XCTFail("NT1 state 402"); return }; NT1.mark(402,"result")
        // reach9.04.03 rename-mode
        openControl("rename-mode",app,"")
        ready("delete-mode",app)
        let rename=ready("rename-mode",app).label
        let eraseInitial=ready("delete-mode",app).label
        // reach9.04.04 delete-mode
        guard item("delete-mode",app).label == eraseInitial else { XCTFail("NT1 state 404"); return }; openControl("delete-mode",app,"",nt1:404)
        ready("rename-mode",app)
        check("mode interlock") { self.item("rename-mode",app).label != rename && self.item("delete-mode",app).label != eraseInitial }
        XCTAssertEqual(item("pick-page",app).label,second); guard item("rename-mode",app).label != rename else { XCTFail("NT1 state 404"); return }; NT1.mark(404,"result")
        // reach9.04.05 delete-mode
        openControl("delete-mode",app,"")
        ready("next-page",app)
        check("safe") { self.item("delete-mode",app).label == eraseInitial }
        // reach9.04.06 page-note
        guard !item("page-note-field",app).exists else { XCTFail("NT1 state 406"); return }; openControl("page-note",app,"",nt1:406)
        ready("page-note-field",app)
        ready("file-edit-cancel",app); guard item("page-note-field",app).exists else { XCTFail("NT1 state 406"); return }; NT1.mark(406,"result")
        // reach9.04.07 file-edit-cancel
        openControl("file-edit-cancel",app,"")
        ready("pick-page",app)
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.04.08 pick-page
        guard !item("type-page",app).exists else { XCTFail("NT1 state 408"); return }; openControl("pick-page",app,"",nt1:408)
        ready("type-page",app); guard item("type-page",app).exists else { XCTFail("NT1 state 408"); return }; NT1.mark(408,"result")
        // reach9.04.09 type-page
        guard !item("page-jump-field",app).exists else { XCTFail("NT1 state 409"); return }; openControl("type-page",app,"",nt1:409)
        ready("page-jump-field",app); guard item("page-jump-field",app).exists else { XCTFail("NT1 state 409"); return }; NT1.mark(409,"result")
        // reach9.04.10 file-edit-cancel
        openControl("file-edit-cancel",app,"")
        ready("previous-page",app)
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.04.11 previous-page
        guard item("pick-page",app).label == second else { XCTFail("NT1 state 411"); return }; openControl("previous-page",app,"",nt1:411)
        ready("pick-page",app)
        check("first") { self.item("pick-page",app).label == first && !self.item("previous-page",app).isEnabled }; guard item("pick-page",app).label == first else { XCTFail("NT1 state 411"); return }; NT1.mark(411,"result")
        // reach9.04.12 panel-done
        guard item("pick-page",app).exists else { XCTFail("NT1 state 412"); return }; openControl("panel-done",app,"",nt1:412)
        ready("start",app)
        gone("confirm",app); guard !item("pick-page",app).exists else { XCTFail("NT1 state 412"); return }; NT1.mark(412,"result")
        // reach9.04.13 manage
        guard !item("read-settings",app).exists else { XCTFail("NT1 state 413"); return }; openControl("manage",app,"",nt1:413)
        ready("panel-done",app)
        XCTAssertTrue(item("read-settings",app).waitForExistence(timeout:5))
        XCTAssertFalse(item("read-settings",app).isEnabled); guard item("read-settings",app).exists else { XCTFail("NT1 state 413"); return }; NT1.mark(413,"result")
        // reach9.04.14 panel-done
        openControl("panel-done",app,"")
        ready("manage",app)
        gone("read-settings",app)
        gone("album",app)
        let qx = Probe136(app:app)
        try qx.tap(4101,4,"settings","",
            { qx.ready("manage") && qx.gone("settings-tab-0") && qx.gone("pick-page") },
            { qx.selected("settings-tab-0") && qx.has("settings-preview-music") && qx.ready("panel-done") })
        try qx.tap(4102,286,"settings-tab-1","",
            { qx.selected("settings-tab-0") && qx.has("settings-preview-music") },
            { qx.selected("settings-tab-1") && qx.has("layout-margin") && qx.gone("settings-preview-music") })
        try qx.tap(4103,285,"settings-tab-0","",
            { qx.selected("settings-tab-1") && qx.has("layout-margin") },
            { qx.selected("settings-tab-0") && qx.has("settings-preview-music") && qx.gone("layout-margin") })
        try qx.tap(4104,284,"panel-done","",
            { qx.selected("settings-tab-0") },
            { qx.gone("settings-tab-0") && qx.ready("manage") && qx.ready("settings") && qx.gone("pick-page") })
    }
    @MainActor func testR9MenuChildReturnsAndIndependentPageMode() throws { NT1.begin(5); defer { NT1.end(5) }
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
        guard !item("switch-slots",app).exists else { XCTFail("NT1 state 504"); return }; openControl("menu-saves",app,"menu-actions",nt1:504)
        ready("switch-slots",app)
        let initial=ready("switch-slots",app).label
        let page=ready("pick-page",app).label; guard item("switch-slots",app).exists else { XCTFail("NT1 state 504"); return }; NT1.mark(504,"result")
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
        guard item("pick-page",app).exists else { XCTFail("NT1 state 507"); return }; openControl("panel-done",app,"",nt1:507)
        ready("menu-tab-1",app)
        XCTAssertTrue(item("menu-tab-1",app).isSelected); guard !item("pick-page",app).exists else { XCTFail("NT1 state 507"); return }; NT1.mark(507,"result")
        // reach9.05.08 menu-load
        guard !item("switch-slots",app).exists else { XCTFail("NT1 state 508"); return }; openControl("menu-load",app,"menu-actions",nt1:508)
        ready("switch-slots",app)
        XCTAssertNotEqual(item("switch-slots",app).label,initial); guard item("switch-slots",app).exists else { XCTFail("NT1 state 508"); return }; NT1.mark(508,"result")
        // reach9.05.09 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-1",app)
        let qx = Probe136(app:app)
        try qx.wait(5001) { qx.selected("menu-tab-1") && qx.gone("switch-slots") }
        try qx.tap(5101,75,"game-settings","menu-actions",
            { qx.selected("menu-tab-1") && qx.gone("settings-tab-0") },
            { qx.selected("settings-tab-0") && qx.has("settings-preview-music") && qx.ready("panel-done") })
        try qx.tap(5102,284,"panel-done","",
            { qx.selected("settings-tab-0") && qx.has("settings-preview-music") },
            { qx.gone("settings-tab-0") && qx.selected("menu-tab-1") && qx.has("menu-gallery") })
        // reach9.05.10 menu-gallery
        guard !item("gallery-count",app).exists else { XCTFail("NT1 state 510"); return }; openControl("menu-gallery",app,"menu-actions",nt1:510)
        ready("gallery-count",app)
        gone("gallery-viewer",app); guard item("gallery-count",app).exists else { XCTFail("NT1 state 510"); return }; NT1.mark(510,"result")
        // reach9.05.11 panel-done
        guard item("gallery-count",app).exists else { XCTFail("NT1 state 511"); return }; openControl("panel-done",app,"",nt1:511)
        ready("menu-tab-1",app)
        XCTAssertTrue(item("menu-tab-1",app).isSelected); guard !item("gallery-count",app).exists else { XCTFail("NT1 state 511"); return }; NT1.mark(511,"result")
        // reach9.05.12 menu-music
        guard !item("music-volume",app).exists else { XCTFail("NT1 state 512"); return }; openControl("menu-music",app,"menu-actions",nt1:512)
        ready("music-volume",app)
        ready("panel-done",app); guard item("music-volume",app).exists else { XCTFail("NT1 state 512"); return }; NT1.mark(512,"result")
        // reach9.05.13 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-1",app)
        XCTAssertTrue(item("menu-tab-1",app).isSelected)
        // reach9.05.14 menu-tab-3
        openControl("menu-tab-3",app,"")
        ready("menu-tab-3",app)
        check("selected") { self.item("menu-tab-3",app).isSelected }
        // reach9.05.15 menu-chronicle
        guard !item("album",app).exists else { XCTFail("NT1 state 515"); return }; openControl("menu-chronicle",app,"menu-actions",nt1:515)
        ready("album",app); guard item("album",app).exists else { XCTFail("NT1 state 515"); return }; NT1.mark(515,"result")
        // reach9.05.16 panel-done
        guard item("album",app).exists else { XCTFail("NT1 state 516"); return }; openControl("panel-done",app,"",nt1:516)
        ready("menu-tab-3",app)
        XCTAssertTrue(item("menu-tab-3",app).isSelected); guard !item("album",app).exists else { XCTFail("NT1 state 516"); return }; NT1.mark(516,"result")
        // reach9.05.17 menu-speakers
        guard !item("settings-tab-3",app).exists else { XCTFail("NT1 state 517"); return }; openControl("menu-speakers",app,"menu-actions",nt1:517)
        ready("settings-tab-3",app)
        XCTAssertTrue(item("settings-tab-3",app).isSelected); guard item("settings-tab-3",app).isSelected else { XCTFail("NT1 state 517"); return }; NT1.mark(517,"result")
        // reach9.05.18 panel-done
        guard item("settings-tab-3",app).exists else { XCTFail("NT1 state 518"); return }; openControl("panel-done",app,"",nt1:518)
        ready("menu-tab-3",app); guard !item("settings-tab-3",app).exists else { XCTFail("NT1 state 518"); return }; NT1.mark(518,"result")
        try qx.wait(5201) { qx.selected("menu-tab-3") && qx.gone("settings-tab-3") && qx.gone("album") }
        try qx.tap(5202,81,"menu-help","menu-actions",
            { qx.selected("menu-tab-3") && qx.gone("help-done") },
            { qx.ready("help-done") && qx.ready("help-opacity") })
        try qx.tap(5203,155,"help-opacity","",
            { qx.ready("help-done") && qx.gone("live-opacity-back") },
            { qx.ready("live-opacity-back") && qx.ready("live-opacity-move") })
        let qxMove = ready("live-opacity-move",app)
        let qxTop = qxMove.frame.midY
        let qxDirection = qxMove.label
        try qx.tap(5204,160,"live-opacity-move","",
            { qxTop.isFinite && !qxDirection.isEmpty && qx.label("live-opacity-move") == qxDirection },
            { qx.changed("live-opacity-move",qxDirection) && qx.mid("live-opacity-move") > qxTop + 10 })
        try qx.tap(5205,160,"live-opacity-move","",
            { qx.changed("live-opacity-move",qxDirection) },
            { qx.label("live-opacity-move") == qxDirection && abs(qx.mid("live-opacity-move") - qxTop) <= 2 })
        try qx.tap(5206,159,"live-opacity-back","",
            { qx.has("live-opacity-move") },
            { qx.gone("live-opacity-back") && qx.ready("help-done") && qx.ready("help-opacity") })
        try qx.tap(5207,157,"help-done","",
            { qx.has("help-opacity") && qx.gone("live-opacity-back") },
            { qx.gone("help-done") && qx.selected("menu-tab-3") && qx.has("menu-help") })
        // reach9.05.19 menu-tab-0
        openControl("menu-tab-0",app,"")
        ready("menu-tab-0",app)
        check("selected") { self.item("menu-tab-0",app).isSelected }
        // reach9.05.20 panel-done
        openControl("panel-done",app,"menu-actions")
        ready("next-line",app)
        XCTAssertEqual(item("next-line",app).label,line)
    }
    @MainActor func testR9GenericTitleSlotPagerWithoutSave() throws { NT1.begin(6); defer { NT1.end(6) }
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        print("PAGER9 launch")
        let app=start(["-UITestDemoHome"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.06.01 title-saves
        print("PAGER9 action-1")
        guard !item("pick-page",app).exists else { XCTFail("NT1 state 601"); return }; openControl("title-saves",app,"",nt1:601)
        print("PAGER9 state-1")
        ready("next-page",app)
        let first=ready("pick-page",app).label
        XCTAssertFalse(item("previous-page",app).isEnabled); guard item("pick-page",app).exists else { XCTFail("NT1 state 601"); return }; NT1.mark(601,"result")
        // reach9.06.02 next-page
        print("PAGER9 action-2")
        guard item("pick-page",app).label == first else { XCTFail("NT1 state 602"); return }; openControl("next-page",app,"",nt1:602)
        print("PAGER9 state-2")
        check("page changed by next",18) { self.item("pick-page",app).label != first }
        ready("previous-page",app)
        let second=ready("pick-page",app).label; guard second != first else { XCTFail("NT1 state 602"); return }; NT1.mark(602,"result")
        // reach9.06.03 pick-page
        print("PAGER9 action-3")
        guard !item("type-page",app).exists else { XCTFail("NT1 state 603"); return }; openControl("pick-page",app,"",nt1:603)
        print("PAGER9 state-3")
        ready("type-page",app); guard item("type-page",app).exists else { XCTFail("NT1 state 603"); return }; NT1.mark(603,"result")
        // reach9.06.04 type-page
        print("PAGER9 action-4")
        guard !item("page-jump-field",app).exists else { XCTFail("NT1 state 604"); return }; openControl("type-page",app,"",nt1:604)
        print("PAGER9 state-4")
        ready("page-jump-field",app)
        ready("file-edit-cancel",app); guard item("page-jump-field",app).exists else { XCTFail("NT1 state 604"); return }; NT1.mark(604,"result")
        // reach9.06.05 file-edit-cancel
        print("PAGER9 action-5")
        openControl("file-edit-cancel",app,"")
        print("PAGER9 state-5")
        ready("pick-page",app)
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.06.06 previous-page
        print("PAGER9 action-6")
        guard item("pick-page",app).label == second else { XCTFail("NT1 state 606"); return }; openControl("previous-page",app,"",nt1:606)
        print("PAGER9 state-6")
        ready("next-page",app)
        check("first") { self.item("pick-page",app).label == first && !self.item("previous-page",app).isEnabled }; guard item("pick-page",app).label == first else { XCTFail("NT1 state 606"); return }; NT1.mark(606,"result")
        // reach9.06.07 panel-done
        print("PAGER9 action-7")
        openControl("panel-done",app,"")
        print("PAGER9 state-7")
        ready("title-saves",app)
        gone("pick-page",app)
        print("PAGER9 observed")
    }
    @MainActor func testR9DialogueAcrossMenuAndDock() throws { NT1.begin(7); defer { NT1.end(7) }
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
        guard !item("restore-dialogue",app).exists else { XCTFail("NT1 state 702"); return }; openControl("toggle-dialogue",app,"",nt1:702)
        ready("reader-menu",app)
        check("dialogue hidden") { self.item("toggle-dialogue",app).label != original }
        ready("restore-dialogue",app)
        XCTAssertTrue(line.hasPrefix("下页，") && line.count>3)
        XCTAssertEqual(item("next-line",app).label,"下页")
        guard item("restore-dialogue",app).exists else { XCTFail("NT1 state 702"); return }; NT1.mark(702,"result")
        // reach9.07.03 reader-menu
        openControl("reader-menu",app,"")
        ready("menu-tab-1",app)
        // reach9.07.04 menu-tab-3
        openControl("menu-tab-3",app,"")
        ready("menu-tab-3",app)
        check("selected") { self.item("menu-tab-3",app).isSelected }
        // reach9.07.05 menu-dialogue
        guard item("menu-tab-3",app).isSelected else { XCTFail("NT1 state 705"); return }; openControl("menu-dialogue",app,"menu-actions",nt1:705)
        ready("toggle-dialogue",app)
        check("dialogue shown") { self.item("toggle-dialogue",app).label == original }
        gone("restore-dialogue",app)
        XCTAssertEqual(item("next-line",app).label,line); guard !item("restore-dialogue",app).exists else { XCTFail("NT1 state 705"); return }; NT1.mark(705,"result")
        // reach9.07.06 reader-menu
        openControl("reader-menu",app,"")
        ready("menu-tab-1",app)
        // reach9.07.07 menu-tab-2
        guard item("menu-tab-2",app).exists && !item("menu-tab-2",app).isSelected else { XCTFail("NT1 state 707"); return }; openControl("menu-tab-2",app,"",nt1:707)
        ready("menu-tab-2",app)
        check("selected") { self.item("menu-tab-2",app).isSelected }
        let oldRate=ready("menu-rate",app).label; guard item("menu-tab-2",app).isSelected else { XCTFail("NT1 state 707"); return }; NT1.mark(707,"result")
        let qx = Probe136(app:app)
        try qx.tap(7101,87,"menu-tab-3","",
            { qx.selected("menu-tab-2") && qx.label("menu-rate") == oldRate && !oldRate.isEmpty },
            { qx.selected("menu-tab-3") && qx.has("menu-dialogue") && qx.gone("menu-rate") })
        try qx.tap(7102,91,"live-opacity","menu-actions",
            { qx.selected("menu-tab-3") && qx.gone("live-opacity-back") },
            { qx.ready("live-opacity-back") && qx.ready("live-opacity-move") })
        try qx.tap(7103,159,"live-opacity-back","",
            { qx.has("live-opacity-move") },
            { qx.gone("live-opacity-back") && qx.selected("menu-tab-3") && qx.has("menu-dialogue") })
        try qx.tap(7104,86,"menu-tab-2","",
            { qx.selected("menu-tab-3") && qx.gone("menu-rate") },
            { qx.selected("menu-tab-2") && qx.label("menu-rate") == oldRate && qx.gone("menu-dialogue") })
        // reach9.07.08 menu-rate
        openControl("menu-rate",app,"menu-actions")
        ready("menu-tab-2",app)
        check("rate") { self.item("menu-rate",app).label != oldRate }
        // reach9.07.09 panel-done
        openControl("panel-done",app,"menu-actions")
        ready("next-line",app)
        XCTAssertEqual(item("next-line",app).label,line)
    }
    @MainActor func testR9VoiceHistoryTextAndReplayShareSelection() throws { NT1.begin(8); defer { NT1.end(8) }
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
        guard item("history-line-0",app).exists else { XCTFail("NT1 state 809"); return }; openControl("panel-done",app,"",nt1:809)
        ready("next-line",app)
        XCTAssertEqual(item("next-line",app).label,second); guard !item("history-line-0",app).exists else { XCTFail("NT1 state 809"); return }; NT1.mark(809,"result")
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

// Appended inside the simulator guard of the neutral IndependentReach9 source.
// Emit only numeric locations, using the same invocation nonce as NT1.
@MainActor private extension NT1 {
    static func qx(_ n:Int, _ phase:String) {
        precondition(batch != 0)
        FileHandle.standardOutput.write(Data(("QX1 \(batch) \(n) \(phase)\n").utf8))
    }
}

@MainActor private struct Probe136 {
    private enum Failure:Error { case condition }
    let app:XCUIApplication
    private func query(_ id:String) -> XCUIElementQuery {
        app.descendants(matching:.any).matching(identifier:id)
    }
    private func only(_ id:String) -> XCUIElement? {
        let q=query(id)
        guard q.count == 1 else { return nil }
        let e=q.firstMatch
        return e.exists && e.identifier == id ? e:nil
    }
    func has(_ id:String) -> Bool { only(id) != nil }
    func gone(_ id:String) -> Bool { query(id).count == 0 }
    func selected(_ id:String) -> Bool { only(id)?.isSelected == true }
    func enabled(_ id:String) -> Bool { only(id)?.isEnabled == true }
    func ready(_ id:String) -> Bool {
        guard let e=only(id) else { return false }
        return e.isEnabled && e.isHittable && !e.frame.isEmpty
    }
    func label(_ id:String) -> String { only(id)?.label ?? "" }
    func changed(_ id:String, _ old:String) -> Bool {
        let value=label(id)
        return !old.isEmpty && !value.isEmpty && value != old
    }
    func mid(_ id:String) -> CGFloat { only(id)?.frame.midY ?? .nan }
    func wait(_ key:Int, _ check:@MainActor ()->Bool, line:UInt = #line) throws {
        let deadline=ProcessInfo.processInfo.systemUptime+8
        repeat {
            if check() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.10))
        } while ProcessInfo.processInfo.systemUptime < deadline
        XCTFail("QX1 condition \(key) at \(line)")
        throw Failure.condition
    }
    func tap(_ key:Int, _ row:Int, _ id:String, _ rail:String,
             _ before:@MainActor ()->Bool, _ after:@MainActor ()->Bool, line:UInt = #line) throws {
        // Use the suite's standard scrolling and in-window target checks. Recheck
        // uniqueness and the parent after scrolling, immediately before the tap.
        let target=Interaction9.ready(app,id,box:rail,line:line)
        try wait(key,{ self.ready(id) && before() },line:line)
        guard target.identifier == id && target.isEnabled && target.isHittable else {
            XCTFail("QX1 target \(key) row \(row) at \(line)")
            throw Failure.condition
        }
        NT1.qx(key,"before")
        target.tap()
        NT1.qx(key,"action")
        try wait(key,after,line:line)
        NT1.qx(key,"result")
    }
}

// Additional simulator-only XCTest helpers for the isolated neutral R9 project.
// No direct invocation of application actions. Never print field or game values.
@MainActor private final class FileVisit136 {
    private enum Stop:Error { case invalid }
    let app:XCUIApplication
    let method:Int
    let token=UInt64.random(in:1_000_000_000_000_000...9_999_999_999_999_999)
    private var ordinal=0
    init(_ app:XCUIApplication, _ method:Int) {
        self.app=app
        self.method=method
        emit(0,"begin")
    }
    private func emit(_ row:Int, _ phase:String) {
        FileHandle.standardOutput.write(Data("FS1 \(token) \(method) \(ordinal) \(row) \(phase)\n".utf8))
    }
    func end() { emit(0,"end") }
    private func items(_ key:String)->XCUIElementQuery {
        if key=="panel-done" || key=="sheet-back" { return app.buttons.matching(identifier:key) }
        return app.descendants(matching:.any).matching(identifier:key)
    }
    func has(_ key:String)->Bool { items(key).count==1 && items(key).firstMatch.exists }
    func gone(_ key:String)->Bool { items(key).count==0 }
    func label(_ key:String)->String { has(key) ? items(key).firstMatch.label : "" }
    func value(_ key:String)->String { has(key) ? (items(key).firstMatch.value as? String ?? "") : "" }
    func enabled(_ key:String)->Bool { has(key) && items(key).firstMatch.isEnabled }
    func disabled(_ key:String)->Bool { has(key) && !items(key).firstMatch.isEnabled }
    func chosen(_ key:String)->Bool { has(key) && items(key).firstMatch.isSelected }
    func free()->Bool { app.alerts.count==0 && gone("confirm") && gone("slot-comment-field") }
    func page(_ number:Int)->Bool {
        label("pick-page").filter { !$0.isWhitespace } == "第\(number)页"
    }
    func generic(_ number:Int)->Bool {
        page(number) && gone("rename-mode") && gone("delete-mode") && gone("switch-slots")
            && has("page-note") && free()
    }
    func classic(_ number:Int, _ slot:String)->Bool {
        page(number) && has("rename-mode") && has("delete-mode") && has("switch-slots")
            && has(slot) && free()
    }
    func prompt(_ verb:String, _ slot:String)->Bool {
        app.alerts.count==1 && app.alerts.firstMatch.staticTexts[verb+slot+"？"].exists &&
        app.alerts.firstMatch.buttons[verb].exists && app.alerts.firstMatch.buttons["取消"].exists
    }
    func classicPrompt(_ verb:String, _ slot:String)->Bool {
        label("confirm")==verb && has("cancel") && gone("slot-comment-field") &&
        app.staticTexts[verb+slot+"？"].exists && app.alerts.count==0
    }
    private func stop(_ line:UInt) throws ->Never {
        XCTFail("FS1 condition \(method) \(ordinal) at \(line)")
        throw Stop.invalid
    }
    private func wait(_ condition:()->Bool, line:UInt) throws {
        let by=ProcessInfo.processInfo.systemUptime+12
        var good=false
        repeat {
            let ok=condition()
            if good && ok { return }
            good=ok
            Interaction9.pause()
        } while ProcessInfo.processInfo.systemUptime < by
        try stop(line)
    }
    func act(_ row:Int,_ id:String,_ mode:String,_ before:()->Bool,_ result:()->Bool,
             line:UInt = #line) throws {
        ordinal+=1
        let target:XCUIElement
        if mode=="alert" {
            guard ["取消","关闭","写入","读取"].contains(id) else { try stop(line) }
            try wait({ self.app.alerts.count==1 && before() },line:line)
            target=app.alerts.firstMatch.buttons[id]
        } else {
            let area=["@scroll","generic-menu-list","menu-actions"].contains(mode) ? mode : ""
            target=Interaction9.ready(app,id,box:area,line:line)
            try wait({ self.has(id) && before() },line:line)
            guard target.identifier==id else { try stop(line) }
        }
        guard target.exists && target.isHittable && target.isEnabled && !target.frame.isEmpty && before() else { try stop(line) }
        if id=="confirm" {
            guard ["读取","保存并继续","覆盖并继续"].contains(target.label) else { try stop(line) }
        }
        emit(row,"before")
        if mode.hasPrefix("text:") || mode=="overflow" {
            guard ["slot-comment-field","page-note-field","page-jump-field","save-name"].contains(id) else { try stop(line) }
            let limit=["save-name":64,"slot-comment-field":84,"page-note-field":140,"page-jump-field":20][id]!
            let overflow=id=="page-jump-field" ? String(repeating:"8",count:limit+1) :
                "e\u{301}" + String(repeating:"8",count:limit)
            let data=mode=="overflow" ? overflow : String(mode.dropFirst(5))
            guard !data.isEmpty && (mode=="overflow" || data.allSatisfy({ $0.isNumber })) else { try stop(line) }
            target.tap()
            guard target.exists && has(id) else { try stop(line) }
            target.typeText(data)
        } else if mode=="hold" {
            target.press(forDuration:0.85)
        } else {
            target.tap()
        }
        emit(row,"action")
        try wait(result,line:line)
        emit(row,"result")
    }
}

extension IndependentReach9 {
    // @route 1 testSavePanelCommentRoundTrip
    @MainActor func testFS1ClassicCommentAndModes() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo","-R8Views"])
        defer { app.terminate(); if old.isLandscape || old.isPortrait { XCUIDevice.shared.orientation=old } }
        let f=FileVisit136(app,1)
        try f.act(0,"start","tap",{f.gone("classic-save")},{f.has("classic-save") && !f.label("next-line").isEmpty})
        let line=f.label("next-line")
        try f.act(0,"classic-save","tap",{f.gone("pick-page")},{f.classic(1,"save-1") && f.disabled("previous-page")})
        try f.act(117,"save-1","tap",{f.classic(1,"save-1") && f.value("save-1").isEmpty},{f.has("slot-comment-field") && f.has("save-and-stay") && f.gone("pick-page")})
        try f.act(407,"slot-comment-field","overflow",{f.has("save-and-stay")},{f.value("slot-comment-field").count==85 && f.disabled("save-and-stay") && f.disabled("confirm")})
        try f.act(126,"cancel","tap",{f.disabled("save-and-stay") && f.value("slot-comment-field").count==85},{f.classic(1,"save-1") && f.value("save-1").isEmpty})
        try f.act(0,"save-1","tap",{f.classic(1,"save-1") && f.value("save-1").isEmpty},{f.enabled("save-and-stay") && f.has("slot-comment-field") && !f.value("slot-comment-field").contains("888")})
        try f.act(0,"slot-comment-field","text:4136",{f.has("save-and-stay")},{f.value("slot-comment-field")=="4136" && f.enabled("save-and-stay")})
        try f.act(125,"save-and-stay","tap",{f.value("slot-comment-field")=="4136"},{f.classic(1,"save-1") && f.value("save-1").contains("4136") && f.has("save-2") && !f.value("save-2").contains("4136")})
        let original=f.value("save-1")
        try f.act(0,"save-1","hold",{f.classic(1,"save-1") && f.value("save-1")==original},{f.has("write-slot-comment") && f.has("view-slot-comment")})
        try f.act(115,"view-slot-comment","tap",{f.has("write-slot-comment")},{app.alerts.count==1 && app.alerts.firstMatch.staticTexts["4136"].exists && app.alerts.firstMatch.buttons["关闭"].exists})
        try f.act(0,"关闭","alert",{app.alerts.firstMatch.staticTexts["4136"].exists},{f.classic(1,"save-1") && f.value("save-1")==original})
        try f.act(0,"save-1","hold",{f.classic(1,"save-1")},{f.has("write-slot-comment") && f.has("view-slot-comment")})
        try f.act(116,"write-slot-comment","tap",{f.has("view-slot-comment")},{f.value("slot-comment-field")=="4136" && f.has("save-and-stay")})
        try f.act(0,"slot-comment-field","text:7",{f.value("slot-comment-field")=="4136"},{f.value("slot-comment-field").count==5 && f.value("slot-comment-field").contains("7")})
        try f.act(0,"cancel","tap",{f.value("slot-comment-field").count==5 && f.has("save-and-stay")},{f.classic(1,"save-1") && f.value("save-1")==original})
        try f.act(0,"next-page","tap",{f.classic(1,"save-1")},{f.classic(2,"save-19") && f.gone("save-1") && f.value("save-19").isEmpty})
        try f.act(118,"save-19","tap",{f.classic(2,"save-19") && f.gone("save-1")},{f.has("slot-comment-field") && f.has("save-and-stay") && f.value("slot-comment-field") != "4136"})
        try f.act(0,"slot-comment-field","text:1919",{f.has("save-and-stay")},{f.value("slot-comment-field")=="1919"})
        try f.act(125,"save-and-stay","tap",{f.value("slot-comment-field")=="1919"},{f.classic(2,"save-19") && f.value("save-19").contains("1919") && f.gone("save-1")})
        try f.act(109,"rename-mode","tap",{f.classic(2,"save-19") && f.label("rename-mode")=="改名"},{f.label("rename-mode")=="取消" && f.label("delete-mode")=="删除" && f.page(2) && f.disabled("save-20")})
        try f.act(111,"switch-slots","tap",{f.label("rename-mode")=="取消" && f.has("save-19")},{f.classic(2,"load-19") && f.label("rename-mode")=="改名" && f.label("delete-mode")=="删除" && f.gone("save-19") && f.value("load-19").contains("1919")})
        try f.act(120,"load-19","tap",{f.classic(2,"load-19") && f.enabled("load-19")},{f.classicPrompt("读取","存档 19") && f.gone("load-19")})
        try f.act(535,"cancel","tap",{f.classicPrompt("读取","存档 19")},{f.classic(2,"load-19") && f.value("load-19").contains("1919")})
        try f.act(108,"load-0","tap",{f.classic(2,"load-19") && f.label("delete-mode")=="删除" && f.enabled("load-0")},{f.classicPrompt("读取","自动进度") && f.gone("load-19")})
        try f.act(0,"cancel","tap",{f.classicPrompt("读取","自动进度")},{f.classic(2,"load-19") && f.enabled("load-0") && f.value("load-19").contains("1919") && f.label("delete-mode")=="删除"})
        try f.act(0,"delete-mode","tap",{f.classic(2,"load-19")},{f.label("delete-mode")=="取消" && f.page(2)})
        try f.act(111,"switch-slots","tap",{f.label("delete-mode")=="取消" && f.has("load-19")},{f.classic(2,"save-19") && f.label("delete-mode")=="删除" && f.label("rename-mode")=="改名" && f.gone("load-19")})
        try f.act(0,"previous-page","tap",{f.classic(2,"save-19")},{f.classic(1,"save-1") && f.value("save-1")==original && f.gone("save-19")})
        try f.act(0,"save-1","tap",{f.value("save-1")==original},{f.value("slot-comment-field")=="4136" && f.has("save-and-stay")})
        try f.act(0,"cancel","tap",{f.value("slot-comment-field")=="4136"},{f.classic(1,"save-1") && f.value("save-1")==original})
        try f.act(0,"save-2","tap",{f.classic(1,"save-2") && f.value("save-2").isEmpty},{f.has("slot-comment-field") && f.label("confirm")=="保存并继续"})
        try f.act(0,"slot-comment-field","text:2413",{f.has("save-and-stay")},{f.value("slot-comment-field")=="2413"})
        try f.act(124,"confirm","tap",{f.value("slot-comment-field")=="2413" && f.label("confirm")=="保存并继续"},{f.has("classic-load") && f.label("next-line")==line && f.gone("pick-page") && f.free()})
        try f.act(0,"next-line","tap",{f.label("next-line")==line},{!f.label("next-line").isEmpty && f.label("next-line") != line && f.has("classic-load")})
        try f.act(0,"classic-load","tap",{f.gone("pick-page")},{f.classic(1,"load-1") && f.value("load-1").contains("4136") && f.value("load-2").contains("2413")})
        try f.act(119,"load-1","tap",{f.classic(1,"load-1") && f.label("delete-mode")=="删除"},{f.classicPrompt("读取","存档 1") && f.gone("load-1")})
        try f.act(534,"confirm","tap",{f.classicPrompt("读取","存档 1")},{f.free() && f.label("next-line")==line && f.has("classic-save") && f.gone("pick-page")})
        try f.act(0,"classic-load","tap",{f.label("next-line")==line},{f.classic(1,"load-1") && f.value("load-1").contains("4136") && f.value("load-2").contains("2413")})
        try f.act(0,"panel-done","tap",{f.classic(1,"load-1")},{f.gone("pick-page") && f.label("next-line")==line})
        f.end()
    }

    // @route 2 testTouchPanelsAndPagination
    @MainActor func testFS1ClassicQuickCancel() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo","-R8Views"])
        defer { app.terminate(); if old.isLandscape || old.isPortrait { XCUIDevice.shared.orientation=old } }
        let f=FileVisit136(app,2)
        try f.act(0,"start","tap",{f.gone("reader-menu")},{f.has("reader-menu") && !f.label("next-line").isEmpty})
        let line=f.label("next-line")
        try f.act(0,"reader-menu","tap",{f.gone("menu-actions")},{f.has("menu-tab-1") && f.has("menu-actions")})
        try f.act(0,"menu-tab-1","tap",{f.has("menu-actions")},{f.has("quick-save") && f.disabled("quick-load")})
        try f.act(0,"quick-save","menu-actions",{f.disabled("quick-load")},{f.free() && f.has("classic-load") && f.label("next-line")==line})
        try f.act(0,"classic-load","tap",{f.has("reader-menu")},{f.classic(1,"load-1") && f.gone("delete-quick")})
        try f.act(0,"delete-mode","tap",{f.label("delete-mode")=="删除"},{f.label("delete-mode")=="取消" && f.has("delete-quick")})
        try f.act(106,"delete-quick","tap",{f.classic(1,"load-1") && f.label("delete-mode")=="取消"},{f.classicPrompt("删除","快速档")})
        try f.act(0,"cancel","tap",{f.classicPrompt("删除","快速档")},{f.classic(1,"load-1") && f.enabled("delete-quick") && f.label("delete-mode")=="取消"})
        try f.act(0,"delete-mode","tap",{f.enabled("delete-quick")},{f.gone("delete-quick") && f.label("delete-mode")=="删除"})
        try f.act(0,"panel-done","tap",{f.classic(1,"load-1")},{f.gone("pick-page") && f.label("next-line")==line})
        try f.act(0,"reader-menu","tap",{f.has("classic-load")},{f.has("menu-tab-1")})
        try f.act(0,"menu-tab-1","tap",{f.has("menu-actions")},{f.enabled("quick-load")})
        f.end()
    }
}

extension IndependentReach9 {
    // @route 3 testGenericStandalonePageMemoAndJump
    @MainActor func testFS1GenericPageAndMemo() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-UITestDemoHome"])
        defer { app.terminate(); if old.isLandscape || old.isPortrait { XCUIDevice.shared.orientation=old } }
        let f=FileVisit136(app,3)
        try f.act(0,"title-saves","tap",{f.gone("pick-page")},{f.generic(1) && f.disabled("previous-page") && f.has("panel-done")})
        try f.act(131,"page-note","tap",{f.generic(1) && f.value("page-note").isEmpty},{f.has("page-note-field") && f.enabled("page-note-save") && f.gone("pick-page")})
        try f.act(405,"page-note-field","overflow",{f.has("file-edit-cancel")},{f.value("page-note-field").count==141 && f.disabled("page-note-save")})
        try f.act(348,"file-edit-cancel","tap",{f.disabled("page-note-save") && f.value("page-note-field").count==141},{f.generic(1) && f.gone("page-note-field") && f.value("page-note").isEmpty})
        try f.act(0,"page-note","tap",{f.generic(1)},{f.has("page-note-field") && f.enabled("page-note-save") && !f.value("page-note-field").contains("888")})
        try f.act(0,"page-note-field","text:4815",{f.enabled("page-note-save")},{f.value("page-note-field")=="4815"})
        try f.act(346,"page-note-save","tap",{f.value("page-note-field")=="4815"},{f.generic(1) && f.gone("page-note-field") && f.value("page-note")=="4815"})
        try f.act(130,"next-page","tap",{f.generic(1) && f.value("page-note")=="4815"},{f.generic(2) && f.enabled("previous-page") && f.value("page-note").isEmpty})
        try f.act(0,"page-note","tap",{f.generic(2)},{f.has("page-note-field") && !f.value("page-note-field").contains("4815")})
        try f.act(0,"page-note-field","text:8426",{f.has("file-edit-cancel")},{f.value("page-note-field")=="8426"})
        try f.act(348,"file-edit-cancel","tap",{f.value("page-note-field")=="8426"},{f.generic(2) && f.value("page-note").isEmpty && f.gone("page-note-field")})
        try f.act(127,"previous-page","tap",{f.generic(2) && f.value("page-note").isEmpty},{f.generic(1) && f.disabled("previous-page") && f.value("page-note")=="4815"})
        try f.act(129,"pick-page","tap",{f.generic(1) && f.gone("type-page")},{f.has("file-pages-cancel") && f.has("type-page") && f.gone("page-jump-field")})
        try f.act(128,"type-page","tap",{f.has("file-pages-cancel") && f.gone("page-jump-field")},{f.has("page-jump-field") && f.has("file-edit-cancel") && f.disabled("page-jump-go")})
        try f.act(406,"page-jump-field","text:0",{f.disabled("page-jump-go")},{f.value("page-jump-field")=="0" && f.disabled("page-jump-go")})
        try f.act(348,"file-edit-cancel","tap",{f.value("page-jump-field")=="0" && f.disabled("page-jump-go")},{f.generic(1) && f.gone("page-jump-field") && f.value("page-note")=="4815"})
        try f.act(0,"pick-page","tap",{f.generic(1)},{f.has("file-pages-cancel") && f.has("type-page")})
        try f.act(0,"type-page","tap",{f.gone("page-jump-field")},{f.has("page-jump-field") && f.disabled("page-jump-go")})
        try f.act(406,"page-jump-field","overflow",{f.has("file-edit-cancel")},{f.value("page-jump-field").count==21 && f.disabled("page-jump-go")})
        try f.act(0,"file-edit-cancel","tap",{f.value("page-jump-field").count==21},{f.generic(1) && f.gone("page-jump-field") && f.value("page-note")=="4815"})
        try f.act(0,"pick-page","tap",{f.generic(1)},{f.has("type-page") && f.has("file-pages-cancel")})
        try f.act(0,"type-page","tap",{f.gone("page-jump-field")},{f.has("page-jump-field") && f.disabled("page-jump-go")})
        try f.act(406,"page-jump-field","text:２",{f.disabled("page-jump-go")},{f.value("page-jump-field")=="２" && f.enabled("page-jump-go")})
        try f.act(347,"page-jump-go","tap",{f.value("page-jump-field")=="２"},{f.generic(2) && f.gone("page-jump-field") && f.value("page-note").isEmpty})
        try f.act(0,"pick-page","tap",{f.generic(2)},{f.has("type-page") && f.has("file-pages-cancel")})
        try f.act(0,"type-page","tap",{f.gone("page-jump-field")},{f.has("page-jump-field") && f.disabled("page-jump-go")})
        try f.act(406,"page-jump-field","text:1",{f.disabled("page-jump-go")},{f.value("page-jump-field")=="1" && f.enabled("page-jump-go")})
        try f.act(347,"page-jump-go","tap",{f.value("page-jump-field")=="1"},{f.generic(1) && f.gone("page-jump-field") && f.value("page-note")=="4815"})
        try f.act(388,"panel-done","tap",{f.generic(1) && f.gone("sheet-back")},{f.gone("pick-page") && f.has("title-saves") && f.has("start")})
        try f.act(0,"title-saves","tap",{f.gone("pick-page")},{f.generic(1) && f.value("page-note")=="4815"})
        try f.act(0,"panel-done","tap",{f.generic(1)},{f.has("title-saves") && f.gone("pick-page")})
        f.end()
    }

    // @route 4 testGenericPushedSaveCancelRenameDeleteAndParent
    @MainActor func testFS1GenericCardsAndCancel() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-UITestDemoHome"])
        defer { app.terminate(); if old.isLandscape || old.isPortrait { XCUIDevice.shared.orientation=old } }
        let f=FileVisit136(app,4)
        try f.act(0,"start","tap",{f.gone("reader-menu")},{f.has("reader-menu") && !f.label("next-line").isEmpty})
        let line=f.label("next-line")
        try f.act(0,"reader-menu","tap",{f.gone("generic-menu-list")},{f.has("generic-menu-list")})
        try f.act(102,"menu-saves","generic-menu-list",{f.gone("pick-page") && f.has("generic-menu-list")},{f.generic(1) && f.has("sheet-back") && f.has("quick-save")})
        try f.act(135,"save-1","@scroll",{f.generic(1) && f.gone("load-1")},{f.prompt("写入","存档 1")})
        try f.act(0,"取消","alert",{f.prompt("写入","存档 1")},{f.generic(1) && f.gone("load-1") && f.has("save-1")})
        try f.act(0,"save-1","@scroll",{f.generic(1) && f.gone("load-1")},{f.prompt("写入","存档 1")})
        try f.act(0,"写入","alert",{f.prompt("写入","存档 1")},{f.free() && f.gone("pick-page") && f.label("next-line")==line})
        try f.act(0,"reader-menu","tap",{f.gone("generic-menu-list")},{f.has("generic-menu-list")})
        try f.act(0,"menu-saves","generic-menu-list",{f.gone("pick-page")},{f.generic(1) && f.has("sheet-back")})
        try f.act(139,"slot-actions-1","@scroll",{f.generic(1) && f.enabled("load-1")},{f.has("rename-1") && f.has("delete-1")})
        try f.act(137,"rename-1","tap",{f.has("delete-1") && f.gone("save-name")},{f.has("save-name") && f.has("rename-done") && f.has("file-edit-cancel")})
        try f.act(404,"save-name","overflow",{f.enabled("rename-done")},{f.value("save-name").count==65 && f.disabled("rename-done")})
        try f.act(348,"file-edit-cancel","tap",{f.disabled("rename-done")},{f.generic(1) && f.gone("save-name")})
        try f.act(0,"slot-actions-1","@scroll",{f.generic(1)},{f.has("rename-1") && f.has("delete-1")})
        try f.act(0,"rename-1","tap",{f.gone("save-name")},{f.has("save-name") && !f.value("save-name").contains("888")})
        try f.act(0,"save-name","text:8243",{f.enabled("rename-done")},{f.value("save-name")=="8243"})
        try f.act(345,"rename-done","tap",{f.value("save-name")=="8243"},{f.generic(1) && f.gone("save-name") && f.has("load-1")})
        try f.act(0,"slot-actions-1","@scroll",{f.generic(1)},{f.has("rename-1") && f.has("delete-1")})
        try f.act(0,"rename-1","tap",{f.gone("save-name")},{f.value("save-name")=="8243"})
        try f.act(0,"save-name","text:5",{f.value("save-name")=="8243"},{f.value("save-name").count==5 && f.value("save-name").contains("5")})
        try f.act(348,"file-edit-cancel","tap",{f.value("save-name").count==5},{f.generic(1) && f.gone("save-name")})
        try f.act(0,"slot-actions-1","@scroll",{f.generic(1) && f.has("load-1")},{f.has("rename-1") && f.has("delete-1")})
        try f.act(138,"delete-1","tap",{f.has("rename-1") && app.alerts.count==0},{f.prompt("删除","存档 1")})
        try f.act(0,"取消","alert",{f.prompt("删除","存档 1")},{f.generic(1) && f.enabled("load-1")})
        try f.act(0,"slot-actions-1","@scroll",{f.generic(1)},{f.has("rename-1") && f.has("delete-1")})
        try f.act(0,"rename-1","tap",{f.gone("save-name")},{f.value("save-name")=="8243"})
        try f.act(0,"file-edit-cancel","tap",{f.value("save-name")=="8243"},{f.generic(1) && f.gone("save-name")})
        try f.act(381,"sheet-back","tap",{f.generic(1) && f.has("sheet-back")},{f.gone("pick-page") && f.has("generic-menu-list") && f.has("panel-done")})
        try f.act(0,"panel-done","tap",{f.has("generic-menu-list")},{f.gone("generic-menu-list") && f.label("next-line")==line})
        try f.act(0,"next-line","tap",{f.label("next-line")==line},{!f.label("next-line").isEmpty && f.label("next-line") != line})
        try f.act(0,"reader-menu","tap",{f.gone("generic-menu-list")},{f.has("generic-menu-list")})
        try f.act(0,"menu-saves","generic-menu-list",{f.gone("pick-page")},{f.generic(1) && f.has("sheet-back")})
        try f.act(136,"load-1","@scroll",{f.generic(1) && f.has("slot-actions-1")},{f.prompt("读取","存档 1")})
        try f.act(0,"读取","alert",{f.prompt("读取","存档 1")},{f.free() && f.gone("pick-page") && f.label("next-line")==line})
        f.end()
    }

    // @route 5 testGenericPushedSaveCancelRenameDeleteAndParent
    @MainActor func testFS1GenericQuickCancelAndLoad() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-UITestDemoHome"])
        defer { app.terminate(); if old.isLandscape || old.isPortrait { XCUIDevice.shared.orientation=old } }
        let f=FileVisit136(app,5)
        try f.act(0,"start","tap",{f.gone("reader-menu")},{f.has("reader-menu") && !f.label("next-line").isEmpty})
        let line=f.label("next-line")
        try f.act(0,"reader-menu","tap",{f.gone("generic-menu-list")},{f.has("generic-menu-list")})
        try f.act(0,"menu-saves","generic-menu-list",{f.gone("pick-page")},{f.generic(1) && f.has("sheet-back")})
        try f.act(133,"quick-save","@scroll",{f.generic(1) && f.gone("quick-load")},{f.gone("pick-page") && f.free() && f.label("next-line")==line})
        try f.act(0,"next-line","tap",{f.label("next-line")==line},{!f.label("next-line").isEmpty && f.label("next-line") != line})
        try f.act(0,"reader-menu","tap",{f.gone("generic-menu-list")},{f.has("generic-menu-list")})
        try f.act(0,"menu-saves","generic-menu-list",{f.gone("pick-page")},{f.generic(1) && f.has("sheet-back")})
        try f.act(0,"slot-actions--1","@scroll",{f.generic(1) && f.enabled("quick-load")},{f.has("delete-quick") && f.gone("rename-1")})
        try f.act(134,"delete-quick","tap",{app.alerts.count==0 && f.gone("delete-mode")},{f.prompt("删除","快速档")})
        try f.act(0,"取消","alert",{f.prompt("删除","快速档")},{f.generic(1) && f.enabled("quick-load") && f.has("slot-actions--1")})
        try f.act(132,"quick-load","@scroll",{f.generic(1) && f.has("slot-actions--1")},{f.gone("pick-page") && f.free() && f.label("next-line")==line})
        f.end()
    }
}

extension IndependentReach9 {
    // @route 6 testTabletRotationAndClassicSlots
    @MainActor func testFS1ThirdFirstKey() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo","-R8Views","-ThirdNavigation"])
        defer { app.terminate(); if old.isLandscape || old.isPortrait { XCUIDevice.shared.orientation=old } }
        let f=FileVisit136(app,6)
        try f.act(0,"load","tap",{f.gone("pick-page")},{f.page(1) && f.chosen("file-page-1") && f.has("load-1") && f.gone("switch-slots")})
        try f.act(0,"next-page","tap",{f.chosen("file-page-1") && f.has("load-1")},{f.page(2) && f.chosen("file-page-2") && f.has("load-19") && f.gone("load-1")})
        try f.act(121,"file-page-1","tap",{f.page(2) && f.chosen("file-page-2") && f.has("load-19") && !f.chosen("file-page-1")},{f.chosen("file-page-1") && f.page(1) && f.has("load-1") && f.gone("load-19") && f.disabled("previous-page") && f.gone("switch-slots")})
        try f.act(0,"panel-done","tap",{f.chosen("file-page-1")},{f.has("start") && f.has("load") && f.gone("pick-page")})
        f.end()
    }
}
#endif
