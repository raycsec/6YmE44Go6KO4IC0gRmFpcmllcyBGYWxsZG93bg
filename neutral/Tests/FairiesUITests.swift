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
        if ["home","background","pose","expression","preserved"].contains(where:{
            key.hasPrefix("portrait-"+$0+"-")
        }) { return Track(key:"portrait-grid",horizontal:false) }
        if ["portrait-option","portrait-variant"].contains(key) || key.hasPrefix("portrait-actor-") {
            return Track(key:"portrait-groups",horizontal:true)
        }
        if ["portrait-reserved","portrait-previous","portrait-next","portrait-clear"].contains(key) {
            for lane in ["portrait-paging","portrait-groups"] {
                let owner=app.scrollViews.matching(identifier:lane)
                if owner.count==1 && owner.containing(.any,identifier:key).count==1 {
                    return Track(key:lane,horizontal:true)
                }
            }
        }
        return nil
    }

    /// Look at a mounted sibling on the same lane only while the target
    /// has no usable frame. The gesture still has to reveal the exact key.
    private func initialDirection(_ key:String,_ host:XCUIElement,_ lane:String,_ window:CGRect) -> Bool? {
        let first=host.descendants(matching:.button).firstMatch
        let mounted=first.exists ? first.identifier : ""
        // On compact headers a long trailing caption may be all that is
        // visible at the far end. The ordered buttons all precede it.
        if mounted.isEmpty && lane=="portrait-groups" && window.width<525 { return false }
        func number(_ value:String,_ prefix:String) -> Int? {
            guard value.hasPrefix(prefix) else {return nil}
            return Int(value.dropFirst(prefix.count))
        }
        func rank(_ value:String) -> Int? {
            switch lane {
            case "portrait-grid":
                guard let i=key.lastIndex(of:"-") else {return nil}
                return number(value,String(key[...i]))
            case "portrait-groups":
                if value=="portrait-variant" {return 0}
                if value=="portrait-option" {return 1}
                if value=="portrait-clear" {return Int.max}
                if let i=number(value,"portrait-actor-"), i>=0, i<Int.max-2 {return i+2}
                return nil
            case "portrait-paging":
                return ["portrait-reserved","portrait-previous","portrait-next"].firstIndex(of:value)
            default:return nil
            }
        }
        guard let here=rank(mounted), let goal=rank(key), here != goal else {return nil}
        return goal>here
    }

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

    // Each read belongs to one observation only. Never retain the snapshot,
    // substitute a centre tap for isHittable, or infer success from a tap.
    private struct Mounted: Equatable {
        let frame: CGRect
        let window: CGRect
        let clip: CGRect
    }

    // Failure-only diagnostics. Neither a label nor a coordinate is a tap fallback.
    // Emit counts and equality flags, never labels or the accessibility tree.
    private func focusTrace(_ key:String, _ index:Int, _ current:XCUIElement?,
                            _ window:CGRect, _ previous:Mounted?, _ stable:CGRect?) {
        var stats=[Int](repeating:0,count:17)
        stats[0]=index
        let live=current?.frame
        if let live {
            if live==stable { stats[1] |= 1 }
            if live==previous?.frame { stats[1] |= 2 }
        }
        let laneKey=track(key)?.key
        if let frame=try? mounted(key,lane:laneKey) {
            stats[1] |= 4
            if frame==previous { stats[1] |= 8 }
            if frame.frame==live { stats[1] |= 16 }
            if frame.window==window { stats[1] |= 32 }
            if let live {
                let d=[live.minX-frame.frame.minX,live.minY-frame.frame.minY,
                       live.maxX-frame.frame.maxX,live.maxY-frame.frame.maxY]
                for (i,delta) in d.enumerated() {
                    stats[2+i] = delta.isFinite && abs(delta)<90 ? Int((delta*1000).rounded()) : -99999
                }
            }
        }
        if let laneKey, let host=lane(laneKey) {
            stats[6]=host.descendants(matching:.any).matching(identifier:key).count
            if let live,IndexMotion.inside(live,host.frame.intersection(window)) { stats[1] |= 64 }
        }
        var total=0
        @MainActor func sample(_ node:any XCUIElementSnapshot,_ depth:Int) {
            guard depth<96, total<4096 else {stats[7]=1;return}
            total+=1
            let id=node.identifier, rect=node.frame
            let same=id==key
            let preview=node.label=="预览" || node.label=="プレビュー"
            let center=rect.width>=44 && rect.height>=44 && rect.contains(CGPoint(x:window.midX,y:window.midY))
            if same { stats[8]+=1 }
            if preview { stats[9]+=1 }
            if node.elementType == .button {
                if same { stats[10]+=1 }
                if preview { stats[11]+=1 }
                if center { stats[12]+=1 }
                if center && id.isEmpty { stats[13]+=1 }
                if center && node.isEnabled {stats[14]+=1}
            }
            if center && node.elementType == .image { stats[15]+=1 }
            for child in node.children { sample(child,depth+1) }
        }
        if let root=try? app.snapshot() { sample(root,0) } else { stats[7]=1 }
        stats[16]=total
        ip1line("ROOM focus "+stats.map(String.init).joined(separator:","))
    }

    private func mounted(_ key:String, lane:String?) throws -> Mounted? {
        guard app.state == .runningForeground, let tree=try? app.snapshot() else {return nil}
        var hits=0, lanes=0, windows=0, alerts=0, owners=0, modal=0
        var keyboard=false, target:CGRect?, host:CGRect?, screen:CGRect?
        var seen=0, complete=true
        // A SwiftUI wrapper and its native scroll view may have the same id.
        // Check the typed ancestor and the window containing that id separately.
        @MainActor func visit(_ node:any XCUIElementSnapshot, _ depth:Int) -> (Bool,Bool) {
            guard complete, depth<96, seen<4096 else {complete=false;return (false,false)}
            seen+=1
            var hasTarget=false, hasOwner=false
            for child in node.children {
                let (found,owned)=visit(child,depth+1)
                hasTarget = hasTarget || found
                hasOwner = hasOwner || owned
            }
            let id=node.identifier
            switch node.elementType {
            case .keyboard: keyboard=true
            case .window:
                if hasOwner {
                    windows+=1
                    if hasTarget {screen=node.frame}
                }
            case .alert:
                alerts+=1
                if hasOwner && hasTarget {modal+=1}
            case .scrollView:
                if id==lane {
                    lanes+=1
                    if hasTarget {host=node.frame}
                }
            default: break
            }
            if id==key {
                hits+=1
                if node.isEnabled {target=node.frame}
            }
            if id==(lane ?? key) {owners+=1}
            return (hasTarget || id==key,hasOwner || id==(lane ?? key))
        }
        _=visit(tree,0)
        if hits>1 {throw Refused(why:"duplicate "+key)}
        guard complete, hits==1, owners>0, !keyboard, alerts==modal, windows==1,
              let target, let screen, IndexMotion.finite(screen),
              screen.width>=screen.height, screen.height>=44 else {return nil}
        if lane != nil && (lanes != 1 || host==nil) {return nil}
        let clip=host?.intersection(screen) ?? screen
        guard IndexMotion.inside(target,clip) else {return nil}
        return Mounted(frame:target,window:screen,clip:clip)
    }

    /// Use the mounted order for an unrealized cell. When no reliable
    /// sibling is present, retain the bounded two-direction search.
    func seek(_ key:String) throws -> Ref {
        let deadline=ProcessInfo.processInfo.systemUptime+80
        var tracker=IndexMotion.Tracker()
        var attempts=0, drags=0, absentDrags=0, seen=0
        var phase="entry"
        var direction=true
        var previousMount:Mounted?
        var previousHost:String?
        var stable:CGRect?
        repeat {
            attempts+=1
            let track=track(key)
            if track?.key != previousHost {
                tracker=IndexMotion.Tracker()
                previousMount=nil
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
            // Restrict this shortcut to visible controls. The original path
            // still handles load failures, missing cells, every drag and edge.
            // On the first backdrop tile require the full live scroll-view
            // path below. A snapshot and a live query can report different
            // pixel rounding even though two live reads are identical.
            if found, key.hasPrefix("portrait-"), key != "portrait-background-0",
               let mounted=try mounted(key,lane:track?.key), item.isHittable {
                if previousMount==mounted, item.exists, item.frame==mounted.frame,
                   let owner=WindowGate.sample(app,id), owner.frame==mounted.window {
                    return Ref(item:item,frame:mounted.frame,viewport:mounted.clip,
                               owner:owner,key:key,edge:nil,lane:track?.key)
                }
                stable=nil
                previousMount=mounted
                phase="stable"
                Interaction9.pause()
                continue
            }
            previousMount=nil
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
        let watch = ["portrait-stage","portrait-export","portrait-preview-close","portrait-hide",
                     "picture-retry","picture-pending-restore","picture-restore-controls",
                     "portrait-grid","portrait-home-0","portrait-background-0","portrait-expression-0",
                     "media-restore-controls"]
        if watch.contains(key) {
            var codes = [watch.firstIndex(of:key) ?? 99, app.state == .runningForeground ? 1 : 0,
                         app.alerts.count, app.keyboards.count]
            for id in watch {
                let q=matches(id)
                let n=q.count
                var value=0
                if n > 1 {value=4}
                else if n==1 {
                    let node=q.firstMatch
                    value=node.isEnabled ? (node.isHittable ? 3:2):1
                }
                codes.append(value)
            }
            // Numeric failure detail only. Observe the query and its own
            // window, never use a label or a coordinate as an alternate hit.
            let owned = track(key)?.key ?? key
            let hits = matches(key)
            let hitCount = hits.count
            let probe = hitCount == 1 ? hits.firstMatch : nil
            let bounds = probe?.frame ?? .zero
            let owners = app.windows.containing(.any,identifier:owned)
            let ownerCount = owners.count
            let box = ownerCount == 1 ? owners.firstMatch.frame : .zero
            func numeric(_ x:CGFloat) -> Int {
                x.isFinite && abs(x)<10000 ? Int(x.rounded()) : -10001
            }
            let names = ["entry","window","lane","hit","disabled","stable","clip","absent"]
            var extra = [names.firstIndex(of:phase) ?? 8,attempts,drags,seen,hitCount,ownerCount]
            extra.append(app.alerts.containing(.any,identifier:owned).count)
            extra.append(app.windows.containing(.any,identifier:key).count)
            extra.append(app.alerts.containing(.any,identifier:key).count)
            extra.append(app.descendants(matching:.button).matching(identifier:key).count)
            extra.append(probe?.isEnabled == true ? 1:0)
            extra.append(probe?.isHittable == true ? 1:0)
            for x in [bounds.minX,bounds.minY,bounds.width,bounds.height,box.minX,box.minY,box.width,box.height] {
                extra.append(numeric(x))
            }
            ip1line("ROOM gate "+(codes+extra).map(String.init).joined(separator:","))
            let visibleWindow=ownerCount==1 ? box : (app.windows.count==1 ? app.windows.firstMatch.frame : .zero)
            focusTrace(key,codes[0],probe,visibleWindow,previousMount,stable)
            ip1line("ROOM view "+codes.map(String.init).joined(separator:","))
        }
        var message="unavailable \(key) drags=\(drags) phase=\(phase) n=\(seen) loops=\(attempts)"
        if phase == "window", let id=previousHost {
            let alertCount=app.alerts.count
            let scoped=app.alerts.containing(.any,identifier:id).count
            let scopedTarget=app.alerts.containing(.any,identifier:key).count
            let windows=app.windows.containing(.any,identifier:id)
            let size=windows.count == 1 ? windows.firstMatch.frame.size : .zero
            let w=size.width.isFinite && (0...9999).contains(size.width) ? Int(size.width):0
            let h=size.height.isFinite && (0...9999).contains(size.height) ? Int(size.height):0
            let samples=[app.state == .runningForeground ? 1:0,app.keyboards.count,alertCount,
                         scoped,scopedTarget,windows.count,w,h]
            print("ROOM numeric "+samples.map(String.init).joined(separator:","))
        }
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

#if canImport(Darwin)
import Darwin
#endif

private func ip1line(_ value:String) {
    _ = fflush(nil)
    FileHandle.standardOutput.write(Data((value+"\n").utf8))
}

/// This fixture never invokes the photo writer. Its enabled state is checked
/// against the exact frame, with disabled states during a missing/pending load.
@MainActor private enum PortraitRun {
    typealias Refused=PortraitFocus.Refused

    private struct Change {
        var before:[String:String]=[:]
        var first:[String:String]=[:]
        var visits:[String:Int]=[:]
        @MainActor func meaning(_ item:XCUIElement,_ field:String) -> String {
            field=="label" ? item.label : (item.value as? String ?? "")
        }
        @MainActor mutating func capture(_ key:String,_ ref:PortraitFocus.Ref,_ field:String) throws {
            let was=meaning(ref.item,field)
            if was.isEmpty { throw Refused(why:"unknown value") }
            before[key]=was
            if first[key]==nil {first[key]=was}
        }
        @MainActor mutating func confirm(_ key:String,_ ref:PortraitFocus.Ref,
                                         _ field:String,_ ui:PortraitFocus) throws {
            guard let was=before[key] else { throw Refused(why:"missing baseline") }
            try ui.wait("unchanged toggle") {
                let now=meaning(ref.item,field)
                return !now.isEmpty && now != was
            }
            visits[key,default:0]+=1
            if visits[key]==2 && meaning(ref.item,field) != first[key] {
                throw Refused(why:"second toggle did not restore")
            }
        }
    }

    private static func tools(_ ui:PortraitFocus,_ box:CGRect,_ loaded:Bool) throws {
        // Compare all three controls to one image frame. Read that frame
        // again on exit so a resize cannot produce a mixed success.
        let stage=loaded ? ui.unique("portrait-stage")?.frame : nil
        guard !loaded || stage != nil else {throw Refused(why:"missing preview image")}
        var bounds=[CGRect]()
        for id in PortraitFocus.tools {
            guard let item=ui.unique(id),item.isHittable || !loaded && id=="portrait-export",
                  item.isEnabled==(loaded || id != "portrait-export") else {
                throw Refused(why:"preview tools "+id)
            }
            let frame=item.frame
            guard IndexMotion.inside(frame,box),!bounds.contains(where:{$0.intersects(frame)}) else {
                throw Refused(why:"preview bounds "+id)
            }
            if let stage, stage.intersects(frame) {
                throw Refused(why:"image overlap "+id)
            }
            bounds.append(frame)
        }
        if loaded && ui.unique("portrait-stage")?.frame != stage {
            throw Refused(why:"preview image changed")
        }
    }

    private static func verify(_ ui:PortraitFocus,_ key:String,_ check:String,
                               _ change:inout Change,_ number:Int,_ step:Int) throws {
        var gate=0
        defer {
            if check=="loaded" {
                ip1line("IX12 \(number) \(step) \(gate)")
            }
        }
        // Read the new frame after waiting for the action. Never count a
        // successful request, launch or screenshot as a completed transition.
        switch check {
        case "loaded":
            try ui.wait("not loaded") {
                ui.unique("portrait-export")?.isEnabled==true &&
                ui.absent("picture-retry") && ui.absent("picture-pending-restore")
            }
        case "concealed","edge":
            try ui.wait("residual buttons") {PortraitFocus.tools.allSatisfy(ui.absent)}
        case "pending","failed":
            try ui.wait("wrong availability") {
                ui.unique("portrait-export")?.isEnabled==false && ui.absent("portrait-stage") &&
                  (check=="failed" ? ui.unique("picture-retry") != nil : ui.absent("picture-retry"))
            }
        default:break
        }
        gate=1
        let here=try ui.seek(key)
        gate=2
        switch check {
        case "loaded","failed","pending":try tools(ui,here.owner.frame,check=="loaded")
        case "selected","unselected":
            try ui.wait("selection") { here.item.isSelected==(check=="selected") }
        case "value","label":try change.confirm(key,here,check,ui)
        case "edge":if here.edge==nil { throw Refused(why:"no margin") }
        case "concealed":break
        case "visible":
            if key=="show-cast" && !ui.absent("portrait-close") {throw Refused(why:"close left overlay")}
        default:throw Refused(why:"unknown condition")
        }
        gate=3
    }

    static func run(_ number:Int,_ retry:Bool,_ rows:[String]) throws {
        let app=XCUIApplication()
        let old=XCUIDevice.shared.orientation
        defer {
            if app.state != .notRunning { app.terminate() }
            if old.isLandscape || old.isPortrait { XCUIDevice.shared.orientation=old }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments=["-ClassicDemo","-R8Views","-SpeechLocalMandarin","NO",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launchEnvironment["PORTRAIT_ROUTE"]=retry ? "indexRetry":"indexAudit"
        app.launchEnvironment["IX12_CASE"]=String(number)
        ip1line("IP1 \(number) 0 0")
        app.launch()
        Interaction9.title(app)
        let ui=PortraitFocus(app:app)
        for id in ["chapters","show-cast"] { try ui.activate(ui.seek(id)) }
        var changes=Change()
        _=try ui.seek("portrait-home-0")
        ip1line("IP1 \(number) 0 1")
        for (index,wire) in rows.enumerated() {
            let step=index+1
            let parts=wire.split(separator:" ").map(String.init)
            guard parts.count==3 else {throw Refused(why:"invalid test")}
            let action=parts[0], key=parts[1], check=parts[2]
            if action != "-" {
                let target=try ui.seek(action)
                if check=="value" || check=="label" {
                    try changes.capture(action,target,check)
                }
                ip1line("IP1 \(number) \(step) 2")
                try ui.activate(target)
                ip1line("IP1 \(number) \(step) 3")
            }
            try verify(ui,key,check,&changes,number,step)
            ip1line("IP1 \(number) \(step) 4")
        }
        ip1line("IP1 \(number) \(rows.count) 5")
    }
}

final class IndexedPortraitTests:XCTestCase {

    @MainActor func testIndexedGroups() throws {
        continueAfterFailure=false
        try PortraitRun.run(1,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-actor-1 portrait-actor-1 selected",
            "portrait-actor-2 portrait-actor-2 selected",
            "portrait-actor-3 portrait-actor-3 selected",
            "portrait-actor-4 portrait-actor-4 selected",
            "portrait-actor-5 portrait-actor-5 selected",
            "portrait-actor-6 portrait-actor-6 selected",
            "portrait-actor-7 portrait-actor-7 selected",
            "portrait-actor-8 portrait-actor-8 selected",
            "portrait-actor-9 portrait-actor-9 selected",
            "portrait-actor-0 portrait-actor-0 selected",
            "portrait-option portrait-option value",
            "portrait-option portrait-option value",
            "portrait-variant portrait-variant label",
            "portrait-variant portrait-variant label",
            "portrait-back portrait-home-0 unselected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedPoses() throws {
        continueAfterFailure=false
        try PortraitRun.run(2,false,[
            "portrait-home-2 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-back portrait-pose-0 visible",
            "portrait-pose-1 portrait-expression-0 visible",
            "portrait-back portrait-pose-1 visible",
            "portrait-pose-2 portrait-expression-0 visible",
            "portrait-back portrait-pose-2 visible",
            "portrait-pose-3 portrait-expression-0 visible",
            "portrait-back portrait-pose-3 visible",
            "portrait-pose-4 portrait-expression-0 visible",
            "portrait-back portrait-pose-4 visible",
            "portrait-pose-5 portrait-expression-0 visible",
            "portrait-back portrait-pose-5 visible",
            "portrait-pose-6 portrait-expression-0 visible",
            "portrait-back portrait-pose-6 visible",
            "portrait-pose-7 portrait-expression-0 visible",
            "portrait-back portrait-pose-7 visible",
            "portrait-pose-8 portrait-expression-0 visible",
            "portrait-back portrait-pose-8 visible",
            "portrait-pose-9 portrait-expression-0 visible",
            "portrait-back portrait-pose-9 visible",
            "portrait-back portrait-home-2 unselected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedThreeSlots() throws {
        continueAfterFailure=false
        try PortraitRun.run(3,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-actor-1 portrait-actor-1 selected",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-expression-0 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-1 portrait-variant visible",
            "portrait-actor-2 portrait-actor-2 selected",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-expression-1 portrait-stage loaded",
            "portrait-preview-close portrait-home-1 selected",
            "portrait-home-2 portrait-variant visible",
            "portrait-actor-3 portrait-actor-3 selected",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-expression-2 portrait-stage loaded",
            "portrait-preview-close portrait-home-2 selected",
            "portrait-home-2 portrait-variant visible",
            "portrait-clear portrait-home-2 unselected",
            "portrait-home-0 portrait-variant visible",
            "portrait-clear portrait-home-0 unselected",
            "portrait-home-1 portrait-variant visible",
            "portrait-clear portrait-home-1 unselected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedHidden() throws {
        continueAfterFailure=false
        try PortraitRun.run(4,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-background-0 portrait-stage loaded",
            "portrait-hide portrait-stage concealed",
            "portrait-stage portrait-stage loaded",
            "portrait-stage portrait-home-4 visible",
            "portrait-home-4 portrait-stage loaded",
            "portrait-hide media-restore-controls edge",
            "media-restore-controls portrait-stage loaded",
            "portrait-preview-close portrait-home-4 visible",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedRetry() throws {
        continueAfterFailure=false
        try PortraitRun.run(5,true,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-background-0 picture-retry failed",
            "portrait-hide picture-restore-controls concealed",
            "picture-restore-controls picture-retry failed",
            "picture-retry portrait-hide pending",
            "portrait-hide picture-pending-restore concealed",
            "picture-pending-restore portrait-stage loaded",
            "portrait-preview-close portrait-home-4 visible",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedPageReturn() throws {
        continueAfterFailure=false
        try PortraitRun.run(6,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-previous portrait-preserved-36 visible",
            "portrait-next portrait-preserved-0 visible",
            "portrait-back portrait-expression-56 visible",
            "portrait-next portrait-expression-0 visible",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 visible",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedEmptySlot() throws {
        continueAfterFailure=false
        try PortraitRun.run(7,false,[
            "portrait-home-1 portrait-variant visible",
            "portrait-pose-1 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "portrait-expression-83 portrait-stage loaded",
            "portrait-preview-close portrait-home-1 selected",
            "portrait-home-1 portrait-variant visible",
            "portrait-pose-1 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "portrait-expression-83 portrait-stage loaded",
            "portrait-preview-close portrait-home-1 selected",
            "portrait-home-1 portrait-variant visible",
            "portrait-clear portrait-home-1 unselected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression00() throws {
        continueAfterFailure=false
        try PortraitRun.run(8,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-expression-0 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-0 selected",
            "portrait-expression-1 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-1 selected",
            "portrait-expression-2 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-2 selected",
            "portrait-expression-3 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-3 selected",
            "portrait-expression-4 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-4 selected",
            "portrait-expression-5 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-5 selected",
            "portrait-expression-6 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-6 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression07() throws {
        continueAfterFailure=false
        try PortraitRun.run(9,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-expression-7 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-7 selected",
            "portrait-expression-8 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-8 selected",
            "portrait-expression-9 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-9 selected",
            "portrait-expression-10 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-10 selected",
            "portrait-expression-11 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-11 selected",
            "portrait-expression-12 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-12 selected",
            "portrait-expression-13 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-13 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression14() throws {
        continueAfterFailure=false
        try PortraitRun.run(10,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-expression-14 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-14 selected",
            "portrait-expression-15 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-15 selected",
            "portrait-expression-16 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-16 selected",
            "portrait-expression-17 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-17 selected",
            "portrait-expression-18 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-18 selected",
            "portrait-expression-19 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-19 selected",
            "portrait-expression-20 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-20 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression21() throws {
        continueAfterFailure=false
        try PortraitRun.run(11,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-expression-21 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-21 selected",
            "portrait-expression-22 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-22 selected",
            "portrait-expression-23 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-23 selected",
            "portrait-expression-24 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-24 selected",
            "portrait-expression-25 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-25 selected",
            "portrait-expression-26 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-26 selected",
            "portrait-expression-27 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "- portrait-expression-27 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression28() throws {
        continueAfterFailure=false
        try PortraitRun.run(12,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "portrait-expression-28 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-28 selected",
            "portrait-expression-29 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-29 selected",
            "portrait-expression-30 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-30 selected",
            "portrait-expression-31 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-31 selected",
            "portrait-expression-32 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-32 selected",
            "portrait-expression-33 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-33 selected",
            "portrait-expression-34 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-34 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression35() throws {
        continueAfterFailure=false
        try PortraitRun.run(13,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "portrait-expression-35 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-35 selected",
            "portrait-expression-36 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-36 selected",
            "portrait-expression-37 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-37 selected",
            "portrait-expression-38 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-38 selected",
            "portrait-expression-39 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-39 selected",
            "portrait-expression-40 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-40 selected",
            "portrait-expression-41 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-41 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression42() throws {
        continueAfterFailure=false
        try PortraitRun.run(14,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "portrait-expression-42 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-42 selected",
            "portrait-expression-43 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-43 selected",
            "portrait-expression-44 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-44 selected",
            "portrait-expression-45 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-45 selected",
            "portrait-expression-46 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-46 selected",
            "portrait-expression-47 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-47 selected",
            "portrait-expression-48 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-48 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression49() throws {
        continueAfterFailure=false
        try PortraitRun.run(15,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "portrait-expression-49 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-49 selected",
            "portrait-expression-50 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-50 selected",
            "portrait-expression-51 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-51 selected",
            "portrait-expression-52 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-52 selected",
            "portrait-expression-53 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-53 selected",
            "portrait-expression-54 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-54 selected",
            "portrait-expression-55 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-next portrait-expression-28 visible",
            "- portrait-expression-55 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression56() throws {
        continueAfterFailure=false
        try PortraitRun.run(16,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "portrait-expression-56 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-56 selected",
            "portrait-expression-57 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-57 selected",
            "portrait-expression-58 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-58 selected",
            "portrait-expression-59 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-59 selected",
            "portrait-expression-60 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-60 selected",
            "portrait-expression-61 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-61 selected",
            "portrait-expression-62 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-62 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression63() throws {
        continueAfterFailure=false
        try PortraitRun.run(17,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "portrait-expression-63 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-63 selected",
            "portrait-expression-64 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-64 selected",
            "portrait-expression-65 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-65 selected",
            "portrait-expression-66 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-66 selected",
            "portrait-expression-67 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-67 selected",
            "portrait-expression-68 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-68 selected",
            "portrait-expression-69 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-69 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression70() throws {
        continueAfterFailure=false
        try PortraitRun.run(18,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "portrait-expression-70 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-70 selected",
            "portrait-expression-71 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-71 selected",
            "portrait-expression-72 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-72 selected",
            "portrait-expression-73 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-73 selected",
            "portrait-expression-74 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-74 selected",
            "portrait-expression-75 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-75 selected",
            "portrait-expression-76 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-76 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedExpression77() throws {
        continueAfterFailure=false
        try PortraitRun.run(19,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "portrait-expression-77 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-77 selected",
            "portrait-expression-78 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-78 selected",
            "portrait-expression-79 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-79 selected",
            "portrait-expression-80 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-80 selected",
            "portrait-expression-81 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-81 selected",
            "portrait-expression-82 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-82 selected",
            "portrait-expression-83 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-previous portrait-expression-56 visible",
            "- portrait-expression-83 selected",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedPreserved00() throws {
        continueAfterFailure=false
        try PortraitRun.run(20,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-preserved-0 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-0 selected",
            "portrait-preserved-1 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-1 selected",
            "portrait-preserved-2 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-2 selected",
            "portrait-preserved-3 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-3 selected",
            "portrait-preserved-4 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-4 selected",
            "portrait-preserved-5 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-5 selected",
            "portrait-back portrait-expression-0 visible",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedPreserved06() throws {
        continueAfterFailure=false
        try PortraitRun.run(21,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-preserved-6 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-6 selected",
            "portrait-preserved-7 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-7 selected",
            "portrait-preserved-8 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-8 selected",
            "portrait-preserved-9 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-9 selected",
            "portrait-preserved-10 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-10 selected",
            "portrait-preserved-11 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "- portrait-preserved-11 selected",
            "portrait-back portrait-expression-0 visible",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedPreserved12() throws {
        continueAfterFailure=false
        try PortraitRun.run(22,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-preserved-12 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-12 selected",
            "portrait-preserved-13 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-13 selected",
            "portrait-preserved-14 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-14 selected",
            "portrait-preserved-15 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-15 selected",
            "portrait-preserved-16 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-16 selected",
            "portrait-preserved-17 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-17 selected",
            "portrait-back portrait-expression-0 visible",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedPreserved18() throws {
        continueAfterFailure=false
        try PortraitRun.run(23,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-preserved-18 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-18 selected",
            "portrait-preserved-19 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-19 selected",
            "portrait-preserved-20 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-20 selected",
            "portrait-preserved-21 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-21 selected",
            "portrait-preserved-22 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-22 selected",
            "portrait-preserved-23 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "- portrait-preserved-23 selected",
            "portrait-back portrait-expression-0 visible",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedPreserved24() throws {
        continueAfterFailure=false
        try PortraitRun.run(24,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "portrait-preserved-24 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-24 selected",
            "portrait-preserved-25 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-25 selected",
            "portrait-preserved-26 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-26 selected",
            "portrait-preserved-27 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-27 selected",
            "portrait-preserved-28 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-28 selected",
            "portrait-preserved-29 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-29 selected",
            "portrait-back portrait-expression-0 visible",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedPreserved30() throws {
        continueAfterFailure=false
        try PortraitRun.run(25,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "portrait-preserved-30 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-30 selected",
            "portrait-preserved-31 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-31 selected",
            "portrait-preserved-32 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-32 selected",
            "portrait-preserved-33 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-33 selected",
            "portrait-preserved-34 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-34 selected",
            "portrait-preserved-35 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-next portrait-preserved-12 visible",
            "portrait-next portrait-preserved-24 visible",
            "- portrait-preserved-35 selected",
            "portrait-back portrait-expression-0 visible",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedPreserved36() throws {
        continueAfterFailure=false
        try PortraitRun.run(26,false,[
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-previous portrait-preserved-36 visible",
            "portrait-preserved-36 portrait-stage loaded",
            "portrait-preview-close portrait-home-0 selected",
            "portrait-home-0 portrait-variant visible",
            "portrait-pose-0 portrait-expression-0 visible",
            "portrait-reserved portrait-preserved-0 visible",
            "portrait-previous portrait-preserved-36 visible",
            "- portrait-preserved-36 selected",
            "portrait-back portrait-expression-0 visible",
            "portrait-back portrait-pose-0 visible",
            "portrait-back portrait-home-0 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground00() throws {
        continueAfterFailure=false
        try PortraitRun.run(27,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-background-0 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-0 selected",
            "portrait-background-1 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-1 selected",
            "portrait-background-2 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-2 selected",
            "portrait-background-3 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-3 selected",
            "portrait-background-4 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-4 selected",
            "portrait-background-5 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-5 selected",
            "portrait-background-6 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-6 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground07() throws {
        continueAfterFailure=false
        try PortraitRun.run(28,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-background-7 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-7 selected",
            "portrait-background-8 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-8 selected",
            "portrait-background-9 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-9 selected",
            "portrait-background-10 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-10 selected",
            "portrait-background-11 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-11 selected",
            "portrait-background-12 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-12 selected",
            "portrait-background-13 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-13 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground14() throws {
        continueAfterFailure=false
        try PortraitRun.run(29,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-background-14 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-14 selected",
            "portrait-background-15 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-15 selected",
            "portrait-background-16 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-16 selected",
            "portrait-background-17 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-17 selected",
            "portrait-background-18 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-18 selected",
            "portrait-background-19 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-19 selected",
            "portrait-background-20 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-20 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground21() throws {
        continueAfterFailure=false
        try PortraitRun.run(30,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-background-21 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-21 selected",
            "portrait-background-22 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-22 selected",
            "portrait-background-23 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-23 selected",
            "portrait-background-24 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "- portrait-background-24 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground25() throws {
        continueAfterFailure=false
        try PortraitRun.run(31,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "portrait-background-25 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-25 selected",
            "portrait-background-26 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-26 selected",
            "portrait-background-27 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-27 selected",
            "portrait-background-28 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-28 selected",
            "portrait-background-29 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-29 selected",
            "portrait-background-30 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-30 selected",
            "portrait-background-31 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-31 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground32() throws {
        continueAfterFailure=false
        try PortraitRun.run(32,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "portrait-background-32 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-32 selected",
            "portrait-background-33 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-33 selected",
            "portrait-background-34 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-34 selected",
            "portrait-background-35 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-35 selected",
            "portrait-background-36 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-36 selected",
            "portrait-background-37 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-37 selected",
            "portrait-background-38 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-38 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground39() throws {
        continueAfterFailure=false
        try PortraitRun.run(33,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "portrait-background-39 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-39 selected",
            "portrait-background-40 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-40 selected",
            "portrait-background-41 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-41 selected",
            "portrait-background-42 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-42 selected",
            "portrait-background-43 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-43 selected",
            "portrait-background-44 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-44 selected",
            "portrait-background-45 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-45 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground46() throws {
        continueAfterFailure=false
        try PortraitRun.run(34,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "portrait-background-46 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-46 selected",
            "portrait-background-47 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-47 selected",
            "portrait-background-48 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-48 selected",
            "portrait-background-49 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-next portrait-background-25 visible",
            "- portrait-background-49 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground50() throws {
        continueAfterFailure=false
        try PortraitRun.run(35,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "portrait-background-50 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-50 selected",
            "portrait-background-51 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-51 selected",
            "portrait-background-52 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-52 selected",
            "portrait-background-53 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-53 selected",
            "portrait-background-54 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-54 selected",
            "portrait-background-55 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-55 selected",
            "portrait-background-56 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-56 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground57() throws {
        continueAfterFailure=false
        try PortraitRun.run(36,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "portrait-background-57 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-57 selected",
            "portrait-background-58 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-58 selected",
            "portrait-background-59 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-59 selected",
            "portrait-background-60 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-60 selected",
            "portrait-background-61 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-61 selected",
            "portrait-background-62 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-62 selected",
            "portrait-background-63 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-63 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

    @MainActor func testIndexedBackground64() throws {
        continueAfterFailure=false
        try PortraitRun.run(37,false,[
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "portrait-background-64 portrait-stage loaded",
            "portrait-preview-close portrait-home-3 selected",
            "portrait-home-3 portrait-background-0 visible",
            "portrait-previous portrait-background-50 visible",
            "- portrait-background-64 selected",
            "portrait-back portrait-home-3 selected",
            "portrait-close show-cast visible"
        ])
    }

}

#endif
