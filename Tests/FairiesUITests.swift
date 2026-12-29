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

@MainActor private enum WindowGate {
    struct Sample {
        let window: XCUIElement
        let frame: CGRect
    }
    static func sample(_ app:XCUIApplication, _ id:String="", allowKeyboard:Bool=false,
                       landscape:Bool=true) -> Sample? {
        guard app.state == .runningForeground,
              allowKeyboard || app.keyboards.count==0 else { return nil }
        // .isModal containers can appear as alerts even when the target is
        // their own child. A count alone cannot identify an interruption.
        let alerts=app.alerts.count
        if alerts>0 {
            guard !id.isEmpty,app.alerts.containing(.any,identifier:id).count==alerts,
                  app.alerts.count==alerts else { return nil }
        }
        let windows=id.isEmpty ? app.windows : app.windows.containing(.any,identifier:id)
        guard windows.count==1 else { return nil }
        let window=windows.firstMatch
        guard window.exists else { return nil }
        let frame=window.frame
        guard frame.width>=44, frame.height>=44, !landscape || frame.width>=frame.height,
              [frame.minX,frame.minY,frame.width,frame.height].allSatisfy({$0.isFinite}) else { return nil }
        return Sample(window:window,frame:frame)
    }
    static func owner(_ app:XCUIApplication, _ id:String="", allowKeyboard:Bool=false,
                      landscape:Bool=true) -> XCUIElement? {
        sample(app,id,allowKeyboard:allowKeyboard,landscape:landscape)?.window
    }

    // Rotation changes only the reported screenPoint. The normalized input is unchanged.
    enum Axes:CaseIterable {
        case direct, left, right
        @MainActor func local(_ p:CGPoint,in r:CGRect) -> CGPoint {
            switch self {
            case .direct:return p
            case .left:return CGPoint(x:p.y,y:r.height-p.x)
            case .right:return CGPoint(x:r.width-p.y,y:p.x)
            }
        }
    }
    private static func fits(_ p:CGPoint,_ target:CGPoint,_ rect:CGRect) -> Bool {
        rect.contains(p) && abs(p.x-target.x)<=1.5 && abs(p.y-target.y)<=1.5
    }
    static func axes(_ window:XCUIElement,_ screen:CGRect) -> Axes? {
        guard window.exists,window.frame==screen else { return nil }
        var valid:[Axes]=screen.origin == .zero && screen.width>screen.height ? Axes.allCases:[.direct]
        for v in [CGVector(dx:0.25,dy:0.25),CGVector(dx:0.75,dy:0.25),CGVector(dx:0.25,dy:0.75)] {
            let reported=window.coordinate(withNormalizedOffset:v).screenPoint
            let actual=CGPoint(x:screen.minX+v.dx*screen.width,y:screen.minY+v.dy*screen.height)
            valid.removeAll { !fits($0.local(reported,in:screen),actual,screen) }
            if valid.isEmpty { return nil }
        }
        return valid.count==1 && window.frame==screen ? valid.first:nil
    }

    static func drag(_ start:CGPoint,_ end:CGPoint,axes:Axes,screen:CGRect,area:CGRect,
                     path:(x:CGFloat,start:CGFloat,end:CGFloat)) -> Bool {
        let p=axes.local(start,in:screen),q=axes.local(end,in:screen)
        let x=screen.minX+screen.width*path.x
        let a=CGPoint(x:x,y:screen.minY+screen.height*path.start)
        let b=CGPoint(x:x,y:screen.minY+screen.height*path.end)
        return screen.contains(p) && screen.contains(q) && fits(p,a,area) && fits(q,b,area) &&
            abs(p.x-q.x)<=2 && abs(p.y-q.y)>10 && (p.y<q.y)==(path.start<path.end)
    }

    static func restore(_ app:XCUIApplication,_ id:String,prior:inout CGRect?) -> Bool {
        guard let sample=sample(app,id) else {prior=nil;return false}
        let screen=sample.frame, w=sample.window
        guard prior==screen else {prior=screen;return false}
        let touch=w.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        guard let axes=axes(w,screen) else {prior=nil;return false}
        let fixed=touch.screenPoint
        let center=CGPoint(x:screen.midX,y:screen.midY)
        guard fits(axes.local(fixed,in:screen),center,screen),
              Self.sample(app,id)?.frame==screen,w.exists,w.frame==screen,
              touch.screenPoint==fixed else {prior=nil;return false}
        touch.tap()
        return true
    }

    static func elementTap(_ app:XCUIApplication,_ id:String,_ element:XCUIElement,_ x:CGFloat,_ y:CGFloat) -> Bool {
        guard let sample=sample(app,id),element.exists else { return false }
        let screen=sample.frame, w=sample.window, box=element.frame
        let view=box.intersection(screen)
        let target=CGPoint(x:box.minX+box.width*x,y:box.minY+box.height*y)
        guard !view.isEmpty,view.contains(target),let mapping=axes(w,screen) else { return false }
        let touch=element.coordinate(withNormalizedOffset:CGVector(dx:x,dy:y))
        let point=touch.screenPoint
        guard fits(mapping.local(point,in:screen),target,view),element.exists,element.frame==box,
              Self.sample(app,id)?.frame==screen,w.frame==screen,touch.screenPoint==point else { return false }
        touch.tap()
        return true
    }
}

/// Coordinates are screen points in the application's current window.
enum IndexMotion {
    struct Path {
        let from: CGPoint
        let to: CGPoint
        let bounds: CGRect
    }

    static func finite(_ r:CGRect) -> Bool {
        !r.isNull && !r.isEmpty && [r.minX,r.maxX,r.minY,r.maxY,r.width,r.height].allSatisfy {
            $0.isFinite && abs($0)<1_000_000
        }
    }

    static func inside(_ box:CGRect,_ viewport:CGRect) -> Bool {
        finite(box) && finite(viewport) && box.width>=44 && box.height>=44 &&
            viewport.insetBy(dx:-1,dy:-1).contains(box)
    }

    /// If the tile is not realized yet, advance by less than a viewport.
    /// Otherwise correct only the remaining distance to the nearest fully
    /// visible position. A fixed fraction overshoots very short grids.
    static func path(visible:CGRect, target:CGRect?, sideways:Bool, forward:Bool=true) -> Path? {
        guard finite(visible),visible.width>=44,visible.height>=44 else { return nil }
        let length=sideways ? visible.width : visible.height
        let start=sideways ? visible.minX : visible.minY
        let margin=min(19,max(5,length*0.13))
        let travel=length-2*margin
        let delta:CGFloat
        if let target {
            guard finite(target),target.width>=44,target.height>=44,
                  target.width<=visible.width+1,target.height<=visible.height+1 else { return nil }
            let a=sideways ? target.minX : target.minY
            let b=sideways ? target.maxX : target.maxY
            let slack=length-(b-a)
            let extra=min(14,max(0,slack/2))
            if a < start-1 { delta = -min(travel,start-a+extra) }
            else if b > start+length+1 { delta = min(travel,b-start-length+extra) }
            else { return nil }
        } else { delta=(forward ? 1 : -1)*travel*0.88 }
        // A pan needs a real gesture. If fewer than eleven points remain,
        // approach the stop from the other side on the following observation.
        let distance=abs(delta)<11 ? (delta>0 ? 25 : -25) : delta
        let u=start+(length+distance)/2
        let v=u-distance
        let first = sideways ? CGPoint(x:u,y:visible.midY) : CGPoint(x:visible.midX,y:u)
        let last  = sideways ? CGPoint(x:v,y:visible.midY) : CGPoint(x:visible.midX,y:v)
        let interior=visible.insetBy(dx:4,dy:4)
        guard interior.contains(first),interior.contains(last) else {return nil}
        return Path(from:first,to:last,bounds:interior)
    }

    static func recovery(in window:CGRect,button:CGRect,art:CGRect) -> CGPoint? {
        guard finite(window),finite(button),finite(art) else {return nil}
        let area=window.intersection(button)
        let occupied=area.intersection(art)
        guard finite(area),finite(occupied) else {return nil}
        let edges=[
            CGRect(x:area.minX,y:area.minY,width:area.width,height:occupied.minY-area.minY),
            CGRect(x:area.minX,y:occupied.maxY,width:area.width,height:area.maxY-occupied.maxY),
            CGRect(x:area.minX,y:area.minY,width:occupied.minX-area.minX,height:area.height),
            CGRect(x:occupied.maxX,y:area.minY,width:area.maxX-occupied.maxX,height:area.height)
        ]
        guard let region=edges.filter({ $0.width>=44 && $0.height>=44 }).max(by:{
            min($0.width,$0.height)<min($1.width,$1.height)
        }) else { return nil }
        let result=CGPoint(x:region.midX,y:region.midY)
        guard !art.contains(result) && area.contains(result) else { return nil }
        return result
    }
}

extension IndexMotion {
    /// One tracker per search, with the next call made only after the
    /// previous drag has settled. Never carry it to another target or page.
    struct Tracker {
        private struct Last {
            let viewport: CGRect
            let target: CGRect
            let sideways: Bool
            let displacement: CGFloat
        }
        private var last: Last?

        init() {}

        mutating func path(visible: CGRect, target: CGRect?, sideways: Bool,
                           forward: Bool = true) -> Path? {
            let old = last
            last = nil
            guard let base = IndexMotion.path(visible:visible, target:target,
                                             sideways:sideways, forward:forward) else { return nil }
            let length = sideways ? visible.width : visible.height
            let origin = sideways ? visible.midX : visible.midY
            let basic = sideways ? base.from.x - base.to.x : base.from.y - base.to.y
            let direction: CGFloat = basic < 0 ? -1 : 1
            let distance: CGFloat
            if let target {
                let width = sideways ? target.width : target.height
                let lead = sideways ? visible.minX - target.minX : visible.minY - target.minY
                let tail = sideways ? target.maxX - visible.maxX : target.maxY - visible.maxY
                let rest = max(lead,tail) + min(14,max(0,length-width)/2)
                var resistance: CGFloat = 0
                if let old, old.sideways == sideways, old.viewport == visible,
                   old.target.size == target.size {
                    let dx = old.target.midX - target.midX
                    let dy = old.target.midY - target.midY
                    let observed = sideways ? dx : dy
                    let cross = sideways ? dy : dx
                    // Use a single settled same-axis reading. Ignore stationary,
                    // reversed or reflowed samples and bound any compensation.
                    if abs(cross) <= 0.5, abs(observed) > 0.5, observed * old.displacement > 0 {
                        resistance = min(10,max(-6,abs(old.displacement)-abs(observed)))
                    }
                }
                let requested = max(0,rest+resistance)
                let corrected = requested < 11 ? max(22,requested+14) : requested
                let travel = length-2*min(19,max(5,length*0.13))
                distance = direction*min(travel,corrected)
            } else if length < 160 {
                // Leave five points at both ends and keep adjacent viewports
                // overlapping even if a short pan travels 10% more than asked.
                distance = direction*min(length-10,length*0.88)
            } else {
                return base
            }
            let start = origin+distance/2, end = origin-distance/2
            let from = sideways ? CGPoint(x:start,y:visible.midY) : CGPoint(x:visible.midX,y:start)
            let to = sideways ? CGPoint(x:end,y:visible.midY) : CGPoint(x:visible.midX,y:end)
            guard base.bounds.contains(from), base.bounds.contains(to) else { return nil }
            if let target {
                last = Last(viewport:visible,target:target,sideways:sideways,displacement:distance)
            }
            return Path(from:from,to:to,bounds:base.bounds)
        }
    }
}

/// UI tests use identifiers from the mounted room. A query can be unique
/// yet lie behind the toolbar, or refer to a preloaded, offscreen tile.
@MainActor private struct PortraitFocus {
    let app: XCUIApplication

    struct Ref {
        let item:XCUIElement
        let frame:CGRect
        let viewport:CGRect
        let owner:WindowGate.Sample
        let key:String
        let edge:CGPoint?
        let lane:String?
    }
    struct Refused:Error {
        let why:String
    }
    private struct Track {
        let key:String
        let horizontal:Bool
    }
    static let tools = ["portrait-hide","portrait-export","portrait-preview-close"]

    func matches(_ key:String) -> XCUIElementQuery {
        app.descendants(matching:.any).matching(identifier:key)
    }
    func absent(_ key:String) -> Bool { matches(key).count == 0 }
    func unique(_ key:String) -> XCUIElement? {
        let q=matches(key)
        guard q.count==1, q.firstMatch.exists else { return nil }
        return q.firstMatch
    }
    /// SwiftUI may expose the same named wrapper and UIScrollView. Demand
    /// exactly one typed lane, and still verify window and cell ownership.
    private func lane(_ key:String) -> XCUIElement? {
        let hits=app.scrollViews.matching(identifier:key)
        let host=hits.firstMatch
        guard hits.count==1,host.exists,host.elementType == .scrollView else {return nil}
        return host
    }
    func wait(_ why:String,_ done:()->Bool) throws {
        let stop=ProcessInfo.processInfo.systemUptime+15
        repeat {
            if done() { return }
            Interaction9.pause()
        } while ProcessInfo.processInfo.systemUptime<stop
        throw Refused(why:why)
    }

    private func track(_ key:String) -> Track? {
        if key.hasSuffix("-picture") { return nil }
        let all=app.scrollViews
        for index in 0..<all.count {
            let host=all.element(boundBy:index)
            let name=host.identifier
            if ["am137-av","am137-ah","am137-bv","am137-bh","am137-cv"].contains(name),
               host.descendants(matching:.any).matching(identifier:key).count==1 {
                return Track(key:name,horizontal:name.hasSuffix("h"))
            }
        }
        return nil
    }
    private func initialDirection(_ key:String,_ host:XCUIElement,_ lane:String,_ window:CGRect) -> Bool? {nil}
    private func edgePoint(_ item:XCUIElement,_ screen:CGRect) -> CGPoint? {
        guard let art=unique("portrait-stage") else {return nil}
        return IndexMotion.recovery(in:screen,button:item.frame,art:art.frame)
    }

    /// The point is resolved and verified again immediately before dispatch.
    private func shift(_ path:IndexMotion.Path,_ window:WindowGate.Sample,
                       _ host:XCUIElement,_ key:String,_ clip:CGRect) throws {
        let frame=window.frame
        guard let axes=WindowGate.axes(window.window,frame) else {throw Refused(why:"axes")}
        @MainActor func point(_ p:CGPoint) -> XCUICoordinate {
            let offset=CGVector(dx:(p.x-frame.minX)/frame.width,dy:(p.y-frame.minY)/frame.height)
            return window.window.coordinate(withNormalizedOffset:offset)
        }
        @MainActor func fits(_ coord:XCUICoordinate,_ want:CGPoint)->Bool {
            let p=axes.local(coord.screenPoint,in:frame)
            return path.bounds.contains(p) && abs(p.x-want.x)<=1.5 && abs(p.y-want.y)<=1.5
        }
        let a=point(path.from), b=point(path.to)
        guard WindowGate.sample(app,key)?.frame==frame,
              host.exists,lane(key)?.frame==host.frame,host.frame.intersection(frame)==clip,
              fits(a,path.from),fits(b,path.to) else {throw Refused(why:"drag owner")}
        a.press(forDuration:0.08,thenDragTo:b,withVelocity:.slow,thenHoldForDuration:0.16)
        Interaction9.pause()
    }

    /// Use the mounted order for an unrealized cell. When no reliable
    /// sibling is present, retain the bounded two-direction search.
    func seek(_ key:String) throws -> Ref {
        let deadline=ProcessInfo.processInfo.systemUptime+80
        var tracker=IndexMotion.Tracker()
        var attempts=0, drags=0, absentDrags=0, seen=0
        var phase="entry"
        var direction=true
        var previousHost:String?
        var stable:CGRect?
        repeat {
            attempts+=1
            let track=track(key)
            if track?.key != previousHost {
                tracker=IndexMotion.Tracker()
                previousHost=track?.key
                absentDrags=0
                direction=true
                stable=nil
            }
            let query=matches(key), count=query.count
            if count>1 {throw Refused(why:"duplicate "+key)}
            let item=query.firstMatch
            let found = count==1 && item.exists
            seen=count
            let id=track?.key ?? key
            phase="window"
            guard let owner=WindowGate.sample(app,id) else {
                Interaction9.pause()
                continue
            }
            let clip:CGRect
            let scroll:XCUIElement?
            if track != nil {
                phase="lane"
                guard let host=lane(id) else {
                    Interaction9.pause()
                    continue
                }
                clip=host.frame.intersection(owner.frame)
                scroll=host
            } else { clip=owner.frame;scroll=nil }
            let frame=found ? item.frame:CGRect.null
            if found && IndexMotion.inside(frame,clip) {
                let enabled=item.isEnabled
                guard enabled && item.isHittable else {
                    phase=enabled ? "hit" : "disabled"
                    Interaction9.pause()
                    continue
                }
                if let scroll,scroll.descendants(matching:.any).matching(identifier:key).count != 1 {
                    throw Refused(why:"not a child of "+id)
                }
                let edge=key=="media-restore-controls" ? edgePoint(item,owner.frame):nil
                if key=="media-restore-controls" && edge==nil {
                    throw Refused(why:"no independent 44 point margin")
                }
                if stable==frame && item.exists && item.frame==frame {
                    return Ref(item:item,frame:frame,viewport:clip,owner:owner,key:key,edge:edge,lane:track?.key)
                }
                phase="stable"
                stable=frame
                Interaction9.pause()
                continue
            }
            stable=nil
            phase=found ? "clip" : "absent"
            if let track, let scroll, (found || attempts>=3), drags<106 {
                // Do not scroll compressed, disabled, or unowned elements.
                let known=found && IndexMotion.finite(frame)
                if !known, absentDrags==0,
                   let hint=initialDirection(key,scroll,track.key,owner.frame) {direction=hint}
                guard let move=tracker.path(visible:clip,target:known ? frame:nil,
                                            sideways:track.horizontal,forward:direction) else {
                    if known { throw Refused(why:"unreachable "+key) }
                    Interaction9.pause()
                    continue
                }
                try shift(move,owner,scroll,id,clip)
                drags+=1
                if !known {
                    absentDrags+=1
                    if absentDrags==48 { direction.toggle();tracker=IndexMotion.Tracker() }
                } else { absentDrags=0 }
            } else { Interaction9.pause() }
        } while attempts<145 && ProcessInfo.processInfo.systemUptime<deadline
        var message="unavailable \(key) drags=\(drags) phase=\(phase) n=\(seen) loops=\(attempts)"
        if let id=previousHost {
            let wrappers=matches(id).count
            let lanes=app.scrollViews.matching(identifier:id).count
            let close=matches("portrait-close").count
            message+=" hosts=\(wrappers)/\(lanes) close=\(close)"
        }
        throw Refused(why:message)
    }

    func activate(_ ref:Ref) throws {
        guard ref.key != "portrait-export", let target=unique(ref.key),
              target.isEnabled,target.isHittable,target.frame==ref.frame,
              WindowGate.sample(app,ref.key)?.frame==ref.owner.frame else {
            throw Refused(why:"retired "+ref.key)
        }
        let active=track(ref.key)
        guard active?.key == ref.lane else {throw Refused(why:"replaced lane")}
        if let t=active {
            guard let host=lane(t.key),
                  host.frame.intersection(ref.owner.frame)==ref.viewport,
                  host.descendants(matching:.any).matching(identifier:ref.key).count==1 else {
                throw Refused(why:"changed clip")
            }
        }
        if let edge=ref.edge {
            guard edgePoint(target,ref.owner.frame)==edge,
                  WindowGate.elementTap(app,ref.key,target,
                      (edge.x-ref.frame.minX)/ref.frame.width,(edge.y-ref.frame.minY)/ref.frame.height)
            else {throw Refused(why:"recovery point")}
        } else {target.tap()}
    }
}

@MainActor private enum Compact137 {
    static func run(_ app: XCUIApplication) throws {
        app.terminate()
        app.launchArguments += ["-Compact137"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launch()
        Interaction9.title(app)
        let ui = PortraitFocus(app:app)
        func measured(_ phase:Int) throws {
            let cover = phase < 5 || phase == 8
            var values = [Int]()
            try ui.wait("compact geometry \(phase)") {
                guard let element = ui.unique(cover ? "cp137-cover" : "cp137-settings"),
                      let payload = element.value as? String else { return false }
                values = payload.split(separator:" ").compactMap { Int($0) }
                return values.count == 8 && (phase <= 4
                    ? values[6] == 196 && values[7] == 130 : values[6] > 196 && values[7] > 130)
            }
            print("CP137 1 \(phase) " + values.map { String($0) }.joined(separator:" "))
        }
        func visible(_ id:String) -> Bool {
            guard let button = ui.unique(id) else { return false }
            return button.isEnabled && button.isHittable
        }
        func lane(_ id:String) -> XCUIElement? {
            let q = app.scrollViews.matching(identifier:id)
            return q.count == 1 && q.firstMatch.exists ? q.firstMatch : nil
        }
        func edge(_ id:String,_ other:String) throws {
            try ui.wait("compact edge " + id) {
                guard let bar = lane("am137-ah"), let hit = ui.unique(id),
                      let off = ui.unique(other), off.isEnabled, !off.isHittable,
                      bar.descendants(matching:.any).matching(identifier:id).count == 1,
                      bar.descendants(matching:.any).matching(identifier:other).count == 1,
                      hit.frame.width >= 44, hit.frame.height >= 44 else { return false }
                let bounds = bar.frame
                let aligned = id == "start"
                    ? abs(hit.frame.minX - bounds.minX - hit.frame.width - 6) <= 2
                    : abs(hit.frame.maxX - bounds.maxX + 2) <= 2
                return aligned && bounds.insetBy(dx:-1,dy:-1).contains(hit.frame)
                    && hit.isEnabled && hit.isHittable && !bounds.intersects(off.frame)
            }
        }
        func tab(_ n:Int) throws {
            let id = "settings-tab-\(n)"
            try ui.wait("compact tab " + id) { visible(id) }
            guard let t = ui.unique(id) else { throw PortraitFocus.Refused(why:id) }
            t.tap()
            try ui.wait("compact selected " + id) { ui.unique(id)?.isSelected == true }
        }
        try edge("start","title-hide")
        try measured(1)
        _ = try ui.seek("title-hide")
        try edge("title-hide","start")
        try measured(2)
        _ = try ui.seek("start")
        // Start is the first action, after the decorative title cell.
        // Seeing it alone does not imply the rail reached its leading stop.
        guard let rail = lane("am137-ah") else { throw PortraitFocus.Refused(why:"compact rail") }
        rail.swipeRight()
        try edge("start","title-hide")
        try measured(3)
        let settings = try ui.seek("settings")
        guard settings.lane == "am137-ah" else { throw PortraitFocus.Refused(why:"compact settings lane") }
        try measured(4)
        try ui.activate(settings)
        try tab(1)
        try ui.wait("compact columns") {
            lane("subtitle-controls") != nil && ui.unique("settings-preview-primary") != nil
                && visible("layout-margin")
        }
        try measured(5)
        func bottom() -> Bool {
            guard let controls = lane("subtitle-controls"), let slider = ui.unique("settings-播放倍速"),
                  let foot = ui.unique("cp137-subtitle-last"), let sample = ui.unique("settings-preview-primary"),
                  let panel = ui.unique("cp137-settings"), let tab = ui.unique("settings-tab-2")
                  else { return false }
            let clip = controls.frame.intersection(panel.frame).insetBy(dx:-1,dy:-1)
            return !foot.frame.isEmpty && !sample.frame.isEmpty && !sample.label.isEmpty
                && clip.contains(foot.frame) && clip.contains(slider.frame)
                && !tab.frame.intersects(slider.frame) && !tab.frame.intersects(foot.frame)
                && panel.frame.intersects(sample.frame)
                && controls.frame.maxX <= sample.frame.minX + 1
                && slider.isEnabled && slider.isHittable
        }
        for _ in 0..<8 {
            if bottom() { break }
            guard let host = lane("subtitle-controls") else { throw PortraitFocus.Refused(why:"compact scroll") }
            // Keep the drag on headings, outside all slider tracks.
            let start = host.coordinate(withNormalizedOffset:CGVector(dx:0.08,dy:0.82))
            let stop = host.coordinate(withNormalizedOffset:CGVector(dx:0.08,dy:0.16))
            start.press(forDuration:0.08,thenDragTo:stop,withVelocity:.slow,thenHoldForDuration:0.14)
        }
        try ui.wait("compact last") { bottom() }
        try measured(6)
        try tab(2)
        try ui.wait("compact pane replacement") {
            lane("touch-controls") != nil && ui.absent("subtitle-controls")
                && ui.absent("cp137-subtitle-last") && ui.absent("settings-preview-primary")
        }
        try measured(7)
        try ui.wait("compact close") { visible("panel-done") }
        guard let close = ui.unique("panel-done") else { throw PortraitFocus.Refused(why:"compact close") }
        close.tap()
        try ui.wait("compact full title") {
            ui.absent("settings-tab-2") && ui.absent("touch-controls") && ui.unique("start") != nil
        }
        try measured(8)
    }
}

@MainActor private enum Steps137 {
    struct Row:Decodable {
        let n,op,pick:Int
        let key,screen,before:String
        let tap:Bool
        let predicates:[[String]]
        let shown:[Int]
    }

    static func matches(_ ui:PortraitFocus,_ key:String,_ wanted:String)->Bool {
        if wanted=="0" {return ui.absent(key)}
        guard let e=ui.unique(key) else {return false}
        if wanted=="-" {return !e.isEnabled}
        if wanted.hasPrefix("=") {return (e.value as? String)==String(wanted.dropFirst())}
        return wanted=="+" && e.isEnabled
    }

    // Foreground pixels only. Never capture an application, attach an image,
    // persist samples, request a photo library or print accessibility labels.
    static func renders(_ ui:PortraitFocus,_ key:String,_ token:[Int])->Bool {
        guard ["title-picture","launch-picture","music-picture","staff-menu-picture"].contains(key),
              token.count==4, let e=ui.unique(key), e.isHittable,
              e.frame.width>=44, e.frame.height>=44,
              let image=e.screenshot().image.cgImage,
              let cs=CGColorSpace(name:CGColorSpace.sRGB) else {return false}
        let w=128,h=72
        var pixels=[UInt8](repeating:0,count:4*w*h)
        let ok=pixels.withUnsafeMutableBytes { bytes -> Bool in
            let mode=CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let c=CGContext(data:bytes.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:4*w,
                                  space:cs,bitmapInfo:mode) else {return false}
            c.interpolationQuality = .medium
            c.draw(image,in:CGRect(x:0,y:0,width:CGFloat(w),height:CGFloat(h)))
            return true
        }
        return ok && coverage(pixels,token)
    }

    static func coverage(_ pixels:[UInt8],_ token:[Int])->Bool {
        let w=128,h=72
        guard pixels.count==w*h*4,token.count==4 else {return false}
        var background=0,mark=0
        for y in 0..<h {
            for x in 0..<w {
                let p=(y*w+x)*4
                let r=Int(pixels[p]),g=Int(pixels[p+1]),b=Int(pixels[p+2])
                if abs(r-token[0])<=10 && abs(g-token[1])<=10 && abs(b-token[2])<=10 {background+=1}
                if x>=10 && x<118 && y>=19 && y<53 && min(r,g,b)>210 {mark+=1}
            }
        }
        return background>1500 && (token[3]==1 ? mark>16:mark==0)
    }

    static func validate(_ ui:PortraitFocus,_ row:Row) -> Bool {
        if row.pick>=0 {
            for index in 0...3 {
                guard let option=ui.unique("launch-option-"+String(index)), option.isEnabled,
                      option.isSelected==(row.pick==index) else {return false}
            }
        }
        return row.predicates.allSatisfy { $0.count==2 && matches(ui,$0[0],$0[1]) }
    }

    static func drive(_ ui:PortraitFocus,_ row:Row,_ suite:Int) throws {
        print("AM137 \(suite) \(row.n) \(row.op) 0")
        guard row.tap, !row.key.hasSuffix("-export") else { throw PortraitFocus.Refused(why:"scope") }
        let ref=try ui.seek(row.key)
        guard matches(ui,row.key,row.before) else {throw PortraitFocus.Refused(why:"before \(row.n)")}
        try ui.activate(ref)
        print("AM137 \(suite) \(row.n) \(row.op) 1")
        try ui.wait("after \(row.n)") { validate(ui,row) }
        if !row.shown.isEmpty {
            try ui.wait("canvas \(row.n)") {renders(ui,row.screen,row.shown)}
        }
        guard validate(ui,row) else {throw PortraitFocus.Refused(why:"drift \(row.n)")}
        print("AM137 \(suite) \(row.n) \(row.op) 2")
    }

    static func run(_ suite:Int,_ text:String) throws {
        let rows=try JSONDecoder().decode([Row].self,from:Data(text.utf8))
        let app=XCUIApplication()
        let old=XCUIDevice.shared.orientation
        defer {
            if app.state != .notRunning {app.terminate()}
            if old.isLandscape || old.isPortrait {XCUIDevice.shared.orientation=old}
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        let book=suite==10 ? 2:min(suite,4)
        app.launchArguments=["-ClassicDemo","-TitleNavigation","-SpeechLocalMandarin","NO",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        if book==4 {app.launchArguments += ["-SelectorNavigation"]}
        if suite==9 {app.launchArguments += ["-AMMusic"]}
        if suite==10 {app.launchArguments += ["-R8Views","-AMStaff"]}
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launchEnvironment["AM137_BOOK"]=String(book)
        app.launch()
        Interaction9.title(app)
        let ui=PortraitFocus(app:app)
        try ui.wait("title first plate") {
            matches(ui,"title-picture","=title:print.plate_title:000") &&
            matches(ui,"title-source","+") && matches(ui,"title-text","+") &&
            matches(ui,"title-export","+") &&
            renders(ui,"title-picture",[27+book*30,43,184,1])
        }
        for row in rows {try drive(ui,row,suite)}
        if suite == 1 { try Compact137.run(app) }
        print("AM137 \(suite) 0 0 3")
    }
}

final class Artwork137Tests:XCTestCase {
    @MainActor func testArtwork137Title1() throws {
        continueAfterFailure=false
        try Steps137.run(1,#"[{"before":"+","key":"title-source","n":1,"op":0,"pick":-1,"predicates":[["title-picture","=title:raw.title:100"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-source","+"],["title-export","+"],["title-hide","+"],["title-text","-"]],"screen":"title-picture","shown":[224,63,54,0],"tap":true},{"before":"+","key":"title-source","n":2,"op":0,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[57,43,184,1],"tap":true},{"before":"+","key":"title-text","n":3,"op":12,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[57,43,184,0],"tap":true},{"before":"+","key":"title-source","n":4,"op":0,"pick":-1,"predicates":[["title-picture","=title:raw.title:110"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-source","+"],["title-export","+"],["title-hide","+"],["title-text","-"]],"screen":"title-picture","shown":[224,63,54,0],"tap":true},{"before":"+","key":"title-source","n":5,"op":0,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[57,43,184,0],"tap":true},{"before":"+","key":"title-hide","n":6,"op":11,"pick":-1,"predicates":[["title-picture","=title:wait:011"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","0"],["title-text","0"],["title-source","0"],["title-export","0"],["title-hide","0"]],"screen":"title-picture","shown":[],"tap":true},{"before":"+","key":"title-picture","n":7,"op":397,"pick":-1,"predicates":[["title-picture","=title:wait:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","-"],["title-source","-"],["title-export","-"],["title-hide","-"]],"screen":"title-picture","shown":[],"tap":true},{"before":"+","key":"title-picture","n":8,"op":0,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[57,43,184,0],"tap":true},{"before":"+","key":"title-text","n":9,"op":12,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[57,43,184,1],"tap":true},{"before":"+","key":"title-picture","n":10,"op":397,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:001"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","0"],["title-text","0"],["title-source","0"],["title-export","0"],["title-hide","0"]],"screen":"title-picture","shown":[57,43,184,0],"tap":true},{"before":"+","key":"title-picture","n":11,"op":397,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[57,43,184,1],"tap":true},{"before":"+","key":"title-text","n":12,"op":12,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[57,43,184,0],"tap":true},{"before":"+","key":"title-text","n":13,"op":12,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[57,43,184,1],"tap":true}]"#)
    }
    @MainActor func testArtwork137Title2() throws {
        continueAfterFailure=false
        try Steps137.run(2,#"[{"before":"+","key":"title-source","n":1,"op":0,"pick":-1,"predicates":[["title-picture","=title:raw.title:100"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-source","+"],["title-export","+"],["title-hide","+"],["title-text","-"]],"screen":"title-picture","shown":[224,98,54,0],"tap":true},{"before":"+","key":"title-source","n":2,"op":0,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[87,43,184,1],"tap":true},{"before":"+","key":"title-text","n":3,"op":12,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[87,43,184,0],"tap":true},{"before":"+","key":"title-source","n":4,"op":0,"pick":-1,"predicates":[["title-picture","=title:raw.title:110"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-source","+"],["title-export","+"],["title-hide","+"],["title-text","-"]],"screen":"title-picture","shown":[224,98,54,0],"tap":true},{"before":"+","key":"title-source","n":5,"op":0,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[87,43,184,0],"tap":true},{"before":"+","key":"title-hide","n":6,"op":11,"pick":-1,"predicates":[["title-picture","=title:wait:011"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","0"],["title-text","0"],["title-source","0"],["title-export","0"],["title-hide","0"]],"screen":"title-picture","shown":[],"tap":true},{"before":"+","key":"title-picture","n":7,"op":397,"pick":-1,"predicates":[["title-picture","=title:wait:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","-"],["title-source","-"],["title-export","-"],["title-hide","-"]],"screen":"title-picture","shown":[],"tap":true},{"before":"+","key":"title-picture","n":8,"op":0,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[87,43,184,0],"tap":true},{"before":"+","key":"title-text","n":9,"op":12,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[87,43,184,1],"tap":true},{"before":"+","key":"title-picture","n":10,"op":397,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:001"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","0"],["title-text","0"],["title-source","0"],["title-export","0"],["title-hide","0"]],"screen":"title-picture","shown":[87,43,184,0],"tap":true},{"before":"+","key":"title-picture","n":11,"op":397,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[87,43,184,1],"tap":true},{"before":"+","key":"title-text","n":12,"op":12,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[87,43,184,0],"tap":true},{"before":"+","key":"title-text","n":13,"op":12,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[87,43,184,1],"tap":true}]"#)
    }
    @MainActor func testArtwork137Title3() throws {
        continueAfterFailure=false
        try Steps137.run(3,#"[{"before":"+","key":"title-source","n":1,"op":0,"pick":-1,"predicates":[["title-picture","=title:raw.title:100"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-source","+"],["title-export","+"],["title-hide","+"],["title-text","-"]],"screen":"title-picture","shown":[224,133,54,0],"tap":true},{"before":"+","key":"title-source","n":2,"op":0,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[117,43,184,1],"tap":true},{"before":"+","key":"title-text","n":3,"op":12,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[117,43,184,0],"tap":true},{"before":"+","key":"title-source","n":4,"op":0,"pick":-1,"predicates":[["title-picture","=title:raw.title:110"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-source","+"],["title-export","+"],["title-hide","+"],["title-text","-"]],"screen":"title-picture","shown":[224,133,54,0],"tap":true},{"before":"+","key":"title-source","n":5,"op":0,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[117,43,184,0],"tap":true},{"before":"+","key":"title-hide","n":6,"op":11,"pick":-1,"predicates":[["title-picture","=title:wait:011"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","0"],["title-text","0"],["title-source","0"],["title-export","0"],["title-hide","0"]],"screen":"title-picture","shown":[],"tap":true},{"before":"+","key":"title-picture","n":7,"op":397,"pick":-1,"predicates":[["title-picture","=title:wait:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","-"],["title-source","-"],["title-export","-"],["title-hide","-"]],"screen":"title-picture","shown":[],"tap":true},{"before":"+","key":"title-picture","n":8,"op":0,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[117,43,184,0],"tap":true},{"before":"+","key":"title-text","n":9,"op":12,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[117,43,184,1],"tap":true},{"before":"+","key":"title-picture","n":10,"op":397,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:001"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","0"],["title-text","0"],["title-source","0"],["title-export","0"],["title-hide","0"]],"screen":"title-picture","shown":[117,43,184,0],"tap":true},{"before":"+","key":"title-picture","n":11,"op":397,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[117,43,184,1],"tap":true},{"before":"+","key":"title-text","n":12,"op":12,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[117,43,184,0],"tap":true},{"before":"+","key":"title-text","n":13,"op":12,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[117,43,184,1],"tap":true}]"#)
    }
    @MainActor func testArtwork137Title4() throws {
        continueAfterFailure=false
        try Steps137.run(4,#"[{"before":"+","key":"title-source","n":1,"op":0,"pick":-1,"predicates":[["title-picture","=title:raw.title:100"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-source","+"],["title-export","+"],["title-hide","+"],["title-text","-"]],"screen":"title-picture","shown":[224,168,54,0],"tap":true},{"before":"+","key":"title-source","n":2,"op":0,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,1],"tap":true},{"before":"+","key":"title-text","n":3,"op":12,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,0],"tap":true},{"before":"+","key":"title-source","n":4,"op":0,"pick":-1,"predicates":[["title-picture","=title:raw.title:110"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-source","+"],["title-export","+"],["title-hide","+"],["title-text","-"]],"screen":"title-picture","shown":[224,168,54,0],"tap":true},{"before":"+","key":"title-source","n":5,"op":0,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,0],"tap":true},{"before":"+","key":"title-hide","n":6,"op":11,"pick":-1,"predicates":[["title-picture","=title:wait:011"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","0"],["title-text","0"],["title-source","0"],["title-export","0"],["title-hide","0"]],"screen":"title-picture","shown":[],"tap":true},{"before":"+","key":"title-picture","n":7,"op":397,"pick":-1,"predicates":[["title-picture","=title:wait:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","-"],["title-source","-"],["title-export","-"],["title-hide","-"]],"screen":"title-picture","shown":[],"tap":true},{"before":"+","key":"title-picture","n":8,"op":0,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,0],"tap":true},{"before":"+","key":"title-text","n":9,"op":12,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,1],"tap":true},{"before":"+","key":"title-picture","n":10,"op":397,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:001"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","0"],["title-text","0"],["title-source","0"],["title-export","0"],["title-hide","0"]],"screen":"title-picture","shown":[147,43,184,0],"tap":true},{"before":"+","key":"title-picture","n":11,"op":397,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,1],"tap":true},{"before":"+","key":"title-text","n":12,"op":12,"pick":-1,"predicates":[["title-picture","=title:plain.plate_title:010"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,0],"tap":true},{"before":"+","key":"title-text","n":13,"op":12,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,1],"tap":true}]"#)
    }
    @MainActor func testArtwork137Launch0() throws {
        continueAfterFailure=false
        try Steps137.run(5,#"[{"before":"+","key":"start","n":1,"op":2,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-option-1","n":2,"op":20,"pick":1,"predicates":[["launch-picture","=launch1:print.plate_launch1:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[78,37,211,1],"tap":true},{"before":"+","key":"launch-option-0","n":3,"op":19,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-source","n":4,"op":0,"pick":0,"predicates":[["launch-picture","=launch0:raw.launch0:100"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,36,36,0],"tap":true},{"before":"+","key":"launch-source","n":5,"op":0,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-text","n":6,"op":25,"pick":0,"predicates":[["launch-picture","=launch0:plain.plate_launch0_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,38,0],"tap":true},{"before":"+","key":"launch-source","n":7,"op":0,"pick":0,"predicates":[["launch-picture","=launch0:raw.launch0:110"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,36,36,0],"tap":true},{"before":"+","key":"launch-source","n":8,"op":0,"pick":0,"predicates":[["launch-picture","=launch0:plain.plate_launch0_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,38,0],"tap":true},{"before":"+","key":"launch-hide","n":9,"op":24,"pick":-1,"predicates":[["launch-picture","=launch0:wait:011"],["title-picture","0"],["launch-option-0","0"],["launch-option-1","0"],["launch-option-2","0"],["launch-option-3","0"],["launch-cancel","0"],["launch-confirm","0"],["launch-text","0"],["launch-source","0"],["launch-export","0"],["launch-hide","0"]],"screen":"launch-picture","shown":[],"tap":true},{"before":"+","key":"launch-picture","n":10,"op":398,"pick":0,"predicates":[["launch-picture","=launch0:wait:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","-"],["launch-text","-"],["launch-source","-"],["launch-export","-"],["launch-hide","-"]],"screen":"launch-picture","shown":[],"tap":true},{"before":"+","key":"launch-picture","n":11,"op":0,"pick":0,"predicates":[["launch-picture","=launch0:plain.plate_launch0_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,38,0],"tap":true},{"before":"+","key":"launch-text","n":12,"op":25,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-picture","n":13,"op":398,"pick":-1,"predicates":[["launch-picture","=launch0:plain.plate_launch0_plain:001"],["title-picture","0"],["launch-option-0","0"],["launch-option-1","0"],["launch-option-2","0"],["launch-option-3","0"],["launch-cancel","0"],["launch-confirm","0"],["launch-text","0"],["launch-source","0"],["launch-export","0"],["launch-hide","0"]],"screen":"launch-picture","shown":[31,183,38,0],"tap":true},{"before":"+","key":"launch-picture","n":14,"op":398,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-source","n":15,"op":0,"pick":0,"predicates":[["launch-picture","=launch0:raw.launch0:100"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,36,36,0],"tap":true},{"before":"+","key":"launch-cancel","n":16,"op":17,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,1],"tap":true},{"before":"+","key":"start","n":17,"op":2,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-option-1","n":18,"op":20,"pick":1,"predicates":[["launch-picture","=launch1:print.plate_launch1:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[78,37,211,1],"tap":true},{"before":"+","key":"launch-option-0","n":19,"op":19,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-confirm","n":20,"op":18,"pick":-1,"predicates":[["launch-picture","0"],["launch-confirm","0"],["title-picture","0"],["next-line","=1.1.0"],["reader-menu","+"]],"screen":"next-line","shown":[],"tap":true}]"#)
    }
    @MainActor func testArtwork137Launch1() throws {
        continueAfterFailure=false
        try Steps137.run(6,#"[{"before":"+","key":"start","n":1,"op":2,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-option-1","n":2,"op":20,"pick":1,"predicates":[["launch-picture","=launch1:print.plate_launch1:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[78,37,211,1],"tap":true},{"before":"+","key":"launch-source","n":3,"op":0,"pick":1,"predicates":[["launch-picture","=launch1:raw.launch1:100"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,81,36,0],"tap":true},{"before":"+","key":"launch-source","n":4,"op":0,"pick":1,"predicates":[["launch-picture","=launch1:print.plate_launch1:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[78,37,211,1],"tap":true},{"before":"+","key":"launch-text","n":5,"op":25,"pick":1,"predicates":[["launch-picture","=launch1:plain.plate_launch1_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,90,0],"tap":true},{"before":"+","key":"launch-source","n":6,"op":0,"pick":1,"predicates":[["launch-picture","=launch1:raw.launch1:110"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,81,36,0],"tap":true},{"before":"+","key":"launch-source","n":7,"op":0,"pick":1,"predicates":[["launch-picture","=launch1:plain.plate_launch1_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,90,0],"tap":true},{"before":"+","key":"launch-hide","n":8,"op":24,"pick":-1,"predicates":[["launch-picture","=launch1:wait:011"],["title-picture","0"],["launch-option-0","0"],["launch-option-1","0"],["launch-option-2","0"],["launch-option-3","0"],["launch-cancel","0"],["launch-confirm","0"],["launch-text","0"],["launch-source","0"],["launch-export","0"],["launch-hide","0"]],"screen":"launch-picture","shown":[],"tap":true},{"before":"+","key":"launch-picture","n":9,"op":398,"pick":1,"predicates":[["launch-picture","=launch1:wait:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","-"],["launch-text","-"],["launch-source","-"],["launch-export","-"],["launch-hide","-"]],"screen":"launch-picture","shown":[],"tap":true},{"before":"+","key":"launch-picture","n":10,"op":0,"pick":1,"predicates":[["launch-picture","=launch1:plain.plate_launch1_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,90,0],"tap":true},{"before":"+","key":"launch-text","n":11,"op":25,"pick":1,"predicates":[["launch-picture","=launch1:print.plate_launch1:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[78,37,211,1],"tap":true},{"before":"+","key":"launch-picture","n":12,"op":398,"pick":-1,"predicates":[["launch-picture","=launch1:plain.plate_launch1_plain:001"],["title-picture","0"],["launch-option-0","0"],["launch-option-1","0"],["launch-option-2","0"],["launch-option-3","0"],["launch-cancel","0"],["launch-confirm","0"],["launch-text","0"],["launch-source","0"],["launch-export","0"],["launch-hide","0"]],"screen":"launch-picture","shown":[31,183,90,0],"tap":true},{"before":"+","key":"launch-picture","n":13,"op":398,"pick":1,"predicates":[["launch-picture","=launch1:print.plate_launch1:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[78,37,211,1],"tap":true},{"before":"+","key":"launch-source","n":14,"op":0,"pick":1,"predicates":[["launch-picture","=launch1:raw.launch1:100"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,81,36,0],"tap":true},{"before":"+","key":"launch-cancel","n":15,"op":17,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,1],"tap":true},{"before":"+","key":"start","n":16,"op":2,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-option-1","n":17,"op":20,"pick":1,"predicates":[["launch-picture","=launch1:print.plate_launch1:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[78,37,211,1],"tap":true},{"before":"+","key":"launch-confirm","n":18,"op":18,"pick":-1,"predicates":[["launch-picture","0"],["launch-confirm","0"],["title-picture","0"],["next-line","=1.1.1"],["reader-menu","+"]],"screen":"next-line","shown":[],"tap":true}]"#)
    }
    @MainActor func testArtwork137Launch2() throws {
        continueAfterFailure=false
        try Steps137.run(7,#"[{"before":"+","key":"start","n":1,"op":2,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-option-2","n":2,"op":21,"pick":2,"predicates":[["launch-picture","=launch2:print.plate_launch2:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[118,37,211,1],"tap":true},{"before":"+","key":"launch-source","n":3,"op":0,"pick":2,"predicates":[["launch-picture","=launch2:raw.launch2:100"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,126,36,0],"tap":true},{"before":"+","key":"launch-source","n":4,"op":0,"pick":2,"predicates":[["launch-picture","=launch2:print.plate_launch2:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[118,37,211,1],"tap":true},{"before":"+","key":"launch-text","n":5,"op":25,"pick":2,"predicates":[["launch-picture","=launch2:plain.plate_launch2_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,142,0],"tap":true},{"before":"+","key":"launch-source","n":6,"op":0,"pick":2,"predicates":[["launch-picture","=launch2:raw.launch2:110"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,126,36,0],"tap":true},{"before":"+","key":"launch-source","n":7,"op":0,"pick":2,"predicates":[["launch-picture","=launch2:plain.plate_launch2_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,142,0],"tap":true},{"before":"+","key":"launch-hide","n":8,"op":24,"pick":-1,"predicates":[["launch-picture","=launch2:wait:011"],["title-picture","0"],["launch-option-0","0"],["launch-option-1","0"],["launch-option-2","0"],["launch-option-3","0"],["launch-cancel","0"],["launch-confirm","0"],["launch-text","0"],["launch-source","0"],["launch-export","0"],["launch-hide","0"]],"screen":"launch-picture","shown":[],"tap":true},{"before":"+","key":"launch-picture","n":9,"op":398,"pick":2,"predicates":[["launch-picture","=launch2:wait:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","-"],["launch-text","-"],["launch-source","-"],["launch-export","-"],["launch-hide","-"]],"screen":"launch-picture","shown":[],"tap":true},{"before":"+","key":"launch-picture","n":10,"op":0,"pick":2,"predicates":[["launch-picture","=launch2:plain.plate_launch2_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,142,0],"tap":true},{"before":"+","key":"launch-text","n":11,"op":25,"pick":2,"predicates":[["launch-picture","=launch2:print.plate_launch2:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[118,37,211,1],"tap":true},{"before":"+","key":"launch-picture","n":12,"op":398,"pick":-1,"predicates":[["launch-picture","=launch2:plain.plate_launch2_plain:001"],["title-picture","0"],["launch-option-0","0"],["launch-option-1","0"],["launch-option-2","0"],["launch-option-3","0"],["launch-cancel","0"],["launch-confirm","0"],["launch-text","0"],["launch-source","0"],["launch-export","0"],["launch-hide","0"]],"screen":"launch-picture","shown":[31,183,142,0],"tap":true},{"before":"+","key":"launch-picture","n":13,"op":398,"pick":2,"predicates":[["launch-picture","=launch2:print.plate_launch2:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[118,37,211,1],"tap":true},{"before":"+","key":"launch-source","n":14,"op":0,"pick":2,"predicates":[["launch-picture","=launch2:raw.launch2:100"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,126,36,0],"tap":true},{"before":"+","key":"launch-cancel","n":15,"op":17,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,1],"tap":true},{"before":"+","key":"start","n":16,"op":2,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-option-2","n":17,"op":21,"pick":2,"predicates":[["launch-picture","=launch2:print.plate_launch2:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[118,37,211,1],"tap":true},{"before":"+","key":"launch-confirm","n":18,"op":18,"pick":-1,"predicates":[["launch-picture","0"],["launch-confirm","0"],["title-picture","0"],["next-line","=1.1.2"],["reader-menu","+"]],"screen":"next-line","shown":[],"tap":true}]"#)
    }
    @MainActor func testArtwork137Launch3() throws {
        continueAfterFailure=false
        try Steps137.run(8,#"[{"before":"+","key":"start","n":1,"op":2,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-option-3","n":2,"op":22,"pick":3,"predicates":[["launch-picture","=launch3:print.plate_launch3:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[158,37,211,1],"tap":true},{"before":"+","key":"launch-source","n":3,"op":0,"pick":3,"predicates":[["launch-picture","=launch3:raw.launch3:100"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,171,36,0],"tap":true},{"before":"+","key":"launch-source","n":4,"op":0,"pick":3,"predicates":[["launch-picture","=launch3:print.plate_launch3:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[158,37,211,1],"tap":true},{"before":"+","key":"launch-text","n":5,"op":25,"pick":3,"predicates":[["launch-picture","=launch3:plain.plate_launch3_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,194,0],"tap":true},{"before":"+","key":"launch-source","n":6,"op":0,"pick":3,"predicates":[["launch-picture","=launch3:raw.launch3:110"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,171,36,0],"tap":true},{"before":"+","key":"launch-source","n":7,"op":0,"pick":3,"predicates":[["launch-picture","=launch3:plain.plate_launch3_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,194,0],"tap":true},{"before":"+","key":"launch-hide","n":8,"op":24,"pick":-1,"predicates":[["launch-picture","=launch3:wait:011"],["title-picture","0"],["launch-option-0","0"],["launch-option-1","0"],["launch-option-2","0"],["launch-option-3","0"],["launch-cancel","0"],["launch-confirm","0"],["launch-text","0"],["launch-source","0"],["launch-export","0"],["launch-hide","0"]],"screen":"launch-picture","shown":[],"tap":true},{"before":"+","key":"launch-picture","n":9,"op":398,"pick":3,"predicates":[["launch-picture","=launch3:wait:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","-"],["launch-text","-"],["launch-source","-"],["launch-export","-"],["launch-hide","-"]],"screen":"launch-picture","shown":[],"tap":true},{"before":"+","key":"launch-picture","n":10,"op":0,"pick":3,"predicates":[["launch-picture","=launch3:plain.plate_launch3_plain:010"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[31,183,194,0],"tap":true},{"before":"+","key":"launch-text","n":11,"op":25,"pick":3,"predicates":[["launch-picture","=launch3:print.plate_launch3:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[158,37,211,1],"tap":true},{"before":"+","key":"launch-picture","n":12,"op":398,"pick":-1,"predicates":[["launch-picture","=launch3:plain.plate_launch3_plain:001"],["title-picture","0"],["launch-option-0","0"],["launch-option-1","0"],["launch-option-2","0"],["launch-option-3","0"],["launch-cancel","0"],["launch-confirm","0"],["launch-text","0"],["launch-source","0"],["launch-export","0"],["launch-hide","0"]],"screen":"launch-picture","shown":[31,183,194,0],"tap":true},{"before":"+","key":"launch-picture","n":13,"op":398,"pick":3,"predicates":[["launch-picture","=launch3:print.plate_launch3:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[158,37,211,1],"tap":true},{"before":"+","key":"launch-source","n":14,"op":0,"pick":3,"predicates":[["launch-picture","=launch3:raw.launch3:100"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"],["launch-text","-"]],"screen":"launch-picture","shown":[220,171,36,0],"tap":true},{"before":"+","key":"launch-cancel","n":15,"op":17,"pick":-1,"predicates":[["title-picture","=title:print.plate_title:000"],["launch-picture","0"],["launch-confirm","0"],["next-line","0"],["start","+"],["title-text","+"],["title-source","+"],["title-export","+"],["title-hide","+"]],"screen":"title-picture","shown":[147,43,184,1],"tap":true},{"before":"+","key":"start","n":16,"op":2,"pick":0,"predicates":[["launch-picture","=launch0:print.plate_launch0:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[38,37,211,1],"tap":true},{"before":"+","key":"launch-option-3","n":17,"op":22,"pick":3,"predicates":[["launch-picture","=launch3:print.plate_launch3:000"],["title-picture","0"],["launch-cancel","+"],["launch-confirm","+"],["launch-text","+"],["launch-source","+"],["launch-export","+"],["launch-hide","+"]],"screen":"launch-picture","shown":[158,37,211,1],"tap":true},{"before":"+","key":"launch-confirm","n":18,"op":18,"pick":-1,"predicates":[["launch-picture","0"],["launch-confirm","0"],["title-picture","0"],["next-line","=1.1.3"],["reader-menu","+"]],"screen":"next-line","shown":[],"tap":true}]"#)
    }
    @MainActor func testArtwork137MusicRefresh() throws {
        continueAfterFailure=false
        try Steps137.run(9,#"[{"before":"+","key":"chapters","n":1,"op":0,"pick":-1,"predicates":[["music","+"],["show-cast","+"],["music-picture","0"],["music-volume-value","0"],["music-export","0"]],"screen":"chronicle","shown":[],"tap":true},{"before":"+","key":"music","n":2,"op":181,"pick":-1,"predicates":[["music-picture","=tracks:print.plate_tracks:000"],["music","0"],["panel-done","+"],["music-volume-value","+"],["music-text","+"],["music-source","+"],["music-export","+"],["music-hide","+"]],"screen":"music-picture","shown":[114,49,207,1],"tap":true},{"before":"+","key":"music-text","n":3,"op":0,"pick":-1,"predicates":[["music-picture","=tracks:plain.plate_tracks_plain:010"],["music","0"],["panel-done","+"],["music-volume-value","+"],["music-text","+"],["music-source","+"],["music-export","+"],["music-hide","+"]],"screen":"music-picture","shown":[25,179,143,0],"tap":true},{"before":"+","key":"music-hide","n":4,"op":0,"pick":-1,"predicates":[["music-picture","=tracks:wait:011"],["music","0"],["panel-done","0"],["music-volume-value","0"],["music-text","0"],["music-source","0"],["music-export","0"],["music-hide","0"]],"screen":"music-picture","shown":[],"tap":true},{"before":"+","key":"music-picture","n":5,"op":0,"pick":-1,"predicates":[["music-picture","=tracks:wait:010"],["music","0"],["panel-done","+"],["music-volume-value","+"],["music-text","-"],["music-source","-"],["music-export","-"],["music-hide","-"]],"screen":"music-picture","shown":[],"tap":true},{"before":"+","key":"music-picture","n":6,"op":0,"pick":-1,"predicates":[["music-picture","=tracks:plain.plate_tracks_plain:010"],["music","0"],["panel-done","+"],["music-volume-value","+"],["music-text","+"],["music-source","+"],["music-export","+"],["music-hide","+"]],"screen":"music-picture","shown":[25,179,143,0],"tap":true},{"before":"+","key":"panel-done","n":7,"op":0,"pick":-1,"predicates":[["music","+"],["show-cast","+"],["music-picture","0"],["music-volume-value","0"],["music-export","0"]],"screen":"chronicle","shown":[],"tap":true}]"#)
    }
    @MainActor func testArtwork137StaffRefresh() throws {
        continueAfterFailure=false
        try Steps137.run(10,#"[{"before":"+","key":"chapters","n":1,"op":0,"pick":-1,"predicates":[["staff-messages","+"],["show-cast","+"],["staff-menu-picture","0"],["staff-item-0","0"],["staff-menu-export","0"]],"screen":"chronicle","shown":[],"tap":true},{"before":"+","key":"staff-messages","n":2,"op":187,"pick":-1,"predicates":[["staff-menu-picture","=extras:print.plate_extras:000"],["staff-messages","0"],["staff-list-back","+"],["staff-item-0","+"],["staff-menu-text","+"],["staff-menu-source","+"],["staff-menu-export","+"],["staff-menu-hide","+"]],"screen":"staff-menu-picture","shown":[42,78,194,1],"tap":true},{"before":"+","key":"staff-menu-hide","n":3,"op":0,"pick":-1,"predicates":[["staff-menu-picture","=extras:wait:001"],["staff-messages","0"],["staff-list-back","0"],["staff-item-0","0"],["staff-menu-text","0"],["staff-menu-source","0"],["staff-menu-export","0"],["staff-menu-hide","0"]],"screen":"staff-menu-picture","shown":[],"tap":true},{"before":"+","key":"staff-menu-picture","n":4,"op":0,"pick":-1,"predicates":[["staff-menu-picture","=extras:wait:000"],["staff-messages","0"],["staff-list-back","+"],["staff-item-0","+"],["staff-menu-text","-"],["staff-menu-source","-"],["staff-menu-export","-"],["staff-menu-hide","-"]],"screen":"staff-menu-picture","shown":[],"tap":true},{"before":"+","key":"staff-menu-picture","n":5,"op":0,"pick":-1,"predicates":[["staff-menu-picture","=extras:print.plate_extras:000"],["staff-messages","0"],["staff-list-back","+"],["staff-item-0","+"],["staff-menu-text","+"],["staff-menu-source","+"],["staff-menu-export","+"],["staff-menu-hide","+"]],"screen":"staff-menu-picture","shown":[42,78,194,1],"tap":true},{"before":"+","key":"staff-list-back","n":6,"op":199,"pick":-1,"predicates":[["staff-messages","+"],["show-cast","+"],["staff-menu-picture","0"],["staff-item-0","0"],["staff-menu-export","0"]],"screen":"chronicle","shown":[],"tap":true}]"#)
    }
}
#endif
