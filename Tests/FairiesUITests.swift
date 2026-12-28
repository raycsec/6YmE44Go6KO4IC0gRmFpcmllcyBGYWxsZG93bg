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
        let windows=id.isEmpty ? a.windows : a.windows.containing(.any,identifier:id)
        guard windows.count==1 else { return nil }
        let w=windows.firstMatch
        guard w.exists else { return nil }
        let r=w.frame
        guard !r.isEmpty,r.minX.isFinite,r.minY.isFinite,r.width.isFinite,r.height.isFinite,
              r.width>r.height else { return nil }
        return w
    }
    static func geometry(_ a:XCUIApplication,_ id:String)->String {
        let windows=id.isEmpty ? a.windows : a.windows.containing(.any,identifier:id)
        let count=windows.count
        let frame=count==1 && windows.firstMatch.exists ? windows.firstMatch.frame : CGRect.null
        return " app=\(box(a.frame)) owners=\(count) owner=\(box(frame))"
    }
    static func title(_ app:XCUIApplication,_ phase:Int) {
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:32),"foreground after launch")
        let current=XCUIApplication()
        XCTAssertTrue(current.wait(for:.runningForeground,timeout:16),"current application")
        let buttons=current.buttons.matching(identifier:"start")
        let windows=current.windows.containing(.button,identifier:"start")
        guard buttons.firstMatch.waitForExistence(timeout:38),
              windows.firstMatch.waitForExistence(timeout:18) else {
            XCTFail("missing title window phase=\(phase)"); return
        }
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
        guard app.state == .runningForeground,app.keyboards.count==0,exposed(app,id),
              window.exists,window.frame==screen,owner(app,id)?.frame==screen,
              host.exists,host.frame==bounds,bounds.contains(p),bounds.contains(q),
              fits(p,start,visible),fits(q,end,visible),screen.contains(p),screen.contains(q),
              abs(p.x-q.x)<=2,abs(p.y-q.y)>10,(p.y<q.y)==(start.y<end.y),
              a.screenPoint==fixedA,b.screenPoint==fixedB else {
            XCTFail("\(label()) app=\(box(app.frame)) owner=\(box(screen)) visible=\(box(visible)) actual=\(describe([p.x,p.y,q.x,q.y]))")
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
                if present && node.isHittable && node.isEnabled && !node.frame.isEmpty,
                   let window=Target9.owner(app,id),window.frame.contains(node.frame),Target9.exposed(app,id) {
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
            let anchor=present ? id:host.identifier
            guard let owner=Target9.owner(app,anchor) else { pause();continue }
            let viewport=owner.frame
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
            let anchor=target.exists ? id:""
            guard let owner=Target9.owner(app,anchor) else {
                previous=nil
                Interaction9.pause()
                continue
            }
            let window=owner.frame
            let top=owner.navigationBars.firstMatch
            let bar=top.exists ? top.frame:CGRect.null
            let lists=owner.collectionViews.allElementsBoundByIndex+owner.tables.allElementsBoundByIndex
            let areas=lists.compactMap { view -> (host:XCUIElement,bounds:CGRect,clip:CGRect)? in
                guard view.exists else { return nil }
                let bounds=view.frame
                guard let visible=FormPlan9.visible(bounds,window:window,bar:bar) else { return nil }
                return (view,bounds,visible)
            }
            let rect=target.exists ? target.frame:CGRect.null
            let containing=areas.filter { !$0.clip.intersection(rect).isEmpty }
            guard let selected=(containing.isEmpty ? areas:containing).max(by:{
                $0.clip.height*$0.clip.width < $1.clip.height*$1.clip.width
            }) else {
                previous=nil
                Interaction9.pause()
                continue
            }
            let area=selected.clip
            let clip=area.insetBy(dx:-2,dy:-2)
            if !rect.isEmpty && clip.contains(rect) {
                if target.isEnabled && target.isHittable {
                    if rect==previous,window==owner.frame,window.contains(rect),Target9.exposed(app,id) {
                        return Interaction9.unique(app,id,line:line)
                    }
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
                    let item=owner.descendants(matching:.any).matching(identifier:later[index]).firstMatch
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
            guard Target9.scroll(owner,window,area,path,app,anchor,selected.host,selected.bounds,
                                 "Form coordinates outside list "+Interaction9.details(app,id,line:line)) else { return target }
            gestures+=1
        } while ProcessInfo.processInfo.systemUptime-start < 72
        XCTFail("Form unreachable drags=\(gestures) down=\(direction) drift=\(drift) "+Interaction9.details(app,id,line:line)
                + Target9.geometry(app,query.firstMatch.exists ? id:""))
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
        guard let window=Target9.owner(app,"start") else {
            XCTFail("missing landscape owner"+Target9.geometry(app,"start")); return
        }
        XCTAssertGreaterThan(window.frame.width,window.frame.height)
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
        poll(id) {
            guard e.exists,e.isSelected != before,let current=e.value as? String,!current.isEmpty else { return false }
            return current != label
        }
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
        @MainActor func sample() -> (position:CGFloat,text:String)? {
            guard readout.exists else { return nil }
            let text=separate ? readout.label : (readout.value as? String ?? "")
            guard let position=Motion9.position(text,id:id) else { return nil }
            return (position,text)
        }
        var acceptedText=""
        @MainActor func drag(_ target:CGFloat) -> CGFloat {
            acceptedText=""
            let frame=slider.frame
            guard let before=sample()?.position,slider.exists,slider.isHittable,slider.isEnabled,
                  let x=Motion9.thumb(before,width:frame.width),
                  let y=Motion9.thumb(target,width:frame.width) else {
                XCTFail("no thumb or readout "+Interaction9.details(a,id,line:line))
                return -1
            }
            func stopped(_ reason:String) -> CGFloat {
                XCTFail("unstable or clipped thumb "+Interaction9.details(a,id,line:line)
                        + " gate="+reason+" app="+Target9.box(a.frame)+" frame="+Target9.box(frame))
                return -1
            }
            guard let owner=Target9.owner(a,id) else { return stopped("window"+Target9.geometry(a,id)) }
            let screen=owner.frame
            guard let visible=Target9.sliderArea(owner,id,area) else {
                return stopped("container owner="+Target9.box(screen))
            }
            let from=CGPoint(x:frame.minX+frame.width*x,y:frame.midY)
            let to=CGPoint(x:frame.minX+frame.width*y,y:frame.midY)
            let start=owner.coordinate(withNormalizedOffset:CGVector(dx:(from.x-screen.minX)/screen.width,
                                                                    dy:(from.y-screen.minY)/screen.height))
            let end=owner.coordinate(withNormalizedOffset:CGVector(dx:(to.x-screen.minX)/screen.width,
                                                                  dy:(to.y-screen.minY)/screen.height))
            guard let mapping=Target9.axes(owner,screen) else { return stopped("axes owner="+Target9.box(screen)) }
            let fixedA=start.screenPoint,fixedB=end.screenPoint
            let p=mapping.local(fixedA,in:screen),q=mapping.local(fixedB,in:screen)
            func denied(_ reason:String)->CGFloat {
                stopped(reason+" owner="+Target9.box(screen)+" visible="+Target9.box(visible)
                        + " actual="+Target9.describe([p.x,p.y,q.x,q.y]))
            }
            guard screen.contains(frame),visible.contains(frame) else { return denied("clip") }
            guard frame.contains(p),Target9.fits(p,from,visible),screen.contains(p) else { return denied("origin") }
            guard frame.contains(q),Target9.fits(q,to,visible),screen.contains(q) else { return denied("destination") }
            guard abs(q.y-p.y)<=2,abs(q.x-p.x)>1,(q.x>p.x)==(target>before) else { return denied("direction") }
            guard a.state == .runningForeground,a.keyboards.count==0,Target9.exposed(a,id),
                  a.descendants(matching:.any).matching(identifier:id).count==1,
                  slider.exists,slider.isEnabled,slider.isHittable else { return denied("inactive") }
            guard Target9.owner(a,id)?.frame==screen,Target9.sliderArea(owner,id,area)==visible,
                  owner.frame==screen,slider.frame==frame,start.screenPoint==fixedA,end.screenPoint==fixedB
            else { return denied("moved") }
            start.press(forDuration:0.12,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.20)
            var measured:CGFloat?
            let observed=sample()?.position ?? -1
            poll("drag \(id) line=\(line) from=\(before) target=\(target) observed=\(observed) width=\(frame.width)") {
                guard let reading=sample() else { return false }
                let result=reading.position
                guard abs(result-target)<=0.12,
                      (target>before ? result>before : result<before) else { return false }
                acceptedText=reading.text
                measured=result
                return true
            }
            return measured ?? -1
        }
        guard let initial=sample()?.position else {
            XCTFail("invalid slider units "+Interaction9.details(a,id,line:line))
            return
        }
        if initial<0.32 && drag(0.80)<0 { return }
        // Execute both recorded fractions before any isolation probes.
        let low=drag(0.23)
        guard low>=0 else { return }
        let announcedLow=separate ? (slider.value as? String ?? "") : acceptedText
        XCTAssertFalse(announcedLow.isEmpty,id)
        let upper=drag(0.62)
        guard upper>=0 else { return }
        let announcedHigh=separate ? (slider.value as? String ?? "") : acceptedText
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
        let zh=["简体中文","日文","双语"], ja=["中国語（簡体字）","日本語","日中併記"]
        guard let slot=zh.firstIndex(of:name) else { XCTFail("unknown language");return }
        let previous=(slot+2)%3
        func label(_ language:Int)->String {
            language==0 ? zh[slot] : (language==1 ? ja[slot] : zh[slot]+ja[slot])
        }
        let picker=node(a,"language-selector")
        XCTAssertTrue(picker.waitForExistence(timeout:8))
        let options=picker.buttons
        guard options.count==3 else { XCTFail("language count slot=\(slot)");return }
        let choice=options.element(boundBy:slot)
        XCTAssertTrue(choice.waitForExistence(timeout:6))
        let ready=choice.isHittable && choice.isEnabled
        XCTAssertTrue(ready,"language unavailable slot=\(slot)")
        guard ready,choice.label.filter({ !$0.isWhitespace })==label(previous),!choice.isSelected,
              a.state == .runningForeground,a.keyboards.count==0,
              Target9.exposed(a,"language-selector"),
              let w=Target9.owner(a,"language-selector"),w.frame.contains(choice.frame) else {
            XCTFail("language before tap slot=\(slot)");return
        }
        choice.tap()
        poll("language selected slot=\(slot)") {
            let live=self.node(a,"language-selector")
            guard live.exists else { return false }
            let rows=live.buttons
            guard rows.count==3 else { return false }
            let fresh=rows.element(boundBy:slot)
            return fresh.exists && fresh.isSelected && fresh.isEnabled &&
                   fresh.label.filter({ !$0.isWhitespace })==label(slot)
        }
    }
    @MainActor private func enter(_ a:XCUIApplication,_ id:String,_ input:String) {
        let field = control(a,id)
        guard a.keyboards.count==0,let origin=Target9.field(a,field,id) else {
            XCTFail("search field not ready "+Interaction9.details(a,id,line:#line)); return
        }
        field.tap()
        guard Target9.keyboard(a,field,id,origin,0) else { return }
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
        Interaction9.title(app,1)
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
        guard a.keyboards.count==0,let origin=Target9.field(a,f,"chapter-search") else {
            XCTFail("search field not ready "+Interaction9.details(a,"chapter-search",line:#line)); return
        }
        f.tap()
        guard Target9.keyboard(a,f,"chapter-search",origin,1) else { return }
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
            tap(a,"chapter-scenes-demo-c","chapter-list"); show(a,"route-search")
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
