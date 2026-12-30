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
    func selected<T:EV14Target>(_ id:T)->Bool { present(id) && get(id).isSelected }
    func label<T:EV14Target>(_ id:T)->String { present(id) ? get(id).label : "" }
    func value<T:EV14Target>(_ id:T)->String { present(id) ? (get(id).value as? String ?? "") : "" }
    func rect<T:EV14Target>(_ id:T)->CGRect { present(id) ? get(id).frame : .zero }
    func ready<T:EV14Target>(_ id:T,minSide:CGFloat=44)->Bool {
        let r=read(query(id),minSide)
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
    private func read(_ q:XCUIElementQuery,_ minimum:CGFloat)->Reading {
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

    private func point(_ target:XCUIElement,_ r:CGRect,_ p:CGVector)throws -> XCUICoordinate {
        guard p.dx>0,p.dx<1,p.dy>0,p.dy<1 else {try fail()}
        let a=target.coordinate(withNormalizedOffset:p)
        let screen=app.frame
        guard live,valid(screen),let axis=Self.axes(app,screen) else {try fail()}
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
            let start=try self.point(element,frame,from)
            let end=try self.point(element,frame,to)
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
            if rail.count==1 {return contains(rail.firstMatch.frame,hit.frame)}
            return rail.count==0
        }
        try wait(timeout) {
            self.sample=self.read(rail,44)
            if visible() {
                if !self.sample.matches {self.sample=self.read(key,44)}
                return self.sample.matches
            }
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

private struct ShortBox {
    let data:[Int]
    let frame,window:CGRect
    let along,down:CGVector
    init?(_ value:String?,shape:Int,window:CGRect) {
        guard let value, !value.isEmpty, value.utf8.count<200 else {return nil}
        let raw=value.split(separator:",",omittingEmptySubsequences:false)
        let numbers=raw.compactMap{Int($0)}
        guard raw.count==16,numbers.count==16,numbers.allSatisfy({(-100...1_000_000).contains($0)}) else {return nil}
        let a=numbers.map{CGFloat($0)/100}
        let x=CGVector(dx:a[12],dy:a[13]),y=CGVector(dx:a[14],dy:a[15])
        guard [x.dx,x.dy,y.dx,y.dy].allSatisfy({[-1.0,0,1.0].contains($0)}),
              x.dx*y.dy-x.dy*y.dx==1,
              abs(a[0]-window.width)<1,abs(a[1]-window.height)<1,
              a[2...5].allSatisfy({$0>=0}) else {return nil}
        guard window.width>window.height, x.dx==1, y.dy==1 else {return nil}
        let safe=CGRect(x:a[2],y:a[3],width:a[0]-a[2]-a[4],height:a[1]-a[3]-a[5])
        let r=CGRect(x:a[8],y:a[9],width:a[10],height:a[11])
        guard (0...4).contains(shape) else {return nil}
        let sizes:[(CGFloat,CGFloat)]=[(224,132),(224,224),(568,132),(160,90)]
        let expected=shape==0 ? (a[6],a[7]) : sizes[shape-1]
        guard a[6]==CGFloat(expected.0),a[7]==CGFloat(expected.1),
              a[10]==abs(x.dx)*a[6]+abs(y.dx)*a[7],a[11]==abs(x.dy)*a[6]+abs(y.dy)*a[7],
              safe.width>0,safe.height>0,CGRect(origin:.zero,size:window.size).insetBy(dx:-0.5,dy:-0.5).contains(r),
              shape==0 ? (r.width>=safe.width-2 && r.height>=safe.height-2) : safe.insetBy(dx:-0.5,dy:-0.5).contains(r) else {return nil}
        guard window.minX.isFinite,window.minY.isFinite else {return nil}
        data=numbers+[Int((window.minX*100).rounded()),Int((window.minY*100).rounded())]
        self.window=window
        frame=r.intersection(safe).offsetBy(dx:window.minX,dy:window.minY)
        along=x;down=y
    }
    static func within(_ target:CGRect,_ area:CGRect)->Bool {
        !target.isEmpty && !area.isEmpty &&
        target.minX>=area.minX-0.6 && target.minY>=area.minY-0.6 &&
        target.maxX<=area.maxX+0.6 && target.maxY<=area.maxY+0.6
    }
    static func clear(_ a:CGRect,_ b:CGRect)->Bool {
        let overlap=a.intersection(b)
        return overlap.isEmpty || min(overlap.width,overlap.height)<=0.6
    }
    static func close(_ a:CGRect,_ b:CGRect)->Bool {
        !a.isEmpty && !b.isEmpty && abs(a.minX-b.minX)<=2 && abs(a.minY-b.minY)<=2 &&
        abs(a.width-b.width)<=2 && abs(a.height-b.height)<=2
    }
}

// Everything is compiled in the same file as the unchanged Common/EV14.swift.
// A seek remains setup. Only the calibrated gestures actually sent get phase 2.
private extension EV14 {
    func dockSize(_ shape:Int,_ box:ShortBox) {
        let fields=[token,method,round,step,serial,shape]+box.data
        FileHandle.standardOutput.write(Data(("SD17 "+fields.map(String.init).joined(separator:" ")+"\n").utf8))
    }

    func dockSeek(_ key:Int,_ id:String,_ rail:XCUIElementQuery,_ direction:Direction,
                  _ frame:CGRect, align:CGRect?=nil, mandatory:Bool=false, precision:Bool=false,
                  header:Bool=false, invariant:()->Bool)throws {
        try begin(key,12+direction.rawValue)
        let q=query(id)
        func done()->Bool {
            let item=read(q,44)
            guard item.matches && ShortBox.within(item.frame,frame) else {return false}
            if let align {return ShortBox.close(item.frame,align)}
            return true
        }
        try wait(40) {
            self.sample=self.read(rail,44)
            return self.sample.matches && ShortBox.close(self.sample.frame,frame) && invariant()
        }
        guard !mandatory || !done() else {try fail()}
        let tracked = [3:"start",8:"chapters",31:"reader-menu"][key]
        let origin=tracked.map {rect($0)}
        before()
        let vertical=direction == .up || direction == .down
        let forward=direction == .up || direction == .left
        let length=vertical ? frame.height:frame.width
        let span=precision ? min(0.36,13/length) : (length<56 ? 0.44:0.36)
        let amount:CGFloat=forward ? span:-span
        let from=CGVector(dx:vertical ? 0.5:0.5+amount,dy:vertical ? 0.5+amount:(header ? 0.22:0.5))
        let to=CGVector(dx:vertical ? 0.5:0.5-amount,dy:vertical ? 0.5-amount:from.dy)
        var moved=0
        while moved < 20 && !done() {
            sample=read(rail,44)
            guard sample.matches,ShortBox.close(sample.frame,frame),invariant() else {try fail()}
            let view=rail.firstMatch
            let a=try point(view,sample.frame,from), b=try point(view,sample.frame,to)
            sample.flags |= 32
            a.press(forDuration:0.08,thenDragTo:b,withVelocity:.slow,thenHoldForDuration:0.30)
            write(2,sample)
            moved+=1
            RunLoop.current.run(until:Date().addingTimeInterval(0.18))
        }
        try post(35) {
            guard (!mandatory || moved>0) && done() && invariant() &&
                rail.count==1 && ShortBox.close(rail.firstMatch.frame,frame) else {return false}
            if let tracked,let origin,!self.absent(tracked) {
                let next=self.rect(tracked)
                let shift=vertical ? origin.midY-next.midY : origin.midX-next.midX
                return !origin.isEmpty && !next.isEmpty && (forward ? shift : -shift)>15
            }
            return true
        }
    }

}

@MainActor private final class Dock17 {
    private let t:EV14
    private let shape:Int
    private let mid=CGVector(dx:0.5,dy:0.5)
    private enum Fault:Error {case shape}
    init(_ t:EV14,_ shape:Int) {self.t=t;self.shape=shape}

    private func measure(_ sample:Int)->ShortBox? {
        let key="short17-view"
        let window=t.app.windows.containing(.any,identifier:key)
        guard window.count==1,t.present(key) else {return nil}
        return ShortBox(t.get(key).value as? String,shape:sample,window:window.firstMatch.frame)
    }
    private func live()->Bool {
        t.app.state == .runningForeground && t.app.alerts.count==0 && t.app.keyboards.count==0
    }
    private func unchanged(_ box:ShortBox)->Bool {
        live() && measure(shape)?.data==box.data
    }
    private func visible(_ key:String,_ area:CGRect)->Bool {
        t.ready(key) && ShortBox.within(t.get(key).frame,area)
    }
    private func clear(_ id:String)->Bool {
        t.absent(id) || (t.present(id) && !t.get(id).isHittable)
    }
    private func rail(_ key:String)->XCUIElementQuery {
        t.app.scrollViews.containing(.button,identifier:key)
    }
    private func body()->Bool {
        t.label("history")=="晨风。" && t.present("speaker-history") && t.absent("restore-dialogue")
    }
    private func stable(_ step:Int,_ sample:Int)throws -> ShortBox {
        var last:ShortBox?
        try t.check(step,timeout:48) {
            guard self.live(),let box=self.measure(sample) else {last=nil;return false}
            let same=last?.data==box.data
            last=box
            return same
        }
        guard let last else {throw Fault.shape}
        t.dockSize(sample,last)
        return last
    }

    func run()throws {
        try t.launch(["-ClassicDemo","-R8Views","-ShortScreen17"],env:["S17_SHAPE":String(shape)],timeout:75) {
            self.live() && self.t.ready("start")
        }
        let title=try stable(1,shape==4 ? 0:shape)
        if shape==4 {
            try t.tap(2,"start",at:mid,timeout:65,before:{
                self.measure(0)?.data==title.data && self.visible("start",title.frame)
            }) {
                self.t.absent("start") && self.body() && self.t.present("reader-scroll-tools") &&
                    self.t.present("restore-controls") && self.t.absent("reader-menu")
            }
        } else {try navigateTitle(title)}
        let box=try stable(20,shape)
        try t.check(21) {
            self.unchanged(box) && box.window==title.window && box.data.prefix(6)==title.data.prefix(6) &&
            (self.shape==4 || box.data==title.data) && self.body()
        }
        if shape==4 {try recover(box)}
        try reader(box)
        try t.finish()
    }

    private func navigateTitle(_ b:ShortBox)throws {
        let vertical=shape==3
        let firstRail=rail("start")
        try t.check(2) {
            self.unchanged(b) && firstRail.count==1 && ShortBox.within(firstRail.firstMatch.frame,b.frame) &&
            self.visible("start",firstRail.firstMatch.frame) && self.clear("chapters")
        }
        let r=firstRail.firstMatch.frame, origin=t.rect("start")
        func title()->Bool {unchanged(b) && t.absent("panel-done") && t.absent("reader-menu")}
        try t.dockSeek(3,"chapters",firstRail,vertical ? .up:.left,r,mandatory:true,invariant:title)
        let far=t.rect("chapters")
        try t.tap(4,"chapters",at:mid,timeout:45,before:{
            self.visible("chapters",r) && self.clear("start") && title()
        }) {
            self.t.absent("start") && self.visible("panel-done",b.frame) && self.t.present("album")
        }
        try t.tap(5,"panel-done",at:mid,timeout:45,before:{
            self.unchanged(b) && self.t.present("album") && self.visible("panel-done",b.frame)
        }) {
            self.t.absent("panel-done") && (self.t.present("start") || self.t.present("chapters"))
        }
        let returned=rail(t.present("start") ? "start":"chapters")
        try t.dockSeek(6,"chapters",returned,vertical ? .up:.left,r,align:far,invariant:title)
        try t.check(7) {self.clear("start") && self.visible("chapters",r) && title()}
        try t.dockSeek(8,"start",returned,vertical ? .down:.right,r,align:origin,mandatory:true,invariant:title)
        try t.tap(9,"start",at:mid,timeout:65,before:{
            self.visible("start",r) && self.clear("chapters") && title() &&
                ShortBox.close(self.t.rect("start"),origin)
        }) {
            self.t.absent("start") && self.t.present("reader-scroll-tools") && self.body()
        }
    }

    private func recover(_ b:ShortBox)throws {
        // No seek, swipe or scroll-to-visible can run before this physical tap.
        let bar=t.rect("reader-scroll-tools"), key=t.rect("restore-controls")
        let words=t.rect("history"), who=t.rect("speaker-history")
        try t.check(22) {
            self.unchanged(b) && self.visible("restore-controls",bar) &&
            self.t.absent("reader-menu") && self.t.absent("expand-dock") &&
            self.visible("history",b.frame) && self.visible("speaker-history",b.frame) &&
            ShortBox.within(key,bar) && ShortBox.within(bar,b.frame) &&
            ShortBox.clear(whose:who,text:words,bar:bar) && abs(bar.maxX-b.frame.maxX)<1 &&
            abs(bar.width-48)<1 && abs(bar.height-46)<1 && abs(key.width-44)<1 && abs(key.height-46)<1
        }
        try t.tap(23,"restore-controls",at:mid,timeout:45,before:{
            self.unchanged(b) && self.body() && self.visible("restore-controls",bar) &&
                ShortBox.close(key,self.t.rect("restore-controls"))
        }) {
            self.t.absent("restore-controls") && self.t.present("live-opacity-back") &&
            self.t.present("live-opacity-reset") && self.t.label("live-opacity-buttons-value")=="0/255"
        }
        let container=rail("live-opacity-back")
        try t.check(24) {
            container.count==1 && ShortBox.within(container.firstMatch.frame,b.frame) &&
                self.unchanged(b) && self.t.absent("reader-menu")
        }
        let viewport=container.firstMatch.frame
        func modal()->Bool {unchanged(b) && t.absent("reader-menu") && t.absent("restore-controls")}
        try t.dockSeek(25,"live-opacity-reset",container,.left,viewport,precision:true,header:true,invariant:modal)
        try t.tap(26,"live-opacity-reset",at:mid,timeout:35,before:{
            modal() && self.visible("live-opacity-reset",viewport) && self.t.label("live-opacity-buttons-value")=="0/255"
        }) {
            self.t.label("live-opacity-buttons-value")=="200/255" && self.t.present("live-opacity-back")
        }
        try t.dockSeek(27,"live-opacity-back",container,.left,viewport,header:true,invariant:modal)
        try t.tap(28,"live-opacity-back",at:mid,timeout:45,before:{
            modal() && self.visible("live-opacity-back",viewport) && self.t.label("live-opacity-buttons-value")=="200/255"
        }) {
            self.t.absent("live-opacity-back") && self.t.absent("restore-controls") &&
            self.visible("reader-menu",bar) && self.body() &&
            ShortBox.close(key,self.t.rect("reader-menu")) && ShortBox.close(words,self.t.rect("history")) &&
            ShortBox.close(who,self.t.rect("speaker-history"))
        }
    }


    private func reader(_ b:ShortBox)throws {
        let row=shape==2, bar=t.rect("reader-scroll-tools")
        let start=t.rect("reader-menu"), words=t.rect("history"), who=t.rect("speaker-history")
        let tools=t.query("reader-scroll-tools")
        func here()->Bool {
            unchanged(b) && body() && t.absent("panel-done") &&
                ShortBox.close(t.rect("history"),words) && ShortBox.close(t.rect("speaker-history"),who)
        }
        try t.check(30,timeout:45) {
            here() && ShortBox.within(bar,b.frame) && ShortBox.clear(whose:who,text:words,bar:bar) &&
            self.visible("speaker-history",b.frame) && self.visible("history",b.frame) &&
            self.visible("reader-menu",bar) && !self.visible("hide",bar)
        }
        try t.dockSeek(31,"hide",tools,row ? .left:.up,bar,mandatory:true,invariant:here)
        let far=t.rect("hide")
        try t.tap(32,"hide",at:mid,timeout:45,before:{
            here() && !self.visible("reader-menu",bar) && self.visible("hide",bar)
        }) {
            self.t.absent("reader-scroll-tools") && self.t.absent("history") && self.t.absent("hide") &&
            self.visible("scene-surface",b.frame) && self.t.label("scene-surface")=="显示界面"
        }
        try t.tap(33,"scene-surface",at:mid,timeout:45,before:{
            self.unchanged(b) && self.t.absent("reader-scroll-tools") && self.t.label("scene-surface")=="显示界面"
        }) {
            here() && ShortBox.close(bar,self.t.rect("reader-scroll-tools"))
        }
        try t.dockSeek(34,"hide",tools,row ? .left:.up,bar,align:far,invariant:here)
        if shape != 4 {
            try t.dockSeek(35,"toggle-dialogue",tools,row ? .right:.down,bar,precision:!row,invariant:here)
            let label=t.label("toggle-dialogue")
            try t.tap(36,"toggle-dialogue",at:mid,timeout:45,before:{
                !label.isEmpty && here() && self.visible("toggle-dialogue",bar)
            }) {
                self.t.absent("history") && self.t.absent("speaker-history") &&
                self.visible("restore-dialogue",b.frame) && self.visible("toggle-dialogue",bar) &&
                self.t.label("toggle-dialogue") != label
            }
            try t.tap(37,"toggle-dialogue",at:mid,timeout:45,before:{
                self.unchanged(b) && self.visible("toggle-dialogue",bar) && self.visible("restore-dialogue",b.frame)
            }) {
                here() && self.t.label("toggle-dialogue")==label
            }
        }
        try t.dockSeek(38,"reader-menu",tools,row ? .right:.down,bar,align:start,mandatory:true,invariant:here)
        try t.tap(39,"history",at:mid,timeout:45,before:{
            here() && self.visible("reader-menu",bar) && !self.visible("hide",bar) &&
            ShortBox.close(start,self.t.rect("reader-menu")) && self.visible("history",b.frame)
        }) {
            self.t.absent("reader-menu") && self.t.absent("history") && self.t.present("panel-done")
        }
        let owner=rail("panel-done")
        try t.check(40) {
            self.unchanged(b) && owner.count==1 && ShortBox.within(owner.firstMatch.frame,b.frame)
        }
        let panel=owner.firstMatch.frame
        try t.dockSeek(41,"panel-done",owner,.left,panel,header:true) {
            self.unchanged(b) && self.t.absent("reader-menu") && self.t.absent("history")
        }
        try t.tap(42,"panel-done",at:mid,timeout:45,before:{
            self.unchanged(b) && self.visible("panel-done",panel) && self.t.absent("history")
        }) {
            here() && self.visible("reader-menu",bar) && ShortBox.close(start,self.t.rect("reader-menu")) &&
                ShortBox.close(bar,self.t.rect("reader-scroll-tools"))
        }
        let again=try stable(43,shape)
        try t.check(44) {again.data==b.data && here() && !self.visible("hide",bar)}
    }
}

private extension ShortBox {
    static func clear(whose name:CGRect,text:CGRect,bar:CGRect)->Bool {
        clear(name,text) && clear(name,bar) && clear(text,bar)
    }
}

extension EV14Tests {
    @MainActor func testDockOpacity233()throws {
        continueAfterFailure=false
        let t=EV14(233)
        defer {t.close()}
        try Dock17(t,4).run()
    }
    @MainActor func testDockSquare234()throws {
        continueAfterFailure=false
        let t=EV14(234)
        defer {t.close()}
        try Dock17(t,2).run()
    }
    @MainActor func testDockWide235()throws {
        continueAfterFailure=false
        let t=EV14(235)
        defer {t.close()}
        try Dock17(t,3).run()
    }
    @MainActor func testDockShort236()throws {
        continueAfterFailure=false
        let t=EV14(236)
        defer {t.close()}
        try Dock17(t,1).run()
    }
}
#endif
