#if os(iOS) && targetEnvironment(simulator)
import Foundation
import XCTest
import UIKit

// Generic reader only. Exact XCUI taps and coordinates, no element fallback.
@MainActor private final class OutsideCheck137 {
    let app=XCUIApplication()
    let serial=UInt64.random(in:100000000000000...999999999999999)
    let row:Int
    private enum Stop:Error {case invalid}
    private let a="OR7|a.1|0|0|1|1|0"
    private let b="OR7|a.2|1|0|1|1|0"
    private let hidden="OR7|a.1|0|0|1|1|1"
    init(_ id:Int) {row=id}
    private func log(_ action:Int,_ phase:Int,_ line:UInt) {
        FileHandle.standardOutput.write(Data("OR7 \(serial) \(row) \(action) \(phase) \(line)\n".utf8))
    }
    private func q(_ id:String)->XCUIElementQuery {app.descendants(matching:.any).matching(identifier:id)}
    private func e(_ id:String)->XCUIElement {q(id).firstMatch}
    private func absent(_ id:String)->Bool {q(id).count==0}
    private func available(_ id:String)->Bool {
        let z=q(id)
        guard z.count==1 else {return false}
        let x=z.firstMatch
        return x.exists && x.identifier==id && x.isEnabled && x.isHittable &&
            x.frame.width>=42 && x.frame.height>=42 && app.frame.contains(CGPoint(x:x.frame.midX,y:x.frame.midY))
    }
    private func value(_ id:String)->String {e(id).value as? String ?? "missing"}
    private func check(_ test:Bool,_ line:UInt) throws {
        if !test {XCTFail("OR7 \(row) \(line)");throw Stop.invalid}
    }
    private func wait(_ line:UInt,seconds:Double=12,_ test:()->Bool) throws {
        let end=ProcessInfo.processInfo.systemUptime+seconds
        var streak=0
        repeat {
            streak=test() ? streak+1:0
            if streak==2 {return}
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while ProcessInfo.processInfo.systemUptime<end
        try check(false,line)
    }
    private func menu(_ cursor:String)->Bool {
        available("reader-menu") && value("reader-menu")==cursor && absent("panel-done")
    }
    private func live(_ cursor:String,attempt:Int=0)->Bool {
        menu(cursor) && available("next-line") && available("scene-surface") &&
            value("scene-surface")==cursor+"|\(attempt)|1" && absent("scene-retry")
    }
    private func blocked(_ n:Int)->Bool {
        menu(a) && available("scene-retry") && value("scene-retry")==a+"|\(n)|0|1" && absent("scene-surface")
    }
    private func pending()->Bool {
        menu(a) && absent("scene-retry") && absent("scene-surface") && available("next-line")
    }
    private func enterPanel()->Bool {
        q("generic-menu-list").count==1 && available("panel-done") &&
            absent("reader-menu") && absent("scene-retry") && absent("scene-surface")
    }
    private func closePanel(_ before:()->Bool,_ after:()->Bool) throws {
        try check(before(),#line)
        e("reader-menu").tap()
        try wait(#line,enterPanel)
        e("panel-done").tap()
        try wait(#line,after)
    }
    private func almost(_ lhs:CGRect,_ rhs:CGRect)->Bool {
        abs(lhs.minX-rhs.minX)<=1 && abs(lhs.minY-rhs.minY)<=1 &&
            abs(lhs.width-rhs.width)<=1 && abs(lhs.height-rhs.height)<=1
    }
    func start() throws {
        app.launchArguments=["-Outside137","-SessionCheck","-R8Views","-SpeechLocalMandarin","NO",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        if row==970 {app.launchArguments.append("-OutsideMissing")}
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        log(0,0,#line)
        try wait(#line,seconds:28){ self.available("start") }
        e("start").tap()
    }
    // Tapping in the full-screen frame's former outer margin must only
    // restore it. The *next* stage tap advances exactly one row.
    func border() throws {
        try wait(#line) {self.live(self.a) && self.available("or7-hide")}
        let base=e("scene-surface").frame,caption=e("next-line").frame,toolbar=e("reader-menu").frame
        try check(base.width>=190 && base.width<222 && base.height>=118 &&
                  caption.minX>=base.maxX-1 && !toolbar.intersects(base),#line)
        for action in [1,2] {
            try check(live(a) && available("or7-hide"),#line)
            e("or7-hide").tap()
            try wait(#line) { self.available("scene-surface") &&
                self.value("scene-surface")==self.hidden+"|0|1" && self.absent("next-line") &&
                self.absent("or7-hide") && self.absent("reader-menu") }
            let scene=e("scene-surface"),f=scene.frame
            try check(abs(f.width-480)<1 && abs(f.height-164)<1,#line)
            let point=scene.coordinate(withNormalizedOffset:CGVector(dx:action==1 ? 0.035:0.965,dy:0.50))
            log(action,1,#line)
            point.tap()
            log(action,2,#line)
            try wait(#line) { self.live(self.a) && self.available("or7-hide") &&
                self.almost(base,self.e("scene-surface").frame) &&
                self.almost(caption,self.e("next-line").frame) &&
                self.almost(toolbar,self.e("reader-menu").frame) }
            log(action,3,#line)
        }
        try check(live(a),#line)
        let scene=e("scene-surface")
        log(3,1,#line)
        scene.tap()
        log(3,2,#line)
        try wait(#line){self.live(self.b)}
        log(3,3,#line)
        let next=e("scene-surface")
        let left=next.coordinate(withNormalizedOffset:CGVector(dx:0.22,dy:0.50))
        let right=next.coordinate(withNormalizedOffset:CGVector(dx:0.82,dy:0.50))
        left.press(forDuration:0.08,thenDragTo:right)
        try wait(#line){self.live(self.a)}
        try closePanel({self.live(self.a)},{self.live(self.a)})
        log(0,9,#line)
    }
    func retry() throws {
        try wait(#line) {self.menu(self.a) && self.available("or7-auto") && self.available("scene-surface")
            && self.value("scene-surface")==self.a+"|0|0" && self.absent("scene-retry")}
        e("or7-auto").tap()
        try wait(#line) {self.blocked(0)}
        try closePanel({self.blocked(0)},{self.blocked(0)})
        for action in [1,2] {
            try check(blocked(action-1),#line)
            let retry=e("scene-retry")
            let r=retry.frame
            let window=app.frame
            let stale=app.coordinate(withNormalizedOffset:CGVector(dx:(r.midX-window.minX)/window.width,
                                                                  dy:(r.midY-window.minY)/window.height))
            log(action,1,#line)
            retry.tap()
            log(action,2,#line)
            try wait(#line,seconds:8){ self.pending() }
            log(action,4,#line)
            stale.doubleTap()
            try wait(#line,seconds:5){self.pending()}
            log(action,5,#line)
            if action==1 {
                try wait(#line,seconds:30){self.blocked(1) && self.almost(r,self.e("scene-retry").frame)}
            } else {
                try wait(#line,seconds:30){self.live(self.a,attempt:2)}
            }
            log(action,3,#line)
        }
        try closePanel({self.live(self.a,attempt:2)},{self.live(self.a,attempt:2)})
        log(0,9,#line)
    }
}

final class Outside137Tests:XCTestCase {
    @MainActor func testGenericMarginRestoreAndSingleTurn() throws {try runOutside(969)}
    @MainActor func testGenericMissingDrawAndGuardedRetry() throws {try runOutside(970)}
    @MainActor private func runOutside(_ row:Int) throws {
        continueAfterFailure=false
        let prior=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let probe=OutsideCheck137(row)
        defer {
            probe.app.terminate()
            if prior.isLandscape || prior.isPortrait {XCUIDevice.shared.orientation=prior}
        }
        try probe.start()
        if row==969 { try probe.border() } else { try probe.retry() }
    }
}


#endif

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
        try qx.creditPair(stoppedLabel)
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
// Check the same play/page state once, between two real taps. The middle
// frame is both the postcondition of 3103 and the precondition of 3104.
@MainActor private extension Probe136 {
    func creditFrame(_ stopped:String, _ playing:Bool) -> Int {
        guard !stopped.isEmpty, app.state == .runningForeground else { return 1 }
        guard let root=try? app.snapshot() else { return 2 }
        var nodes=0, players=0, pages=0, owners=0
        var enabled=false, valid=true
        var frame=CGRect.null, owner=CGRect.null
        var page="", label=""
        @MainActor func scan(_ item:any XCUIElementSnapshot,_ depth:Int) -> Int {
            guard depth<96, nodes<4096 else { valid=false; return 0 }
            nodes+=1
            var flags=0
            if item.identifier=="credit-play" {
                players+=1; frame=item.frame; enabled=item.isEnabled; label=item.label; flags|=1
            }
            if item.identifier=="credit-page" { pages+=1; page=item.label; flags|=2 }
            for child in item.children {
                if !valid { break }
                flags |= scan(child,depth+1)
            }
            switch item.elementType {
            case .keyboard,.alert: valid=false
            case .window:
                if flags != 0 { owners+=1; if flags==3 { owner=item.frame } }
            default:break
            }
            return flags
        }
        _=scan(root,0)
        guard valid else { return 3 }
        guard players==1,pages==1 else { return 4 }
        guard owners==1, !owner.isEmpty, owner.width>owner.height,
              [owner.minX,owner.minY,owner.width,owner.height,frame.minX,frame.minY,frame.width,frame.height].allSatisfy({$0.isFinite}),
              !frame.isEmpty,owner.contains(frame) else {return 5}
        guard enabled else {return 6}
        guard page=="1 / 2" else {return page=="2 / 2" ? 7:8}
        guard !label.isEmpty,(label != stopped)==playing else {return 9}
        return 0
    }

    func creditPair(_ stopped:String, line:UInt = #line) throws {
        let first=Interaction9.ready(app,"credit-play",box:"",line:line)
        var last=0
        var started=ProcessInfo.processInfo.systemUptime
        func observe(_ phase:Int,_ target:XCUIElement?) throws {
            let limit=ProcessInfo.processInfo.systemUptime+8
            var initial:Int?
            repeat {
                if let target,!target.isHittable {last=10}
                else { last=creditFrame(stopped,phase==2) }
                if initial==nil {initial=last}
                if last==0 {return}
                RunLoop.current.run(until:Date().addingTimeInterval(0.10))
            } while ProcessInfo.processInfo.systemUptime<limit
            let elapsed=Int(min(999999,max(0,1000*(ProcessInfo.processInfo.systemUptime-started))))
            XCTFail("CR12 \(phase) \(initial ?? 0) \(last) \(elapsed)",file:#filePath,line:line)
            throw Failure.condition
        }
        try observe(1,first)
        NT1.qx(3103,"before")
        started=ProcessInfo.processInfo.systemUptime
        first.tap()
        NT1.qx(3103,"action")
        let next=app.descendants(matching:.any).matching(identifier:"credit-play").firstMatch
        try observe(2,next)
        NT1.qx(3103,"result")
        NT1.qx(3104,"before")
        next.tap()
        NT1.qx(3104,"action")
        try observe(3,nil)
        NT1.qx(3104,"result")
    }
}

#endif
