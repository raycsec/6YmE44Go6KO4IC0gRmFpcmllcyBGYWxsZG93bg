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
    private var sample=Reading(); private var ready17=Reading(); private var site17=0,channel17=0; private var sawManage18=false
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
        ready17=r; return r.matches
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
        FileHandle.standardOutput.write(Data(("EV14 \(row)\n"+tail17(next)).utf8))
    }
    private func begin(_ key:Int,_ action:Int)throws {
        guard !closed,(100...999).contains(method),(1...99).contains(round),
              phase == -1 || phase==3 && kind != 11 else {throw Fault.sequence}
        if key != 0 && key != 10000 {
            guard (1...9999).contains(key),steps.insert(key).inserted else {throw Fault.sequence}
        } else if key==0 ? !(1...2).contains(action) : action != 11 {throw Fault.sequence}
        reset17();step=key;kind=action;sample=Reading()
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
            reset17(); if predicate() {return}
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

// Public UI only. Buttons are always touched through the common EV14 guard.
// The scroll view itself has no identifier in ArtCollection or the manager.
@MainActor private struct EV14AlbumVariant {
    let t: EV14
    func index() -> Bool {
        t.ready("art-done") && t.absent("art-index") && t.absent("art-collection")
    }
    func manager() -> Bool {
        t.ready("panel-done") && t.present("art-collection") && t.absent("art-done")
    }
    func page(_ title: String) -> Bool {
        t.label("art-edition-sheet") == title && t.value("art-edition-sheet") == "100%" &&
        t.ready("art-index") && t.absent("art-done")
    }
    func endpoint(_ id: String, disabled: Bool) -> Bool {
        if disabled { return t.present(id) && !t.get(id).isEnabled }
        return t.ready(id)
    }
    func displayed(_ title: String, _ i: Int, _ n: Int) -> Bool {
        page(title) && t.ready("art-edition-export") &&
        endpoint("art-previous", disabled: i == 1) && endpoint("art-next", disabled: i == n)
    }
    func concealed(_ title: String) -> Bool {
        t.absent("art-index") && t.absent("art-edition-text") && t.absent("art-edition-hide") &&
        t.label("art-edition-sheet") == title && t.value("art-edition-sheet") == "100%"
    }
    func exposedMargin() -> Bool {
        let frame = t.rect("media-restore-controls")
        let sheet = t.rect("art-edition-sheet")
        let x = frame.minX + frame.width * 0.10
        return !frame.isEmpty && !sheet.isEmpty && x - frame.minX >= 22 &&
            x + 22 <= sheet.minX && sheet.minY <= frame.midY && frame.midY <= sheet.maxY
    }
}

extension EV14Tests {
    @MainActor func testAlbumGroup122() throws {
        continueAfterFailure = false
        let t = EV14(122)
        defer { t.close() }
        let a = EV14AlbumVariant(t: t)
        try t.launch(["-SessionCheck", "-TitleNavigation", "-EV14Album122"]) { t.check17(1,true,t.ready("manage")) && t.check17(2,true,t.ready("start")) }
        try t.tap(1001, "manage", before: { t.check17(3,true,t.ready("start")) && t.check17(4,false,t.absent("art-collection")) }) {
            t.check17(5,true,t.ready("panel-done")) && t.check17(6,false,t.present("art-collection")) && t.check17(7,false,t.absent("art-done")) && t.check17(8,false,t.absent("start"))
        }
        try t.seek(1002, "art-collection", in: t.app.scrollViews.containing(.button, identifier: "art-collection"), .up) {
            t.ready("panel-done")
        }
        try t.tap(1003, "art-collection", before: { t.check17(9,true,t.ready("panel-done")) && t.check17(10,false,t.present("art-collection")) && t.check17(11,false,t.absent("art-done")) }) {
            t.check17(12,true,t.ready("art-done")) && t.check17(13,false,t.absent("art-index")) && t.check17(14,false,t.absent("art-collection")) && t.check17(15,true,t.ready("art-entry-aboutSheet"))
        }
        try t.seek(1004, "art-entry-aboutSheet", in: t.app.scrollViews.containing(.button, identifier: "art-entry-aboutSheet"), .up) {
            t.ready("art-done")
        }
        try t.tap(914, "art-entry-aboutSheet", before: { a.index() && t.label("art-entry-aboutSheet") == "作品信息" }) {
            a.displayed("作品信息", 1, 7)
        }
        try t.tap(1005, "art-index", before: { a.displayed("作品信息", 1, 7) }) {
            a.index() && t.selected("art-entry-aboutSheet") && t.ready("art-entry-aboutSheet") && t.absent("art-edition-sheet")
        }
        try t.seek(1006, "art-entry-credit2", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit2"), .up) {
            t.ready("art-done")
        }
        try t.tap(921, "art-entry-credit2", before: { a.index() && t.label("art-entry-credit2") == "制作人员 2" }) {
            a.displayed("制作人员 2", 2, 7)
        }
        try t.tap(1007, "art-index", before: { a.displayed("制作人员 2", 2, 7) }) {
            a.index() && t.selected("art-entry-credit2") && t.ready("art-entry-credit2") && t.absent("art-edition-sheet")
        }
        try t.seek(1008, "art-entry-credit3", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit3"), .up) {
            t.ready("art-done")
        }
        try t.tap(922, "art-entry-credit3", before: { a.index() && t.label("art-entry-credit3") == "制作人员 3" }) {
            a.displayed("制作人员 3", 3, 7)
        }
        try t.tap(1009, "art-index", before: { a.displayed("制作人员 3", 3, 7) }) {
            a.index() && t.selected("art-entry-credit3") && t.ready("art-entry-credit3") && t.absent("art-edition-sheet")
        }
        try t.seek(1010, "art-entry-credit4", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit4"), .up) {
            t.ready("art-done")
        }
        try t.tap(923, "art-entry-credit4", before: { a.index() && t.label("art-entry-credit4") == "制作人员 4" }) {
            a.displayed("制作人员 4", 4, 7)
        }
        try t.tap(1011, "art-index", before: { a.displayed("制作人员 4", 4, 7) }) {
            a.index() && t.selected("art-entry-credit4") && t.ready("art-entry-credit4") && t.absent("art-edition-sheet")
        }
        try t.seek(1012, "art-entry-credit5", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit5"), .up) {
            t.ready("art-done")
        }
        try t.tap(924, "art-entry-credit5", before: { a.index() && t.label("art-entry-credit5") == "制作人员 5" }) {
            a.displayed("制作人员 5", 5, 7)
        }
        try t.tap(1013, "art-index", before: { a.displayed("制作人员 5", 5, 7) }) {
            a.index() && t.selected("art-entry-credit5") && t.ready("art-entry-credit5") && t.absent("art-edition-sheet")
        }
        try t.seek(1014, "art-entry-credit6", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit6"), .up) {
            t.ready("art-done")
        }
        try t.tap(925, "art-entry-credit6", before: { a.index() && t.label("art-entry-credit6") == "制作人员 6" }) {
            a.displayed("制作人员 6", 6, 7)
        }
        try t.tap(1015, "art-index", before: { a.displayed("制作人员 6", 6, 7) }) {
            a.index() && t.selected("art-entry-credit6") && t.ready("art-entry-credit6") && t.absent("art-edition-sheet")
        }
        try t.seek(1016, "art-entry-credit7", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit7"), .up) {
            t.ready("art-done")
        }
        try t.tap(926, "art-entry-credit7", before: { a.index() && t.label("art-entry-credit7") == "制作人员 7" }) {
            a.displayed("制作人员 7", 7, 7)
        }
        try t.tap(1017, "art-index", before: { a.displayed("制作人员 7", 7, 7) }) {
            a.index() && t.selected("art-entry-credit7") && t.ready("art-entry-credit7") && t.absent("art-edition-sheet")
        }
        try t.tap(1018, "art-done", before: { a.index() && t.absent("art-edition-sheet") }) {
            a.manager() && t.absent("manage")
        }
        try t.tap(1019, "panel-done", before: { a.manager() }) {
            t.ready("manage") && t.ready("start") && t.absent("art-collection")
        }
        try t.finish()
    }

    @MainActor func testAlbumGroup123() throws {
        continueAfterFailure = false
        let t = EV14(123)
        defer { t.close() }
        let a = EV14AlbumVariant(t: t)
        try t.launch(["-SessionCheck", "-TitleNavigation", "-EV14Album123"]) { t.check17(16,true,t.ready("manage")) && t.check17(17,true,t.ready("start")) }
        try t.tap(1001, "manage", before: { t.check17(18,true,t.ready("start")) && t.check17(19,false,t.absent("art-collection")) }) {
            t.check17(20,true,t.ready("panel-done")) && t.check17(21,false,t.present("art-collection")) && t.check17(22,false,t.absent("art-done")) && t.check17(23,false,t.absent("start"))
        }
        try t.seek(1002, "art-collection", in: t.app.scrollViews.containing(.button, identifier: "art-collection"), .up) {
            t.ready("panel-done")
        }
        try t.tap(1003, "art-collection", before: { t.check17(24,true,t.ready("panel-done")) && t.check17(25,false,t.present("art-collection")) && t.check17(26,false,t.absent("art-done")) }) {
            t.check17(27,true,t.ready("art-done")) && t.check17(28,false,t.absent("art-index")) && t.check17(29,false,t.absent("art-collection")) && t.check17(30,true,t.ready("art-entry-credit8"))
        }
        try t.seek(1004, "art-entry-credit8", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit8"), .up) {
            t.ready("art-done")
        }
        try t.tap(927, "art-entry-credit8", before: { a.index() && t.label("art-entry-credit8") == "制作人员 8" }) {
            a.displayed("制作人员 8", 1, 7)
        }
        try t.tap(1005, "art-index", before: { a.displayed("制作人员 8", 1, 7) }) {
            a.index() && t.selected("art-entry-credit8") && t.ready("art-entry-credit8") && t.absent("art-edition-sheet")
        }
        try t.seek(1006, "art-entry-credit9", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit9"), .up) {
            t.ready("art-done")
        }
        try t.tap(928, "art-entry-credit9", before: { a.index() && t.label("art-entry-credit9") == "制作人员 9" }) {
            a.displayed("制作人员 9", 2, 7)
        }
        try t.tap(1007, "art-index", before: { a.displayed("制作人员 9", 2, 7) }) {
            a.index() && t.selected("art-entry-credit9") && t.ready("art-entry-credit9") && t.absent("art-edition-sheet")
        }
        try t.seek(1008, "art-entry-credit10", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit10"), .up) {
            t.ready("art-done")
        }
        try t.tap(916, "art-entry-credit10", before: { a.index() && t.label("art-entry-credit10") == "制作人员 10" }) {
            a.displayed("制作人员 10", 3, 7)
        }
        try t.tap(1009, "art-index", before: { a.displayed("制作人员 10", 3, 7) }) {
            a.index() && t.selected("art-entry-credit10") && t.ready("art-entry-credit10") && t.absent("art-edition-sheet")
        }
        try t.seek(1010, "art-entry-credit11", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit11"), .up) {
            t.ready("art-done")
        }
        try t.tap(917, "art-entry-credit11", before: { a.index() && t.label("art-entry-credit11") == "制作人员 11" }) {
            a.displayed("制作人员 11", 4, 7)
        }
        try t.tap(1011, "art-index", before: { a.displayed("制作人员 11", 4, 7) }) {
            a.index() && t.selected("art-entry-credit11") && t.ready("art-entry-credit11") && t.absent("art-edition-sheet")
        }
        try t.seek(1012, "art-entry-credit12", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit12"), .up) {
            t.ready("art-done")
        }
        try t.tap(918, "art-entry-credit12", before: { a.index() && t.label("art-entry-credit12") == "制作人员 12" }) {
            a.displayed("制作人员 12", 5, 7)
        }
        try t.tap(1013, "art-index", before: { a.displayed("制作人员 12", 5, 7) }) {
            a.index() && t.selected("art-entry-credit12") && t.ready("art-entry-credit12") && t.absent("art-edition-sheet")
        }
        try t.seek(1014, "art-entry-credit13", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit13"), .up) {
            t.ready("art-done")
        }
        try t.tap(919, "art-entry-credit13", before: { a.index() && t.label("art-entry-credit13") == "制作人员 13" }) {
            a.displayed("制作人员 13", 6, 7)
        }
        try t.tap(1015, "art-index", before: { a.displayed("制作人员 13", 6, 7) }) {
            a.index() && t.selected("art-entry-credit13") && t.ready("art-entry-credit13") && t.absent("art-edition-sheet")
        }
        try t.seek(1016, "art-entry-credit14", in: t.app.scrollViews.containing(.button, identifier: "art-entry-credit14"), .up) {
            t.ready("art-done")
        }
        try t.tap(920, "art-entry-credit14", before: { a.index() && t.label("art-entry-credit14") == "制作人员 14" }) {
            a.displayed("制作人员 14", 7, 7)
        }
        try t.tap(1017, "art-index", before: { a.displayed("制作人员 14", 7, 7) }) {
            a.index() && t.selected("art-entry-credit14") && t.ready("art-entry-credit14") && t.absent("art-edition-sheet")
        }
        try t.tap(1018, "art-done", before: { a.index() && t.absent("art-edition-sheet") }) {
            a.manager() && t.absent("manage")
        }
        try t.tap(1019, "panel-done", before: { a.manager() }) {
            t.ready("manage") && t.ready("start") && t.absent("art-collection")
        }
        try t.finish()
    }

    @MainActor func testAlbumGroup124() throws {
        continueAfterFailure = false
        let t = EV14(124)
        defer { t.close() }
        let a = EV14AlbumVariant(t: t)
        try t.launch(["-SessionCheck", "-TitleNavigation", "-EV14Album124"]) { t.check17(31,true,t.ready("manage")) && t.check17(32,true,t.ready("start")) }
        try t.tap(1001, "manage", before: { t.check17(33,true,t.ready("start")) && t.check17(34,false,t.absent("art-collection")) }) {
            t.check17(35,true,t.ready("panel-done")) && t.check17(36,false,t.present("art-collection")) && t.check17(37,false,t.absent("art-done")) && t.check17(38,false,t.absent("start"))
        }
        try t.seek(1002, "art-collection", in: t.app.scrollViews.containing(.button, identifier: "art-collection"), .up) {
            t.ready("panel-done")
        }
        try t.tap(1003, "art-collection", before: { t.check17(39,true,t.ready("panel-done")) && t.check17(40,false,t.present("art-collection")) && t.check17(41,false,t.absent("art-done")) }) {
            t.check17(42,true,t.ready("art-done")) && t.check17(43,false,t.absent("art-index")) && t.check17(44,false,t.absent("art-collection")) && t.check17(45,true,t.ready("art-entry-staffMenuPage_0"))
        }
        try t.seek(1004, "art-entry-staffMenuPage_0", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staffMenuPage_0"), .up) {
            t.ready("art-done")
        }
        try t.tap(948, "art-entry-staffMenuPage_0", before: { a.index() && t.label("art-entry-staffMenuPage_0") == "制作组留言 1" }) {
            a.displayed("制作组留言 1", 1, 7)
        }
        try t.tap(1005, "art-index", before: { a.displayed("制作组留言 1", 1, 7) }) {
            a.index() && t.selected("art-entry-staffMenuPage_0") && t.ready("art-entry-staffMenuPage_0") && t.absent("art-edition-sheet")
        }
        try t.seek(1006, "art-entry-staffMenuPage_1", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staffMenuPage_1"), .up) {
            t.ready("art-done")
        }
        try t.tap(949, "art-entry-staffMenuPage_1", before: { a.index() && t.label("art-entry-staffMenuPage_1") == "制作组留言 2" }) {
            a.displayed("制作组留言 2", 2, 7)
        }
        try t.tap(1007, "art-index", before: { a.displayed("制作组留言 2", 2, 7) }) {
            a.index() && t.selected("art-entry-staffMenuPage_1") && t.ready("art-entry-staffMenuPage_1") && t.absent("art-edition-sheet")
        }
        try t.seek(1008, "art-entry-staffMenuPage_2", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staffMenuPage_2"), .up) {
            t.ready("art-done")
        }
        try t.tap(950, "art-entry-staffMenuPage_2", before: { a.index() && t.label("art-entry-staffMenuPage_2") == "制作组留言 3" }) {
            a.displayed("制作组留言 3", 3, 7)
        }
        try t.tap(1009, "art-index", before: { a.displayed("制作组留言 3", 3, 7) }) {
            a.index() && t.selected("art-entry-staffMenuPage_2") && t.ready("art-entry-staffMenuPage_2") && t.absent("art-edition-sheet")
        }
        try t.seek(1010, "art-entry-staffMenuPage_3", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staffMenuPage_3"), .up) {
            t.ready("art-done")
        }
        try t.tap(951, "art-entry-staffMenuPage_3", before: { a.index() && t.label("art-entry-staffMenuPage_3") == "制作组留言 4" }) {
            a.displayed("制作组留言 4", 4, 7)
        }
        try t.tap(1011, "art-index", before: { a.displayed("制作组留言 4", 4, 7) }) {
            a.index() && t.selected("art-entry-staffMenuPage_3") && t.ready("art-entry-staffMenuPage_3") && t.absent("art-edition-sheet")
        }
        try t.seek(1012, "art-entry-staffMenuPage_4", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staffMenuPage_4"), .up) {
            t.ready("art-done")
        }
        try t.tap(952, "art-entry-staffMenuPage_4", before: { a.index() && t.label("art-entry-staffMenuPage_4") == "制作组留言 5" }) {
            a.displayed("制作组留言 5", 5, 7)
        }
        try t.tap(1013, "art-index", before: { a.displayed("制作组留言 5", 5, 7) }) {
            a.index() && t.selected("art-entry-staffMenuPage_4") && t.ready("art-entry-staffMenuPage_4") && t.absent("art-edition-sheet")
        }
        try t.seek(1014, "art-entry-staffMenuPage_5", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staffMenuPage_5"), .up) {
            t.ready("art-done")
        }
        try t.tap(953, "art-entry-staffMenuPage_5", before: { a.index() && t.label("art-entry-staffMenuPage_5") == "制作组留言 6" }) {
            a.displayed("制作组留言 6", 6, 7)
        }
        try t.tap(1015, "art-index", before: { a.displayed("制作组留言 6", 6, 7) }) {
            a.index() && t.selected("art-entry-staffMenuPage_5") && t.ready("art-entry-staffMenuPage_5") && t.absent("art-edition-sheet")
        }
        try t.seek(1016, "art-entry-staffMenuPage_6", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staffMenuPage_6"), .up) {
            t.ready("art-done")
        }
        try t.tap(954, "art-entry-staffMenuPage_6", before: { a.index() && t.label("art-entry-staffMenuPage_6") == "制作组留言 7" }) {
            a.displayed("制作组留言 7", 7, 7)
        }
        try t.tap(1017, "art-index", before: { a.displayed("制作组留言 7", 7, 7) }) {
            a.index() && t.selected("art-entry-staffMenuPage_6") && t.ready("art-entry-staffMenuPage_6") && t.absent("art-edition-sheet")
        }
        try t.tap(1018, "art-done", before: { a.index() && t.absent("art-edition-sheet") }) {
            a.manager() && t.absent("manage")
        }
        try t.tap(1019, "panel-done", before: { a.manager() }) {
            t.ready("manage") && t.ready("start") && t.absent("art-collection")
        }
        try t.finish()
    }

    @MainActor func testAlbumGroup125() throws {
        continueAfterFailure = false
        let t = EV14(125)
        defer { t.close() }
        let a = EV14AlbumVariant(t: t)
        try t.launch(["-SessionCheck", "-TitleNavigation", "-EV14Album125"]) { t.check17(46,true,t.ready("manage")) && t.check17(47,true,t.ready("start")) }
        try t.tap(1001, "manage", before: { t.check17(48,true,t.ready("start")) && t.check17(49,false,t.absent("art-collection")) }) {
            t.check17(50,true,t.ready("panel-done")) && t.check17(51,false,t.present("art-collection")) && t.check17(52,false,t.absent("art-done")) && t.check17(53,false,t.absent("start"))
        }
        try t.seek(1002, "art-collection", in: t.app.scrollViews.containing(.button, identifier: "art-collection"), .up) {
            t.ready("panel-done")
        }
        try t.tap(1003, "art-collection", before: { t.check17(54,true,t.ready("panel-done")) && t.check17(55,false,t.present("art-collection")) && t.check17(56,false,t.absent("art-done")) }) {
            t.check17(57,true,t.ready("art-done")) && t.check17(58,false,t.absent("art-index")) && t.check17(59,false,t.absent("art-collection")) && t.check17(60,true,t.ready("art-entry-chronicleTips"))
        }
        try t.seek(1004, "art-entry-chronicleTips", in: t.app.scrollViews.containing(.button, identifier: "art-entry-chronicleTips"), .up) {
            t.ready("art-done")
        }
        try t.tap(915, "art-entry-chronicleTips", before: { a.index() && t.label("art-entry-chronicleTips") == "攻略提示" }) {
            a.displayed("攻略提示", 1, 8)
        }
        try t.tap(1005, "art-index", before: { a.displayed("攻略提示", 1, 8) }) {
            a.index() && t.selected("art-entry-chronicleTips") && t.ready("art-entry-chronicleTips") && t.absent("art-edition-sheet")
        }
        try t.seek(1006, "art-entry-staff01", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff01"), .up) {
            t.ready("art-done")
        }
        try t.tap(934, "art-entry-staff01", before: { a.index() && t.label("art-entry-staff01") == "制作人员 1" }) {
            a.displayed("制作人员 1", 2, 8)
        }
        try t.tap(1007, "art-index", before: { a.displayed("制作人员 1", 2, 8) }) {
            a.index() && t.selected("art-entry-staff01") && t.ready("art-entry-staff01") && t.absent("art-edition-sheet")
        }
        try t.seek(1008, "art-entry-staff02", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff02"), .up) {
            t.ready("art-done")
        }
        try t.tap(935, "art-entry-staff02", before: { a.index() && t.label("art-entry-staff02") == "制作人员 2" }) {
            a.displayed("制作人员 2", 3, 8)
        }
        try t.tap(1009, "art-index", before: { a.displayed("制作人员 2", 3, 8) }) {
            a.index() && t.selected("art-entry-staff02") && t.ready("art-entry-staff02") && t.absent("art-edition-sheet")
        }
        try t.seek(1010, "art-entry-staff03", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff03"), .up) {
            t.ready("art-done")
        }
        try t.tap(936, "art-entry-staff03", before: { a.index() && t.label("art-entry-staff03") == "制作人员 3" }) {
            a.displayed("制作人员 3", 4, 8)
        }
        try t.tap(1011, "art-index", before: { a.displayed("制作人员 3", 4, 8) }) {
            a.index() && t.selected("art-entry-staff03") && t.ready("art-entry-staff03") && t.absent("art-edition-sheet")
        }
        try t.seek(1012, "art-entry-staff04", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff04"), .up) {
            t.ready("art-done")
        }
        try t.tap(937, "art-entry-staff04", before: { a.index() && t.label("art-entry-staff04") == "制作人员 4" }) {
            a.displayed("制作人员 4", 5, 8)
        }
        try t.tap(1013, "art-index", before: { a.displayed("制作人员 4", 5, 8) }) {
            a.index() && t.selected("art-entry-staff04") && t.ready("art-entry-staff04") && t.absent("art-edition-sheet")
        }
        try t.seek(1014, "art-entry-staff05", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff05"), .up) {
            t.ready("art-done")
        }
        try t.tap(938, "art-entry-staff05", before: { a.index() && t.label("art-entry-staff05") == "制作人员 5" }) {
            a.displayed("制作人员 5", 6, 8)
        }
        try t.tap(1015, "art-index", before: { a.displayed("制作人员 5", 6, 8) }) {
            a.index() && t.selected("art-entry-staff05") && t.ready("art-entry-staff05") && t.absent("art-edition-sheet")
        }
        try t.seek(1016, "art-entry-staff06", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff06"), .up) {
            t.ready("art-done")
        }
        try t.tap(939, "art-entry-staff06", before: { a.index() && t.label("art-entry-staff06") == "制作人员 6" }) {
            a.displayed("制作人员 6", 7, 8)
        }
        try t.tap(1017, "art-index", before: { a.displayed("制作人员 6", 7, 8) }) {
            a.index() && t.selected("art-entry-staff06") && t.ready("art-entry-staff06") && t.absent("art-edition-sheet")
        }
        try t.seek(1018, "art-entry-staff07", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff07"), .up) {
            t.ready("art-done")
        }
        try t.tap(940, "art-entry-staff07", before: { a.index() && t.label("art-entry-staff07") == "制作人员 7" }) {
            a.displayed("制作人员 7", 8, 8)
        }
        try t.tap(1019, "art-index", before: { a.displayed("制作人员 7", 8, 8) }) {
            a.index() && t.selected("art-entry-staff07") && t.ready("art-entry-staff07") && t.absent("art-edition-sheet")
        }
        try t.tap(1020, "art-done", before: { a.index() && t.absent("art-edition-sheet") }) {
            a.manager() && t.absent("manage")
        }
        try t.tap(1021, "panel-done", before: { a.manager() }) {
            t.ready("manage") && t.ready("start") && t.absent("art-collection")
        }
        try t.finish()
    }

    @MainActor func testAlbumGroup126() throws {
        continueAfterFailure = false
        let t = EV14(126)
        defer { t.close() }
        let a = EV14AlbumVariant(t: t)
        try t.launch(["-SessionCheck", "-TitleNavigation", "-EV14Album126"]) { t.check17(61,true,t.ready("manage")) && t.check17(62,true,t.ready("start")) }
        try t.tap(1001, "manage", before: { t.check17(63,true,t.ready("start")) && t.check17(64,false,t.absent("art-collection")) }) {
            t.check17(65,true,t.ready("panel-done")) && t.check17(66,false,t.present("art-collection")) && t.check17(67,false,t.absent("art-done")) && t.check17(68,false,t.absent("start"))
        }
        try t.seek(1002, "art-collection", in: t.app.scrollViews.containing(.button, identifier: "art-collection"), .up) {
            t.ready("panel-done")
        }
        try t.tap(1003, "art-collection", before: { t.check17(69,true,t.ready("panel-done")) && t.check17(70,false,t.present("art-collection")) && t.check17(71,false,t.absent("art-done")) }) {
            t.check17(72,true,t.ready("art-done")) && t.check17(73,false,t.absent("art-index")) && t.check17(74,false,t.absent("art-collection")) && t.check17(75,true,t.ready("art-entry-staff08"))
        }
        try t.seek(1004, "art-entry-staff08", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff08"), .up) {
            t.ready("art-done")
        }
        try t.tap(941, "art-entry-staff08", before: { a.index() && t.label("art-entry-staff08") == "制作人员 8" }) {
            a.displayed("制作人员 8", 1, 7)
        }
        try t.tap(1005, "art-index", before: { a.displayed("制作人员 8", 1, 7) }) {
            a.index() && t.selected("art-entry-staff08") && t.ready("art-entry-staff08") && t.absent("art-edition-sheet")
        }
        try t.seek(1006, "art-entry-staff09", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff09"), .up) {
            t.ready("art-done")
        }
        try t.tap(942, "art-entry-staff09", before: { a.index() && t.label("art-entry-staff09") == "制作人员 9" }) {
            a.displayed("制作人员 9", 2, 7)
        }
        try t.tap(1007, "art-index", before: { a.displayed("制作人员 9", 2, 7) }) {
            a.index() && t.selected("art-entry-staff09") && t.ready("art-entry-staff09") && t.absent("art-edition-sheet")
        }
        try t.seek(1008, "art-entry-staff10", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff10"), .up) {
            t.ready("art-done")
        }
        try t.tap(943, "art-entry-staff10", before: { a.index() && t.label("art-entry-staff10") == "制作人员 10" }) {
            a.displayed("制作人员 10", 3, 7)
        }
        try t.tap(1009, "art-index", before: { a.displayed("制作人员 10", 3, 7) }) {
            a.index() && t.selected("art-entry-staff10") && t.ready("art-entry-staff10") && t.absent("art-edition-sheet")
        }
        try t.seek(1010, "art-entry-staff11", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff11"), .up) {
            t.ready("art-done")
        }
        try t.tap(944, "art-entry-staff11", before: { a.index() && t.label("art-entry-staff11") == "制作人员 11" }) {
            a.displayed("制作人员 11", 4, 7)
        }
        try t.tap(1011, "art-index", before: { a.displayed("制作人员 11", 4, 7) }) {
            a.index() && t.selected("art-entry-staff11") && t.ready("art-entry-staff11") && t.absent("art-edition-sheet")
        }
        try t.seek(1012, "art-entry-staff12", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff12"), .up) {
            t.ready("art-done")
        }
        try t.tap(945, "art-entry-staff12", before: { a.index() && t.label("art-entry-staff12") == "制作人员 12" }) {
            a.displayed("制作人员 12", 5, 7)
        }
        try t.tap(1013, "art-index", before: { a.displayed("制作人员 12", 5, 7) }) {
            a.index() && t.selected("art-entry-staff12") && t.ready("art-entry-staff12") && t.absent("art-edition-sheet")
        }
        try t.seek(1014, "art-entry-staff13", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff13"), .up) {
            t.ready("art-done")
        }
        try t.tap(946, "art-entry-staff13", before: { a.index() && t.label("art-entry-staff13") == "制作人员 13" }) {
            a.displayed("制作人员 13", 6, 7)
        }
        try t.tap(1015, "art-index", before: { a.displayed("制作人员 13", 6, 7) }) {
            a.index() && t.selected("art-entry-staff13") && t.ready("art-entry-staff13") && t.absent("art-edition-sheet")
        }
        try t.seek(1016, "art-entry-staff14", in: t.app.scrollViews.containing(.button, identifier: "art-entry-staff14"), .up) {
            t.ready("art-done")
        }
        try t.tap(947, "art-entry-staff14", before: { a.index() && t.label("art-entry-staff14") == "制作人员 14" }) {
            a.displayed("制作人员 14", 7, 7)
        }
        try t.tap(1017, "art-index", before: { a.displayed("制作人员 14", 7, 7) }) {
            a.index() && t.selected("art-entry-staff14") && t.ready("art-entry-staff14") && t.absent("art-edition-sheet")
        }
        try t.tap(1018, "art-done", before: { a.index() && t.absent("art-edition-sheet") }) {
            a.manager() && t.absent("manage")
        }
        try t.tap(1019, "panel-done", before: { a.manager() }) {
            t.ready("manage") && t.ready("start") && t.absent("art-collection")
        }
        try t.finish()
    }

    @MainActor func testAlbumGroup127() throws {
        continueAfterFailure = false
        let t = EV14(127)
        defer { t.close() }
        let a = EV14AlbumVariant(t: t)
        try t.launch(["-SessionCheck", "-TitleNavigation", "-EV14Album127"]) { t.check17(76,true,t.ready("skip-intro")) && t.check17(77,false,t.absent("manage")) }
        try t.tap(1001, "skip-intro", before: { t.check17(78,false,t.absent("manage")) }) {
            t.check17(79,true,t.ready("manage")) && t.check17(80,false,t.absent("skip-intro"))
        }
        try t.tap(1002, "manage", before: { t.check17(81,true,t.ready("start")) && t.check17(82,false,t.absent("art-collection")) }) {
            t.check17(83,true,t.ready("panel-done")) && t.check17(84,false,t.present("art-collection")) && t.check17(85,false,t.absent("art-done")) && t.check17(86,false,t.absent("start"))
        }
        try t.seek(1003, "art-collection", in: t.app.scrollViews.containing(.button, identifier: "art-collection"), .up) {
            t.ready("panel-done")
        }
        try t.tap(1004, "art-collection", before: { t.check17(87,true,t.ready("panel-done")) && t.check17(88,false,t.present("art-collection")) && t.check17(89,false,t.absent("art-done")) }) {
            t.check17(90,true,t.ready("art-done")) && t.check17(91,false,t.absent("art-index")) && t.check17(92,false,t.absent("art-collection")) && t.check17(93,true,t.ready("art-entry-splash1"))
        }
        try t.seek(1005, "art-entry-splash1", in: t.app.scrollViews.containing(.button, identifier: "art-entry-splash1"), .up) {
            t.ready("art-done")
        }
        try t.tap(931, "art-entry-splash1", before: { a.index() && t.label("art-entry-splash1") == "开场 1" }) {
            a.displayed("开场 1", 1, 3)
        }
        try t.tap(1006, "art-index", before: { a.displayed("开场 1", 1, 3) }) {
            a.index() && t.selected("art-entry-splash1") && t.ready("art-entry-splash1") && t.absent("art-edition-sheet")
        }
        try t.seek(1007, "art-entry-splash2", in: t.app.scrollViews.containing(.button, identifier: "art-entry-splash2"), .up) {
            t.ready("art-done")
        }
        try t.tap(932, "art-entry-splash2", before: { a.index() && t.label("art-entry-splash2") == "开场 2" }) {
            a.displayed("开场 2", 2, 3)
        }
        try t.tap(1008, "art-index", before: { a.displayed("开场 2", 2, 3) }) {
            a.index() && t.selected("art-entry-splash2") && t.ready("art-entry-splash2") && t.absent("art-edition-sheet")
        }
        try t.seek(1009, "art-entry-splash3", in: t.app.scrollViews.containing(.button, identifier: "art-entry-splash3"), .up) {
            t.ready("art-done")
        }
        try t.tap(933, "art-entry-splash3", before: { a.index() && t.label("art-entry-splash3") == "开场 3" }) {
            a.displayed("开场 3", 3, 3)
        }
        try t.tap(1010, "art-index", before: { a.displayed("开场 3", 3, 3) }) {
            a.index() && t.selected("art-entry-splash3") && t.ready("art-entry-splash3") && t.absent("art-edition-sheet")
        }
        try t.tap(1011, "art-done", before: { a.index() && t.absent("art-edition-sheet") }) {
            a.manager() && t.absent("manage")
        }
        try t.tap(1012, "panel-done", before: { a.manager() }) {
            t.ready("manage") && t.ready("start") && t.absent("art-collection")
        }
        try t.finish()
    }

    @MainActor func testAlbumMargin128() throws {
        continueAfterFailure = false
        let t = EV14(128)
        defer { t.close() }
        let a = EV14AlbumVariant(t: t)
        try t.launch(["-SessionCheck", "-TitleNavigation", "-EV14Album128"]) { t.check17(94,true,t.ready("manage")) && t.check17(95,true,t.ready("start")) }
        try t.tap(1001, "manage", before: { t.check17(96,true,t.ready("start")) && t.check17(97,false,t.absent("art-collection")) }) {
            t.check17(98,true,t.ready("panel-done")) && t.check17(99,false,t.present("art-collection")) && t.check17(100,false,t.absent("art-done")) && t.check17(101,false,t.absent("start"))
        }
        try t.seek(1002, "art-collection", in: t.app.scrollViews.containing(.button, identifier: "art-collection"), .up) {
            t.ready("panel-done")
        }
        try t.tap(1003, "art-collection", before: { t.check17(102,true,t.ready("panel-done")) && t.check17(103,false,t.present("art-collection")) && t.check17(104,false,t.absent("art-done")) }) {
            t.check17(105,true,t.ready("art-done")) && t.check17(106,false,t.absent("art-index")) && t.check17(107,false,t.absent("art-collection")) && t.check17(108,true,t.ready("art-entry-aboutSheet"))
        }
        try t.seek(1004, "art-entry-aboutSheet", in: t.app.scrollViews.containing(.button, identifier: "art-entry-aboutSheet"), .up) {
            t.ready("art-done")
        }
        try t.tap(1005, "art-entry-aboutSheet", before: { a.index() && t.label("art-entry-aboutSheet") == "作品信息" }) {
            a.displayed("作品信息", 1, 1)
        }
        try t.tap(1006, "art-edition-hide", before: { a.displayed("作品信息", 1, 1) }) {
            a.concealed("作品信息") && a.exposedMargin()
        }
        try t.tap(966, "media-restore-controls", at: CGVector(dx: 0.10, dy: 0.50), before: { a.concealed("作品信息") && a.exposedMargin() }) {
            a.displayed("作品信息", 1, 1) && t.absent("media-restore-controls")
        }
        try t.tap(1007, "art-index", before: { a.displayed("作品信息", 1, 1) }) {
            a.index() && t.selected("art-entry-aboutSheet") && t.ready("art-entry-aboutSheet") && t.absent("art-edition-sheet")
        }
        try t.tap(1008, "art-done", before: { a.index() && t.absent("art-edition-sheet") }) {
            a.manager() && t.absent("manage")
        }
        try t.tap(1009, "panel-done", before: { a.manager() }) {
            t.ready("manage") && t.ready("start") && t.absent("art-collection")
        }
        try t.finish()
    }
}
#endif

#if os(iOS) && targetEnvironment(simulator)
extension EV14 {
    // This is the last boolean that actually failed during this iteration of wait.
    // No repeated AX lookups and no synthetic completion events.
    func check17(_ index:Int,_ directReady:Bool,_ answer:Bool)->Bool {
        if answer { reset17() }
        else {
            if index == 77 { sawManage18=true }
            site17=(index == 76 && sawManage18) ? 109 : index
            if !directReady { ready17=Reading() }
        }
        return answer
    }
    func track17(_ index:Int) { channel17=index }
    private func reset17() {
        site17=0
        channel17=0
        ready17=Reading()
    }
    private func tail17(_ next:Int)->String {
        guard next==4,site17>0 else {return ""}
        let r=ready17, f=r.frame
        let a=[token,method,round,serial,step,site17,channel17,r.count,r.flags]
        let b=[f.width,f.height].map { Int(($0*100).rounded()) }
        return "EVWHY17 " + (a+b).map(String.init).joined(separator:" ") + "\n"
    }
}
#endif
