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
@MainActor private struct EV14Choices {
    enum Invalid:Error {case badStep}
    let t:EV14
    func state(_ target:String)->Bool {
        switch target {
        case "title":return t.ready("chapters") && t.absent("show-cast")
        case "chapter":return t.ready("show-cast") && t.absent("portrait-close")
        case "concealed":return t.absent("portrait-close") && t.absent("portrait-hide") && t.ready("portrait-stage")
        case "result":return t.ready("portrait-result-close") && t.ready("portrait-result-export") && t.present("portrait-result")
        case "choose-face","choose-actor","choose-pose":
            let key=String(target.dropFirst(7))
            return t.ready(key+"-item-1") && t.absent("portrait-close")
        default:
            let fields=target.components(separatedBy:"=")
            return fields.count==2 && t.value(fields[0])==fields[1]
        }
    }
    func result(_ proof:String,_ key:String)->Bool {
        switch proof {
        case "-":return true
        case "main":return t.ready("portrait-close") && t.present("portrait-stage")
        case "edge":
            let left=key.hasSuffix("Left")
            let peer=String(key.dropLast(left ? 4:5))+(left ? "Right":"Left")
            return t.present(key) && !t.get(key).isEnabled && t.ready(peer)
        case "selected":return t.selected(key)
        case "clear":return t.present(key) && !t.get(key).isEnabled
        case "front0","front1":return t.label(key)==(proof=="front1" ? "中位在前":"中位在后")
        case "accessory0","accessory2":return t.value(key)==(proof=="accessory2" ? "开":"关")
        case "chosenactor","chosenface","chosenpose":
            let name=String(proof.dropFirst(6))
            return t.absent(key) && t.present("portrait-stage") && t.value(name+"-list").hasSuffix(name=="pose" ? " 2 / 3":" 2 / 2")
        default:return false
        }
    }
    func cycle(_ mode:String,_ table:String)throws {
        try t.launch(["-ClassicDemo","-R8Views"],env:["PORTRAIT_ROUTE":mode]) { state("title") }
        var step=0
        for line in table.split(separator:"\n") {
            let row=String(line).components(separatedBy:"|")
            guard row.count==5 else {throw Invalid.badStep}
            let key=row[0],prior=row[1],next=row[2],rail=row[3],check=row[4]
            if rail != "-" {
                step+=1
                let container:String
                let direction:EV14.Direction
                switch rail {
                case "fields":container="portrait-options";direction = .up
                case "top":container="portrait-options";direction = .down
                case "setup":container="ev14-groups";direction = .left
                default:throw Invalid.badStep
                }
                try t.seek(step,key,in:container,direction,limit:12,timeout:35) { state(prior) }
            }
            step+=1
            try t.tap(step,key,before:{ state(prior) }) { state(next) && result(check,key) }
        }
    }
    static func run(_ number:Int,_ mode:String,_ table:String)throws {
        let t=EV14(number)
        defer { t.close() }
        for _ in 1...2 {try EV14Choices(t:t).cycle(mode,table)}
        try t.finish()
    }
}

extension EV14Tests {
    @MainActor func testPortrait260() throws {
        continueAfterFailure=false
        try EV14Choices.run(260, "main14", """
        chapters|title|chapter|-|-
        show-cast|chapter|portrait-close=1.1.0.-1.0.0.0.0.0.-1.0.0|-|main
        portrait-variant-accessory|portrait-close=1.1.0.-1.0.0.0.0.0.-1.0.0|portrait-close=1.1.0.-1.0.0.0.2.0.-1.0.0|-|accessory2
        portrait-variant-accessory|portrait-close=1.1.0.-1.0.0.0.2.0.-1.0.0|portrait-close=1.1.0.-1.0.0.0.0.0.-1.0.0|-|accessory0
        pose-next|portrait-close=1.1.0.-1.0.0.0.0.0.-1.0.0|portrait-close=1.1.0.-1.0.0.0.1.0.-1.0.0|fields|-
        pose-previous|portrait-close=1.1.0.-1.0.0.0.1.0.-1.0.0|portrait-close=1.1.0.-1.0.0.0.0.0.-1.0.0|fields|-
        pose-list|portrait-close=1.1.0.-1.0.0.0.0.0.-1.0.0|choose-pose|fields|-
        pose-item-1|choose-pose|portrait-close=1.1.0.-1.0.0.0.1.0.-1.0.0|-|chosenpose
        actor-next|portrait-close=1.1.0.-1.0.0.0.1.0.-1.0.0|portrait-close=1.1.0.-1.0.0.1.0.0.-1.0.0|top|-
        actor-previous|portrait-close=1.1.0.-1.0.0.1.0.0.-1.0.0|portrait-close=1.1.0.-1.0.0.0.0.0.-1.0.0|fields|-
        actor-list|portrait-close=1.1.0.-1.0.0.0.0.0.-1.0.0|choose-actor|fields|-
        actor-item-1|choose-actor|portrait-close=1.1.0.-1.0.0.1.0.0.-1.0.0|-|chosenactor
        face-next|portrait-close=1.1.0.-1.0.0.1.0.0.-1.0.0|portrait-close=1.1.0.-1.0.0.1.0.1.-1.0.0|fields|-
        face-previous|portrait-close=1.1.0.-1.0.0.1.0.1.-1.0.0|portrait-close=1.1.0.-1.0.0.1.0.0.-1.0.0|fields|-
        face-list|portrait-close=1.1.0.-1.0.0.1.0.0.-1.0.0|choose-face|fields|-
        face-item-1|choose-face|portrait-close=1.1.0.-1.0.0.1.0.1.-1.0.0|-|chosenface
        portrait-close|portrait-close=1.1.0.-1.0.0.1.0.1.-1.0.0|chapter|-|-
        """)
    }
}
#endif
