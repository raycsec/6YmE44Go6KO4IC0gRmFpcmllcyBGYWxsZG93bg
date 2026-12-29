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

// Simulator only. Real production buttons, including setup and return paths.
// CP7 associates a method invocation, row, phase, call site and obstruction.
@MainActor private final class Decision137 {
    private enum Stop:Error { case invalid }
    let app=XCUIApplication()
    let batch=UInt64.random(in:1...UInt64.max)
    let classic:Bool
    init(_ classic:Bool) { self.classic=classic }
    func log(_ row:Int,_ phase:String,_ at:UInt,_ info:Int=0) {
        FileHandle.standardOutput.write(Data("CP7 \(batch) \(classic ? 1:2) \(row) \(phase) \(at) \(info)\n".utf8))
    }
    func start() throws {
        let mode=classic ? ["-R8Views"] : ["-CPGeneric","-VoiceProof","-BadVoice","-LaunchVoiceProof","-NeutralHistory9"]
        app.launchArguments=["-CP137","-SessionCheck","-SpeechLocalMandarin","NO",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]+mode
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        log(0,"begin",#line)
        Interaction9.title(app,0)
        try go("start")
        try until { self.reading("a.1",0) }
    }
    func query(_ id:String)->XCUIElementQuery {
        app.descendants(matching:.any).matching(identifier:id)
    }
    func has(_ id:String)->Bool {query(id).count==1}
    func gone(_ id:String)->Bool {query(id).count==0}
    func ready(_ id:String)->Bool {
        let q=query(id)
        guard q.count==1 else {return false}
        let e=q.firstMatch
        return e.exists && e.identifier==id && e.isEnabled && e.isHittable && !e.frame.isEmpty
    }
    func until(_ predicate:()->Bool,at:UInt = #line) throws {
        let end=ProcessInfo.processInfo.systemUptime+10
        repeat {
            if predicate(){return}
            RunLoop.current.run(until:Date().addingTimeInterval(0.15))
        } while ProcessInfo.processInfo.systemUptime<end
        XCTFail("CP7 outcome at \(at)")
        throw Stop.invalid
    }
    func target(_ id:String,_ owner:String="",at:UInt = #line) throws -> XCUIElement {
        let e=Interaction9.ready(app,id,box:owner,line:at)
        guard ready(id),e.identifier==id,e.isEnabled,e.isHittable else {
            XCTFail("CP7 target at \(at)"); throw Stop.invalid
        }
        return e
    }
    func go(_ id:String,_ owner:String="",at:UInt = #line) throws {
        try target(id,owner,at:at).tap()
    }
    func snapshot()->String {query("scene-surface").firstMatch.value as? String ?? ""}
    func reading(_ key:String,_ count:Int)->Bool {
        has("scene-surface") && snapshot().hasPrefix("CP7|\(key)|\(count)|read|") &&
            ready("next-line") && gone("decision-scroll") && gone("ending-title")
    }
    func meter(_ n:Int)->Bool {
        snapshot().contains("|#\(n) ") && snapshot().contains("t0") && snapshot().contains("@100:")
    }
    func choosing()->Bool {
        has("decision-scroll") && has("choice-0") && has("choice-1") &&
            gone("ending-directory") && gone("next-line") && gone("reader-menu")
    }
    func ending()->Bool {
        has("decision-scroll") && has("ending-scene-title") && has("ending-directory") &&
            has("ending-title") && gone("choice-0") && gone("choice-1") && gone("next-line")
    }
    func title(_ resume:Bool)->Bool {
        ready("start") && (resume ? has("resume"):gone("resume")) &&
            gone("decision-scroll") && gone("ending-title") && gone("confirm") && gone("cancel")
    }
    func pending()->Bool { ready("cancel") && ready("confirm") }

    // Observe actual stale AX elements, their overlap with the new surface and
    // whether they are still hittable. Any stale element prevents clean credit.
    // Never send a destructive tap into a suspect location.
    func shield(_ row:Int,_ anchor:String,_ old:[String],_ at:UInt) throws {
        guard has(anchor) else {throw Stop.invalid}
        let surface=query(anchor).firstMatch.frame
        guard !surface.isEmpty else {throw Stop.invalid}
        for (i,id) in old.enumerated() {
            let q=query(id)
            let count=q.count
            guard count>0 else {continue}
            var bits=1
            for j in 0..<count {
                let e=q.element(boundBy:j)
                let overlap=e.frame.intersects(surface)
                if overlap { bits |= 2 }
                if e.isHittable { bits |= 4; if overlap {bits |= 8} }
            }
            log(row,"stale",at,(i+1)*16+bits)
            XCTFail("CP7 old element \(id), overlap flags \(bits) at \(at)")
            throw Stop.invalid
        }
    }
    func hit(_ row:Int,_ id:String,_ box:String,_ pre:()->Bool,_ post:()->Bool,
             _ anchor:String,_ old:[String],at:UInt = #line) throws {
        let e=try target(id,box,at:at)
        try until(pre,at:at)
        guard ready(id),e.isHittable else {throw Stop.invalid}
        log(row,"before",at)
        e.tap()
        log(row,"action",at)
        try until(post,at:at)
        try shield(row,anchor,old,at)
        log(row,"result",at)
    }
    func hide(_ row:Int,_ id:String,_ end:Bool,at:UInt = #line) throws {
        let former=try target(id,"decision-scroll",at:at)
        let box=former.frame
        guard end ? ending():choosing() else {throw Stop.invalid}
        let original=end ? query("ending-scene-title").firstMatch.label:query("choice-0").firstMatch.label
        log(row,"before",at)
        former.tap()
        log(row,"action",at)
        let state=end ? "end":"pick"
        try until({ self.ready("scene-surface") &&
            self.snapshot().contains("|\(end ? 5:3)|\(state)|") &&
            self.query("scene-surface").firstMatch.label=="显示界面" },at:at)
        let old=["choice-hide","choice-export","choice-0","choice-1","previous-line",
                 "ending-history","ending-directory","ending-title","decision-scroll","reader-menu","next-line"]
        try shield(row,"scene-surface",old,at)
        let picture=try target("scene-surface",at:at)
        let scene=picture.frame
        let p=CGPoint(x:box.midX,y:box.midY)
        if scene.insetBy(dx:8,dy:8).contains(p) {
            log(row,"former",at)
            picture.coordinate(withNormalizedOffset:CGVector(dx:(p.x-scene.minX)/scene.width,
                                                             dy:(p.y-scene.minY)/scene.height)).tap()
        } else {
            log(row,"center",at)
            picture.tap()
        }
        try until({
            (end ? self.ending():self.choosing()) &&
            self.query(end ? "ending-scene-title":"choice-0").firstMatch.label==original
        },at:at)
        try shield(row,"decision-scroll",["scene-surface","next-line","reader-menu"],at)
        log(row,"result",at)
    }
    func panel(_ row:Int,_ id:String,_ history:Bool,at:UInt = #line) throws {
        let e=try target(id,"decision-scroll",at:at)
        guard ending() && gone("panel-done") else {throw Stop.invalid}
        let title=query("ending-scene-title").firstMatch.label
        log(row,"before",at)
        e.tap()
        log(row,"action",at)
        try until({
            guard self.ready("panel-done") else {return false}
            if history {
                return self.classic ? self.has("rewind-4") : self.app.navigationBars["历史记录"].exists
            }
            return self.has("chapter-list")
        },at:at)
        log(row,"panel",at)
        try go("panel-done",at:at)
        try until({self.gone("panel-done") && self.ending() &&
            self.query("ending-scene-title").firstMatch.label==title},at:at)
        try shield(row,"decision-scroll",["panel-done","chapter-list","rewind-4","next-line"],at)
        log(row,"result",at)
    }
    func advance(_ key:String,_ position:Int) throws {
        try go("next-line")
        try until {self.reading(key,position)}
    }
    func ask() throws {
        try go("next-line")
        try until {self.choosing()}
    }
    func finish() throws {
        try go("next-line")
        try until {self.ending()}
    }
    func secondPass() throws {
        try go("start")
        try until {self.reading("a.1",0)}
        try advance("a.2",1)
        try advance("a.3",2)
        try ask()
    }
    let oldChoices=["choice-hide","choice-export","choice-0","choice-1","decision-scroll"]
    let oldEnd=["choice-hide","choice-export","ending-title","ending-history","ending-directory","decision-scroll"]
}

final class ChoiceActions137:XCTestCase {
    @MainActor func testClassicDecisionReturnAndEnding() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let p=Decision137(true)
        defer { p.app.terminate(); if old.isLandscape || old.isPortrait {XCUIDevice.shared.orientation=old} }
        try p.start()
        try p.advance("a.2",1)
        try p.go("reader-menu")
        try p.go("return-home","menu-actions")
        try p.hit(403,"cancel","",{p.pending()},
            {p.has("menu-actions") && p.ready("return-home") && p.gone("confirm")},
            "menu-actions",["confirm","cancel","start"])
        try p.go("return-home","menu-actions")
        try p.hit(402,"confirm","",{p.pending()},{p.title(true)},
            "start",["confirm","cancel","return-home","menu-actions","reader-menu","next-line"])
        try p.go("resume")
        try p.until {p.reading("a.2",1)}
        try p.advance("a.3",2)
        try p.ask()
        try p.hide(45,"choice-hide",false)
        try p.hit(47,"previous-line","decision-scroll",{p.choosing()},
            {p.reading("a.3",2)},"scene-surface",p.oldChoices)
        try p.ask()
        try p.hit(48,"choice-0","decision-scroll",{p.choosing()},
            {p.reading("b.1",4)},"scene-surface",p.oldChoices)
        try p.finish()
        try p.hide(50,"choice-hide",true)
        try p.hit(52,"previous-line","decision-scroll",{p.ending()},
            {p.reading("b.1",4)},"scene-surface",p.oldEnd)
        try p.finish()
        try p.panel(53,"ending-history",true)
        try p.panel(54,"ending-directory",false)
        try p.hit(55,"ending-title","decision-scroll",{p.ending()},
            {p.title(false)},"start",p.oldEnd+["resume"])
        try p.secondPass()
        try p.hit(49,"choice-1","decision-scroll",{p.choosing()},
            {p.reading("c.1",4)},"scene-surface",p.oldChoices)
        p.log(0,"end",#line)
    }

    @MainActor func testGenericReplayDecisionAndEnding() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let p=Decision137(false)
        defer { p.app.terminate(); if old.isLandscape || old.isPortrait {XCUIDevice.shared.orientation=old} }
        try p.start()
        try p.until {p.meter(1)}
        try p.advance("a.2",1)
        try p.hit(56,"reader-menu","",{p.reading("a.2",1) && p.has("replay-recent")},
            {p.has("generic-menu-list") && p.ready("panel-done") && p.has("menu-chapters")},
            "generic-menu-list",["decision-scroll","choice-0","ending-title"])
        try p.go("panel-done")
        try p.until {p.reading("a.2",1) && p.gone("generic-menu-list")}
        try p.hit(58,"replay-recent","",{p.reading("a.2",1) && p.meter(1)},
            {p.reading("a.2",1) && p.meter(2)},
            "scene-surface",["generic-menu-list","panel-done","decision-scroll"])
        try p.hit(57,"next-line","",{p.reading("a.2",1)},
            {p.reading("a.3",2)},"scene-surface",["generic-menu-list","panel-done","decision-scroll"])
        try p.ask()
        try p.hide(59,"choice-hide",false)
        try p.hit(61,"choice-0","decision-scroll",{p.choosing()},
            {p.reading("b.1",4)},"scene-surface",p.oldChoices)
        try p.finish()
        try p.hide(63,"choice-hide",true)
        try p.panel(65,"ending-history",true)
        try p.panel(66,"ending-directory",false)
        try p.hit(67,"ending-title","decision-scroll",{p.ending()},
            {p.title(false)},"start",p.oldEnd+["resume","restart-new"])
        try p.secondPass()
        try p.hit(62,"choice-1","decision-scroll",{p.choosing()},
            {p.reading("c.1",4)},"scene-surface",p.oldChoices)
        p.log(0,"end",#line)
    }
}

#endif
