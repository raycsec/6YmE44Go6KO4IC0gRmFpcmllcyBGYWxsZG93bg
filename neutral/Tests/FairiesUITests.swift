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
        print("CTRL9 title-\(phase)-foreground")
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:32),"foreground after launch")
        let current=XCUIApplication()
        print("CTRL9 title-\(phase)-proxy")
        XCTAssertTrue(current.wait(for:.runningForeground,timeout:16),"current application")
        let buttons=current.buttons.matching(identifier:"start")
        let windows=current.windows.containing(.button,identifier:"start")
        print("CTRL9 title-\(phase)-button")
        guard buttons.firstMatch.waitForExistence(timeout:38) else {
            XCTFail("missing title button phase=\(phase)"); return
        }
        print("CTRL9 title-\(phase)-owner")
        guard windows.firstMatch.waitForExistence(timeout:18) else {
            XCTFail("missing title window phase=\(phase)"); return
        }
        print("CTRL9 title-\(phase)-frames")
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
        guard area=="generic-menu-list" else { return false }; if id=="return-title" { return true }; guard id=="menu-voices" else { return false }
        func onScreen(_ name:String)->Bool {
            let rows=owner.descendants(matching:.any).matching(identifier:name)
            guard rows.count==1 else { return false }
            let frame=rows.firstMatch.frame
            return !frame.isEmpty && visible.intersects(frame)
        }
        return !onScreen("menu-help") && onScreen("menu-settings")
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
        if area=="@scroll" && id.hasPrefix("inspector-") { return SpeakerReach18.clip(w,visible,"sheet-back") }; return visible.isEmpty ? nil:visible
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
        var lastMotion=false, lastVisible=CGRect.null
        repeat {
            let verifyOnly=lastMotion && attempts>=3 && drags != attempts &&
                ProcessInfo.processInfo.systemUptime>=deadline
            lastMotion=false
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
            if (area=="generic-menu-list" && (id=="menu-voices" || id=="return-title")) || (area=="@scroll" && id.hasPrefix("inspector-")) { guard let cut=SpeakerReach18.clip(owner,visible,area=="generic-menu-list" ? "panel-done":"sheet-back") else { pause(); continue }; visible=cut }; guard !visible.isEmpty && visible.height>=44 else {
                XCTFail("no scroll area "+details(app,id,line:line)); return node
            }
            lastVisible=visible
            let rect=present ? node.frame : CGRect.null
            let requireFull = area=="chapter-list" || area=="@scroll" || area=="generic-menu-list" ||
                id.hasPrefix("auto-interval") || id.hasPrefix("insert-interval") || id.hasPrefix("text-interval")
            let clip = requireFull ? visible : visible.insetBy(dx:-2,dy:-2)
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
            guard drags<14,!verifyOnly else { break }
            let down=present && !rect.isEmpty ? rect.minY<clip.minY :
                Target9.towardTop(owner,id,area,visible)
            guard var motion=Motion9.scroll(in:visible,window:viewport,down:down) else {
                XCTFail("unsafe scroll "+details(app,id,line:line)); return node
            }
            if area=="@scroll" && (id=="inspector-pitch-zh" || id=="inspector-pitch-ja") {
                // Drag in the actual pitch column, not in the edge of the window.
                let band=visible.intersection(viewport.insetBy(dx:min(82,viewport.width*0.16),dy:22))
                guard !band.isEmpty,band.width>=44 else { XCTFail("no pitch drag column"); return node }
                let column=rect.isEmpty ? band:band.intersection(
                    CGRect(x:rect.minX,y:band.minY,width:rect.width,height:band.height))
                guard !column.isEmpty,column.width>=44 else { XCTFail("pitch outside column"); return node }
                motion.x=(column.midX-viewport.minX)/viewport.width
            }
            if (id=="menu-voices" || id=="return-title") && area=="generic-menu-list" {
                motion.x=(visible.midX-viewport.minX)/viewport.width
            }
            if area=="chapter-list" && id.hasPrefix("chapter-scenes-") {
                let band=visible.intersection(viewport.insetBy(dx:min(82,viewport.width*0.16),dy:22))
                guard !band.isEmpty,band.width>=44 else { XCTFail("no chapter drag column"); return node }
                let x=rect.isEmpty ? band.midX : min(band.maxX-12,max(band.minX+12,rect.midX))
                motion.x=(x-viewport.minX)/viewport.width
            }
            guard Target9.scroll(owner,viewport,visible,motion,app,anchor,host,bounds,
                                 "unsafe scroll "+details(app,id,line:line)) else { return node }
            drags+=1
            lastMotion=true
        } while attempts<3 || drags==attempts || lastMotion || ProcessInfo.processInfo.systemUptime<deadline
        XCTFail("unreachable after \(drags) drags "+details(app,id,line:line)+Target9.geometry(app,id)
            + " visible="+Target9.box(lastVisible) + " alerts=\(app.alerts.count) exposed=\(Target9.exposed(app,id))")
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

// The speech-volume row follows playback, system volume, trial and previews.
// Extend only navigation towards this lazy row. Never accept a snapshot for taps.
@MainActor private struct VoiceRoute9 {
    private var last:(rank:Int,y:CGFloat,area:CGRect,window:CGRect,step:Int)?
    mutating func advanced(_ app:XCUIApplication,_ area:CGRect,_ screen:CGRect,
                           _ gestures:Int,_ target:CGRect)->Bool {
        guard let root=try? app.snapshot() else { return false }
        let order=["form-横屏对话框不透明度","form-opacity-layout-note","form-playback-speed",
                   "system-volume-level","live-voice-trial","live-voice-state","live-voice-guide",
                   "settings-voices","form-stop-audition","form-配音-min"]
        var valid=true,n=0,windows=0,seen=Set<Int>(),rank = -1,y:CGFloat=0
        @MainActor func inspect(_ item:any XCUIElementSnapshot,_ depth:Int) {
            guard valid,depth<96,n<4096 else { valid=false; return }
            n+=1
            switch item.elementType {
            case .keyboard,.alert: valid=false; return
            case .window: windows+=1; if item.frame != screen { valid=false; return }
            default: break
            }
            if let index=order.firstIndex(of:item.identifier) {
                let r=item.frame
                if !r.isEmpty && r.intersects(area) {
                    guard seen.insert(index).inserted else { valid=false;return }
                    if index>rank { rank=index; y=r.minY }
                }
            }
            for child in item.children { inspect(child,depth+1) }
        }
        inspect(root,0)
        guard valid,windows==1,rank>=0,y.isFinite,target.isEmpty || target.minY>=area.minY else { return false }
        if let prev=last {
            guard prev.window==screen,prev.area==area,gestures>prev.step,
                  rank>prev.rank || (rank==prev.rank && y<=prev.y-22) else { return false }
        }
        let moved=last != nil
        last=(rank,y,area,screen,gestures)
        return moved
    }
}

@MainActor private enum Form9 {
    static func ready(_ app:XCUIApplication,_ id:String,line:UInt)->XCUIElement {
        let query=app.descendants(matching:.any).matching(identifier:id)
        var gestures=0,drift=0,tail=0
        var route=VoiceRoute9()
        var lastVisible=CGRect.null
        var previous:CGRect?
        var direction=false
        let start=ProcessInfo.processInfo.systemUptime
        repeat {
            let verifyOnly=tail>0 && ProcessInfo.processInfo.systemUptime-start>=72
            tail=max(0,tail-1)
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
            print("CTRL9 form-\(line)-\(gestures)-\(rect.isEmpty ? 0:1)-\(previous == nil ? 0:1)")
            let containing=areas.filter { !$0.clip.intersection(rect).isEmpty }
            guard let selected=(containing.isEmpty ? areas:containing).max(by:{
                $0.clip.height*$0.clip.width < $1.clip.height*$1.clip.width
            }) else {
                previous=nil
                Interaction9.pause()
                continue
            }
            let area=selected.clip
            lastVisible=area
            let clip=area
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
            let forward = id=="form-配音-min" && route.advanced(app,clip,window,gestures,rect)
            guard gestures<14, !verifyOnly || forward else { break }
            if !rect.isEmpty {
                direction=rect.minY<clip.minY
            } else {
                // Cells absent from a virtualized collection have no frame.
                // If a later row is already visible, the missing row is above
                // us. Re-evaluate on every real drag, including a return visit.
                let later=["form-opacity-layout-note","form-配音","form-背景音乐","form-音效","cloud-open-system-settings","cloud-sync-status"]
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
            tail=2
        } while tail>0 || ProcessInfo.processInfo.systemUptime-start < 72
        XCTFail("Form unreachable drags=\(gestures) down=\(direction) drift=\(drift) "+Interaction9.details(app,id,line:line)
                + Target9.geometry(app,query.firstMatch.exists ? id:"") + " visible="+Target9.box(lastVisible))
        return query.firstMatch
    }
}

// The controller verifies every line against the reviewed plan and real XCTest span.
@MainActor private enum SM1 {
    private static var token: UInt64 = 0
    private static var method = 0
    private static var site = 0
    private static var expected = ""
    private static var fired = false
    private static var selection = false
    private static func record(_ phase: String) {
        _ = fflush(nil)
        FileHandle.standardOutput.write(Data("SM1 \(token) \(method) \(site) \(phase)\n".utf8))
    }
    static func open(_ id: Int) {
        precondition(token == 0 && site == 0)
        token = UInt64.random(in: 1000000000000000...9999999999999999)
        method = id
        record("begin")
    }
    static func arm(_ code: Int, _ key: String, select: Bool = false) {
        precondition(token != 0 && site == 0 && !fired && code > 0)
        site = code
        expected = key
        selection = select
    }
    static func press(_ e: XCUIElement, _ key: String) {
        guard site != 0 else { e.tap(); return }
        guard !fired && expected == key else {
            XCTFail("SM1 wrong target \(site)")
            return
        }
        let held = selection && e.isSelected
        fired = true
        record(held ? "held" : "before")
        e.tap()
        record("action")
    }
    static func checked() {
        guard site > 0 && fired else { XCTFail("SM1 absent action \(site)"); return }
        record("result")
        site = 0
        fired = false
        expected = ""
        selection = false
    }
    static func close() {
        if site == 0 && !fired { record("end") }
        site = 0
        fired = false
        token = 0
        method = 0
        expected = ""
        selection = false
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
        print("CTRL9 title-0-launch")
        app.launch()
        Interaction9.title(app)
        print("CTRL9 title-0-ready")
        guard let window=Target9.owner(app,"start") else {
            XCTFail("missing landscape owner"+Target9.geometry(app,"start")); return
        }
        XCTAssertGreaterThan(window.frame.width,window.frame.height)
        run(app)
    }
    @MainActor private func poll(_ reason:String,failure:@MainActor ()->String = { "" },_ predicate:@MainActor ()->Bool) {
        let end = ProcessInfo.processInfo.systemUptime + (reason=="background" ? 30 : 18)
        repeat {
            if predicate() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.08))
        } while ProcessInfo.processInfo.systemUptime < end
        XCTFail(reason+failure())
    }
    @MainActor private func node(_ a:XCUIApplication,_ id:String)->XCUIElement {
        a.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func control(_ a:XCUIApplication,_ id:String,_ box:String="",
                                     line:UInt = #line)->XCUIElement {
        print("CTRL9 query-\(line)")
        if box=="@form" { return Form9.ready(a,id,line:line) }
        return (intervalProbe ? Interval9.ready(a,id,box,line:line,enabled:&intervalProbe) : nil) ?? Interaction9.ready(a,id,box:box,line:line)
    }
    @MainActor private func tap(_ a:XCUIApplication,_ id:String,_ box:String="",line:UInt = #line,nt1:Int=0) {
        let nt1Target=control(a,id,box,line:line); if id=="menu-voices" { stableSix(nt1Target,line) }; NT1.mark(nt1,"before"); SM1.press(nt1Target,id); NT1.mark(nt1,"action")
    }
    @MainActor private func show(_ a:XCUIApplication,_ id:String,line:UInt = #line) {
        XCTAssertTrue(node(a,id).waitForExistence(timeout:9),missingSix(a,id,line))
    }
    @MainActor private func gone(_ a:XCUIApplication,_ id:String) {
        poll(id) { !self.node(a,id).exists }
    }
    @MainActor private func selected(_ a:XCUIApplication,_ id:String,_ state:Bool,_ box:String="",
                                     line:UInt = #line, then apply:((XCUIElement,Bool)->Void)?=nil) {
        let e=control(a,id,box,line:line)
        var samples=0,matched=false
        poll(id) {
            samples+=1
            matched=e.exists && e.isSelected==state
            return matched
        }
        guard matched,let apply else { return }
        if samples==1 { apply(e,state); return }
        let fresh=control(a,id,box,line:line)
        guard fresh.isSelected==state else { XCTFail("selection changed line=\(line)"); return }
        apply(fresh,state)
    }
    @MainActor private func choose(_ a:XCUIApplication,_ id:String,_ area:String,nt1:Int=0) {
        tap(a,id,area,nt1:nt1)
        selected(a,id,true)
    }
    @discardableResult @MainActor private func invert(_ a:XCUIApplication,_ id:String,_ box:String,
                                           sample:(XCUIElement,Bool)?=nil,line:UInt = #line,nt1:Int=0)->Bool {
        let e = sample?.0 ?? control(a,id,box,line:line)
        let before = sample?.1 ?? e.isSelected
        print("CTRL9 flip-\(line)")
        let label = e.value as? String
        XCTAssertFalse((label ?? "").isEmpty)
        NT1.mark(nt1,"before"); SM1.press(e,id); NT1.mark(nt1,"action")
        poll(id) {
            guard e.exists,e.isSelected != before,let current=e.value as? String,!current.isEmpty else { return false }
            return current != label
        }
        print("CTRL9 verified-\(line)"); NT1.mark(nt1,"result")
        return before
    }
    @MainActor private func value(_ a:XCUIApplication,_ id:String,_ text:String) {
        if id=="auto-interval-value" || id=="insert-interval-value" {
            let key = id=="auto-interval-value" ? "auto-interval":"insert-interval"
            let ceiling = key=="auto-interval" ? 8500:2000
            let expected=text.filter { !$0.isWhitespace }
            var heading = -1, slider = -1
            func ms(_ raw:String)->Int {
                let token=raw.filter { !$0.isWhitespace }
                guard token.hasSuffix("ms") || token.hasSuffix("毫秒"),
                      let n=Int(token.dropLast(2)), (500...ceiling).contains(n) else { return -1 }
                return n
            }
            poll(id+" expected=\(ms(text))",failure:{ " heading=\(heading) slider=\(slider)" }) {
                let label=self.node(a,id),control=self.node(a,key)
                heading = -1; slider = -1
                guard label.exists,control.exists else { return false }
                let shown=label.label.filter { !$0.isWhitespace }
                heading=ms(shown)
                slider=ms(control.value as? String ?? "")
                return shown==expected && heading>=0 && slider==heading
            }
            return
        }
        poll(id) {
            let e = self.node(a,id)
            guard e.exists else { return false }
            let raw = (e.value as? String) ?? e.label
            return raw.filter { !$0.isWhitespace }.replacingOccurrences(of:"％",with:"%") == text.filter { !$0.isWhitespace }
        }
    }
    @MainActor private func sweep(_ a:XCUIApplication,_ id:String,_ area:String,line:UInt = #line,nt1:Int=0,retain:((String)->Void)?=nil) {
        let slider = control(a,id,area,line:line)
        XCTAssertEqual(slider.elementType,.slider,id)
        let separate = area=="subtitle-controls" || area=="visual-controls"
        let readout = separate ? node(a,id+"-value") : slider; var readingLog=SweepObservation9()
        @MainActor func sample() -> (position:CGFloat,text:String)? {
            guard readout.exists else { readingLog.invalid=1; return nil }
            let text=separate ? readout.label : (readout.value as? String ?? "")
            guard let position=Motion9.position(text,id:id) else { readingLog.invalid=text.isEmpty ? 2:3; return nil }
            return (position,text)
        }
        var acceptedText=""
        @MainActor func drag(_ target:CGFloat) -> CGFloat {
            acceptedText=""
            let goal=Int((target*100).rounded())
            print("CTRL9 sweep-\(nt1)-\(goal)-1")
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
            guard Target9.owner(a,id)?.frame==screen else { return denied("moved-window") }
            guard Target9.sliderArea(owner,id,area)==visible else { return denied("moved-container") }
            guard owner.frame==screen else { return denied("moved-owner") }
            guard slider.frame==frame else { return denied("moved-track") }
            guard start.screenPoint==fixedA else { return denied("moved-start") }
            guard end.screenPoint==fixedB else { return denied("moved-end") }
            if target==0.23 { NT1.mark(nt1,"before") }; start.press(forDuration:0.12,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.20); if target==0.62 { NT1.mark(nt1,"action") }
            print("CTRL9 sweep-\(nt1)-\(goal)-2")
            var measured:CGFloat?; readingLog=SweepObservation9()
            let observed=sample()?.position ?? -1; readingLog.initial(observed)
            poll("drag \(id) line=\(line) from=\(before) target=\(target) observed=\(observed) width=\(frame.width)",failure:{ readingLog.detail(nt1,before,target) }) {
                guard let reading=sample() else { readingLog.unavailable(); return false }
                let result=reading.position
                guard abs(result-target)<=0.12,
                      (target>before ? result>before : result<before) else { readingLog.missed(result,before,target); return false }
                acceptedText=reading.text
                measured=result
                return true
            }
            if measured != nil { print("CTRL9 sweep-\(nt1)-\(goal)-3") }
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
        guard slider.exists, let current=slider.value as? String, !current.isEmpty else {
            XCTFail(id); return
        }
        if let retain {
            guard !separate, current==acceptedText else { XCTFail(id); return }
            retain(current)
        }
        NT1.mark(nt1,"result")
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
    @MainActor private func enter(_ a:XCUIApplication,_ id:String,_ input:String,nt1:Int=0) {
        let field = control(a,id)
        guard a.keyboards.count==0,let origin=Target9.field(a,field,id) else {
            XCTFail("search field not ready "+Interaction9.details(a,id,line:#line)); return
        }
        guard (field.value as? String) != input else { XCTFail("NT1 state 754"); return }; NT1.mark(nt1,"before"); field.tap()
        guard Target9.keyboard(a,field,id,origin,0) else { return }
        XCTAssertTrue(a.keyboards.firstMatch.waitForExistence(timeout:7))
        field.typeText(input)
        poll("draft",failure:{ self.draftInfo(a,id,nt1) }) { (self.node(a,id).value as? String) == input }
        node(a,id).typeText("\n"); NT1.mark(nt1,"action")
        poll("native submit") { !a.keyboards.firstMatch.exists && (field.value as? String) == input }
    }
    @MainActor private func launchAgain(_ app:XCUIApplication) {
        XCTAssertTrue(app.state == .runningForeground,"lost app before Home")
        XCUIDevice.shared.press(.home)
        poll("background") { app.state == .runningBackground || app.state == .runningBackgroundSuspended }
        app.terminate()
        XCTAssertTrue(app.wait(for:.notRunning,timeout:14),"terminate before relaunch")
        print("CTRL9 title-1-launch")
        app.launch()
        Interaction9.title(app,1)
        print("CTRL9 title-1-ready")
    }
    @MainActor private func demoSpeaker(_ a:XCUIApplication)->XCUIElement {
        let found = a.buttons.matching(NSPredicate(format:"label CONTAINS %@", "守钟人"))
        poll("single demo role") { found.count == 1 && found.firstMatch.isHittable }
        return found.firstMatch
    }
    @MainActor private func speaker(_ a:XCUIApplication) {
        let role=demoSpeaker(a); stableSix(role,#line); role.tap()
        show(a,"inspector-gain")
    }
    @MainActor private func draftInfo(_ a:XCUIApplication,_ id:String,_ step:Int)->String {
        let field=node(a,id)
        let n=(field.value as? String)?.count ?? -1
        return " step=\(step) chars=\(n) keyboard=\(a.keyboards.count) enabled=\(field.isEnabled)"
    }
    @MainActor private func replaceDraft(_ a:XCUIApplication,nt1:Int=0) {
        let f = control(a,"chapter-search")
        guard a.keyboards.count==0,let origin=Target9.field(a,f,"chapter-search") else {
            XCTFail("search field not ready "+Interaction9.details(a,"chapter-search",line:#line)); return
        }
        guard node(a,"chapter-search-empty").exists && (f.value as? String)=="missing8127" else { XCTFail("NT1 state 787"); return }; NT1.mark(nt1,"before"); f.tap()
        guard Target9.keyboard(a,f,"chapter-search",origin,1) else { return }
        XCTAssertTrue(a.keyboards.firstMatch.waitForExistence(timeout:7))
        f.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:11))
        poll("empty before replacement",failure:{self.draftInfo(a,"chapter-search",nt1)}) {
            self.node(a,"chapter-search").exists && !self.node(a,"chapter-search-empty").exists && a.keyboards.count==1
        }
        let fresh=node(a,"chapter-search")
        fresh.typeText("signal76")
        poll("replacement draft",failure:{self.draftInfo(a,"chapter-search",nt1)}) {
            (self.node(a,"chapter-search").value as? String)=="signal76"
        }
        node(a,"chapter-search").typeText("\n"); NT1.mark(nt1,"action")
        poll("replaced draft") { (f.value as? String)=="signal76" && !a.keyboards.firstMatch.exists }
        gone(a,"chapter-search-empty")
        show(a,"chapter-scenes-demo-c")
    }


    @MainActor func testConfirmationMatrixAcrossReopenAndPromptCancellation() { NT1.begin(1); defer { NT1.end(1) }
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            guard !node(a,"settings-tab-0").exists else { XCTFail("NT1 state 101"); return }; tap(a,"settings","",nt1:101)
            show(a,"settings-tab-0"); guard node(a,"settings-tab-0").exists else { XCTFail("NT1 state 101"); return }; NT1.mark(101,"result")
            choose(a,"settings-tab-6","")
            tap(a,"confirm-none","confirmation-controls"); value(a,"confirm-none","已选")
            selected(a,"confirm-option-general",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-general","confirmation-controls",sample:(option,old),nt1:105) }
            selected(a,"confirm-option-general",true,"confirmation-controls")
            selected(a,"confirm-option-rewind",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-rewind","confirmation-controls",sample:(option,old),nt1:108) }
            selected(a,"confirm-option-rewind",true,"confirmation-controls")
            selected(a,"confirm-option-cut",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-cut","confirmation-controls",sample:(option,old),nt1:111) }
            selected(a,"confirm-option-cut",true,"confirmation-controls")
            selected(a,"confirm-option-jump",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-jump","confirmation-controls",sample:(option,old),nt1:114) }
            selected(a,"confirm-option-jump",true,"confirmation-controls")
            selected(a,"confirm-option-warp",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-warp","confirmation-controls",sample:(option,old),nt1:117) }
            selected(a,"confirm-option-warp",true,"confirmation-controls")
            selected(a,"confirm-option-title",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-title","confirmation-controls",sample:(option,old),nt1:120) }
            selected(a,"confirm-option-title",true,"confirmation-controls")
            selected(a,"confirm-option-exit",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-exit","confirmation-controls",sample:(option,old),nt1:123) }
            selected(a,"confirm-option-exit",true,"confirmation-controls")
            selected(a,"confirm-option-memory",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-memory","confirmation-controls",sample:(option,old),nt1:126) }
            selected(a,"confirm-option-memory",true,"confirmation-controls")
            selected(a,"confirm-option-save",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-save","confirmation-controls",sample:(option,old),nt1:129) }
            selected(a,"confirm-option-save",true,"confirmation-controls")
            selected(a,"confirm-option-load",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-load","confirmation-controls",sample:(option,old),nt1:132) }
            selected(a,"confirm-option-load",true,"confirmation-controls")
            selected(a,"confirm-option-overwrite",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-overwrite","confirmation-controls",sample:(option,old),nt1:135) }
            selected(a,"confirm-option-overwrite",true,"confirmation-controls")
            selected(a,"confirm-option-delete",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-delete","confirmation-controls",sample:(option,old),nt1:138) }
            selected(a,"confirm-option-delete",true,"confirmation-controls")
            selected(a,"confirm-option-general",true,"confirmation-controls")
            tap(a,"confirm-none","confirmation-controls"); value(a,"confirm-none","已选")
            tap(a,"confirm-all","confirmation-controls"); value(a,"confirm-all","已选")
            guard node(a,"settings-tab-6").exists else { XCTFail("NT1 state 143"); return }; tap(a,"panel-done","",nt1:143)
            show(a,"start"); guard !node(a,"settings-tab-6").exists else { XCTFail("NT1 state 143"); return }; NT1.mark(143,"result")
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
            invert(a,"confirm-option-general","confirmation-controls",nt1:159)
            tap(a,"settings-reset","")
            show(a,"cancel")
            tap(a,"cancel"); gone(a,"cancel")
            selected(a,"confirm-option-general",false,"confirmation-controls")
            tap(a,"settings-revert","")
            show(a,"cancel")
            tap(a,"cancel"); gone(a,"cancel")
            selected(a,"confirm-option-general",false,"confirmation-controls") { option,old in
                self.invert(a,"confirm-option-general","confirmation-controls",sample:(option,old),nt1:166) }
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testTouchOptionsRoundTripAcrossTabsAndReopen() {
        SM1.open(2); defer { SM1.close() }
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
        SM1.arm(202,"settings-tab-2",select:true)
            choose(a,"settings-tab-2","")
        SM1.checked()
            var initial = [String:Bool]()
            let optiondoubleTapAuto = control(a,"setting-option-doubleTapAuto","touch-controls")
        SM1.arm(204,"setting-option-doubleTapAuto")
            initial["setting-option-doubleTapAuto"] = invert(a,"setting-option-doubleTapAuto","touch-controls",sample:(optiondoubleTapAuto,optiondoubleTapAuto.isSelected))
        SM1.checked()
            let optionholdSkip = control(a,"setting-option-holdSkip","touch-controls")
        SM1.arm(206,"setting-option-holdSkip")
            initial["setting-option-holdSkip"] = invert(a,"setting-option-holdSkip","touch-controls",sample:(optionholdSkip,optionholdSkip.isSelected))
        SM1.checked()
            let optiononlyRead = control(a,"setting-option-onlyRead","touch-controls")
        SM1.arm(208,"setting-option-onlyRead")
            initial["setting-option-onlyRead"] = invert(a,"setting-option-onlyRead","touch-controls",sample:(optiononlyRead,optiononlyRead.isSelected))
        SM1.checked()
            let optionhaptics = control(a,"setting-option-haptics","touch-controls")
            initial["setting-option-haptics"] = invert(a,"setting-option-haptics","touch-controls",sample:(optionhaptics,optionhaptics.isSelected))
            let optionsingleClick = control(a,"setting-option-singleClick","touch-controls")
        SM1.arm(212,"setting-option-singleClick")
            initial["setting-option-singleClick"] = invert(a,"setting-option-singleClick","touch-controls",sample:(optionsingleClick,optionsingleClick.isSelected))
        SM1.checked()
            let optionpinCommandBar = control(a,"setting-option-pinCommandBar","touch-controls")
        SM1.arm(214,"setting-option-pinCommandBar")
            initial["setting-option-pinCommandBar"] = invert(a,"setting-option-pinCommandBar","touch-controls",sample:(optionpinCommandBar,optionpinCommandBar.isSelected))
        SM1.checked()
            let optionhighlightChoices = control(a,"setting-option-highlightChoices","touch-controls")
        SM1.arm(216,"setting-option-highlightChoices")
            initial["setting-option-highlightChoices"] = invert(a,"setting-option-highlightChoices","touch-controls",sample:(optionhighlightChoices,optionhighlightChoices.isSelected))
        SM1.checked()
        SM1.arm(217,"settings-tab-3",select:true)
            choose(a,"settings-tab-3","")
        SM1.checked()
        SM1.arm(218,"settings-tab-5",select:true)
            choose(a,"settings-tab-5","")
        SM1.checked()
            choose(a,"settings-tab-0","")
        SM1.arm(220,"settings-tab-2",select:true)
            choose(a,"settings-tab-2","")
        SM1.checked()
            tap(a,"panel-done","")
            show(a,"start")
            launchAgain(a)
            tap(a,"settings","")
            show(a,"settings-tab-0")
        SM1.arm(224,"settings-tab-2",select:true)
            choose(a,"settings-tab-2","")
        SM1.checked()
            selected(a,"setting-option-doubleTapAuto",initial["setting-option-doubleTapAuto"] == false,"touch-controls") { option,old in
        SM1.arm(226,"setting-option-doubleTapAuto")
                self.invert(a,"setting-option-doubleTapAuto","touch-controls",sample:(option,old)) }
            XCTAssertEqual(node(a,"setting-option-doubleTapAuto").isSelected,initial["setting-option-doubleTapAuto"])
        SM1.checked()
            selected(a,"setting-option-holdSkip",initial["setting-option-holdSkip"] == false,"touch-controls") { option,old in
        SM1.arm(229,"setting-option-holdSkip")
                self.invert(a,"setting-option-holdSkip","touch-controls",sample:(option,old)) }
            XCTAssertEqual(node(a,"setting-option-holdSkip").isSelected,initial["setting-option-holdSkip"])
        SM1.checked()
            selected(a,"setting-option-onlyRead",initial["setting-option-onlyRead"] == false,"touch-controls") { option,old in
        SM1.arm(232,"setting-option-onlyRead")
                self.invert(a,"setting-option-onlyRead","touch-controls",sample:(option,old)) }
            XCTAssertEqual(node(a,"setting-option-onlyRead").isSelected,initial["setting-option-onlyRead"])
        SM1.checked()
            selected(a,"setting-option-haptics",initial["setting-option-haptics"] == false,"touch-controls") { option,old in
                self.invert(a,"setting-option-haptics","touch-controls",sample:(option,old)) }
            XCTAssertEqual(node(a,"setting-option-haptics").isSelected,initial["setting-option-haptics"])
            selected(a,"setting-option-singleClick",initial["setting-option-singleClick"] == false,"touch-controls") { option,old in
        SM1.arm(238,"setting-option-singleClick")
                self.invert(a,"setting-option-singleClick","touch-controls",sample:(option,old)) }
            XCTAssertEqual(node(a,"setting-option-singleClick").isSelected,initial["setting-option-singleClick"])
        SM1.checked()
            selected(a,"setting-option-pinCommandBar",initial["setting-option-pinCommandBar"] == false,"touch-controls") { option,old in
        SM1.arm(241,"setting-option-pinCommandBar")
                self.invert(a,"setting-option-pinCommandBar","touch-controls",sample:(option,old)) }
            XCTAssertEqual(node(a,"setting-option-pinCommandBar").isSelected,initial["setting-option-pinCommandBar"])
        SM1.checked()
            selected(a,"setting-option-highlightChoices",initial["setting-option-highlightChoices"] == false,"touch-controls") { option,old in
        SM1.arm(244,"setting-option-highlightChoices")
                self.invert(a,"setting-option-highlightChoices","touch-controls",sample:(option,old)) }
            XCTAssertEqual(node(a,"setting-option-highlightChoices").isSelected,initial["setting-option-highlightChoices"])
        SM1.checked()
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testOverlayGaugesSeparateFromMarginTextAndPersist() { NT1.begin(3); defer { NT1.end(3) }
        SM1.open(3); defer { SM1.close() }
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
            guard node(a,"settings-tab-1").exists && !node(a,"settings-tab-1").isSelected else { XCTFail("NT1 state 302"); return }; choose(a,"settings-tab-1","",nt1:302)
            let sample = node(a,"settings-preview-primary"); show(a,"settings-preview-primary"); let zh = sample.label; XCTAssertFalse(zh.isEmpty); guard node(a,"settings-tab-1").isSelected else { XCTFail("NT1 state 302"); return }; NT1.mark(302,"result")
        SM1.arm(303,"settings-language-ja",select:true)
            choose(a,"settings-language-ja","subtitle-controls")
            poll("preview") { sample.exists && !sample.label.isEmpty && sample.label != zh }
        SM1.checked()
        SM1.arm(305,"settings-language-zh",select:true)
            choose(a,"settings-language-zh","subtitle-controls")
            poll("preview") { sample.exists && !sample.label.isEmpty && sample.label == zh }
        SM1.checked()
        SM1.arm(307,"layout-margin",select:true)
            choose(a,"layout-margin","subtitle-controls")
        SM1.checked()
            var prior = [String:String](), adjusted = [String:String]()
            _ = control(a,"plate-opacity","subtitle-controls"); prior["plate-opacity"] = node(a,"plate-opacity-value").label; XCTAssertFalse(prior["plate-opacity"]!.isEmpty)
            _ = control(a,"border-opacity","subtitle-controls"); prior["border-opacity"] = node(a,"border-opacity-value").label; XCTAssertFalse(prior["border-opacity"]!.isEmpty)
            _ = control(a,"button-opacity","subtitle-controls"); prior["button-opacity"] = node(a,"button-opacity-value").label; XCTAssertFalse(prior["button-opacity"]!.isEmpty)
        SM1.arm(311,"layout-overlay",select:true)
            choose(a,"layout-overlay","subtitle-controls")
        SM1.checked()
            sweep(a,"settings-文字大小","subtitle-controls",nt1:312)
            adjusted["settings-文字大小"] = node(a,"settings-文字大小-value").label; XCTAssertFalse(adjusted["settings-文字大小"]!.isEmpty)
            sweep(a,"plate-opacity","subtitle-controls",nt1:313)
            adjusted["plate-opacity"] = node(a,"plate-opacity-value").label; XCTAssertFalse(adjusted["plate-opacity"]!.isEmpty)
            sweep(a,"border-opacity","subtitle-controls",nt1:314)
            adjusted["border-opacity"] = node(a,"border-opacity-value").label; XCTAssertFalse(adjusted["border-opacity"]!.isEmpty)
            sweep(a,"button-opacity","subtitle-controls",nt1:315)
            adjusted["button-opacity"] = node(a,"button-opacity-value").label; XCTAssertFalse(adjusted["button-opacity"]!.isEmpty)
        SM1.arm(316,"font-hei",select:true)
            choose(a,"font-hei","subtitle-controls")
        SM1.checked()
        SM1.arm(317,"font-rounded",select:true)
            choose(a,"font-rounded","subtitle-controls")
        SM1.checked()
        SM1.arm(318,"font-song",select:true)
            choose(a,"font-song","subtitle-controls")
        SM1.checked()
        SM1.arm(319,"setting-option-bold")
            invert(a,"setting-option-bold","subtitle-controls")
        SM1.checked()
        SM1.arm(320,"layout-margin",select:true)
            choose(a,"layout-margin","subtitle-controls")
        SM1.checked()
            _ = control(a,"plate-opacity","subtitle-controls"); XCTAssertEqual(node(a,"plate-opacity-value").label,prior["plate-opacity"])
            _ = control(a,"border-opacity","subtitle-controls"); XCTAssertEqual(node(a,"border-opacity-value").label,prior["border-opacity"])
            _ = control(a,"button-opacity","subtitle-controls"); XCTAssertEqual(node(a,"button-opacity-value").label,prior["button-opacity"])
            tap(a,"panel-done","")
            show(a,"start")
            launchAgain(a)
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-1","")
        SM1.arm(328,"layout-overlay",select:true)
            choose(a,"layout-overlay","subtitle-controls")
        SM1.checked()
            _ = control(a,"plate-opacity","subtitle-controls"); XCTAssertEqual(node(a,"plate-opacity-value").label,adjusted["plate-opacity"])
            _ = control(a,"border-opacity","subtitle-controls"); XCTAssertEqual(node(a,"border-opacity-value").label,adjusted["border-opacity"])
            _ = control(a,"button-opacity","subtitle-controls"); XCTAssertEqual(node(a,"button-opacity-value").label,adjusted["button-opacity"])
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testIntervalDirectionHelpAndPreviewVisibility() { NT1.begin(4); defer { NT1.end(4) }; intervalProbe=true; defer { intervalProbe=false }
        SM1.open(4); defer { SM1.close() }
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-1","")
            sweep(a,"text-interval","subtitle-controls",nt1:403)
            sweep(a,"auto-interval","subtitle-controls",nt1:404)
        SM1.arm(405,"auto-interval-min")
            tap(a,"auto-interval-min","subtitle-controls"); value(a,"auto-interval-value","500 ms")
        SM1.checked()
        SM1.arm(406,"auto-interval-max")
            tap(a,"auto-interval-max","subtitle-controls"); value(a,"auto-interval-value","8500 ms")
        SM1.checked()
            choose(a,"settings-tab-0","")
            guard !node(a,"settings-help-original").exists else { XCTFail("NT1 state 408"); return }; tap(a,"settings-help","",nt1:408)
            show(a,"settings-help-original")
            value(a,"settings-help-original","已收起"); guard node(a,"settings-help-original").exists else { XCTFail("NT1 state 408"); return }; NT1.mark(408,"result")
        SM1.arm(410,"settings-help-original")
            tap(a,"settings-help-original"); value(a,"settings-help-original","已展开")
        SM1.checked()
            guard node(a,"settings-help-original").exists else { XCTFail("NT1 state 411"); return }; tap(a,"settings-help-close","",nt1:411)
            show(a,"settings-tab-0"); guard !node(a,"settings-help-original").exists else { XCTFail("NT1 state 411"); return }; NT1.mark(411,"result")
            guard !node(a,"settings-help-original").exists else { XCTFail("NT1 state 412"); return }; tap(a,"settings-help","",nt1:412)
            show(a,"settings-help-original")
            value(a,"settings-help-original","已收起"); guard node(a,"settings-help-original").exists else { XCTFail("NT1 state 412"); return }; NT1.mark(412,"result")
        SM1.arm(414,"settings-help-original")
            tap(a,"settings-help-original"); value(a,"settings-help-original","已展开")
        SM1.checked()
            guard node(a,"settings-help-original").exists else { XCTFail("NT1 state 415"); return }; tap(a,"settings-help-close","",nt1:415)
            show(a,"settings-tab-0"); guard !node(a,"settings-help-original").exists else { XCTFail("NT1 state 415"); return }; NT1.mark(415,"result")
        SM1.arm(416,"settings-tab-4",select:true)
            choose(a,"settings-tab-4","")
        SM1.checked()
        SM1.arm(417,"setting-option-fullscreen")
            invert(a,"setting-option-fullscreen","visual-controls")
        SM1.checked()
        SM1.arm(418,"setting-option-fullscreen")
            invert(a,"setting-option-fullscreen","visual-controls")
        SM1.checked()
            sweep(a,"insert-interval","visual-controls",nt1:419)
        SM1.arm(420,"insert-interval-min")
            tap(a,"insert-interval-min","visual-controls"); value(a,"insert-interval-value","500 ms")
        SM1.checked()
        SM1.arm(421,"insert-interval-max")
            tap(a,"insert-interval-max","visual-controls"); value(a,"insert-interval-value","2000 ms")
            show(a,"settings-speed-frame")
        SM1.checked()
        SM1.arm(422,"setting-option-previewInserts")
            invert(a,"setting-option-previewInserts","visual-controls")
            gone(a,"settings-speed-frame")
        SM1.checked()
        SM1.arm(424,"setting-option-previewInserts")
            invert(a,"setting-option-previewInserts","visual-controls")
            show(a,"settings-speed-frame")
        SM1.checked()
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testGenericFormEndpointsAndIndependentGainValues() { NT1.begin(5); defer { NT1.end(5) }
        fixture(["-UITestDemoHome"]) { a in
            guard !node(a,"language-selector").exists else { XCTFail("NT1 state 501"); return }; tap(a,"title-settings","",nt1:501)
            show(a,"language-selector"); guard node(a,"language-selector").exists else { XCTFail("NT1 state 501"); return }; NT1.mark(501,"result")
            segment(a,"日文")
            segment(a,"双语")
            segment(a,"简体中文")
            var retained=[String:String]()
            tap(a,"form-横屏对话框不透明度-min","@form"); value(a,"form-横屏对话框不透明度","0%")
            tap(a,"form-横屏对话框不透明度-max","@form"); value(a,"form-横屏对话框不透明度","100%")
            sweep(a,"form-横屏对话框不透明度","@form",nt1:507) { retained["form-横屏对话框不透明度"] = $0 }
            tap(a,"form-配音-min","@form"); value(a,"form-配音","0%")
            tap(a,"form-配音-max","@form"); value(a,"form-配音","100%")
            sweep(a,"form-配音","@form",nt1:510) { retained["form-配音"] = $0 }
            tap(a,"form-背景音乐-min","@form"); value(a,"form-背景音乐","0%")
            tap(a,"form-背景音乐-max","@form"); value(a,"form-背景音乐","100%")
            sweep(a,"form-背景音乐","@form",nt1:513) { retained["form-背景音乐"] = $0 }
            tap(a,"form-音效-min","@form"); value(a,"form-音效","0%")
            tap(a,"form-音效-max","@form"); value(a,"form-音效","100%")
            sweep(a,"form-音效","@form",nt1:516) { retained["form-音效"] = $0 }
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

    @MainActor func testGenericDirectVoicePitchRoundTripAndTitle() { NT1.begin(6); defer { NT1.end(6) }
        fixture(["-UITestDemoHome"]) { a in
            tap(a,"start","")
            show(a,"reader-menu")
            tap(a,"reader-menu","")
            show(a,"generic-menu-list")
            barSix(a,"panel-done"); tap(a,"menu-voices","generic-menu-list")
            show(a,"sheet-back")
            SpeakerReach18.seek(a); speaker(a)
            var remembered = [String:String]()
            sweep(a,"inspector-gain","@scroll",nt1:605) { remembered["inspector-gain"] = $0 }
            sweep(a,"inspector-pitch-zh","@scroll",nt1:606) { remembered["inspector-pitch-zh"] = $0 }
            sweep(a,"inspector-pitch-ja","@scroll",nt1:607) { remembered["inspector-pitch-ja"] = $0 }
            guard remembered.count==3, remembered["inspector-pitch-zh"] != remembered["inspector-pitch-ja"] else {
                XCTFail("incomplete or coupled inspector values"); return
            }
            guard node(a,"inspector-gain").exists else { XCTFail("NT1 state 608"); return }; barSix(a,"sheet-back"); tap(a,"sheet-back","",nt1:608)
            show(a,"sheet-back")
            gone(a,"inspector-gain"); _ = demoSpeaker(a); guard !node(a,"inspector-gain").exists else { XCTFail("NT1 state 608"); return }; NT1.mark(608,"result")
            guard !node(a,"generic-menu-list").exists else { XCTFail("NT1 state 609"); return }; barSix(a,"sheet-back"); tap(a,"sheet-back","",nt1:609)
            show(a,"generic-menu-list"); guard node(a,"generic-menu-list").exists else { XCTFail("NT1 state 609"); return }; NT1.mark(609,"result")
            barSix(a,"panel-done"); tap(a,"menu-voices","generic-menu-list")
            show(a,"sheet-back")
            SpeakerReach18.seek(a); speaker(a)
            XCTAssertEqual(control(a,"inspector-gain","@scroll").value as? String,remembered["inspector-gain"])
            XCTAssertEqual(control(a,"inspector-pitch-zh","@scroll").value as? String,remembered["inspector-pitch-zh"])
            XCTAssertEqual(control(a,"inspector-pitch-ja","@scroll").value as? String,remembered["inspector-pitch-ja"])
            barSix(a,"sheet-back"); tap(a,"sheet-back","")
            show(a,"sheet-back")
            gone(a,"inspector-gain"); _ = demoSpeaker(a)
            barSix(a,"sheet-back"); tap(a,"sheet-back","")
            show(a,"generic-menu-list")
            barSix(a,"panel-done"); tap(a,"return-title","generic-menu-list"); print("CTRL9 pitch-1"); confirmSix(a)
            show(a,"title-settings"); print("CTRL9 pitch-6")
            gone(a,"reader-menu"); print("CTRL9 pitch-7")
        }
    }

    @MainActor func testClassicDirectoryScopeRecallAndLocalSearchReset() { NT1.begin(7); defer { NT1.end(7) }
        fixture(["-ClassicDemo", "-RouteProof"]) { a in
            tap(a,"start","")
            show(a,"reader-menu")
            tap(a,"reader-menu","")
            show(a,"menu-actions")
            guard !node(a,"chapter-search").exists else { XCTFail("NT1 state 703"); return }; tap(a,"menu-library","menu-actions",nt1:703)
            show(a,"chapter-search"); guard node(a,"chapter-search").exists else { XCTFail("NT1 state 703"); return }; NT1.mark(703,"result")
            guard node(a,"chapter-start-demo-b").exists else { XCTFail("NT1 state 704"); return }; choose(a,"chapter-branches","",nt1:704)
            gone(a,"chapter-start-demo-b"); guard !node(a,"chapter-start-demo-b").exists else { XCTFail("NT1 state 704"); return }; NT1.mark(704,"result")
            choose(a,"chapter-originals","")
            selected(a,"chapter-branches",false,"")
            guard !node(a,"recall-groups").exists else { XCTFail("NT1 state 707"); return }; tap(a,"recall-toggle",nt1:707); show(a,"recall-groups"); gone(a,"chapter-originals"); guard node(a,"recall-groups").exists else { XCTFail("NT1 state 707"); return }; NT1.mark(707,"result")
            guard node(a,"recall-groups").exists else { XCTFail("NT1 state 708"); return }; tap(a,"recall-toggle",nt1:708); gone(a,"recall-groups"); selected(a,"chapter-originals",false); selected(a,"chapter-branches",false); guard !node(a,"recall-groups").exists else { XCTFail("NT1 state 708"); return }; NT1.mark(708,"result")
            enter(a,"chapter-search","signal76",nt1:709); show(a,"chapter-scenes-demo-c"); NT1.mark(709,"result")
            tap(a,"chapter-scenes-demo-c")
            _ = control(a,"chapter-route-catalog-harbor-76")
            tap(a,"chapter-jump-route-start"); _ = control(a,"chapter-route-catalog-harbor-1")
            enter(a,"route-search","nohits889",nt1:712)
            show(a,"route-search-empty"); gone(a,"chapter-route-catalog-harbor-1"); NT1.mark(712,"result")
            guard node(a,"route-search-empty").exists else { XCTFail("NT1 state 714"); return }; tap(a,"route-clear",nt1:714); gone(a,"route-clear"); gone(a,"route-search-empty"); _ = control(a,"chapter-route-catalog-harbor-1"); guard !node(a,"route-search-empty").exists else { XCTFail("NT1 state 714"); return }; NT1.mark(714,"result")
            enter(a,"route-search","signal52",nt1:715)
            show(a,"chapter-route-catalog-harbor-52"); gone(a,"chapter-route-catalog-harbor-1"); NT1.mark(715,"result")
            guard node(a,"chapter-route-catalog-harbor-52").exists else { XCTFail("NT1 state 717"); return }; tap(a,"route-clear",nt1:717); gone(a,"route-clear"); gone(a,"route-search-empty"); _ = control(a,"chapter-route-catalog-harbor-1"); guard !node(a,"route-clear").exists else { XCTFail("NT1 state 717"); return }; NT1.mark(717,"result")
            guard node(a,"route-search").exists else { XCTFail("NT1 state 718"); return }; tap(a,"chapter-scenes-back","",nt1:718)
            show(a,"chapter-search")
            value(a,"chapter-search","signal76"); guard !node(a,"route-search").exists else { XCTFail("NT1 state 718"); return }; NT1.mark(718,"result")
            guard node(a,"chapter-search-clear").exists else { XCTFail("NT1 state 720"); return }; tap(a,"chapter-search-clear","",nt1:720)
            show(a,"chapter-start-demo-b"); guard !node(a,"chapter-search-clear").exists else { XCTFail("NT1 state 720"); return }; NT1.mark(720,"result")
            guard node(a,"chapter-search").exists else { XCTFail("NT1 state 721"); return }; tap(a,"panel-done","",nt1:721)
            show(a,"menu-library"); guard !node(a,"chapter-search").exists else { XCTFail("NT1 state 721"); return }; NT1.mark(721,"result")
            tap(a,"panel-done","menu-actions")
            show(a,"reader-menu")
        }
    }

    @MainActor func testGenericChapterEmptyAndMatchingSubmitBack() { NT1.begin(8); defer { NT1.end(8) }
        fixture(["-UITestDemoHome", "-RouteProof"]) { a in
            tap(a,"start","")
            show(a,"reader-menu")
            tap(a,"reader-menu","")
            show(a,"generic-menu-list")
            guard !node(a,"chapter-search").exists else { XCTFail("NT1 state 803"); return }; tap(a,"menu-chapters","generic-menu-list",nt1:803)
            show(a,"chapter-search"); guard node(a,"chapter-search").exists else { XCTFail("NT1 state 803"); return }; NT1.mark(803,"result")
            enter(a,"chapter-search","missing8127",nt1:804)
            show(a,"chapter-search-empty"); NT1.mark(804,"result")
            replaceDraft(a,nt1:806); NT1.mark(806,"result")
            tap(a,"chapter-scenes-demo-c","chapter-list")
            show(a,"route-search")
            guard node(a,"route-search").exists else { XCTFail("NT1 state 808"); return }; tap(a,"chapter-scenes-back","",nt1:808)
            show(a,"chapter-search")
            value(a,"chapter-search","signal76"); guard !node(a,"route-search").exists else { XCTFail("NT1 state 808"); return }; NT1.mark(808,"result")
            guard node(a,"chapter-search").exists else { XCTFail("NT1 state 810"); return }; tap(a,"sheet-back","",nt1:810)
            show(a,"generic-menu-list"); guard !node(a,"chapter-search").exists else { XCTFail("NT1 state 810"); return }; NT1.mark(810,"result")
            tap(a,"panel-done","")
            show(a,"reader-menu")
        }
    }
    @MainActor private var intervalProbe=false
}

// Only a timed-out drag emits this bounded record. Reuse the samples which
// already determined success or failure; never query the AX tree here.
private struct SweepObservation9 {
    var invalid = 0
    private var absent=0, blank=0, malformed=0
    private var unchanged=0, opposite=0, short=0, beyond=0
    private var first:CGFloat?
    private var latest:CGFloat?
    private var least:CGFloat?
    private var most:CGFloat?
    private var finalGap=0
    private var firstGap=0

    mutating func initial(_ result:CGFloat) {
        if result < 0 { firstGap=invalid }
        else { first=result }
    }
    mutating func unavailable() {
        finalGap=invalid
        switch invalid {
        case 1: absent += 1
        case 2: blank += 1
        default: malformed += 1
        }
    }
    mutating func missed(_ x:CGFloat,_ from:CGFloat,_ toward:CGFloat) {
        latest=x
        finalGap=0
        least=min(least ?? x,x)
        most=max(most ?? x,x)
        if x==from { unchanged += 1 }
        else if toward>from ? x<from : x>from { opposite += 1 }
        else if toward>from ? x<toward : x>toward { short += 1 }
        else { beyond += 1 }
    }
    private func thousandths(_ value:CGFloat?,_ gap:Int=0)->Int {
        guard let value else { return gap>0 ? -gap : -1 }
        return Int((value*1000).rounded())
    }
    func detail(_ operation:Int,_ before:CGFloat,_ target:CGFloat)->String {
        let last=finalGap==0 ? thousandths(latest) : -finalGap
        let numbers=[operation,thousandths(target),thousandths(before),thousandths(first,firstGap),
                     last,thousandths(least),thousandths(most),absent,blank,malformed,unchanged,opposite,short,beyond]
        return " R9G1 "+numbers.map(String.init).joined(separator:",")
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

// A capture is local to one observation. It is never shared across a tap,
// a drag, a polling iteration or even the final pre-drag verification.
@MainActor private enum Interval9 {
    struct Bounds {
        let owner:XCUIElement
        let screen,clip,frame:CGRect
        let initial:CGFloat?
    }
    static func capture(_ app:XCUIApplication,_ id:String,_ area:String,thumb:Bool,enabled:inout Bool) -> Bounds? {
        guard area.isEmpty || area=="subtitle-controls" || area=="visual-controls",
              id != "panel-done",id != "sheet-back" else { return nil }
        guard let root=try? app.snapshot() else { enabled=false;return nil }
        var count=0,windows=0,targets=0,panels=0,readouts=0
        var screen:CGRect?,clip:CGRect?,rect:CGRect?,start:CGFloat?
        var valid=true,complete=true
        @MainActor func visit(_ node:any XCUIElementSnapshot,_ depth:Int) -> (target:Bool,label:Bool) {
            guard depth<96,count<4096 else { complete=false;return (false,false) }
            count+=1
            var target=false,label=false
            for child in node.children {
                if !complete || !valid { break }
                let pair=visit(child,depth+1)
                target = target || pair.target
                label = label || pair.label
            }
            switch node.elementType {
            case .alert,.keyboard: valid=false
            case .window:
                if target {
                    windows+=1
                    if !thumb || label { screen=node.frame }
                }
            default: break
            }
            let key=node.identifier
            if key==id {
                targets+=1
                if node.isEnabled && (!thumb || node.elementType == .slider) { rect=node.frame }
                target=true
            }
            if !area.isEmpty && key==area {
                panels+=1
                if target && (!thumb || label) { clip=node.frame }
            }
            if thumb && key==id+"-value" {
                readouts+=1
                start=Motion9.position(node.label,id:id)
                label=true
            }
            return (target,label)
        }
        _=visit(root,0)
        guard complete else { enabled=false;return nil }
        guard valid,windows==1,targets==1,let screen,let rect,
              screen.minX.isFinite,screen.minY.isFinite,screen.width.isFinite,screen.height.isFinite,
              !screen.isEmpty,screen.width>screen.height,!rect.isEmpty,screen.contains(rect),
              area.isEmpty || (panels==1 && clip != nil),
              !thumb || (readouts==1 && start != nil) else { return nil }
        let visible=(clip ?? screen).intersection(screen)
        guard !visible.isEmpty,visible.height>=44,visible.contains(rect) else { return nil }
        let owner=app.windows.containing(.any,identifier:id).firstMatch
        guard owner.exists else { return nil }
        return Bounds(owner:owner,screen:screen,clip:visible,frame:rect,initial:start)
    }

    static func ready(_ app:XCUIApplication,_ id:String,_ area:String,line:UInt,enabled:inout Bool) -> XCUIElement? {
        guard let one=capture(app,id,area,thumb:false,enabled:&enabled) else { return nil }
        let node=app.descendants(matching:.any).matching(identifier:id).firstMatch
        // Keep the actual AX hit test and live checks. Ambiguous or changing
        // layouts still take the original bounded wait/scroll path.
        guard node.isHittable,node.isEnabled,node.frame==one.frame,
              Target9.exposed(app,id),one.owner.frame==one.screen else { return nil }
        return Interaction9.unique(app,id,line:line)
    }
}
// Two fresh, matching hit frames after a pop or List update. No retries of a tap.
private extension IndependentControls9 {
    @MainActor func stableSix(_ item:XCUIElement,_ line:UInt) {
        var previous=CGRect.null
        poll("unstable choice line=\(line)") {
            guard item.exists,item.isEnabled,item.isHittable else {
                previous = .null
                return false
            }
            let frame=item.frame
            let steady = !frame.isEmpty && frame == previous
            previous=frame
            return steady
        }
        print("CTRL9 verified-\(line)")
    }

    // XCTest evaluates its failure message lazily. No AX snapshot on successful waits.
    @MainActor func missingSix(_ app:XCUIApplication,_ id:String,_ line:UInt) -> String {
        let keys=["sheet-back","inspector-gain","generic-menu-list","title-settings","menu-voices",
                  "inspector-gain-value","inspector-stop","panel-done","reader-menu"]
        let target=keys.prefix(4).firstIndex(of:id).map { $0+1 } ?? 0
        var mask=0
        if let root=try? app.snapshot() {
            var remaining=4096
            var complete=true
            @MainActor func count(_ item:any XCUIElementSnapshot,_ depth:Int) {
                guard complete,remaining>0,depth<96 else { complete=false; return }
                remaining-=1
                if let index=keys.firstIndex(of:item.identifier) { mask |= 1 << (index+1) }
                if item.elementType == .alert { mask |= 1 << 10 }
                if item.elementType == .keyboard { mask |= 1 << 11 }
                for child in item.children { count(child,depth+1) }
            }
            count(root,0)
            if complete { mask |= 1 } else { mask=0 }
        }
        print("CTRL9 missing-\(line)-\(target)-\(mask)")
        return id+" line=\(line)"
    }
}
// A real bar target is required even when iOS exposes a separate view host.
// The original Interaction9 checks still run before each back press.
private extension IndependentControls9 {
    @MainActor func barSix(_ a:XCUIApplication, _ id:String, line:UInt = #line) {
        var last=CGRect.null, bits=0, height=0
        defer { print("CTRL9 bar-\(line)-\(bits)-\(height)") }
        let buttons=a.buttons.matching(identifier:id)
        poll("toolbar line=\(line)") {
            bits=0
            height=0
            guard buttons.count==1 else { last = .null; return false }
            bits |= 1
            let b=buttons.firstMatch
            if b.isEnabled { bits |= 2 }
            if b.isHittable { bits |= 4 }
            let r=b.frame
            guard r.minX.isFinite, r.minY.isFinite, r.width.isFinite, r.height.isFinite,
                  !r.isEmpty else { last = .null; return false }
            height=Int(min(65535,r.height*100))
            if r.width>=44 { bits |= 8 }
            if r.height>=44 { bits |= 16 }
            if last==r { bits |= 32 }
            guard (bits & 31)==31 else { last = .null; return false }
            last=r
            return bits==63
        }
        let target=Interaction9.unique(a,id,line:line)
        guard target.isEnabled, target.isHittable, target.frame==last,
              let (owner,screen)=Target9.locatedWindow(a,id),
              owner.frame==screen, screen.contains(last), Target9.exposed(a,id)
        else { XCTFail("toolbar moved line=\(line)"); return }
    }

    @MainActor func confirmSix(_ app:XCUIApplication, line:UInt = #line) {
        // zh-Hans is fixed by fixture(). The alert's exact names are accepted
        // only if the system has replaced both SwiftUI identifiers.
        let alerts=app.alerts
        let alert=alerts.firstMatch
        guard alert.waitForExistence(timeout:9), alerts.count==1, alert.buttons.count==2
        else { XCTFail("title confirmation line=\(line)"); return }
        print("CTRL9 pitch-2"); let yes=alert.buttons.matching(identifier:"return-title-confirm")
        let no=alert.buttons.matching(identifier:"return-title-cancel")
        let button:XCUIElement
        if yes.count==1 && no.count==1 {
            button=yes.firstMatch
        } else {
            let names=alert.buttons.matching(NSPredicate(format:"label == %@", "回到首页"))
            let cancels=alert.buttons.matching(NSPredicate(format:"label == %@", "取消"))
            guard yes.count==0, no.count==0, names.count==1, cancels.count==1
            else { XCTFail("ambiguous title confirmation line=\(line)"); return }
            button=names.firstMatch
        }
        print("CTRL9 pitch-3"); stableSix(button,line)
        guard alerts.count==1, button.isEnabled, button.isHittable,
              !button.frame.isEmpty else { XCTFail("inactive confirmation line=\(line)"); return }
        button.tap(); print("CTRL9 pitch-4")
        poll("title alert retained line=\(line)") { alerts.count==0 }; print("CTRL9 pitch-5")
    }
}
// Only the voice route in case 6 uses these deductions. The lower edge
// of the live custom bar replaces no native checks; it can only reduce
// the previously admitted rectangle.
private enum SpeakerPlan18 {
    enum Decision:Equatable { case wait, ready, earlier, later, unsafe }
    static func visible(_ list:CGRect, _ window:CGRect, _ bar:CGRect) -> CGRect? {
        guard [list,window,bar].allSatisfy({ !$0.isEmpty && $0.minX.isFinite && $0.minY.isFinite
            && $0.maxX.isFinite && $0.maxY.isFinite }),
            window.width>window.height,window.contains(bar),bar.width>=44,bar.height>=44 else { return nil }
        let host=list.intersection(window)
        let y=max(host.minY,bar.maxY)
        guard host.width>=44,host.maxY-y>=44 else { return nil }
        return CGRect(x:host.minX,y:y,width:host.width,height:host.maxY-y)
    }

    static func destination(_ visible:CGRect,_ row:CGRect?,_ search:Bool,_ live:Bool) -> Decision {
        guard let row else { return search ? .later:.earlier }
        guard !row.isEmpty,row.minX.isFinite,row.minY.isFinite,
              row.maxX.isFinite,row.maxY.isFinite else { return .wait }
        guard row.minX>=visible.minX,row.maxX<=visible.maxX,row.height<=visible.height else { return .unsafe }
        if row.minY<visible.minY { return .earlier }
        if row.maxY>visible.maxY { return .later }
        return live ? .ready:.wait
    }
}

@MainActor private enum SpeakerReach18 {
    static func clip(_ owner:XCUIElement,_ host:CGRect,_ key:String) -> CGRect? {
        let headers=owner.buttons.matching(identifier:key)
        guard headers.count==1 else { return nil }
        let header=headers.firstMatch
        guard header.isEnabled,header.isHittable else { return nil }
        return SpeakerPlan18.visible(host,owner.frame,header.frame)
    }

    private struct Sample:Equatable {
        let screen,bounds,visible:CGRect
        let row:CGRect?
        let decision:SpeakerPlan18.Decision
    }

    // Reveal only before going into a speaker. On return, the original
    // demoSpeaker assertion still has to succeed without moving the list.
    static func seek(_ app:XCUIApplication,line:UInt = #line) {
        let id="speaker-list"
        let named=app.descendants(matching:.any).matching(identifier:id)
        let role=NSPredicate(format:"label CONTAINS %@", "守钟人")
        let all=app.buttons.matching(role)
        var previous:Sample?
        var drags=0
        var recheck=false
        let deadline=ProcessInfo.processInfo.systemUptime+18
        repeat {
            let prior=previous
            previous=nil
            if recheck { Interaction9.pause() }
            recheck=false
            guard app.state == .runningForeground, app.keyboards.count==0, app.alerts.count==0,
                  named.count==1, let (owner,window)=Target9.locatedWindow(app,id) else {
                Interaction9.pause(); continue
            }
            let list=named.firstMatch
            let bounds=list.frame
            guard let visible=clip(owner,bounds,"sheet-back") else { Interaction9.pause(); continue }
            let roles=list.buttons.matching(role)
            let count=all.count
            guard count<=1,roles.count==count else { Interaction9.pause(); continue }
            let row=count==1 ? roles.firstMatch.frame:nil
            if let row, all.firstMatch.frame != row { Interaction9.pause(); continue }
            let live=count==1 && roles.firstMatch.isEnabled && roles.firstMatch.isHittable
            let field=list.descendants(matching:.any).matching(identifier:"speaker-search")
            let search=count==0 && field.count==1 && visible.intersects(field.firstMatch.frame)
            let plan=SpeakerPlan18.destination(visible,row,search,live)
            if plan == .ready { return }
            if plan == .wait { Interaction9.pause(); continue }
            if plan == .unsafe { XCTFail("unreachable role bounds line=\(line)"); return }
            let sample=Sample(screen:window,bounds:bounds,visible:visible,row:row,decision:plan)
            guard prior==sample else { previous=sample; Interaction9.pause(); continue }
            guard drags<4, ProcessInfo.processInfo.systemUptime<deadline else { break }
            let band=visible.intersection(window.insetBy(dx:min(82,window.width*0.16),dy:22))
            guard band.width>=44,band.height>=44,
                  var motion=Motion9.scroll(in:band,window:window,down:plan == .earlier)
            else { XCTFail("no safe role scroll line=\(line)"); return }
            motion.x=(band.midX-window.minX)/window.width
            guard named.count==1, roles.count==count, all.count==count,
                  count==0 || roles.firstMatch.frame==row,
                  clip(owner,bounds,"sheet-back")==visible else { Interaction9.pause(); continue }
            guard Target9.scroll(owner,window,band,motion,app,id,list,bounds,"speaker list line=\(line)")
            else { return }
            drags+=1
            recheck=true
        } while recheck || ProcessInfo.processInfo.systemUptime<deadline
        XCTFail("unreachable speaker after \(drags) drags line=\(line)")
    }
}
#endif
