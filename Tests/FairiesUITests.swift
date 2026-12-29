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
}
// Keep the reader's real gestures and AX labels. Only launch state is seeded.
// Each pass owns one temporary profile. No media or labels go to the log.
@MainActor private enum RailTrace {
    static var run:UInt64 = 0
    static func log(_ row:Int,_ phase:String,_ line:UInt) {
        precondition(run != 0)
        FileHandle.standardOutput.write(Data("RA1 \(run) \(row) \(phase) \(line)\n".utf8))
    }
}

final class RailActions: XCTestCase {
    @MainActor private func play(_ extra:[String], voice:Bool = false,
        _ body:@MainActor (Probe136) throws -> Void) throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=XCUIApplication()
        let profile=UUID().uuidString
        let mode=voice
            ? ["-SessionCheck","-VoiceProof","-BadVoice","-LaunchVoiceProof","-NeutralHistory9"]
            : ["-ClassicDemo","-R8Views"]
        app.launchArguments=mode+extra+["-RailTest","-SpeechLocalMandarin","NO",
                                        "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=profile
        app.launch()
        defer {
            app.terminate()
            if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old }
        }
        Interaction9.title(app,0)
        let q=Probe136(app:app)
        try q.navigate("start")
        RailTrace.run=UInt64.random(in:1...UInt64.max)
        RailTrace.log(0,extra.contains("-RailWide") ? "wide":"square",#line)
        try body(q)
        RailTrace.log(0,"end",#line)
    }

    @MainActor func testRailRestoreCaptionAndHistory() throws {
        for shape in ["-RailSquare","-RailWide"] {
            try play([shape,"-RailHidden","-RailFold"]) { q in
                try q.tap(362,"restore-dialogue",
                    { q.ready("expand-dock") && q.label("next-line")=="下页" && q.gone("history") },
                    { q.gone("restore-dialogue") && q.silentLine() && q.ready("history") })
                try q.tap(365,"speaker-history",
                    { q.silentLine() && q.ready("expand-dock") && q.gone("replay") && q.gone("panel-done") },
                    { q.inSilentHistory() })
                try q.navigate("panel-done")
                try q.wait(365) { q.silentLine() && q.gone("panel-done") && q.ready("speaker-history") }
                try q.tap(894,"history",
                    { q.silentLine() && q.gone("panel-done") && q.gone("subtitle-text") },
                    { q.inSilentHistory() })
                try q.navigate("panel-done")
                try q.wait(894) { q.gone("panel-done") && q.silentLine() && q.ready("history") }
            }
        }
    }

    @MainActor func testRailOpacityRecovery() throws {
        for shape in ["-RailSquare","-RailWide"] {
            try play([shape,"-RailClear"]) { q in
                let slot=try q.rect("restore-controls")
                // A single tap opens the adjustment panel. Restoration requires an
                // explicit reset and close. Never credit the open alone as success.
                try q.tap(363,"restore-controls",
                    { q.gone("reader-menu") && q.gone("next-line") && q.gone("live-opacity-back") },
                    { q.ready("live-opacity-reset") && q.label("live-opacity-buttons-value")=="0/255" },
                    follow:{
                        try q.navigate("live-opacity-reset")
                        try q.wait(363) { q.label("live-opacity-buttons-value")=="200/255" }
                        try q.navigate("live-opacity-back")
                        try q.wait(363) {
                            q.gone("live-opacity-back") && q.gone("restore-controls") &&
                            q.silentLine() && q.ready("classic-save") && q.at("reader-menu",slot)
                        }
                    })
            }
        }
    }

    @MainActor func testRailExpandAndFold() throws {
        for shape in ["-RailSquare","-RailWide"] {
            try play([shape,"-RailFold"]) { q in
                let slot=try q.rect("expand-dock")
                try q.tap(364,"expand-dock",
                    { q.gone("classic-save") && q.gone("reader-menu") && q.silentLine() },
                    { q.gone("expand-dock") && q.ready("classic-save") && q.at("reader-menu",slot) },
                    follow:{
                        try q.wait(364) {
                            q.at("expand-dock",slot) && q.gone("reader-menu") &&
                            q.gone("classic-save") && q.silentLine()
                        }
                    })
            }
        }
    }

    @MainActor func testRailSlotsAndMenu() throws {
        try play(["-RailSquare","-RailSlot"],voice:true) { q in
            try q.wait(34) { q.firstLine() && q.ready("replay") }
            try q.tap(34,"classic-save",
                { q.firstLine() && q.gone("save-1") },
                { q.ready("save-1") && q.gone("load-1") && q.has("switch-slots") })
            try q.closeBook(34)
            try q.tap(35,"classic-load",
                { q.firstLine() && q.gone("load-1") },
                { q.ready("load-1") && q.gone("save-1") && q.has("switch-slots") })
            try q.closeBook(35)
            try q.tap(42,"reader-menu",
                { q.firstLine() && q.gone("menu-actions") },
                { q.has("menu-actions") && q.ready("menu-saves") && q.gone("next-line") })
            try q.navigate("panel-done",in:"menu-actions")
            try q.wait(42) { q.gone("menu-actions") && q.firstLine() }
        }
    }

    @MainActor func testRailForwardAndBack() throws {
        try play(["-RailWide"],voice:true) { q in
            try q.wait(39) { q.firstLine() && q.ready("replay") }
            try q.tap(39,"next-line",
                { q.firstLine() && q.has("previous-line") && !q.enabled("previous-line") },
                { q.label("next-line")=="下页，第二声。" && q.ready("previous-line") })
            try q.tap(38,"previous-line",
                { q.label("next-line")=="下页，第二声。" && q.gone("panel-done") },
                { q.firstLine() && q.has("previous-line") && !q.enabled("previous-line") })
        }
    }
}

@MainActor private extension Probe136 {
    func silentLine() -> Bool { label("next-line")=="下页，晨风。" && ready("next-line") }
    func firstLine() -> Bool {
        label("next-line")=="下页，第一声。" && label("automatic")=="自动" && gone("panel-done")
    }
    func inSilentHistory() -> Bool {
        has("current-transcript") && has("history-silent-current") &&
        gone("history-replay-current") && gone("next-line") && ready("panel-done")
    }
    func closeBook(_ key:Int) throws {
        try navigate("panel-done")
        try wait(key) { self.gone("switch-slots") && self.firstLine() }
    }
    func navigate(_ id:String,in box:String="",line:UInt = #line) throws {
        let e=Interaction9.ready(app,id,box:box,line:line)
        try wait(0,{ self.ready(id) },line:line)
        guard e.identifier==id && e.isEnabled && e.isHittable else { throw Failure.condition }
        e.tap()
    }
    func rect(_ id:String,line:UInt = #line) throws -> CGRect {
        let e=Interaction9.ready(app,id,box:"",line:line)
        guard ready(id),e.identifier==id else { throw Failure.condition }
        return e.frame
    }
    func at(_ id:String,_ box:CGRect) -> Bool {
        guard ready(id),let e=only(id) else { return false }
        let r=e.frame
        return abs(r.midX-box.midX)<=1 && abs(r.midY-box.midY)<=1 &&
            abs(r.width-box.width)<=1 && abs(r.height-box.height)<=1
    }
    func tap(_ row:Int,_ id:String,_ before:@MainActor ()->Bool,
             _ after:@MainActor ()->Bool, follow:(@MainActor () throws -> Void)?=nil,
             line:UInt = #line) throws {
        let node=Interaction9.ready(app,id,box:"",line:line)
        try wait(row,{ before() && self.ready(id) },line:line)
        guard node.identifier==id && node.isEnabled && node.isHittable else { throw Failure.condition }
        RailTrace.log(row,"before",line)
        node.tap()
        RailTrace.log(row,"action",line)
        try wait(row,after,line:line)
        if let follow {
            RailTrace.log(row,"intermediate",line)
            try follow()
        }
        RailTrace.log(row,"result",line)
    }
}

#endif

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

// VX1 markers describe UI operations, never audio output. Each test owns a fresh profile.
final class Voice136: XCTestCase {
    @MainActor private func runApp(_ flags:[String], _ run:(XCUIApplication)->Void) {
        continueAfterFailure = false
        let device=XCUIDevice.shared, old=device.orientation
        device.orientation = .landscapeLeft
        let app=XCUIApplication()
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launchArguments=flags+["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","-SpeechLocalMandarin","NO"]
        defer {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            if old.isLandscape || old.isPortrait { device.orientation=old }
        }
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:30))
        run(app)
    }

    @MainActor private func find(_ app:XCUIApplication,_ key:String)->XCUIElementQuery {
        if key=="@actor" {
            return app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "守钟人"))
        }
        if key=="@voices" {
            return app.buttons.matching(NSPredicate(format:"label == %@", "角色配音"))
        }
        return app.descendants(matching:.any).matching(identifier:key)
    }

    @MainActor private func visible(_ app:XCUIApplication,_ key:String)->Bool {
        let q=find(app,key)
        guard q.count==1 else {return false}
        let e=q.firstMatch
        guard e.exists, e.isEnabled, e.isHittable else {return false}
        let rect=e.frame
        return !rect.isEmpty && !rect.isNull && app.frame.contains(CGPoint(x:rect.midX,y:rect.midY))
    }

    @MainActor private func until(_ name:String, seconds:Double=10, _ ready:()->Bool) {
        let end=ProcessInfo.processInfo.systemUptime+seconds
        var stable=0
        repeat {
            stable=ready() ? stable+1 : 0
            if stable==2 {return}
            RunLoop.current.run(until:Date(timeIntervalSinceNow:0.1))
        } while ProcessInfo.processInfo.systemUptime < end
        XCTFail("VX not stable "+name)
    }

    @MainActor @discardableResult private func ready(_ app:XCUIApplication,_ key:String,
                                                      list:String?=nil)->XCUIElement {
        if let list, !visible(app,key) {
            let box=list=="@form" ? app.collectionViews.firstMatch : find(app,list).firstMatch
            XCTAssertTrue(box.waitForExistence(timeout:8),list)
            for _ in 0..<12 {
                if visible(app,key) {break}
                let y=find(app,key).firstMatch
                if y.exists && y.frame.midY < box.frame.minY && !y.frame.isEmpty {box.swipeDown()}
                else {box.swipeUp()}
            }
        }
        until(key,seconds:key=="start" ? 30:10) {self.visible(app,key)}
        return find(app,key).firstMatch
    }

    @MainActor private func mark(_ row:Int,_ visit:Int,_ phase:Int) {
        let stamp="VX1:\(row):\(visit):\(phase)"
        XCTContext.runActivity(named:stamp){_ in print(stamp)}
    }

    @MainActor private func act(_ row:Int,_ visit:Int,_ operation:()->Void,_ post:()->Void) {
        mark(row,visit,1)
        operation()
        mark(row,visit,2)
        post()
        mark(row,visit,3)
    }

    @MainActor private func voiceList(_ app:XCUIApplication,_ row:Int,_ visit:Int) {
        let key=row==378 ? "menu-voices":"settings-voices"
        let origin=ready(app,key,list:row==378 ? "generic-menu-list":"@form")
        act(row,visit,{ origin.tap() }) {
            self.ready(app,"@actor")
            self.ready(app,"sheet-back")
            XCTAssertFalse(self.visible(app,key))
        }
    }

    @MainActor private func inspectAndReturn(_ app:XCUIApplication,_ visit:Int) {
        ready(app,"@actor").tap()
        ready(app,"inspector-gain")
        // A named index with an absent take is not a sound fixture.
        let stop=find(app,"inspector-stop").firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout:6))
        XCTAssertFalse(stop.isEnabled)
        let back=ready(app,"sheet-back")
        act(386,visit,{ back.tap() }) {
            self.ready(app,"@actor")
            self.ready(app,"sheet-back")
            XCTAssertFalse(self.find(app,"inspector-gain").firstMatch.exists)
        }
    }

    @MainActor private func leaveList(_ app:XCUIApplication,_ visit:Int, fromMenu:Bool) {
        ready(app,"@actor")
        let back=ready(app,"sheet-back")
        act(385,visit,{ back.tap() }) {
            self.ready(app,fromMenu ? "menu-voices":"settings-voices",list:fromMenu ? "generic-menu-list":"@form")
            XCTAssertFalse(self.visible(app,"@actor"))
        }
    }

    @MainActor func testMenuRolePath() {
        runApp(["-UITestDemo"]) {app in
            for n in 1...2 {
                self.ready(app,"reader-menu").tap()
                self.voiceList(app,378,n)
                self.inspectAndReturn(app,n)
                self.leaveList(app,n,fromMenu:true)
                self.ready(app,"panel-done").tap()
                self.ready(app,"reader-menu")
                XCTAssertFalse(self.visible(app,"menu-voices"))
            }
        }
    }

    @MainActor func testSettingsRolePath() {
        runApp(["-UITestDemoHome"]) {app in
            self.ready(app,"start")
            self.ready(app,"title-settings").tap()
            for n in 1...2 {
                self.voiceList(app,379,n)
                self.inspectAndReturn(app,n)
                self.leaveList(app,n,fromMenu:false)
                self.ready(app,"panel-done")
                XCTAssertFalse(self.visible(app,"sheet-back"))
            }
            self.ready(app,"panel-done").tap()
            self.ready(app,"start").tap()
            self.ready(app,"reader-menu").tap()
            self.ready(app,"menu-settings",list:"generic-menu-list").tap()
            for n in 3...4 {
                self.voiceList(app,379,n)
                self.leaveList(app,n,fromMenu:false)
                self.ready(app,"sheet-back")
            }
            self.ready(app,"sheet-back").tap()
            self.ready(app,"menu-settings",list:"generic-menu-list")
            self.ready(app,"panel-done").tap()
            self.ready(app,"reader-menu")
        }
    }

    @MainActor func testPadSquareVoiceRoot() {
        runApp(["-UITestDemo","-VXSquare"]) {app in
            XCTAssertTrue(app.frame.width>=540 && app.frame.height>=520)
            for n in 1...2 {
                self.ready(app,"reader-menu")
                self.ready(app,"@voices").tap()
                self.ready(app,"@actor")
                XCTAssertFalse(self.visible(app,"sheet-back"))
                let done=self.ready(app,"panel-done")
                self.act(391,n,{done.tap()}) {
                    self.ready(app,"@voices")
                    self.ready(app,"reader-menu")
                    XCTAssertFalse(self.visible(app,"@actor"))
                }
            }
        }
    }

    @MainActor func testStorageScrollOnly() {
        for n in 1...2 {
            runApp(["-ClassicDemo","-R8Views","-R8NeutralStorage"]) {app in
                XCTAssertTrue(self.find(app,"storage-neutral8").firstMatch.waitForExistence(timeout:15))
                let list=self.find(app,"storage-options").firstMatch
                XCTAssertTrue(list.waitForExistence(timeout:8))
                let apply=self.find(app,"storage-confirm").firstMatch
                XCTAssertTrue(apply.exists && !apply.isEnabled)
                self.ready(app,"storage-caches")
                XCTAssertFalse(self.find(app,"storage-saves").firstMatch.exists)
                XCTAssertFalse(self.find(app,"storage-models").firstMatch.exists)
                let last="storage-work-vx23"
                XCTAssertFalse(self.visible(app,last))
                self.act(860,n,{
                    for _ in 0..<16 {
                        list.swipeUp()
                        XCTAssertTrue(apply.exists && !apply.isEnabled)
                        if self.visible(app,last) {break}
                    }
                }) {
                    self.ready(app,last)
                    XCTAssertFalse(self.visible(app,"storage-caches"))
                    XCTAssertTrue(apply.exists && !apply.isEnabled)
                }
                self.ready(app,"storage-cancel").tap()
                self.ready(app,"chapters")
                XCTAssertFalse(list.exists)
            }
        }
    }
}
#endif
