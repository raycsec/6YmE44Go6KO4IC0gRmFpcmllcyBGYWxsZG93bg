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
        if key.hasPrefix("setup-group-") {return Track(key:"g137-groups",horizontal:true)}
        if key.hasPrefix("g137-item-") {return Track(key:"g137-grid",horizontal:false)}
        if key.hasPrefix("standing_type_") || key.hasPrefix("standing_hair_") || key=="standing_clear" {
            return Track(key:"g137-tools",horizontal:true)
        }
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
            case "g137-groups":return number(value,"setup-group-")
            case "g137-grid":return number(value,"g137-item-")
            case "g137-tools":
                if value.hasPrefix("standing_type_") {return 0}
                if value.hasPrefix("standing_hair_") {return 1}
                return value=="standing_clear" ? 2:nil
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

// RGB markers for a disposable neutral chart. No photo, asset or label lookup.
private enum GP137Ink {
    struct RGB:Equatable,Hashable {
        let r,g,b:Int
        init(_ r:Int,_ g:Int,_ b:Int) {self.r=r; self.g=g; self.b=b}
        func near(_ u:RGB) -> Bool {
            max(abs(r-u.r),abs(g-u.g),abs(b-u.b)) <= 12
        }
    }
    static func ink(_ name:String) -> RGB? {
        if name=="B0" {return .init(18,50,215)}
        if name=="B1" {return .init(229,207,6)}
        let fields=name.dropFirst().split(separator:"X")
        guard fields.count==2,let actor=Int(fields[0]),(0..<30).contains(actor),
              let n=Int(fields[1]),(0..<5).contains(n) else {return nil}
        if name.hasPrefix("P") {return .init(74+41*(actor%5),33+38*(actor/5),40+42*n)}
        if name.hasPrefix("F") && n<2 {return n==0 ? .init(13,231,184):.init(196,25,240)}
        return nil
    }
    static func covers(_ pixels:[UInt8],_ ink:RGB,threshold:Int)->Bool {
        guard !pixels.isEmpty,pixels.count%4==0,threshold>0 else {return false}
        var count=0
        for i in stride(from:0,to:pixels.count,by:4) {
            if pixels[i+3]>242 && ink.near(.init(Int(pixels[i]),Int(pixels[i+1]),Int(pixels[i+2]))) {
                count+=1
                if count>=threshold {return true}
            }
        }
        return false
    }
}

@MainActor private enum Steps137 {
    struct Row:Decodable {
        let n,op:Int
        let key,screen,before:String
        let tap:Bool
        let predicates:[[String]]
        let shown:[String]
    }

    static func matches(_ ui:PortraitFocus,_ key:String,_ wanted:String)->Bool {
        if wanted=="0" {return ui.absent(key)}
        guard let e=ui.unique(key) else {return false}
        if wanted=="-" {return !e.isEnabled}
        if wanted=="*" {return e.isEnabled && e.isSelected}
        if wanted.hasPrefix("=") {
            return e.label.filter { !$0.isWhitespace }==wanted.dropFirst().filter { !$0.isWhitespace }
        }
        return wanted=="+" && e.isEnabled
    }

    // Read only an isolated test element. No attachment, disk copy or camera roll access.
    static func renders(_ ui:PortraitFocus,_ key:String,_ tokens:[String],_ vacant:Bool=false)->Bool {
        guard key.hasPrefix("g137-item-") || key=="portrait-result" || key=="portrait-stage",
              let e=ui.unique(key),e.isHittable,e.frame.width>=44,e.frame.height>=44,
              let image=e.screenshot().image.cgImage,
              let cs=CGColorSpace(name:CGColorSpace.sRGB) else {return false}
        let w=112,h=84
        var pixels=[UInt8](repeating:0,count:4*w*h)
        let ok=pixels.withUnsafeMutableBytes { bytes -> Bool in
            let mode=CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let c=CGContext(data:bytes.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:4*w,
                                  space:cs,bitmapInfo:mode) else {return false}
            c.interpolationQuality = .medium
            c.draw(image,in:CGRect(x:0,y:0,width:CGFloat(w),height:CGFloat(h)))
            return true
        }
        guard ok,!tokens.isEmpty else {return false}
        for marker in tokens {
            let name=String(marker.prefix(while:{$0 != "@"}))
            let limit=vacant ? 3200 : name.hasPrefix("B") ? 80:18
            guard let ink=GP137Ink.ink(name),GP137Ink.covers(pixels,ink,threshold:limit) else {return false}
        }
        if vacant {
            for tag in ["P0X3","F0X0","F0X1"] {
                guard let ink=GP137Ink.ink(tag),!GP137Ink.covers(pixels,ink,threshold:18) else {return false}
            }
        }
        return true
    }

    static func drive(_ ui:PortraitFocus,_ row:Row,_ suite:Int) throws {
        print("GP137 \(suite) \(row.n) \(row.op) 0")
        if row.tap {
            let ref=try ui.seek(row.key)
            guard matches(ui,row.key,row.before) else {throw PortraitFocus.Refused(why:"before \(row.n)")}
            try ui.activate(ref)
        } else {
            // Do not synthesize a press on a disabled button.
            guard row.before=="-" else {throw PortraitFocus.Refused(why:"negative \(row.n)")}
            try ui.wait("disabled \(row.n)") {matches(ui,row.key,"-")}
        }
        print("GP137 \(suite) \(row.n) \(row.op) 1")
        try ui.wait("after \(row.n)") {
            row.predicates.allSatisfy { $0.count==2 && matches(ui,$0[0],$0[1]) }
        }
        if row.screen=="step0" || row.screen=="step1" {
            try ui.wait("slots \(row.n)") {
                row.shown.count==3 && row.shown.indices.allSatisfy {
                    (ui.unique("setup-position-"+String($0))?.value as? String)==row.shown[$0]
                }
            }
        } else if row.screen=="result" || row.screen=="hidden" {
            try ui.wait("scene \(row.n)") {
                renders(ui,"portrait-result",row.shown,row.shown.count==1)
            }
        } else if let marker=row.predicates.first(where:{$0[0].hasPrefix("g137-item-") && $0[1].hasPrefix("=")}) {
            try ui.wait("tile \(row.n)") {
                renders(ui,marker[0],[String(marker[1].dropFirst())])
            }
        }
        print("GP137 \(suite) \(row.n) \(row.op) 2")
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
        app.launchArguments=["-ClassicDemo","-R8Views","-SpeechLocalMandarin","NO",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launchEnvironment["PORTRAIT_ROUTE"]="guided137"
        app.launch()
        Interaction9.title(app)
        let ui=PortraitFocus(app:app)
        for id in ["chapters","show-cast"] { try ui.activate(ui.seek(id)) }
        try ui.wait("parent canvas") {renders(ui,"portrait-stage",["B0","P0X0","F0X0"])}
        try ui.activate(ui.seek("portrait-setup"))
        for r in rows {try drive(ui,r,suite)}
        try ui.wait("unchanged parent canvas") {renders(ui,"portrait-stage",["B0","P0X0","F0X0"])}
        try ui.activate(ui.seek("portrait-setup"))
        try ui.wait("new draft") {
            matches(ui,"standing_next_0","*") && (0..<3).allSatisfy {
                (ui.unique("setup-position-"+String($0))?.value as? String)=="-"
            }
        }
        try ui.activate(ui.seek("setup-close"))
        try ui.wait("back to parent") {ui.absent("setup-close") && matches(ui,"portrait-setup","+")}
        print("GP137 \(suite) 0 0 3")
    }
}

final class Guided137Tests:XCTestCase {
    @MainActor func testGuided137Groups00() throws {
        continueAfterFailure=false
        try Steps137.run(1,#"[{"before":"+","key":"setup-position-0","n":1,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"setup-group-1","n":2,"op":602,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P1X3"],["g137-counter","=1 / 2"],["setup-group-1","*"],["g137-item-1","=P1X1"]],"screen":"pose","shown":["P1X3","P1X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":3,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P1X2"]],"screen":"pose","shown":["P1X2"],"tap":true},{"before":"+","key":"setup-group-0","n":4,"op":601,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["setup-group-0","*"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":5,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P0X2"]],"screen":"pose","shown":["P0X2"],"tap":true},{"before":"*","key":"setup-group-0","n":6,"op":601,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["setup-group-0","*"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":7,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P0X2"]],"screen":"pose","shown":["P0X2"],"tap":true},{"before":"+","key":"setup-group-1","n":8,"op":602,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P1X3"],["g137-counter","=1 / 2"],["setup-group-1","*"],["g137-item-1","=P1X1"]],"screen":"pose","shown":["P1X3","P1X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":9,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P1X2"]],"screen":"pose","shown":["P1X2"],"tap":true},{"before":"*","key":"setup-group-1","n":10,"op":602,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P1X3"],["g137-counter","=1 / 2"],["setup-group-1","*"],["g137-item-1","=P1X1"]],"screen":"pose","shown":["P1X3","P1X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":11,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P1X2"]],"screen":"pose","shown":["P1X2"],"tap":true},{"before":"+","key":"setup-group-2","n":12,"op":603,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P2X3"],["g137-counter","=1 / 2"],["setup-group-2","*"],["g137-item-1","=P2X1"]],"screen":"pose","shown":["P2X3","P2X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":13,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P2X2"]],"screen":"pose","shown":["P2X2"],"tap":true},{"before":"*","key":"setup-group-2","n":14,"op":603,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P2X3"],["g137-counter","=1 / 2"],["setup-group-2","*"],["g137-item-1","=P2X1"]],"screen":"pose","shown":["P2X3","P2X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":15,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P2X2"]],"screen":"pose","shown":["P2X2"],"tap":true},{"before":"+","key":"setup-group-3","n":16,"op":604,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P3X3"],["g137-counter","=1 / 2"],["setup-group-3","*"],["g137-item-1","=P3X1"]],"screen":"pose","shown":["P3X3","P3X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":17,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P3X2"]],"screen":"pose","shown":["P3X2"],"tap":true},{"before":"*","key":"setup-group-3","n":18,"op":604,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P3X3"],["g137-counter","=1 / 2"],["setup-group-3","*"],["g137-item-1","=P3X1"]],"screen":"pose","shown":["P3X3","P3X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":19,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P3X2"]],"screen":"pose","shown":["P3X2"],"tap":true},{"before":"+","key":"setup-group-4","n":20,"op":605,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P4X3"],["g137-counter","=1 / 2"],["setup-group-4","*"],["g137-item-1","=P4X1"]],"screen":"pose","shown":["P4X3","P4X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":21,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P4X2"]],"screen":"pose","shown":["P4X2"],"tap":true},{"before":"*","key":"setup-group-4","n":22,"op":605,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P4X3"],["g137-counter","=1 / 2"],["setup-group-4","*"],["g137-item-1","=P4X1"]],"screen":"pose","shown":["P4X3","P4X1"],"tap":true},{"before":"=P4X3","key":"g137-item-0","n":23,"op":0,"predicates":[["setup-position-0","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["P4X3","-","-"],"tap":true},{"before":"+","key":"setup-position-0","n":24,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P4X3"],["g137-counter","=1 / 2"],["g137-item-1","=P4X1"]],"screen":"pose","shown":["P4X3","P4X1"],"tap":true},{"before":"+","key":"setup-close","n":25,"op":275,"predicates":[["g137-counter","0"],["setup-position-0","+"]],"screen":"step0","shown":["P4X3","-","-"],"tap":true},{"before":"+","key":"setup-close","n":26,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
    @MainActor func testGuided137Groups05() throws {
        continueAfterFailure=false
        try Steps137.run(2,#"[{"before":"+","key":"setup-position-0","n":1,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":2,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P0X2"]],"screen":"pose","shown":["P0X2"],"tap":true},{"before":"+","key":"setup-group-5","n":3,"op":606,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P5X3"],["g137-counter","=1 / 2"],["setup-group-5","*"],["g137-item-1","=P5X1"]],"screen":"pose","shown":["P5X3","P5X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":4,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P5X2"]],"screen":"pose","shown":["P5X2"],"tap":true},{"before":"*","key":"setup-group-5","n":5,"op":606,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P5X3"],["g137-counter","=1 / 2"],["setup-group-5","*"],["g137-item-1","=P5X1"]],"screen":"pose","shown":["P5X3","P5X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":6,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P5X2"]],"screen":"pose","shown":["P5X2"],"tap":true},{"before":"+","key":"setup-group-6","n":7,"op":607,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P6X3"],["g137-counter","=1 / 2"],["setup-group-6","*"],["g137-item-1","=P6X1"]],"screen":"pose","shown":["P6X3","P6X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":8,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P6X2"]],"screen":"pose","shown":["P6X2"],"tap":true},{"before":"*","key":"setup-group-6","n":9,"op":607,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P6X3"],["g137-counter","=1 / 2"],["setup-group-6","*"],["g137-item-1","=P6X1"]],"screen":"pose","shown":["P6X3","P6X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":10,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P6X2"]],"screen":"pose","shown":["P6X2"],"tap":true},{"before":"+","key":"setup-group-7","n":11,"op":608,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P7X3"],["g137-counter","=1 / 2"],["setup-group-7","*"],["g137-item-1","=P7X1"]],"screen":"pose","shown":["P7X3","P7X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":12,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P7X2"]],"screen":"pose","shown":["P7X2"],"tap":true},{"before":"*","key":"setup-group-7","n":13,"op":608,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P7X3"],["g137-counter","=1 / 2"],["setup-group-7","*"],["g137-item-1","=P7X1"]],"screen":"pose","shown":["P7X3","P7X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":14,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P7X2"]],"screen":"pose","shown":["P7X2"],"tap":true},{"before":"+","key":"setup-group-8","n":15,"op":609,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P8X3"],["g137-counter","=1 / 2"],["setup-group-8","*"],["g137-item-1","=P8X1"]],"screen":"pose","shown":["P8X3","P8X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":16,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P8X2"]],"screen":"pose","shown":["P8X2"],"tap":true},{"before":"*","key":"setup-group-8","n":17,"op":609,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P8X3"],["g137-counter","=1 / 2"],["setup-group-8","*"],["g137-item-1","=P8X1"]],"screen":"pose","shown":["P8X3","P8X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":18,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P8X2"]],"screen":"pose","shown":["P8X2"],"tap":true},{"before":"+","key":"setup-group-9","n":19,"op":610,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P9X3"],["g137-counter","=1 / 2"],["setup-group-9","*"],["g137-item-1","=P9X1"]],"screen":"pose","shown":["P9X3","P9X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":20,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P9X2"]],"screen":"pose","shown":["P9X2"],"tap":true},{"before":"*","key":"setup-group-9","n":21,"op":610,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P9X3"],["g137-counter","=1 / 2"],["setup-group-9","*"],["g137-item-1","=P9X1"]],"screen":"pose","shown":["P9X3","P9X1"],"tap":true},{"before":"=P9X3","key":"g137-item-0","n":22,"op":0,"predicates":[["setup-position-0","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["P9X3","-","-"],"tap":true},{"before":"+","key":"setup-position-0","n":23,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P9X3"],["g137-counter","=1 / 2"],["g137-item-1","=P9X1"]],"screen":"pose","shown":["P9X3","P9X1"],"tap":true},{"before":"+","key":"setup-close","n":24,"op":275,"predicates":[["g137-counter","0"],["setup-position-0","+"]],"screen":"step0","shown":["P9X3","-","-"],"tap":true},{"before":"+","key":"setup-close","n":25,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
    @MainActor func testGuided137Groups10() throws {
        continueAfterFailure=false
        try Steps137.run(3,#"[{"before":"+","key":"setup-position-0","n":1,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":2,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P0X2"]],"screen":"pose","shown":["P0X2"],"tap":true},{"before":"+","key":"setup-group-10","n":3,"op":611,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P10X3"],["g137-counter","=1 / 2"],["setup-group-10","*"],["g137-item-1","=P10X1"]],"screen":"pose","shown":["P10X3","P10X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":4,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P10X2"]],"screen":"pose","shown":["P10X2"],"tap":true},{"before":"*","key":"setup-group-10","n":5,"op":611,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P10X3"],["g137-counter","=1 / 2"],["setup-group-10","*"],["g137-item-1","=P10X1"]],"screen":"pose","shown":["P10X3","P10X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":6,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P10X2"]],"screen":"pose","shown":["P10X2"],"tap":true},{"before":"+","key":"setup-group-11","n":7,"op":612,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P11X3"],["g137-counter","=1 / 2"],["setup-group-11","*"],["g137-item-1","=P11X1"]],"screen":"pose","shown":["P11X3","P11X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":8,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P11X2"]],"screen":"pose","shown":["P11X2"],"tap":true},{"before":"*","key":"setup-group-11","n":9,"op":612,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P11X3"],["g137-counter","=1 / 2"],["setup-group-11","*"],["g137-item-1","=P11X1"]],"screen":"pose","shown":["P11X3","P11X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":10,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P11X2"]],"screen":"pose","shown":["P11X2"],"tap":true},{"before":"+","key":"setup-group-12","n":11,"op":613,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P12X3"],["g137-counter","=1 / 2"],["setup-group-12","*"],["g137-item-1","=P12X1"]],"screen":"pose","shown":["P12X3","P12X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":12,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P12X2"]],"screen":"pose","shown":["P12X2"],"tap":true},{"before":"*","key":"setup-group-12","n":13,"op":613,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P12X3"],["g137-counter","=1 / 2"],["setup-group-12","*"],["g137-item-1","=P12X1"]],"screen":"pose","shown":["P12X3","P12X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":14,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P12X2"]],"screen":"pose","shown":["P12X2"],"tap":true},{"before":"+","key":"setup-group-13","n":15,"op":614,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P13X3"],["g137-counter","=1 / 2"],["setup-group-13","*"],["g137-item-1","=P13X1"]],"screen":"pose","shown":["P13X3","P13X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":16,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P13X2"]],"screen":"pose","shown":["P13X2"],"tap":true},{"before":"*","key":"setup-group-13","n":17,"op":614,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P13X3"],["g137-counter","=1 / 2"],["setup-group-13","*"],["g137-item-1","=P13X1"]],"screen":"pose","shown":["P13X3","P13X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":18,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P13X2"]],"screen":"pose","shown":["P13X2"],"tap":true},{"before":"+","key":"setup-group-14","n":19,"op":615,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P14X3"],["g137-counter","=1 / 2"],["setup-group-14","*"],["g137-item-1","=P14X1"]],"screen":"pose","shown":["P14X3","P14X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":20,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P14X2"]],"screen":"pose","shown":["P14X2"],"tap":true},{"before":"*","key":"setup-group-14","n":21,"op":615,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P14X3"],["g137-counter","=1 / 2"],["setup-group-14","*"],["g137-item-1","=P14X1"]],"screen":"pose","shown":["P14X3","P14X1"],"tap":true},{"before":"=P14X3","key":"g137-item-0","n":22,"op":0,"predicates":[["setup-position-0","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["P14X3","-","-"],"tap":true},{"before":"+","key":"setup-position-0","n":23,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P14X3"],["g137-counter","=1 / 2"],["g137-item-1","=P14X1"]],"screen":"pose","shown":["P14X3","P14X1"],"tap":true},{"before":"+","key":"setup-close","n":24,"op":275,"predicates":[["g137-counter","0"],["setup-position-0","+"]],"screen":"step0","shown":["P14X3","-","-"],"tap":true},{"before":"+","key":"setup-close","n":25,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
    @MainActor func testGuided137Groups15() throws {
        continueAfterFailure=false
        try Steps137.run(4,#"[{"before":"+","key":"setup-position-0","n":1,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":2,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P0X2"]],"screen":"pose","shown":["P0X2"],"tap":true},{"before":"+","key":"setup-group-15","n":3,"op":616,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P15X3"],["g137-counter","=1 / 2"],["setup-group-15","*"],["g137-item-1","=P15X1"]],"screen":"pose","shown":["P15X3","P15X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":4,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P15X2"]],"screen":"pose","shown":["P15X2"],"tap":true},{"before":"*","key":"setup-group-15","n":5,"op":616,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P15X3"],["g137-counter","=1 / 2"],["setup-group-15","*"],["g137-item-1","=P15X1"]],"screen":"pose","shown":["P15X3","P15X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":6,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P15X2"]],"screen":"pose","shown":["P15X2"],"tap":true},{"before":"+","key":"setup-group-16","n":7,"op":617,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P16X3"],["g137-counter","=1 / 2"],["setup-group-16","*"],["g137-item-1","=P16X1"]],"screen":"pose","shown":["P16X3","P16X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":8,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P16X2"]],"screen":"pose","shown":["P16X2"],"tap":true},{"before":"*","key":"setup-group-16","n":9,"op":617,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P16X3"],["g137-counter","=1 / 2"],["setup-group-16","*"],["g137-item-1","=P16X1"]],"screen":"pose","shown":["P16X3","P16X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":10,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P16X2"]],"screen":"pose","shown":["P16X2"],"tap":true},{"before":"+","key":"setup-group-17","n":11,"op":618,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P17X3"],["g137-counter","=1 / 2"],["setup-group-17","*"],["g137-item-1","=P17X1"]],"screen":"pose","shown":["P17X3","P17X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":12,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P17X2"]],"screen":"pose","shown":["P17X2"],"tap":true},{"before":"*","key":"setup-group-17","n":13,"op":618,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P17X3"],["g137-counter","=1 / 2"],["setup-group-17","*"],["g137-item-1","=P17X1"]],"screen":"pose","shown":["P17X3","P17X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":14,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P17X2"]],"screen":"pose","shown":["P17X2"],"tap":true},{"before":"+","key":"setup-group-18","n":15,"op":619,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P18X3"],["g137-counter","=1 / 2"],["setup-group-18","*"],["g137-item-1","=P18X1"]],"screen":"pose","shown":["P18X3","P18X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":16,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P18X2"]],"screen":"pose","shown":["P18X2"],"tap":true},{"before":"*","key":"setup-group-18","n":17,"op":619,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P18X3"],["g137-counter","=1 / 2"],["setup-group-18","*"],["g137-item-1","=P18X1"]],"screen":"pose","shown":["P18X3","P18X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":18,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P18X2"]],"screen":"pose","shown":["P18X2"],"tap":true},{"before":"+","key":"setup-group-19","n":19,"op":620,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P19X3"],["g137-counter","=1 / 2"],["setup-group-19","*"],["g137-item-1","=P19X1"]],"screen":"pose","shown":["P19X3","P19X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":20,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P19X2"]],"screen":"pose","shown":["P19X2"],"tap":true},{"before":"*","key":"setup-group-19","n":21,"op":620,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P19X3"],["g137-counter","=1 / 2"],["setup-group-19","*"],["g137-item-1","=P19X1"]],"screen":"pose","shown":["P19X3","P19X1"],"tap":true},{"before":"=P19X3","key":"g137-item-0","n":22,"op":0,"predicates":[["setup-position-0","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["P19X3","-","-"],"tap":true},{"before":"+","key":"setup-position-0","n":23,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P19X3"],["g137-counter","=1 / 2"],["g137-item-1","=P19X1"]],"screen":"pose","shown":["P19X3","P19X1"],"tap":true},{"before":"+","key":"setup-close","n":24,"op":275,"predicates":[["g137-counter","0"],["setup-position-0","+"]],"screen":"step0","shown":["P19X3","-","-"],"tap":true},{"before":"+","key":"setup-close","n":25,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
    @MainActor func testGuided137Groups20() throws {
        continueAfterFailure=false
        try Steps137.run(5,#"[{"before":"+","key":"setup-position-0","n":1,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":2,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P0X2"]],"screen":"pose","shown":["P0X2"],"tap":true},{"before":"+","key":"setup-group-20","n":3,"op":621,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P20X3"],["g137-counter","=1 / 2"],["setup-group-20","*"],["g137-item-1","=P20X1"]],"screen":"pose","shown":["P20X3","P20X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":4,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P20X2"]],"screen":"pose","shown":["P20X2"],"tap":true},{"before":"*","key":"setup-group-20","n":5,"op":621,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P20X3"],["g137-counter","=1 / 2"],["setup-group-20","*"],["g137-item-1","=P20X1"]],"screen":"pose","shown":["P20X3","P20X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":6,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P20X2"]],"screen":"pose","shown":["P20X2"],"tap":true},{"before":"+","key":"setup-group-21","n":7,"op":622,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P21X3"],["g137-counter","=1 / 2"],["setup-group-21","*"],["g137-item-1","=P21X1"]],"screen":"pose","shown":["P21X3","P21X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":8,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P21X2"]],"screen":"pose","shown":["P21X2"],"tap":true},{"before":"*","key":"setup-group-21","n":9,"op":622,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P21X3"],["g137-counter","=1 / 2"],["setup-group-21","*"],["g137-item-1","=P21X1"]],"screen":"pose","shown":["P21X3","P21X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":10,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P21X2"]],"screen":"pose","shown":["P21X2"],"tap":true},{"before":"+","key":"setup-group-22","n":11,"op":623,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P22X3"],["g137-counter","=1 / 2"],["setup-group-22","*"],["g137-item-1","=P22X1"]],"screen":"pose","shown":["P22X3","P22X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":12,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P22X2"]],"screen":"pose","shown":["P22X2"],"tap":true},{"before":"*","key":"setup-group-22","n":13,"op":623,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P22X3"],["g137-counter","=1 / 2"],["setup-group-22","*"],["g137-item-1","=P22X1"]],"screen":"pose","shown":["P22X3","P22X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":14,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P22X2"]],"screen":"pose","shown":["P22X2"],"tap":true},{"before":"+","key":"setup-group-23","n":15,"op":624,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P23X3"],["g137-counter","=1 / 2"],["setup-group-23","*"],["g137-item-1","=P23X1"]],"screen":"pose","shown":["P23X3","P23X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":16,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P23X2"]],"screen":"pose","shown":["P23X2"],"tap":true},{"before":"*","key":"setup-group-23","n":17,"op":624,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P23X3"],["g137-counter","=1 / 2"],["setup-group-23","*"],["g137-item-1","=P23X1"]],"screen":"pose","shown":["P23X3","P23X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":18,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P23X2"]],"screen":"pose","shown":["P23X2"],"tap":true},{"before":"+","key":"setup-group-24","n":19,"op":625,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P24X3"],["g137-counter","=1 / 2"],["setup-group-24","*"],["g137-item-1","=P24X1"]],"screen":"pose","shown":["P24X3","P24X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":20,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P24X2"]],"screen":"pose","shown":["P24X2"],"tap":true},{"before":"*","key":"setup-group-24","n":21,"op":625,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P24X3"],["g137-counter","=1 / 2"],["setup-group-24","*"],["g137-item-1","=P24X1"]],"screen":"pose","shown":["P24X3","P24X1"],"tap":true},{"before":"=P24X3","key":"g137-item-0","n":22,"op":0,"predicates":[["setup-position-0","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["P24X3","-","-"],"tap":true},{"before":"+","key":"setup-position-0","n":23,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P24X3"],["g137-counter","=1 / 2"],["g137-item-1","=P24X1"]],"screen":"pose","shown":["P24X3","P24X1"],"tap":true},{"before":"+","key":"setup-close","n":24,"op":275,"predicates":[["g137-counter","0"],["setup-position-0","+"]],"screen":"step0","shown":["P24X3","-","-"],"tap":true},{"before":"+","key":"setup-close","n":25,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
    @MainActor func testGuided137Groups25() throws {
        continueAfterFailure=false
        try Steps137.run(6,#"[{"before":"+","key":"setup-position-0","n":1,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":2,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P0X2"]],"screen":"pose","shown":["P0X2"],"tap":true},{"before":"+","key":"setup-group-25","n":3,"op":643,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P25X3"],["g137-counter","=1 / 2"],["setup-group-25","*"],["g137-item-1","=P25X1"]],"screen":"pose","shown":["P25X3","P25X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":4,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P25X2"]],"screen":"pose","shown":["P25X2"],"tap":true},{"before":"*","key":"setup-group-25","n":5,"op":643,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P25X3"],["g137-counter","=1 / 2"],["setup-group-25","*"],["g137-item-1","=P25X1"]],"screen":"pose","shown":["P25X3","P25X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":6,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P25X2"]],"screen":"pose","shown":["P25X2"],"tap":true},{"before":"+","key":"setup-group-26","n":7,"op":644,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P26X3"],["g137-counter","=1 / 2"],["setup-group-26","*"],["g137-item-1","=P26X1"]],"screen":"pose","shown":["P26X3","P26X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":8,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P26X2"]],"screen":"pose","shown":["P26X2"],"tap":true},{"before":"*","key":"setup-group-26","n":9,"op":644,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P26X3"],["g137-counter","=1 / 2"],["setup-group-26","*"],["g137-item-1","=P26X1"]],"screen":"pose","shown":["P26X3","P26X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":10,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P26X2"]],"screen":"pose","shown":["P26X2"],"tap":true},{"before":"+","key":"setup-group-27","n":11,"op":645,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P27X3"],["g137-counter","=1 / 2"],["setup-group-27","*"],["g137-item-1","=P27X1"]],"screen":"pose","shown":["P27X3","P27X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":12,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P27X2"]],"screen":"pose","shown":["P27X2"],"tap":true},{"before":"*","key":"setup-group-27","n":13,"op":645,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P27X3"],["g137-counter","=1 / 2"],["setup-group-27","*"],["g137-item-1","=P27X1"]],"screen":"pose","shown":["P27X3","P27X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":14,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P27X2"]],"screen":"pose","shown":["P27X2"],"tap":true},{"before":"+","key":"setup-group-28","n":15,"op":646,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P28X3"],["g137-counter","=1 / 2"],["setup-group-28","*"],["g137-item-1","=P28X1"]],"screen":"pose","shown":["P28X3","P28X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":16,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P28X2"]],"screen":"pose","shown":["P28X2"],"tap":true},{"before":"*","key":"setup-group-28","n":17,"op":646,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P28X3"],["g137-counter","=1 / 2"],["setup-group-28","*"],["g137-item-1","=P28X1"]],"screen":"pose","shown":["P28X3","P28X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":18,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P28X2"]],"screen":"pose","shown":["P28X2"],"tap":true},{"before":"+","key":"setup-group-29","n":19,"op":647,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P29X3"],["g137-counter","=1 / 2"],["setup-group-29","*"],["g137-item-1","=P29X1"]],"screen":"pose","shown":["P29X3","P29X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":20,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P29X2"]],"screen":"pose","shown":["P29X2"],"tap":true},{"before":"*","key":"setup-group-29","n":21,"op":647,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P29X3"],["g137-counter","=1 / 2"],["setup-group-29","*"],["g137-item-1","=P29X1"]],"screen":"pose","shown":["P29X3","P29X1"],"tap":true},{"before":"+","key":"standing_type_normal","n":22,"op":638,"predicates":[["standing_type_normal","0"],["standing_type_large","*"],["standing_poseLeft","-"],["standing_poseRight","-"],["g137-item-0","0"],["g137-counter","=0 / 0"]],"screen":"pose","shown":[],"tap":true},{"before":"-","key":"standing_poseLeft","n":23,"op":626,"predicates":[["standing_poseLeft","-"]],"screen":"pose","shown":[],"tap":false},{"before":"-","key":"standing_poseRight","n":24,"op":627,"predicates":[["standing_poseRight","-"]],"screen":"pose","shown":[],"tap":false},{"before":"*","key":"standing_type_large","n":25,"op":639,"predicates":[["standing_type_large","0"],["standing_type_normal","+"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P29X3"],["g137-counter","=1 / 2"],["g137-item-1","=P29X1"]],"screen":"pose","shown":["P29X3","P29X1"],"tap":true},{"before":"=P29X3","key":"g137-item-0","n":26,"op":0,"predicates":[["setup-position-0","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["P29X3","-","-"],"tap":true},{"before":"+","key":"setup-position-0","n":27,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P29X3"],["g137-counter","=1 / 2"],["g137-item-1","=P29X1"]],"screen":"pose","shown":["P29X3","P29X1"],"tap":true},{"before":"+","key":"setup-close","n":28,"op":275,"predicates":[["g137-counter","0"],["setup-position-0","+"]],"screen":"step0","shown":["P29X3","-","-"],"tap":true},{"before":"+","key":"setup-close","n":29,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
    @MainActor func testGuided137Options() throws {
        continueAfterFailure=false
        try Steps137.run(7,#"[{"before":"+","key":"setup-position-1","n":1,"op":279,"predicates":[["setup-position-1","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"-","key":"standing_poseLeft","n":2,"op":626,"predicates":[["standing_poseLeft","-"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":false},{"before":"+","key":"standing_poseRight","n":3,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P0X2"]],"screen":"pose","shown":["P0X2"],"tap":true},{"before":"-","key":"standing_poseRight","n":4,"op":627,"predicates":[["standing_poseRight","-"]],"screen":"pose","shown":["P0X2"],"tap":false},{"before":"+","key":"standing_poseLeft","n":5,"op":626,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-counter","=1 / 2"],["g137-item-0","=P0X3"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"*","key":"standing_hair_on","n":6,"op":640,"predicates":[["standing_hair_on","0"],["standing_hair_off","+"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X0"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X0","P0X1"],"tap":true},{"before":"+","key":"standing_hair_off","n":7,"op":641,"predicates":[["standing_hair_off","0"],["standing_hair_on","*"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":8,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P0X2"]],"screen":"pose","shown":["P0X2"],"tap":true},{"before":"+","key":"standing_type_normal","n":9,"op":638,"predicates":[["standing_type_normal","0"],["standing_type_large","*"],["standing_poseLeft","-"],["standing_poseRight","-"],["g137-item-0","=P0X4"],["g137-counter","=1 / 1"]],"screen":"pose","shown":["P0X4"],"tap":true},{"before":"-","key":"standing_poseRight","n":10,"op":627,"predicates":[["standing_poseRight","-"]],"screen":"pose","shown":["P0X4"],"tap":false},{"before":"*","key":"standing_type_large","n":11,"op":639,"predicates":[["standing_type_large","0"],["standing_type_normal","+"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"*","key":"standing_hair_on","n":12,"op":640,"predicates":[["standing_hair_on","0"],["standing_hair_off","+"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X0"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X0","P0X1"],"tap":true},{"before":"=P0X0","key":"g137-item-0","n":13,"op":0,"predicates":[["setup-position-1","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["-","P0X0","-"],"tap":true},{"before":"+","key":"setup-position-1","n":14,"op":279,"predicates":[["setup-position-1","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X0"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X0","P0X1"],"tap":true},{"before":"+","key":"standing_hair_off","n":15,"op":641,"predicates":[["standing_hair_off","0"],["standing_hair_on","*"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"setup-close","n":16,"op":275,"predicates":[["g137-counter","0"],["setup-position-1","+"]],"screen":"step0","shown":["-","P0X0","-"],"tap":true},{"before":"+","key":"setup-position-1","n":17,"op":279,"predicates":[["setup-position-1","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"standing_type_normal","n":18,"op":638,"predicates":[["standing_type_normal","0"],["standing_type_large","*"],["standing_poseLeft","-"],["standing_poseRight","-"],["g137-item-0","=P0X4"],["g137-counter","=1 / 1"]],"screen":"pose","shown":["P0X4"],"tap":true},{"before":"=P0X4","key":"g137-item-0","n":19,"op":0,"predicates":[["setup-position-1","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["-","P0X4","-"],"tap":true},{"before":"+","key":"setup-close","n":20,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
    @MainActor func testGuided137Positions() throws {
        continueAfterFailure=false
        try Steps137.run(8,#"[{"before":"+","key":"setup-position-0","n":1,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"=P0X3","key":"g137-item-0","n":2,"op":0,"predicates":[["setup-position-0","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["P0X3","-","-"],"tap":true},{"before":"+","key":"setup-position-1","n":3,"op":279,"predicates":[["setup-position-1","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"setup-group-1","n":4,"op":602,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P1X3"],["g137-counter","=1 / 2"],["setup-group-1","*"],["g137-item-1","=P1X1"]],"screen":"pose","shown":["P1X3","P1X1"],"tap":true},{"before":"=P1X1","key":"g137-item-1","n":5,"op":0,"predicates":[["setup-position-1","+"],["standing_next_0","*"],["g137-item-1","0"]],"screen":"step0","shown":["P0X3","P1X1","-"],"tap":true},{"before":"+","key":"setup-position-2","n":6,"op":280,"predicates":[["setup-position-2","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P1X3"],["g137-counter","=1 / 2"],["g137-item-1","=P1X1"]],"screen":"pose","shown":["P1X3","P1X1"],"tap":true},{"before":"+","key":"setup-group-2","n":7,"op":603,"predicates":[["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P2X3"],["g137-counter","=1 / 2"],["setup-group-2","*"],["g137-item-1","=P2X1"]],"screen":"pose","shown":["P2X3","P2X1"],"tap":true},{"before":"+","key":"standing_poseRight","n":8,"op":627,"predicates":[["standing_poseRight","-"],["standing_poseLeft","+"],["g137-counter","=2 / 2"],["g137-item-2","=P2X2"]],"screen":"pose","shown":["P2X2"],"tap":true},{"before":"=P2X2","key":"g137-item-2","n":9,"op":0,"predicates":[["setup-position-2","+"],["standing_next_0","*"],["g137-item-2","0"]],"screen":"step0","shown":["P0X3","P1X1","P2X2"],"tap":true},{"before":"+","key":"setup-position-1","n":10,"op":279,"predicates":[["setup-position-1","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P2X3"],["g137-counter","=1 / 2"],["g137-item-1","=P2X1"]],"screen":"pose","shown":["P2X3","P2X1"],"tap":true},{"before":"+","key":"standing_clear","n":11,"op":642,"predicates":[["setup-position-1","+"],["standing_next_0","*"],["standing_clear","0"]],"screen":"step0","shown":["P0X3","-","P2X2"],"tap":true},{"before":"*","key":"standing_next_0","n":12,"op":632,"predicates":[["standing_next_1","-"],["setup-position-0","+"],["setup-position-1","-"],["setup-position-2","+"],["standing_next_0","0"]],"screen":"step1","shown":["P0X3","-","P2X2"],"tap":true},{"before":"-","key":"setup-position-1","n":13,"op":279,"predicates":[["setup-position-1","-"]],"screen":"step1","shown":["P0X3","-","P2X2"],"tap":false},{"before":"-","key":"standing_next_1","n":14,"op":634,"predicates":[["standing_next_1","-"]],"screen":"step1","shown":["P0X3","-","P2X2"],"tap":false},{"before":"+","key":"setup-position-0","n":15,"op":278,"predicates":[["setup-position-0","0"],["g137-item-1","=F0X1"],["standing_expressionLeft","-"],["standing_expressionRight","+"]],"screen":"expression","shown":["F0X1"],"tap":true},{"before":"=F0X1","key":"g137-item-1","n":16,"op":0,"predicates":[["setup-position-0","+"],["standing_next_1","-"],["g137-item-1","0"]],"screen":"step1","shown":["P0X3.F0X1","-","P2X2"],"tap":true},{"before":"-","key":"standing_next_1","n":17,"op":634,"predicates":[["standing_next_1","-"]],"screen":"step1","shown":["P0X3.F0X1","-","P2X2"],"tap":false},{"before":"+","key":"setup-position-2","n":18,"op":280,"predicates":[["setup-position-2","0"],["g137-item-1","=F2X1"],["standing_expressionLeft","-"],["standing_expressionRight","+"]],"screen":"expression","shown":["F2X1"],"tap":true},{"before":"=F2X1","key":"g137-item-1","n":19,"op":0,"predicates":[["setup-position-2","+"],["standing_next_1","*"],["g137-item-1","0"]],"screen":"step1","shown":["P0X3.F0X1","-","P2X2.F2X1"],"tap":true},{"before":"*","key":"standing_next_1","n":20,"op":634,"predicates":[["setup-background","+"],["standing_next_2","-"],["standing_next_1","0"]],"screen":"step2","shown":["-"],"tap":true},{"before":"+","key":"standing_back_1","n":21,"op":635,"predicates":[["standing_next_1","*"],["setup-position-0","+"],["setup-position-1","-"],["setup-position-2","+"],["standing_back_1","0"]],"screen":"step1","shown":["P0X3.F0X1","-","P2X2.F2X1"],"tap":true},{"before":"+","key":"standing_back_0","n":22,"op":633,"predicates":[["standing_next_0","*"],["standing_back_0","0"]],"screen":"step0","shown":["P0X3.F0X1","-","P2X2.F2X1"],"tap":true},{"before":"+","key":"setup-position-1","n":23,"op":279,"predicates":[["setup-position-1","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P2X3"],["g137-counter","=1 / 2"],["g137-item-1","=P2X1"]],"screen":"pose","shown":["P2X3","P2X1"],"tap":true},{"before":"=P2X3","key":"g137-item-0","n":24,"op":0,"predicates":[["setup-position-1","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["P0X3.F0X1","P2X3","P2X2.F2X1"],"tap":true},{"before":"*","key":"standing_next_0","n":25,"op":632,"predicates":[["standing_next_1","-"],["setup-position-0","+"],["setup-position-1","+"],["setup-position-2","+"],["standing_next_0","0"]],"screen":"step1","shown":["P0X3.F0X1","P2X3","P2X2.F2X1"],"tap":true},{"before":"-","key":"standing_next_1","n":26,"op":634,"predicates":[["standing_next_1","-"]],"screen":"step1","shown":["P0X3.F0X1","P2X3","P2X2.F2X1"],"tap":false},{"before":"+","key":"setup-position-1","n":27,"op":279,"predicates":[["setup-position-1","0"],["g137-item-1","=F2X1"],["standing_expressionLeft","-"],["standing_expressionRight","+"]],"screen":"expression","shown":["F2X1"],"tap":true},{"before":"=F2X1","key":"g137-item-1","n":28,"op":0,"predicates":[["setup-position-1","+"],["standing_next_1","*"],["g137-item-1","0"]],"screen":"step1","shown":["P0X3.F0X1","P2X3.F2X1","P2X2.F2X1"],"tap":true},{"before":"*","key":"standing_next_1","n":29,"op":634,"predicates":[["setup-background","+"],["standing_next_2","-"],["standing_next_1","0"]],"screen":"step2","shown":["-"],"tap":true},{"before":"+","key":"setup-close","n":30,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
    @MainActor func testGuided137Faces() throws {
        continueAfterFailure=false
        try Steps137.run(9,#"[{"before":"+","key":"setup-position-2","n":1,"op":280,"predicates":[["setup-position-2","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"=P0X3","key":"g137-item-0","n":2,"op":0,"predicates":[["setup-position-2","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["-","-","P0X3"],"tap":true},{"before":"*","key":"standing_next_0","n":3,"op":632,"predicates":[["standing_next_1","-"],["setup-position-0","-"],["setup-position-1","-"],["setup-position-2","+"],["standing_next_0","0"]],"screen":"step1","shown":["-","-","P0X3"],"tap":true},{"before":"-","key":"setup-position-0","n":4,"op":278,"predicates":[["setup-position-0","-"]],"screen":"step1","shown":["-","-","P0X3"],"tap":false},{"before":"-","key":"setup-position-1","n":5,"op":279,"predicates":[["setup-position-1","-"]],"screen":"step1","shown":["-","-","P0X3"],"tap":false},{"before":"-","key":"standing_next_1","n":6,"op":634,"predicates":[["standing_next_1","-"]],"screen":"step1","shown":["-","-","P0X3"],"tap":false},{"before":"+","key":"setup-position-2","n":7,"op":280,"predicates":[["setup-position-2","0"],["g137-item-1","=F0X1"],["standing_expressionLeft","-"],["standing_expressionRight","+"]],"screen":"expression","shown":["F0X1"],"tap":true},{"before":"-","key":"standing_expressionLeft","n":8,"op":628,"predicates":[["standing_expressionLeft","-"]],"screen":"expression","shown":["F0X1"],"tap":false},{"before":"+","key":"standing_expressionRight","n":9,"op":629,"predicates":[["standing_expressionRight","-"],["standing_expressionLeft","+"],["g137-counter","=2 / 2"],["g137-item-0","=F0X0"]],"screen":"expression","shown":["F0X0"],"tap":true},{"before":"-","key":"standing_expressionRight","n":10,"op":629,"predicates":[["standing_expressionRight","-"]],"screen":"expression","shown":["F0X0"],"tap":false},{"before":"+","key":"standing_expressionLeft","n":11,"op":628,"predicates":[["standing_expressionLeft","-"],["standing_expressionRight","+"],["g137-counter","=1 / 2"],["g137-item-1","=F0X1"]],"screen":"expression","shown":["F0X1"],"tap":true},{"before":"+","key":"setup-close","n":12,"op":275,"predicates":[["g137-counter","0"],["setup-position-2","+"]],"screen":"step1","shown":["-","-","P0X3"],"tap":true},{"before":"-","key":"standing_next_1","n":13,"op":634,"predicates":[["standing_next_1","-"]],"screen":"step1","shown":["-","-","P0X3"],"tap":false},{"before":"+","key":"setup-position-2","n":14,"op":280,"predicates":[["setup-position-2","0"],["g137-item-1","=F0X1"],["standing_expressionLeft","-"],["standing_expressionRight","+"]],"screen":"expression","shown":["F0X1"],"tap":true},{"before":"=F0X1","key":"g137-item-1","n":15,"op":0,"predicates":[["setup-position-2","+"],["standing_next_1","*"],["g137-item-1","0"]],"screen":"step1","shown":["-","-","P0X3.F0X1"],"tap":true},{"before":"+","key":"standing_back_0","n":16,"op":633,"predicates":[["standing_next_0","*"],["standing_back_0","0"]],"screen":"step0","shown":["-","-","P0X3.F0X1"],"tap":true},{"before":"+","key":"setup-position-2","n":17,"op":280,"predicates":[["setup-position-2","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"=P0X1","key":"g137-item-1","n":18,"op":0,"predicates":[["setup-position-2","+"],["standing_next_0","*"],["g137-item-1","0"]],"screen":"step0","shown":["-","-","P0X1"],"tap":true},{"before":"*","key":"standing_next_0","n":19,"op":632,"predicates":[["standing_next_1","-"],["setup-position-0","-"],["setup-position-1","-"],["setup-position-2","+"],["standing_next_0","0"]],"screen":"step1","shown":["-","-","P0X1"],"tap":true},{"before":"-","key":"standing_next_1","n":20,"op":634,"predicates":[["standing_next_1","-"]],"screen":"step1","shown":["-","-","P0X1"],"tap":false},{"before":"+","key":"setup-position-2","n":21,"op":280,"predicates":[["setup-position-2","0"],["g137-item-1","=F0X1"],["standing_expressionLeft","-"],["standing_expressionRight","+"]],"screen":"expression","shown":["F0X1"],"tap":true},{"before":"+","key":"standing_expressionRight","n":22,"op":629,"predicates":[["standing_expressionRight","-"],["standing_expressionLeft","+"],["g137-counter","=2 / 2"],["g137-item-0","=F0X0"]],"screen":"expression","shown":["F0X0"],"tap":true},{"before":"=F0X0","key":"g137-item-0","n":23,"op":0,"predicates":[["setup-position-2","+"],["standing_next_1","*"],["g137-item-0","0"]],"screen":"step1","shown":["-","-","P0X1.F0X0"],"tap":true},{"before":"*","key":"standing_next_1","n":24,"op":634,"predicates":[["setup-background","+"],["standing_next_2","-"],["standing_next_1","0"]],"screen":"step2","shown":["-"],"tap":true},{"before":"+","key":"standing_back_1","n":25,"op":635,"predicates":[["standing_next_1","*"],["setup-position-0","-"],["setup-position-1","-"],["setup-position-2","+"],["standing_back_1","0"]],"screen":"step1","shown":["-","-","P0X1.F0X0"],"tap":true},{"before":"+","key":"standing_back_0","n":26,"op":633,"predicates":[["standing_next_0","*"],["standing_back_0","0"]],"screen":"step0","shown":["-","-","P0X1.F0X0"],"tap":true},{"before":"+","key":"setup-close","n":27,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
    @MainActor func testGuided137Background() throws {
        continueAfterFailure=false
        try Steps137.run(10,#"[{"before":"+","key":"setup-position-0","n":1,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"=P0X3","key":"g137-item-0","n":2,"op":0,"predicates":[["setup-position-0","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["P0X3","-","-"],"tap":true},{"before":"*","key":"standing_next_0","n":3,"op":632,"predicates":[["standing_next_1","-"],["setup-position-0","+"],["setup-position-1","-"],["setup-position-2","-"],["standing_next_0","0"]],"screen":"step1","shown":["P0X3","-","-"],"tap":true},{"before":"+","key":"setup-position-0","n":4,"op":278,"predicates":[["setup-position-0","0"],["g137-item-1","=F0X1"],["standing_expressionLeft","-"],["standing_expressionRight","+"]],"screen":"expression","shown":["F0X1"],"tap":true},{"before":"=F0X1","key":"g137-item-1","n":5,"op":0,"predicates":[["setup-position-0","+"],["standing_next_1","*"],["g137-item-1","0"]],"screen":"step1","shown":["P0X3.F0X1","-","-"],"tap":true},{"before":"*","key":"standing_next_1","n":6,"op":634,"predicates":[["setup-background","+"],["standing_next_2","-"],["standing_next_1","0"]],"screen":"step2","shown":["-"],"tap":true},{"before":"-","key":"standing_next_2","n":7,"op":636,"predicates":[["standing_next_2","-"]],"screen":"step2","shown":["-"],"tap":false},{"before":"+","key":"setup-background","n":8,"op":276,"predicates":[["setup-background","0"],["g137-item-1","=B1"],["standing_backgroundLeft","-"],["standing_backgroundRight","+"]],"screen":"background","shown":["B1"],"tap":true},{"before":"-","key":"standing_backgroundLeft","n":9,"op":630,"predicates":[["standing_backgroundLeft","-"]],"screen":"background","shown":["B1"],"tap":false},{"before":"+","key":"standing_backgroundRight","n":10,"op":631,"predicates":[["standing_backgroundRight","-"],["standing_backgroundLeft","+"],["g137-counter","=2 / 2"],["g137-item-0","=B0"]],"screen":"background","shown":["B0"],"tap":true},{"before":"-","key":"standing_backgroundRight","n":11,"op":631,"predicates":[["standing_backgroundRight","-"]],"screen":"background","shown":["B0"],"tap":false},{"before":"+","key":"standing_backgroundLeft","n":12,"op":630,"predicates":[["standing_backgroundLeft","-"],["standing_backgroundRight","+"],["g137-counter","=1 / 2"],["g137-item-1","=B1"]],"screen":"background","shown":["B1"],"tap":true},{"before":"+","key":"setup-close","n":13,"op":275,"predicates":[["g137-counter","0"],["setup-background","+"]],"screen":"step2","shown":["-"],"tap":true},{"before":"-","key":"standing_next_2","n":14,"op":636,"predicates":[["standing_next_2","-"]],"screen":"step2","shown":["-"],"tap":false},{"before":"+","key":"setup-background","n":15,"op":276,"predicates":[["setup-background","0"],["g137-item-1","=B1"],["standing_backgroundLeft","-"],["standing_backgroundRight","+"]],"screen":"background","shown":["B1"],"tap":true},{"before":"=B1","key":"g137-item-1","n":16,"op":0,"predicates":[["setup-background","+"],["standing_next_2","*"],["g137-item-1","0"]],"screen":"step2","shown":["B1"],"tap":true},{"before":"*","key":"standing_next_2","n":17,"op":636,"predicates":[["setup-confirm","+"],["standing_next_2","0"]],"screen":"step3","shown":["B1","P0X3@-320","F0X1@-320"],"tap":true},{"before":"+","key":"standing_back_2","n":18,"op":637,"predicates":[["setup-background","+"],["standing_next_2","*"],["standing_back_2","0"]],"screen":"step2","shown":["B1"],"tap":true},{"before":"+","key":"setup-background","n":19,"op":276,"predicates":[["setup-background","0"],["g137-item-1","=B1"],["standing_backgroundLeft","-"],["standing_backgroundRight","+"]],"screen":"background","shown":["B1"],"tap":true},{"before":"+","key":"standing_backgroundRight","n":20,"op":631,"predicates":[["standing_backgroundRight","-"],["standing_backgroundLeft","+"],["g137-counter","=2 / 2"],["g137-item-0","=B0"]],"screen":"background","shown":["B0"],"tap":true},{"before":"=B0","key":"g137-item-0","n":21,"op":0,"predicates":[["setup-background","+"],["standing_next_2","*"],["g137-item-0","0"]],"screen":"step2","shown":["B0"],"tap":true},{"before":"*","key":"standing_next_2","n":22,"op":636,"predicates":[["setup-confirm","+"],["standing_next_2","0"]],"screen":"step3","shown":["B0","P0X3@-320","F0X1@-320"],"tap":true},{"before":"+","key":"setup-confirm","n":23,"op":277,"predicates":[["setup-confirm","0"],["portrait-result-export","+"],["portrait-result-close","+"],["portrait-result-hide","+"]],"screen":"result","shown":["B0","P0X3@-320","F0X1@-320"],"tap":true},{"before":"+","key":"portrait-result-hide","n":24,"op":0,"predicates":[["portrait-result-hide","0"],["portrait-result-close","0"],["portrait-result","+"]],"screen":"hidden","shown":["B0","P0X3@-320","F0X1@-320"],"tap":true},{"before":"+","key":"portrait-result","n":25,"op":0,"predicates":[["setup-confirm","0"],["portrait-result-export","+"],["portrait-result-close","+"],["portrait-result-hide","+"]],"screen":"result","shown":["B0","P0X3@-320","F0X1@-320"],"tap":true},{"before":"+","key":"portrait-result-close","n":26,"op":0,"predicates":[["setup-confirm","+"],["portrait-result-close","0"]],"screen":"step3","shown":["B0","P0X3@-320","F0X1@-320"],"tap":true},{"before":"+","key":"standing_back_2","n":27,"op":637,"predicates":[["setup-background","+"],["standing_next_2","*"],["standing_back_2","0"]],"screen":"step2","shown":["B0"],"tap":true},{"before":"+","key":"standing_back_1","n":28,"op":635,"predicates":[["standing_next_1","*"],["setup-position-0","+"],["setup-position-1","-"],["setup-position-2","-"],["standing_back_1","0"]],"screen":"step1","shown":["P0X3.F0X1","-","-"],"tap":true},{"before":"+","key":"standing_back_0","n":29,"op":633,"predicates":[["standing_next_0","*"],["standing_back_0","0"]],"screen":"step0","shown":["P0X3.F0X1","-","-"],"tap":true},{"before":"+","key":"setup-close","n":30,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
    @MainActor func testGuided137Vacant() throws {
        continueAfterFailure=false
        try Steps137.run(11,#"[{"before":"*","key":"standing_next_0","n":1,"op":632,"predicates":[["setup-background","+"],["standing_next_2","-"],["standing_next_0","0"]],"screen":"step2","shown":["-"],"tap":true},{"before":"-","key":"standing_next_2","n":2,"op":636,"predicates":[["standing_next_2","-"]],"screen":"step2","shown":["-"],"tap":false},{"before":"+","key":"standing_back_1","n":3,"op":635,"predicates":[["standing_next_0","*"],["standing_back_1","0"]],"screen":"step0","shown":["-","-","-"],"tap":true},{"before":"+","key":"setup-position-0","n":4,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"=P0X3","key":"g137-item-0","n":5,"op":0,"predicates":[["setup-position-0","+"],["standing_next_0","*"],["g137-item-0","0"]],"screen":"step0","shown":["P0X3","-","-"],"tap":true},{"before":"+","key":"setup-position-0","n":6,"op":278,"predicates":[["setup-position-0","0"],["standing_poseLeft","-"],["standing_poseRight","+"],["g137-item-0","=P0X3"],["g137-counter","=1 / 2"],["g137-item-1","=P0X1"]],"screen":"pose","shown":["P0X3","P0X1"],"tap":true},{"before":"+","key":"standing_clear","n":7,"op":642,"predicates":[["setup-position-0","+"],["standing_next_0","*"],["standing_clear","0"]],"screen":"step0","shown":["-","-","-"],"tap":true},{"before":"*","key":"standing_next_0","n":8,"op":632,"predicates":[["setup-background","+"],["standing_next_2","-"],["standing_next_0","0"]],"screen":"step2","shown":["-"],"tap":true},{"before":"+","key":"setup-background","n":9,"op":276,"predicates":[["setup-background","0"],["g137-item-1","=B1"],["standing_backgroundLeft","-"],["standing_backgroundRight","+"]],"screen":"background","shown":["B1"],"tap":true},{"before":"=B1","key":"g137-item-1","n":10,"op":0,"predicates":[["setup-background","+"],["standing_next_2","*"],["g137-item-1","0"]],"screen":"step2","shown":["B1"],"tap":true},{"before":"*","key":"standing_next_2","n":11,"op":636,"predicates":[["setup-confirm","+"],["standing_next_2","0"]],"screen":"step3","shown":["B1"],"tap":true},{"before":"+","key":"setup-confirm","n":12,"op":277,"predicates":[["setup-confirm","0"],["portrait-result-export","+"],["portrait-result-close","+"],["portrait-result-hide","+"]],"screen":"result","shown":["B1"],"tap":true},{"before":"+","key":"portrait-result-close","n":13,"op":0,"predicates":[["setup-confirm","+"],["portrait-result-close","0"]],"screen":"step3","shown":["B1"],"tap":true},{"before":"+","key":"standing_back_2","n":14,"op":637,"predicates":[["setup-background","+"],["standing_next_2","*"],["standing_back_2","0"]],"screen":"step2","shown":["B1"],"tap":true},{"before":"+","key":"standing_back_1","n":15,"op":635,"predicates":[["standing_next_0","*"],["standing_back_1","0"]],"screen":"step0","shown":["-","-","-"],"tap":true},{"before":"+","key":"setup-close","n":16,"op":275,"predicates":[["setup-close","0"],["portrait-setup","+"]],"screen":"parent","shown":["parent"],"tap":true}]"#)
    }
}
#endif
