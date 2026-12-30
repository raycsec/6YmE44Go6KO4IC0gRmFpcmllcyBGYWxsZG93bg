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

// Test the shipped buttons. The trace only carries EV14's numbers.
@MainActor private struct EV14Portrait {
    private enum Invalid:Error {case route}
    let t:EV14
    var seed:Int?
    private func state(_ stamp:String)->Bool {
        switch stamp {
        case "title": return t.ready("chapters") && t.absent("show-cast")
        case "chapter": return t.ready("show-cast") && t.absent("portrait-close")
        case "hide": return t.absent("portrait-preview-close") && t.absent("portrait-hide") && t.ready("portrait-stage")
        default:break
        }
        let token=stamp.components(separatedBy:"=")
        guard token.count==2 else {return false}
        let expected=token[1].components(separatedBy:"/")
        let observed=t.value(token[0])
        guard !observed.isEmpty else {return false}
        if expected.count==2, let seed {
            guard expected[seed]==observed else {return false}
        } else if !expected.contains(observed) {return false}
        if token[0]=="portrait-preview-close" {
            return t.present("portrait-stage") && t.ready("portrait-export")
        }
        return true
    }
    private func result(_ code:String,key:String)->Bool {
        switch code {
        case "-":return true
        case "home":return t.present("portrait-home-1") && t.absent("portrait-preview-close")
        case "pose":return t.present("portrait-pose-0") && t.absent("portrait-home-1")
        case "face":return t.present("portrait-expression-0") && t.present("portrait-reserved")
        case "page0":return t.present("portrait-expression-0") && t.absent("portrait-preserved-0")
        case "bg":return t.present("portrait-background-0")
        case "reserve":return t.present("portrait-preserved-0") && t.absent("portrait-expression-0")
        case "selected":return t.selected(key)
        case "cleared0","cleared1","cleared2":
            let tile="portrait-home-"+String(code.suffix(1))
            return t.present(tile) && !t.get(tile).isSelected
        default:return false
        }
    }
    private mutating func cycle(_ mode:String,_ table:String) throws {
        try t.launch(["-ClassicDemo","-R8Views"],env:["PORTRAIT_ROUTE":mode]) { state("title") }
        var step=0
        for line in table.split(separator:"\n") {
            let row=String(line).components(separatedBy:"|")
            guard row.count==5 else {throw Invalid.route}
            let id=row[0], prior=row[1], next=row[2], rail=row[3], proof=row[4]
            if rail != "-" {
                step+=1
                let container:String
                let direction:EV14.Direction
                switch rail {
                case "grid":container="portrait-grid";direction = .up
                case "groups":container="portrait-groups";direction = .left
                case "fields":container="portrait-options";direction = .up
                case "top":container="portrait-options";direction = .down
                case "setup":container="ev14-groups";direction = .left
                default:throw Invalid.route
                }
                try t.seek(step,id,in:container,direction,limit:12) { state(prior) }
            }
            step+=1
            try t.tap(step,id,before:{ state(prior) }) {
                state(next) && result(proof,key:id)
            }
            if id=="show-cast" && mode=="indexAudit" {
                let v=t.value("portrait-close").components(separatedBy:".")
                guard let last=v.last, let flag=Int(last), flag==0 || flag==1 else {throw Invalid.route}
                seed=flag
            }
        }
    }
    static func run(_ method:Int,_ mode:String,_ table:String) throws {
        let t=EV14(method)
        defer { t.close() }
        for _ in 1...2 {
            var probe=EV14Portrait(t:t)
            try probe.cycle(mode,table)
        }
        try t.finish()
    }
}

extension EV14Tests {
    @MainActor func testPortrait210() throws {
        continueAfterFailure=false
        try EV14Portrait.run(210, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-4|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.1.-1.2.0.6.0/5.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.1.-1.2.1.6.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.1.-1.2.0.6.0/5.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.1.-1.2.1.6.1|portrait-close=0.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-5|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.4.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.1.-1.2.0.7.0/5.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.1.-1.2.1.7.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.1.-1.2.0.7.0/5.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.1.-1.2.1.7.1|portrait-close=0.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-6|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.5.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.1.-1.2.0.8.0/5.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.1.-1.2.1.8.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.1.-1.2.0.8.0/5.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.1.-1.2.1.8.1|portrait-close=0.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-7|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.6.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.1.-1.2.0.9.0/5.0.1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.1.-1.2.1.9.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.1.-1.2.0.9.0/5.0.1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.1.-1.2.1.9.1|portrait-close=0.0.1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.0.0.0.7.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait211() throws {
        continueAfterFailure=false
        try EV14Portrait.run(211, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-8|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.1.-1.2.0.10.0/5.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.1.-1.2.1.10.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.1.-1.2.0.10.0/5.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.1.-1.2.1.10.1|portrait-close=0.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-9|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.8.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.1.-1.2.0.11.0/5.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.1.-1.2.1.11.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.1.-1.2.0.11.0/5.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.1.-1.2.1.11.1|portrait-close=0.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-10|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.9.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.1.-1.2.0.12.0/5.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.1.-1.2.1.12.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.1.-1.2.0.12.0/5.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.1.-1.2.1.12.1|portrait-close=0.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-11|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.10.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.1.-1.2.0.13.0/5.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.1.-1.2.1.13.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.1.-1.2.0.13.0/5.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.1.-1.2.1.13.1|portrait-close=0.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-12|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.11.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.1.-1.2.0.14.0/5.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.1.-1.2.1.14.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.1.-1.2.0.14.0/5.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.1.-1.2.1.14.1|portrait-close=0.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-13|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.12.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.1.-1.2.0.15.0/5.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.1.-1.2.1.15.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.1.-1.2.0.15.0/5.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.1.-1.2.1.15.1|portrait-close=0.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-14|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.13.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.1.-1.2.0.16.0/5.0.1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.1.-1.2.1.16.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.1.-1.2.0.16.0/5.0.1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.1.-1.2.1.16.1|portrait-close=0.0.1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.0.0.0.14.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait212() throws {
        continueAfterFailure=false
        try EV14Portrait.run(212, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-15|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.1.-1.2.0.17.0/5.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.1.-1.2.1.17.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.1.-1.2.0.17.0/5.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.1.-1.2.1.17.1|portrait-close=0.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-16|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.15.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.1.-1.2.0.18.0/5.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.1.-1.2.1.18.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.1.-1.2.0.18.0/5.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.1.-1.2.1.18.1|portrait-close=0.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-17|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.16.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.1.-1.2.0.19.0/5.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.1.-1.2.1.19.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.1.-1.2.0.19.0/5.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.1.-1.2.1.19.1|portrait-close=0.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-18|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.17.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.1.-1.2.0.20.0/5.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.1.-1.2.1.20.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.1.-1.2.0.20.0/5.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.1.-1.2.1.20.1|portrait-close=0.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-19|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.18.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.1.-1.2.0.21.0/5.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.1.-1.2.1.21.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.1.-1.2.0.21.0/5.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.1.-1.2.1.21.1|portrait-close=0.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-20|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.19.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.1.-1.2.0.22.0/5.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.1.-1.2.1.22.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.1.-1.2.0.22.0/5.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.1.-1.2.1.22.1|portrait-close=0.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-21|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.20.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.1.-1.2.0.23.0/5.0.1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.1.-1.2.1.23.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.1.-1.2.0.23.0/5.0.1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.1.-1.2.1.23.1|portrait-close=0.0.1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.0.0.0.21.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait213() throws {
        continueAfterFailure=false
        try EV14Portrait.run(213, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-22|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.1.-1.2.0.24.0/5.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.1.-1.2.1.24.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.1.-1.2.0.24.0/5.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.1.-1.2.1.24.1|portrait-close=0.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-23|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.22.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.1.-1.2.0.25.0/5.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.1.-1.2.1.25.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.1.-1.2.0.25.0/5.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.1.-1.2.1.25.1|portrait-close=0.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-24|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.23.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.1.-1.2.0.26.0/5.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.1.-1.2.1.26.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.1.-1.2.0.26.0/5.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.1.-1.2.1.26.1|portrait-close=0.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-25|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.24.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.1.-1.2.0.27.0/5.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.1.-1.2.1.27.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.1.-1.2.0.27.0/5.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.1.-1.2.1.27.1|portrait-close=0.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-26|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.25.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.1.-1.2.0.28.0/5.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.1.-1.2.1.28.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.1.-1.2.0.28.0/5.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.1.-1.2.1.28.1|portrait-close=0.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-expression-27|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.26.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1.-1.2.0.29.0/5.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1.-1.2.1.29.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1.-1.2.0.29.0/5.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1.-1.2.1.29.1|portrait-close=0.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-28|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.27.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.1.-1.2.0.30.0/5.0.1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.1.-1.2.1.30.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.1.-1.2.0.30.0/5.0.1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.1.-1.2.1.30.1|portrait-close=0.0.1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.0.0.0.28.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait214() throws {
        continueAfterFailure=false
        try EV14Portrait.run(214, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-29|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1.-1.2.0.31.0/5.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1.-1.2.1.31.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1.-1.2.0.31.0/5.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1.-1.2.1.31.1|portrait-close=0.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-30|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.29.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1.-1.2.0.32.0/5.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1.-1.2.1.32.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1.-1.2.0.32.0/5.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1.-1.2.1.32.1|portrait-close=0.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-31|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.30.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1.-1.2.0.33.0/5.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1.-1.2.1.33.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1.-1.2.0.33.0/5.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1.-1.2.1.33.1|portrait-close=0.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-32|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.31.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1.-1.2.0.34.0/5.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1.-1.2.1.34.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1.-1.2.0.34.0/5.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1.-1.2.1.34.1|portrait-close=0.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-33|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.32.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1.-1.2.0.35.0/5.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1.-1.2.1.35.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1.-1.2.0.35.0/5.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1.-1.2.1.35.1|portrait-close=0.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-34|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.33.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1.-1.2.0.36.0/5.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1.-1.2.1.36.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1.-1.2.0.36.0/5.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1.-1.2.1.36.1|portrait-close=0.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-35|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.34.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.1.-1.2.0.37.0/5.0.1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.1.-1.2.1.37.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.1.-1.2.0.37.0/5.0.1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.1.-1.2.1.37.1|portrait-close=0.0.1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.0.0.0.35.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait215() throws {
        continueAfterFailure=false
        try EV14Portrait.run(215, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-36|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1.-1.2.0.38.0/5.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1.-1.2.1.38.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1.-1.2.0.38.0/5.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1.-1.2.1.38.1|portrait-close=0.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-37|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.36.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1.-1.2.0.39.0/5.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1.-1.2.1.39.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1.-1.2.0.39.0/5.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1.-1.2.1.39.1|portrait-close=0.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-38|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.37.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1.-1.2.0.40.0/5.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1.-1.2.1.40.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1.-1.2.0.40.0/5.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1.-1.2.1.40.1|portrait-close=0.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-39|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.38.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1.-1.2.0.41.0/5.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1.-1.2.1.41.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1.-1.2.0.41.0/5.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1.-1.2.1.41.1|portrait-close=0.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-40|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.39.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1.-1.2.0.42.0/5.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1.-1.2.1.42.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1.-1.2.0.42.0/5.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1.-1.2.1.42.1|portrait-close=0.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-41|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.40.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1.-1.2.0.43.0/5.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1.-1.2.1.43.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1.-1.2.0.43.0/5.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1.-1.2.1.43.1|portrait-close=0.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-42|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.41.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.1.-1.2.0.44.0/5.0.1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.1.-1.2.1.44.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.1.-1.2.0.44.0/5.0.1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.1.-1.2.1.44.1|portrait-close=0.0.1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.0.0.0.42.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait216() throws {
        continueAfterFailure=false
        try EV14Portrait.run(216, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-43|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1.-1.2.0.45.0/5.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1.-1.2.1.45.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1.-1.2.0.45.0/5.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1.-1.2.1.45.1|portrait-close=0.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-44|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.43.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1.-1.2.0.46.0/5.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1.-1.2.1.46.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1.-1.2.0.46.0/5.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1.-1.2.1.46.1|portrait-close=0.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-45|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.44.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1.-1.2.0.47.0/5.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1.-1.2.1.47.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1.-1.2.0.47.0/5.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1.-1.2.1.47.1|portrait-close=0.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-46|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.45.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1.-1.2.0.48.0/5.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1.-1.2.1.48.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1.-1.2.0.48.0/5.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1.-1.2.1.48.1|portrait-close=0.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-47|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.46.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1.-1.2.0.49.0/5.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1.-1.2.1.49.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1.-1.2.0.49.0/5.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1.-1.2.1.49.1|portrait-close=0.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-48|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.47.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1.-1.2.0.50.0/5.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1.-1.2.1.50.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1.-1.2.0.50.0/5.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1.-1.2.1.50.1|portrait-close=0.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-49|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.48.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.1.-1.2.0.51.0/5.0.1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.1.-1.2.1.51.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.1.-1.2.0.51.0/5.0.1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.1.-1.2.1.51.1|portrait-close=0.0.1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.0.0.0.49.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait217() throws {
        continueAfterFailure=false
        try EV14Portrait.run(217, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-50|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1.-1.2.0.52.0/5.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1.-1.2.1.52.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1.-1.2.0.52.0/5.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1.-1.2.1.52.1|portrait-close=0.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-51|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.50.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1.-1.2.0.53.0/5.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1.-1.2.1.53.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1.-1.2.0.53.0/5.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1.-1.2.1.53.1|portrait-close=0.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-52|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.51.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1.-1.2.0.54.0/5.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1.-1.2.1.54.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1.-1.2.0.54.0/5.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1.-1.2.1.54.1|portrait-close=0.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-53|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.52.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1.-1.2.0.55.0/5.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1.-1.2.1.55.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1.-1.2.0.55.0/5.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1.-1.2.1.55.1|portrait-close=0.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-54|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.53.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1.-1.2.0.56.0/5.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1.-1.2.1.56.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1.-1.2.0.56.0/5.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1.-1.2.1.56.1|portrait-close=0.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-55|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.54.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1.-1.2.0.57.0/5.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1.-1.2.1.57.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1.-1.2.0.57.0/5.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1.-1.2.1.57.1|portrait-close=0.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-56|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.55.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.1.-1.2.0.58.0/5.0.1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.1.-1.2.1.58.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.1.-1.2.0.58.0/5.0.1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.1.-1.2.1.58.1|portrait-close=0.0.1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.0.0.0.56.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait218() throws {
        continueAfterFailure=false
        try EV14Portrait.run(218, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-57|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1.-1.2.0.59.0/5.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1.-1.2.1.59.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1.-1.2.0.59.0/5.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1.-1.2.1.59.1|portrait-close=0.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-58|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.57.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1.-1.2.0.60.0/5.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1.-1.2.1.60.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1.-1.2.0.60.0/5.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1.-1.2.1.60.1|portrait-close=0.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-59|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.58.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1.-1.2.0.61.0/5.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1.-1.2.1.61.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1.-1.2.0.61.0/5.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1.-1.2.1.61.1|portrait-close=0.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-60|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.59.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1.-1.2.0.62.0/5.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1.-1.2.1.62.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1.-1.2.0.62.0/5.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1.-1.2.1.62.1|portrait-close=0.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-61|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.60.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1.-1.2.0.63.0/5.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1.-1.2.1.63.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1.-1.2.0.63.0/5.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1.-1.2.1.63.1|portrait-close=0.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-62|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.61.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1.-1.2.0.64.0/5.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1.-1.2.1.64.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1.-1.2.0.64.0/5.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1.-1.2.1.64.1|portrait-close=0.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-63|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.62.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.1.-1.2.0.65.0/5.0.1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.1.-1.2.1.65.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.1.-1.2.0.65.0/5.0.1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.1.-1.2.1.65.1|portrait-close=0.0.1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.0.0.0.63.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait219() throws {
        continueAfterFailure=false
        try EV14Portrait.run(219, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-64|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1.-1.2.0.66.0/5.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1.-1.2.1.66.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1.-1.2.0.66.0/5.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1.-1.2.1.66.1|portrait-close=0.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-65|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.64.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1.-1.2.0.67.0/5.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1.-1.2.1.67.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1.-1.2.0.67.0/5.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1.-1.2.1.67.1|portrait-close=0.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-66|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.65.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1.-1.2.0.68.0/5.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1.-1.2.1.68.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1.-1.2.0.68.0/5.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1.-1.2.1.68.1|portrait-close=0.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-67|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.66.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1.-1.2.0.69.0/5.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1.-1.2.1.69.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1.-1.2.0.69.0/5.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1.-1.2.1.69.1|portrait-close=0.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-68|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.67.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1.-1.2.0.70.0/5.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1.-1.2.1.70.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1.-1.2.0.70.0/5.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1.-1.2.1.70.1|portrait-close=0.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-69|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.68.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1.-1.2.0.71.0/5.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1.-1.2.1.71.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1.-1.2.0.71.0/5.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1.-1.2.1.71.1|portrait-close=0.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-70|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.69.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.1.-1.2.0.72.0/5.0.1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.1.-1.2.1.72.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.1.-1.2.0.72.0/5.0.1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.1.-1.2.1.72.1|portrait-close=0.0.1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.0.0.0.70.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait220() throws {
        continueAfterFailure=false
        try EV14Portrait.run(220, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-71|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1.-1.2.0.73.0/5.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1.-1.2.1.73.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1.-1.2.0.73.0/5.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1.-1.2.1.73.1|portrait-close=0.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-72|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.71.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1.-1.2.0.74.0/5.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1.-1.2.1.74.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1.-1.2.0.74.0/5.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1.-1.2.1.74.1|portrait-close=0.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-73|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.72.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1.-1.2.0.75.0/5.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1.-1.2.1.75.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1.-1.2.0.75.0/5.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1.-1.2.1.75.1|portrait-close=0.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-74|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.73.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1.-1.2.0.76.0/5.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1.-1.2.1.76.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1.-1.2.0.76.0/5.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1.-1.2.1.76.1|portrait-close=0.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-75|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.74.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1.-1.2.0.77.0/5.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1.-1.2.1.77.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1.-1.2.0.77.0/5.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1.-1.2.1.77.1|portrait-close=0.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-76|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.75.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1.-1.2.0.78.0/5.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1.-1.2.1.78.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1.-1.2.0.78.0/5.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1.-1.2.1.78.1|portrait-close=0.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-77|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.76.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.1.-1.2.0.79.0/5.0.1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.1.-1.2.1.79.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.1.-1.2.0.79.0/5.0.1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.1.-1.2.1.79.1|portrait-close=0.0.1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.0.0.0.77.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
    @MainActor func testPortrait221() throws {
        continueAfterFailure=false
        try EV14Portrait.run(221, "indexAudit", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-78|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1.-1.2.0.80.0/5.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1.-1.2.1.80.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1.-1.2.0.80.0/5.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1.-1.2.1.80.1|portrait-close=0.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-79|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.78.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1.-1.2.0.81.0/5.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1.-1.2.1.81.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1.-1.2.0.81.0/5.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1.-1.2.1.81.1|portrait-close=0.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-80|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.79.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1.-1.2.0.82.0/5.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1.-1.2.1.82.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1.-1.2.0.82.0/5.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1.-1.2.1.82.1|portrait-close=0.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-81|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.80.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1.-1.2.0.83.0/5.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1.-1.2.1.83.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1.-1.2.0.83.0/5.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1.-1.2.1.83.1|portrait-close=0.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-82|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.81.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1.-1.2.0.84.0/5.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1.-1.2.1.84.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1.-1.2.0.84.0/5.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1.-1.2.1.84.1|portrait-close=0.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-home-1|portrait-close=0.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1|portrait-back=1.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1|-|pose
        portrait-pose-0|portrait-back=1.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0/1.0.1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1|grid|face
        portrait-next|portrait-back=2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0/2.0.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-next|portrait-back=2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0/2.1.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1|-|-
        portrait-expression-83|portrait-back=2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.0/2.2.1.-1.0.0.0.0.-1.-1.-1.-1.-1.-1.0.0.0.82.-1.-1.-1.-1.-1.-1.1|portrait-preview-close=5.0.1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.1.-1.2.0.85.0/5.0.1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.1.-1.2.1.85.1|grid|-
        portrait-preview-close|portrait-preview-close=5.0.1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.1.-1.2.0.85.0/5.0.1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.1.-1.2.1.85.1|portrait-close=0.0.1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.1|-|home
        portrait-close|portrait-close=0.0.1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.0/0.0.1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.0.0.0.83.-1.-1.-1.-1.-1.-1.1|chapter|-|-
        """)
    }
}
#endif
