#if os(iOS) && targetEnvironment(simulator)
import XCTest
final class EV14Tests: XCTestCase {}
#endif

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

/// Query, not a firstMatch. Resolution never searches outside the app under test.
@MainActor protocol EV14Target {
    func ev14Query(_ app: XCUIApplication) -> XCUIElementQuery
}
extension String: EV14Target {
    @MainActor func ev14Query(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching:.any).matching(identifier:self)
    }
}
extension XCUIElementQuery: EV14Target {
    @MainActor func ev14Query(_ app: XCUIApplication) -> XCUIElementQuery { self }
}

@MainActor final class EV14 {
    enum Direction: Int { case up, down, left, right }
    private enum Fault: Error { case sequence, condition }
    private struct Reading {
        var count = 0
        var flags = 0
        var frame = CGRect.zero
        var matches:Bool { (flags & 31) == 31 }
    }
    let app:XCUIApplication
    private let method:Int
    private let token = Int.random(in:100000000000000...999999999999999)
    private let start=ProcessInfo.processInfo.systemUptime
    private let original:UIDeviceOrientation
    private var session:String?
    private var serial=0, round=0, step=0, kind=0, phase = -1
    private var steps=Set<Int>()
    private var closed=false
    private var sample=Reading()
    private var now:Double { ProcessInfo.processInfo.systemUptime }
    private var live:Bool { app.state == .runningForeground }

    init(_ method:Int,app:XCUIApplication?=nil) {
        self.method=method
        self.app=app ?? XCUIApplication()
        original=XCUIDevice.shared.orientation
    }

    func query<T:EV14Target>(_ id:T)->XCUIElementQuery { id.ev14Query(app) }
    func count<T:EV14Target>(_ id:T)->Int { query(id).count }
    func get<T:EV14Target>(_ id:T)->XCUIElement { query(id).firstMatch }
    func present<T:EV14Target>(_ id:T)->Bool { count(id)==1 }
    func absent<T:EV14Target>(_ id:T)->Bool { count(id)==0 }
    // Reuse a local selector for its count and the following attribute,
    // never an element, count or property from an earlier request.
    private func one<T:EV14Target>(_ id:T)->XCUIElement? {
        let q=query(id)
        return q.count==1 ? q.firstMatch:nil
    }
    func selected<T:EV14Target>(_ id:T)->Bool { one(id)?.isSelected == true }
    func label<T:EV14Target>(_ id:T)->String { one(id)?.label ?? "" }
    func value<T:EV14Target>(_ id:T)->String { (one(id)?.value as? String) ?? "" }
    func rect<T:EV14Target>(_ id:T)->CGRect { one(id)?.frame ?? .zero }
    func ready<T:EV14Target>(_ id:T,minSide:CGFloat=44)->Bool {
        let r=read(query(id),minSide,trace:false)
        return r.matches
    }

    private func valid(_ r:CGRect)->Bool {
        !r.isEmpty && !r.isNull && [r.minX,r.minY,r.width,r.height].allSatisfy { $0.isFinite && abs($0)<50000 }
    }
    // Avoid recomputing a width by subtracting fractional origins. A frame
    // fully inside a scroll rail can fail exact CGRect intersection equality.
    private func contains(_ host:CGRect,_ child:CGRect)->Bool {
        valid(host) && valid(child) && child.minX>=host.minX-0.6 && child.minY>=host.minY-0.6 &&
            child.maxX<=host.maxX+0.6 && child.maxY<=host.maxY+0.6
    }
    private func read(_ q:XCUIElementQuery,_ minimum:CGFloat,trace:Bool=true)->Reading {
        guard live else {return Reading()}
        let n=q.count
        var r=Reading(count:n,flags:16)
        guard n==1 else {return r}
        let e=q.firstMatch
        r.flags |= 1
        let box=e.frame
        guard valid(box) else {return r}
        r.frame=box
        let short=min(box.width,box.height)
        if short>=43.99 {r.flags |= 128}
        let window=app.frame
        guard minimum.isFinite,minimum>0,short>=minimum-0.01,contains(window,box) else {return r}
        r.flags |= 8
        if e.isEnabled {r.flags |= 2}
        else if !trace {return r} // ready() alone cannot emit a failed Reading.
        if e.isHittable {r.flags |= 4}
        return r
    }

    // A trace has no text fields, screen captures, object values, UUIDs or names.
    private func write(_ next:Int,_ observation:Reading) {
        serial+=1
        phase=next
        let f=observation.frame
        let coords=[f.minX,f.minY,f.width,f.height].map { Int(($0*100).rounded()) }
        let head=[token,method,round,serial,step,next,kind,Int((now-start)*1000),observation.count,observation.flags]
        let row=(head+coords).map(String.init).joined(separator:" ")
        FileHandle.standardOutput.write(Data("EV14 \(row)\n".utf8))
    }
    private func begin(_ key:Int,_ action:Int)throws {
        guard !closed,(100...999).contains(method),(1...99).contains(round),
              phase == -1 || phase==3 && kind != 11 else {throw Fault.sequence}
        if key != 0 && key != 10000 {
            guard (1...9999).contains(key),steps.insert(key).inserted else {throw Fault.sequence}
        } else if key==0 ? !(1...2).contains(action) : action != 11 {throw Fault.sequence}
        step=key;kind=action;sample=Reading()
        write(0,sample)
    }
    private func fail()throws -> Never {
        if (0...2).contains(phase) {write(4,sample)}
        throw Fault.condition
    }
    private func wait(_ timeout:Double,_ predicate:()->Bool)throws {
        guard timeout.isFinite,timeout>0,timeout<=300 else {try fail()}
        let until=now+timeout
        repeat {
            if predicate() {return}
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while now<until
        try fail()
    }
    private func before() {
        sample.flags |= 32
        write(1,sample)
    }
    private func post(_ timeout:Double,_ predicate:()->Bool)throws {
        try wait(timeout) { self.live && predicate() }
        guard live else {try fail()}
        var observed=sample
        observed.flags |= 64|16
        write(3,observed)
    }

    func launch(_ args:[String],env:[String:String]=[:],reset:Bool=true,timeout:Double=50,
                _ after:()->Bool)throws {
        guard round<99,(round==0 ? reset : !steps.isEmpty) else {throw Fault.sequence}
        round+=1
        steps.removeAll(keepingCapacity:true)
        try begin(0,reset ? 1:2)
        guard env["FAIRIES_SIMULATOR_PROFILE"]==nil else {try fail()}
        if reset { session=UUID().uuidString }
        guard let session else {try fail()}
        if round>1 {
            if !reset {
                guard live else {try fail()}
                XCUIDevice.shared.press(.home)
                try wait(8) {
                    let s=self.app.state
                    return s == .runningBackground || s == .runningBackgroundSuspended
                }
            }
            app.terminate()
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        var flags=args
        if !flags.contains("-AppleLanguages") {flags+=["-AppleLanguages","(zh-Hans)"]}
        if !flags.contains("-AppleLocale") {flags+=["-AppleLocale","zh_CN"]}
        if !flags.contains("-SpeechLocalMandarin") {flags+=["-SpeechLocalMandarin","NO"]}
        let idx=flags.indices.filter {flags[$0]=="-SpeechLocalMandarin"}
        guard idx.count==1,idx[0]+1<flags.count,flags[idx[0]+1]=="NO" else {try fail()}
        app.launchArguments=flags
        var environment=env
        environment["FAIRIES_SIMULATOR_PROFILE"]=session
        app.launchEnvironment=environment
        before()
        app.launch()
        write(2,sample)
        try post(timeout,after)
    }
    func check(_ key:Int,timeout:Double=18,_ predicate:()->Bool)throws {
        try begin(key,3)
        guard live else {try fail()}
        sample.flags=16
        before()
        write(2,sample)
        try post(timeout,predicate)
    }
    private func contact<T:EV14Target>(_ key:Int,_ id:T,_ action:Int,_ minSide:CGFloat,
                _ timeout:Double,_ predicate:()->Bool,_ after:()->Bool,
                _ operation:(XCUIElement,CGRect)throws->Void)throws {
        try begin(key,action)
        guard minSide.isFinite,minSide>=44 else {try fail()}
        let q=query(id)
        try wait(timeout) {
            self.sample=self.read(q,minSide)
            return self.sample.matches && predicate()
        }
        let original=sample.frame
        let e=q.firstMatch
        let fresh=e.frame
        guard live,valid(fresh),abs(fresh.midX-original.midX)<=1,abs(fresh.midY-original.midY)<=1,
              abs(fresh.width-original.width)<=1,abs(fresh.height-original.height)<=1,q.count==1 else {try fail()}
        before()
        try operation(e,original)
        write(2,sample)
        try post(timeout,after)
    }
    // Calibrate reported screen coordinates using the foreground application's
    // own three non-collinear points. Never transform the coordinate sent to UIKit.
    private enum Axes:CaseIterable {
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
    @MainActor private static func axes(_ window:XCUIElement,_ screen:CGRect) -> Axes? {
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

    private func point(_ target:XCUIElement,_ r:CGRect,_ p:CGVector,
                       calibrated:(CGRect,Axes)?=nil)throws -> XCUICoordinate {
        guard p.dx>0,p.dx<1,p.dy>0,p.dy<1 else {try fail()}
        let a=target.coordinate(withNormalizedOffset:p)
        let screen=app.frame
        guard live,valid(screen) else {try fail()}
        let axis:Axes
        if let (fixed,prior)=calibrated {
            guard fixed==screen else {try fail()}
            axis=prior
        } else {
            guard let fresh=Self.axes(app,screen) else {try fail()}
            axis=fresh
        }
        let expected=CGPoint(x:r.minX+p.dx*r.width,y:r.minY+p.dy*r.height)
        let area=r.intersection(screen)
        guard area.contains(expected), Self.fits(axis.local(a.screenPoint,in:screen),expected,area),
              app.frame==screen,target.frame==r,live else {try fail()}
        return a
    }
    func tap<T:EV14Target>(_ step:Int,_ id:T,at:CGVector?=nil,minSide:CGFloat=44,timeout:Double=18,
                before:()->Bool={true},_ after:()->Bool)throws {
        try contact(step,id,at==nil ? 4:5,minSide,timeout,before,after) { element,frame in
            if let at {try self.point(element,frame,at).tap()}
            else {element.tap()}
        }
    }
    #if os(iOS)
    func doubleTap<T:EV14Target>(_ step:Int,_ id:T,at:CGVector?=nil,timeout:Double=18,
                before:()->Bool={true},_ after:()->Bool)throws {
        try contact(step,id,17,44,timeout,before,after) { element,frame in
            if let at {try self.point(element,frame,at).doubleTap()}
            else {element.doubleTap()}
        }
    }
    func pinch<T:EV14Target>(_ step:Int,_ id:T,scale:CGFloat,velocity:CGFloat,timeout:Double=18,
                before:()->Bool={true},_ after:()->Bool)throws {
        try contact(step,id,18,44,timeout,before,after) {element,_ in
            guard scale.isFinite,velocity.isFinite,scale>0,
                  (scale>1 && velocity>0) || (scale<1 && velocity<0) else {try self.fail()}
            element.pinch(withScale:scale,velocity:velocity)
        }
    }
    // Only a selected keyboard method requests the XCTest key API. The
    // visible target is a precondition and is never pressed as a fallback.
    func hardwareKey<T:EV14Target>(_ step:Int,_ id:T,_ key:String,timeout:Double=18,
                before:()->Bool,_ after:()->Bool)throws {
        try contact(step,id,19,44,timeout,before,after) {_,_ in
            #if EV14_NATIVE_KEY
            guard key=="o",self.app.keyboards.count==0,self.live else {try self.fail()}
            self.app.typeKey("o",modifierFlags:[])
            #else
            try self.fail()
            #endif
        }
    }
    #endif
    func typeText<T:EV14Target>(_ step:Int,_ id:T,_ text:String,timeout:Double=18,
                before:()->Bool={true},_ after:()->Bool)throws {
        try contact(step,id,16,44,timeout,before,after) {element,_ in
            let type=element.elementType
            guard !text.isEmpty, text.utf8.count<=128, text.rangeOfCharacter(from:.controlCharacters)==nil,
                  type == .textField || type == .textView || type == .searchField else {try self.fail()}
            element.typeText(text)
        }
    }
    func drag<T:EV14Target>(_ step:Int,_ id:T,from:CGVector,to:CGVector,timeout:Double=18,
                before:()->Bool={true},_ after:()->Bool)throws {
        try contact(step,id,10,44,timeout,before,after) {element,frame in
            // Calibrate the pair once. Both points retain their own geometry,
            // screenPoint, foreground and post-conversion stability checks.
            let screen=self.app.frame
            guard self.live,self.valid(screen),let axis=Self.axes(self.app,screen) else {try self.fail()}
            let start=try self.point(element,frame,from,calibrated:(screen,axis))
            let end=try self.point(element,frame,to,calibrated:(screen,axis))
            let a=start.screenPoint,b=end.screenPoint
            guard max(abs(a.x-b.x),abs(a.y-b.y))>=4 else {try self.fail()}
            start.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.18)
        }
    }
    private func swipeElement(_ element:XCUIElement,_ direction:Direction) {
        switch direction {
        case .up:element.swipeUp()
        case .down:element.swipeDown()
        case .left:element.swipeLeft()
        case .right:element.swipeRight()
        }
    }
    func swipe<T:EV14Target>(_ step:Int,_ id:T,_ direction:Direction,timeout:Double=18,
                before:()->Bool={true},_ after:()->Bool)throws {
        try contact(step,id,6+direction.rawValue,44,timeout,before,after) {element,_ in
            self.swipeElement(element,direction)
        }
    }

    // A seek is only setup. Its action entries count actual swipes, including zero.
    func seek<T:EV14Target,U:EV14Target>(_ step:Int,_ id:T,in container:U,_ direction:Direction,
                  limit:Int=5,timeout:Double=18,_ after:()->Bool={true})throws {
        try begin(step,12+direction.rawValue)
        guard (0...20).contains(limit) else {try fail()}
        let key=query(id),rail=query(container)
        func visible()->Bool {
            let hit=read(key,44)
            guard hit.matches else {return false}
            let count=rail.count
            if count==1 {return contains(rail.firstMatch.frame,hit.frame)}
            return count==0
        }
        try wait(timeout) {
            self.sample=self.read(rail,44)
            // A usable rail already satisfies the setup predicate. The
            // independent visibility check before each swipe stays below.
            if self.sample.matches {return true}
            guard visible() else {return false}
            self.sample=self.read(key,44)
            return self.sample.matches
        }
        before()
        for _ in 0..<limit {
            if visible() {break}
            sample=read(rail,44)
            guard sample.matches else {try fail()}
            sample.flags |= 32
            swipeElement(rail.firstMatch,direction)
            write(2,sample)
            RunLoop.current.run(until:Date().addingTimeInterval(0.15))
        }
        try post(timeout) {visible() && after()}
    }
    func finish()throws {
        guard !steps.isEmpty else {throw Fault.sequence}
        try begin(10000,11)
        guard live else {try fail()}
        sample.flags=16
        before()
        write(2,sample)
        try post(2){true}
    }
    func close() {
        guard !closed else {return}
        if (0...2).contains(phase) {write(4,sample)}
        closed=true
        if session != nil {
            app.terminate()
            if original.isLandscape || original.isPortrait {XCUIDevice.shared.orientation=original}
        }
    }
}
#endif

#if os(iOS) && targetEnvironment(simulator)
import XCTest
import UIKit

@MainActor private final class EV14MarginFlow {
    enum Invalid:Error {case command}
    let t:EV14, lane:Int
    // 0 is the free editor, 1 the artwork index, 2 the wizard preview.
    init(_ t:EV14,_ lane:Int) {self.t=t;self.lane=lane}
    var side:String {lane==2 ? "portrait-result":"portrait-stage"}
    var save:String {lane==2 ? "portrait-result-export":"portrait-export"}
    var hide:String {lane==2 ? "portrait-result-hide":"portrait-hide"}
    var close:String {["portrait-close","portrait-preview-close","portrait-result-close"][lane]}
    var alternate:String?
    func index(_ key:String,_ expected:String)->Bool {
        let raw=t.value(key)
        guard let last=raw.last,last=="0" || last=="1",raw==expected+String(last) else {return false}
        if alternate==nil {alternate=String(last)}
        return alternate==String(last)
    }
    func layoutOK()->Bool {
        guard t.ready(close) && t.ready(hide) else {return false}
        if lane==0 {return t.value(close)=="1.1.0.-1.0.0.0.0.0.-1.0.0"}
        if lane==1 {return index(close,"5.0.1.0.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.2.0.0.")}
        return t.absent("setup-close")
    }
    func panelHidden()->Bool {t.absent(close) && t.absent(save) && t.absent(hide)}
    func notReady()->Bool {
        layoutOK() && t.present(save) && !t.get(save).isEnabled && t.absent(side) &&
        t.absent("picture-restore-controls") && t.absent("picture-pending-restore")
    }
    func state(_ s:String)->Bool {
        switch s {
        case "title":return t.ready("chapters") && t.absent("show-cast")
        case "chapter":return t.ready("show-cast") && t.absent("portrait-close") && t.absent(side)
        case "main":return t.value("portrait-close")=="1.1.0.-1.0.0.0.0.0.-1.0.0" && t.ready("portrait-stage") && t.ready("portrait-export")
        case "index":return index("portrait-close","0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.") && t.ready("portrait-home-3") && t.absent("portrait-stage")
        case "back":return index("portrait-close","0.0.1.0.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.") && t.ready("portrait-home-3") && t.absent(side)
        case "pages0","pages1","pages2":
            guard let n=Int(s.suffix(1)),index("portrait-back","4.#.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.".replacingOccurrences(of:"#",with:String(n))) else {return false}
            return t.present("portrait-background-"+String(n*25)) && t.absent("portrait-home-1") &&
                   t.absent("portrait-preserved-0") && t.absent("portrait-expression-0")
        case "picker":return t.ready("actor-item-0") && t.absent("portrait-close") && t.absent(side)
        case "actor","face":
            return t.value(close)==(s=="actor" ? "1.1.0.-1.0.0.1.0.0.-1.0.0":"1.1.0.-1.0.0.1.0.1.-1.0.0") && t.ready(save) && t.ready(side)
        case "live":return layoutOK() && t.ready(save) && t.ready(side) && t.absent("picture-retry") && t.absent("picture-pending-restore")
        case "bare":return panelHidden() && t.ready(side) && t.absent("picture-retry") && t.absent("picture-pending-restore")
        case "failed":return notReady() && t.value("picture-retry")=="1.0.1.0" && t.ready("picture-retry")
        case "failedHidden":return panelHidden() && t.absent(side) && t.value("picture-retry")=="1.0.1.0" &&
                                 t.ready("picture-restore-controls") && t.absent("picture-pending-restore")
        case "busy":return notReady() && t.absent("picture-retry")
        case "hold0","hold1":
            return panelHidden() && t.absent(side) && t.absent("picture-retry") && t.absent("picture-restore-controls") &&
                t.value("picture-pending-restore")==(s=="hold0" ? "2.1.2.0":"2.1.2.1") && t.ready("picture-pending-restore")
        default:
            guard s.hasPrefix("setup-close=") else {return false}
            return t.value("setup-close")==String(s.dropFirst(12)) && t.absent("portrait-result-close") && t.absent("portrait-result")
        }
    }
    // The transparent recovery button is behind the full image. Its midpoint
    // is usually covered. Require a complete thumb target in an exposed strip.
    static func edge(_ outer:CGRect,_ artwork:CGRect)->CGVector? {
        guard outer.width>=44,outer.height>=44,!artwork.isEmpty,
              outer.insetBy(dx:-0.5,dy:-0.5).contains(artwork) else {return nil}
        let box=artwork.intersection(outer)
        guard !box.isEmpty else {return nil}
        let l=box.minX-outer.minX,r=outer.maxX-box.maxX
        let top=box.minY-outer.minY,bottom=outer.maxY-box.maxY
        let w=max(l,r),h=max(top,bottom)
        if w>=44 && w>=h {return CGVector(dx:r>=l ? 1-r/(2*outer.width):l/(2*outer.width),dy:0.5)}
        if h>=44 {return CGVector(dx:0.5,dy:bottom>=top ? 1-bottom/(2*outer.height):top/(2*outer.height))}
        return nil
    }
    func margin()->CGVector? {Self.edge(t.rect("media-restore-controls"),t.rect(side))}
    func cycle(_ route:String,_ failure:Bool,_ script:String)throws {
        var args=["-ClassicDemo","-R8Views"]
        if failure {args.append("-E14HoldPortrait")}
        try t.launch(args,env:["PORTRAIT_ROUTE":route]) {self.state("title")}
        for (i,line) in script.split(separator:"\n").enumerated() {
            let row=line.components(separatedBy:"|")
            guard row.count==4 else {throw Invalid.command}
            let k=i+1,cmd=row[0],id=row[1],before=row[2],after=row[3]
            let pre={self.state(before)}
            let post={self.state(after)}
            switch cmd {
            case "tap":try t.tap(k,id,before:pre,post)
            case "grid","options":
                try t.seek(k,id,in:cmd=="grid" ? "portrait-grid":"portrait-options",.up,limit:5,post)
            case "left","right","up","down":
                let horizontal=cmd=="left" || cmd=="right"
                let low:CGFloat=cmd=="right" || cmd=="down" ? 0.24:0.76
                let p=CGVector(dx:horizontal ? low:0.5,dy:horizontal ? 0.5:low)
                try t.drag(k,id,from:p,to:CGVector(dx:1-p.dx,dy:1-p.dy),before:pre,post)
            case "edge":
                let spot=margin()
                try t.tap(k,id,at:spot ?? CGVector(dx:0,dy:0),before:{
                    guard let spot,pre(),let same=self.margin() else {return false}
                    return same.dx==spot.dx && same.dy==spot.dy
                },post)
            default:throw Invalid.command
            }
        }
    }
}

extension EV14Tests {
    @MainActor func testPortraitMargin240() throws {
        continueAfterFailure=false
        let t=EV14(240)
        defer {t.close()}
        try EV14MarginFlow(t,1).cycle("indexAudit",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|index
        tap|portrait-home-3|index|pages0
        tap|portrait-next|pages0|pages1
        tap|portrait-next|pages1|pages2
        tap|portrait-previous|pages2|pages1
        tap|portrait-previous|pages1|pages0
        grid|portrait-background-0|pages0|pages0
        tap|portrait-background-0|pages0|live
        tap|portrait-preview-close|live|back
        tap|portrait-close|back|chapter
        """)
        try EV14MarginFlow(t,1).cycle("indexAudit",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|index
        tap|portrait-home-3|index|pages0
        tap|portrait-next|pages0|pages1
        tap|portrait-next|pages1|pages2
        tap|portrait-previous|pages2|pages1
        tap|portrait-previous|pages1|pages0
        grid|portrait-background-0|pages0|pages0
        tap|portrait-background-0|pages0|live
        tap|portrait-preview-close|live|back
        tap|portrait-close|back|chapter
        """)
        try t.finish()
    }
    @MainActor func testPortraitMargin241() throws {
        continueAfterFailure=false
        let t=EV14(241)
        defer {t.close()}
        try EV14MarginFlow(t,0).cycle("main14",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|live
        options|actor-list|live|live
        tap|actor-list|live|picker
        tap|actor-item-0|picker|live
        tap|portrait-stage|live|bare
        tap|portrait-stage|bare|live
        left|portrait-stage|live|actor
        up|portrait-stage|actor|face
        down|portrait-stage|face|actor
        right|portrait-stage|actor|live
        tap|portrait-close|live|chapter
        """)
        try EV14MarginFlow(t,0).cycle("main14",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|live
        options|actor-list|live|live
        tap|actor-list|live|picker
        tap|actor-item-0|picker|live
        tap|portrait-stage|live|bare
        tap|portrait-stage|bare|live
        left|portrait-stage|live|actor
        up|portrait-stage|actor|face
        down|portrait-stage|face|actor
        right|portrait-stage|actor|live
        tap|portrait-close|live|chapter
        """)
        try t.finish()
    }
    @MainActor func testPortraitMargin242() throws {
        continueAfterFailure=false
        let t=EV14(242)
        defer {t.close()}
        try EV14MarginFlow(t,2).cycle("guided137",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|main
        tap|portrait-setup|main|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0
        tap|setup-position-1|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1
        tap|standing_type_normal|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1|setup-close=0.1.1.0.0.1.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.1.1.0.4
        tap|standing_type_large|setup-close=0.1.1.0.0.1.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.1.1.0.4|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1
        tap|ev14-cell-P0X3|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.0.0.-1.0.0.0
        tap|standing_next_0|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.0.0.-1.0.0.0|setup-close=1.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0
        tap|setup-position-1|setup-close=1.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0|setup-close=1.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0.2.1.1
        tap|ev14-cell-F0X1|setup-close=1.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0.2.1.1|setup-close=1.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|standing_next_1|setup-close=1.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=2.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-background|setup-close=2.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=2.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0.2.1.1
        tap|ev14-cell-B1|setup-close=2.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0.2.1.1|setup-close=2.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|standing_next_2|setup-close=2.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-confirm|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|live
        tap|portrait-result-hide|live|bare
        tap|portrait-result|bare|live
        tap|portrait-result|live|bare
        tap|portrait-result|bare|live
        tap|portrait-result-close|live|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-close|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|main
        tap|portrait-close|main|chapter
        """)
        try EV14MarginFlow(t,2).cycle("guided137",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|main
        tap|portrait-setup|main|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0
        tap|setup-position-1|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1
        tap|standing_type_normal|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1|setup-close=0.1.1.0.0.1.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.1.1.0.4
        tap|standing_type_large|setup-close=0.1.1.0.0.1.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.1.1.0.4|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1
        tap|ev14-cell-P0X3|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.0.0.-1.0.0.0
        tap|standing_next_0|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.0.0.-1.0.0.0|setup-close=1.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0
        tap|setup-position-1|setup-close=1.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0|setup-close=1.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0.2.1.1
        tap|ev14-cell-F0X1|setup-close=1.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0.2.1.1|setup-close=1.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|standing_next_1|setup-close=1.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=2.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-background|setup-close=2.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=2.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0.2.1.1
        tap|ev14-cell-B1|setup-close=2.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0.2.1.1|setup-close=2.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|standing_next_2|setup-close=2.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-confirm|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|live
        tap|portrait-result-hide|live|bare
        tap|portrait-result|bare|live
        tap|portrait-result|live|bare
        tap|portrait-result|bare|live
        tap|portrait-result-close|live|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-close|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|main
        tap|portrait-close|main|chapter
        """)
        try t.finish()
    }
    @MainActor func testPortraitMargin243() throws {
        continueAfterFailure=false
        let t=EV14(243)
        defer {t.close()}
        try EV14MarginFlow(t,1).cycle("indexAudit",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|index
        tap|portrait-home-3|index|pages0
        grid|portrait-background-0|pages0|pages0
        tap|portrait-background-0|pages0|live
        tap|portrait-hide|live|bare
        edge|media-restore-controls|bare|live
        tap|portrait-preview-close|live|back
        tap|portrait-close|back|chapter
        """)
        try EV14MarginFlow(t,1).cycle("indexAudit",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|index
        tap|portrait-home-3|index|pages0
        grid|portrait-background-0|pages0|pages0
        tap|portrait-background-0|pages0|live
        tap|portrait-hide|live|bare
        edge|media-restore-controls|bare|live
        tap|portrait-preview-close|live|back
        tap|portrait-close|back|chapter
        """)
        try t.finish()
    }
    @MainActor func testPortraitMargin244() throws {
        continueAfterFailure=false
        let t=EV14(244)
        defer {t.close()}
        try EV14MarginFlow(t,2).cycle("guided137",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|main
        tap|portrait-setup|main|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0
        tap|setup-position-1|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1
        tap|ev14-cell-P0X3|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.0.0.-1.0.0.0
        tap|standing_next_0|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.0.0.-1.0.0.0|setup-close=1.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0
        tap|setup-position-1|setup-close=1.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0|setup-close=1.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0.2.1.1
        tap|ev14-cell-F0X1|setup-close=1.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0.2.1.1|setup-close=1.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|standing_next_1|setup-close=1.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=2.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-background|setup-close=2.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=2.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0.2.1.1
        tap|ev14-cell-B1|setup-close=2.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0.2.1.1|setup-close=2.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|standing_next_2|setup-close=2.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-confirm|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|live
        tap|portrait-result-hide|live|bare
        edge|media-restore-controls|bare|live
        tap|portrait-result-close|live|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-close|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|main
        tap|portrait-close|main|chapter
        """)
        try EV14MarginFlow(t,2).cycle("guided137",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|main
        tap|portrait-setup|main|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0
        tap|setup-position-1|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1
        tap|ev14-cell-P0X3|setup-close=0.1.1.0.0.0.1.-1.1.-1.0.0.0.-1.0.0.0.-1.0.0.0.2.2.0.3.0.1|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.0.0.-1.0.0.0
        tap|standing_next_0|setup-close=0.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.0.0.-1.0.0.0|setup-close=1.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0
        tap|setup-position-1|setup-close=1.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0|setup-close=1.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0.2.1.1
        tap|ev14-cell-F0X1|setup-close=1.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.0.0.-1.0.0.0.2.1.1|setup-close=1.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|standing_next_1|setup-close=1.0.1.0.0.0.1.-1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=2.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-background|setup-close=2.0.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=2.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0.2.1.1
        tap|ev14-cell-B1|setup-close=2.1.1.0.0.0.1.-1.0.-1.0.0.0.0.3.1.1.-1.0.0.0.2.1.1|setup-close=2.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|standing_next_2|setup-close=2.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-confirm|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|live
        tap|portrait-result-hide|live|bare
        edge|media-restore-controls|bare|live
        tap|portrait-result-close|live|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0
        tap|setup-close|setup-close=3.0.1.0.0.0.1.1.1.-1.0.0.0.0.3.1.1.-1.0.0.0|main
        tap|portrait-close|main|chapter
        """)
        try t.finish()
    }
    @MainActor func testPortraitMargin245() throws {
        continueAfterFailure=false
        let t=EV14(245)
        defer {t.close()}
        try EV14MarginFlow(t,0).cycle("main14",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|live
        tap|portrait-hide|live|bare
        edge|media-restore-controls|bare|live
        tap|portrait-close|live|chapter
        """)
        try EV14MarginFlow(t,0).cycle("main14",false,"""
        tap|chapters|title|chapter
        tap|show-cast|chapter|live
        tap|portrait-hide|live|bare
        edge|media-restore-controls|bare|live
        tap|portrait-close|live|chapter
        """)
        try t.finish()
    }
}
#endif
