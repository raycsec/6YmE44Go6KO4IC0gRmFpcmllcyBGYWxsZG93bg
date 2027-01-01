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

extension EV14Tests {
    @MainActor func testGalleryRegister500() throws {
        continueAfterFailure = false
        let t = EV14(500)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-CollectionProof"]) { t.ready("start") && t.absent("gallery-item-0") }
        try t.tap(1,"start",before:{ t.ready("start") && t.absent("gallery-item-0") }) {
            t.ready("reader-menu") && t.absent("start")
        }
        try t.tap(2,"reader-menu",before:{ t.ready("reader-menu") && t.absent("start") }) {
            t.selected("menu-tab-0") && t.absent("gallery-count")
        }
        try t.tap(3,"menu-tab-1",before:{ t.selected("menu-tab-0") && t.absent("gallery-count") }) {
            t.selected("menu-tab-1") && t.absent("menu-help") && t.present("menu-actions")
        }
        try t.seek(4,"menu-gallery",in:"menu-actions",.up) {
            t.selected("menu-tab-1") && t.absent("menu-help") && t.present("menu-actions")
        }
        try t.tap(5,"menu-gallery",before:{ t.selected("menu-tab-1") && t.absent("menu-help") && t.present("menu-actions") }) {
            t.g14LockedGrid()
        }
        try t.tap(6,"gallery-count",before:{ t.g14LockedGrid() }) {
            t.ready("gallery-jump-field") && t.g14Blocked("gallery-jump-go") && t.present("可输入 1 至 3 之间的编号。") && t.absent("gallery-index") && t.absent("gallery-count")
        }
        try t.tap(7,"gallery-jump-cancel",before:{ t.ready("gallery-jump-field") && t.g14Blocked("gallery-jump-go") && t.present("可输入 1 至 3 之间的编号。") && t.absent("gallery-index") && t.absent("gallery-count") }) {
            t.absent("gallery-jump-field") && t.absent("gallery-jump-go") && t.g14LockedGrid()
        }
        try t.seek(8,"gallery-unlock-all",in:"gallery-filters",.left) {
            t.g14LockedGrid()
        }
        try t.tap(9,"gallery-unlock-all",before:{ t.g14LockedGrid() }) {
            t.ready("cancel") && t.label("confirm") == "全部开放" && t.absent("gallery-item-0") && t.present("开放全部图鉴？") && t.absent("开放全部图鉴和回想？")
        }
        try t.tap(10,"cancel",before:{ t.ready("cancel") && t.label("confirm") == "全部开放" && t.absent("gallery-item-0") && t.present("开放全部图鉴？") && t.absent("开放全部图鉴和回想？") }) {
            t.absent("confirm") && t.absent("cancel") && t.g14LockedGrid()
        }
        try t.seek(11,"gallery-reset",in:"gallery-filters",.left) {
            t.g14LockedGrid()
        }
        try t.tap(12,"gallery-reset",before:{ t.g14LockedGrid() }) {
            t.ready("cancel") && t.label("confirm") == "继续" && t.absent("gallery-item-0") && t.present("重置图鉴？") && t.absent("重置图鉴和回想？")
        }
        try t.tap(13,"cancel",before:{ t.ready("cancel") && t.label("confirm") == "继续" && t.absent("gallery-item-0") && t.present("重置图鉴？") && t.absent("重置图鉴和回想？") }) {
            t.absent("confirm") && t.absent("cancel") && t.g14LockedGrid()
        }
        try t.seek(14,"gallery-groups",in:"gallery-filters",.right) {
            t.g14LockedGrid()
        }
        try t.tap(15,"gallery-groups",before:{ t.g14LockedGrid() }) {
            t.ready("gallery-item-1") && t.absent("gallery-locked-2") && t.label("gallery-groups") == "原版缩略目录"
        }
        try t.tap(16,"gallery-groups",before:{ t.ready("gallery-item-1") && t.absent("gallery-locked-2") && t.label("gallery-groups") == "原版缩略目录" }) {
            t.g14LockedGrid()
        }
        try t.tap(17,"panel-done",before:{ t.g14LockedGrid() }) {
            t.present("menu-actions") && t.absent("gallery-count") && t.absent("start")
        }
        try t.finish()
    }

    @MainActor func testGalleryLockedJump501() throws {
        continueAfterFailure = false
        let t = EV14(501)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-CollectionProof"]) { t.ready("start") && t.absent("gallery-item-0") }
        try t.tap(1,"start",before:{ t.ready("start") && t.absent("gallery-item-0") }) {
            t.ready("reader-menu") && t.absent("start")
        }
        try t.tap(2,"reader-menu",before:{ t.ready("reader-menu") && t.absent("start") }) {
            t.selected("menu-tab-0") && t.absent("gallery-count")
        }
        try t.tap(3,"menu-tab-1",before:{ t.selected("menu-tab-0") && t.absent("gallery-count") }) {
            t.selected("menu-tab-1") && t.absent("menu-help") && t.present("menu-actions")
        }
        try t.seek(4,"menu-gallery",in:"menu-actions",.up) {
            t.selected("menu-tab-1") && t.absent("menu-help") && t.present("menu-actions")
        }
        try t.tap(5,"menu-gallery",before:{ t.selected("menu-tab-1") && t.absent("menu-help") && t.present("menu-actions") }) {
            t.g14LockedGrid()
        }
        try t.tap(6,"gallery-item-0",before:{ t.g14LockedGrid() }) {
            t.g14Page("1 / 2") && t.g14Blocked("gallery-next")
        }
        try t.tap(7,"gallery-index",before:{ t.g14Page("1 / 2") && t.g14Blocked("gallery-next") }) {
            t.ready("gallery-jump-field") && t.g14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index") && t.absent("gallery-count")
        }
        try t.tap(8,"gallery-jump-field",before:{ t.ready("gallery-jump-field") && t.g14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index") && t.absent("gallery-count") }) {
            t.app.keyboards.count == 1 && t.ready("gallery-jump-field") && t.g14Blocked("gallery-jump-go")
        }
        try t.typeText(9,"gallery-jump-field","3",before:{ t.app.keyboards.count == 1 && t.ready("gallery-jump-field") && t.g14Blocked("gallery-jump-go") }) {
            t.value("gallery-jump-field") == "3" && t.g14Blocked("gallery-jump-go") && t.absent("gallery-next")
        }
        try t.tap(10,"gallery-jump-cancel",before:{ t.value("gallery-jump-field") == "3" && t.g14Blocked("gallery-jump-go") && t.absent("gallery-next") }) {
            t.absent("gallery-jump-field") && t.absent("gallery-jump-go") && t.g14Page("1 / 2") && t.g14Blocked("gallery-next")
        }
        try t.tap(11,"gallery-index",before:{ t.g14Page("1 / 2") && t.g14Blocked("gallery-next") }) {
            t.ready("gallery-jump-field") && t.g14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index") && t.absent("gallery-count")
        }
        try t.tap(12,"gallery-jump-field",before:{ t.ready("gallery-jump-field") && t.g14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index") && t.absent("gallery-count") }) {
            t.app.keyboards.count == 1 && t.ready("gallery-jump-field") && t.g14Blocked("gallery-jump-go")
        }
        try t.typeText(13,"gallery-jump-field","2",before:{ t.app.keyboards.count == 1 && t.ready("gallery-jump-field") && t.g14Blocked("gallery-jump-go") }) {
            t.value("gallery-jump-field") == "2" && t.ready("gallery-jump-go")
        }
        try t.tap(14,"gallery-jump-go",before:{ t.value("gallery-jump-field") == "2" && t.ready("gallery-jump-go") }) {
            t.absent("gallery-jump-field") && t.absent("gallery-jump-go") && t.label("gallery-index") == "2 / 2" && t.g14Blocked("gallery-export") && t.g14Blocked("gallery-inspect") && t.ready("gallery-prev")
        }
        try t.tap(15,"gallery-prev",before:{ t.absent("gallery-jump-field") && t.absent("gallery-jump-go") && t.label("gallery-index") == "2 / 2" && t.g14Blocked("gallery-export") && t.g14Blocked("gallery-inspect") && t.ready("gallery-prev") }) {
            t.g14Page("1 / 2") && t.g14Blocked("gallery-next")
        }
        try t.tap(16,"gallery-close",before:{ t.g14Page("1 / 2") && t.g14Blocked("gallery-next") }) {
            t.g14LockedGrid()
        }
        try t.finish()
    }

    @MainActor func testGalleryMove502() throws {
        continueAfterFailure = false
        let t = EV14(502)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-MediaDemo"]) { t.ready("chapters") && t.absent("album") }
        try t.tap(1,"chapters",before:{ t.absent("album") }) {
            t.ready("album") && t.present("replay-intro") && t.absent("gallery-count")
        }
        try t.tap(2,"album",before:{ t.ready("album") && t.present("replay-intro") && t.absent("gallery-count") }) {
            t.g14MediaGrid()
        }
        try t.tap(3,"gallery-groups",before:{ t.g14MediaGrid() }) {
            t.ready("gallery-item-0") && t.absent("gallery-item-1") && t.label("gallery-groups") == "展开所有原画"
        }
        try t.tap(4,"gallery-item-0",before:{ t.ready("gallery-item-0") && t.absent("gallery-item-1") && t.label("gallery-groups") == "展开所有原画" }) {
            t.g14Page("1 / 2")
        }
        try t.tap(5,"gallery-next",before:{ t.g14Page("1 / 2") }) {
            t.g14Page("特写 1/2")
        }
        try t.tap(6,"gallery-next",before:{ t.g14Page("特写 1/2") }) {
            t.g14Page("特写 2/2")
        }
        try t.tap(7,"gallery-prev",before:{ t.g14Page("特写 2/2") }) {
            t.g14Page("特写 1/2")
        }
        try t.tap(8,"gallery-next-set",before:{ t.g14Page("特写 1/2") }) {
            t.g14Page("2 / 2")
        }
        try t.tap(9,"gallery-prev-set",before:{ t.g14Page("2 / 2") }) {
            t.g14Page("1 / 2")
        }
        try t.tap(10,"gallery-hide-text",before:{ t.g14Page("1 / 2") }) {
            t.ready("gallery-viewer") && t.absent("gallery-index") && t.absent("gallery-close") && t.absent("gallery-export")
        }
        try t.tap(11,"gallery-viewer",at:CGVector(dx:0.5,dy:0.5),before:{ t.ready("gallery-viewer") && t.absent("gallery-index") && t.absent("gallery-close") && t.absent("gallery-export") }) {
            t.g14Page("1 / 2")
        }
        try t.swipe(12,"gallery-viewer",.left,before:{ t.g14Page("1 / 2") }) {
            t.g14Page("特写 1/2")
        }
        try t.swipe(13,"gallery-viewer",.right,before:{ t.g14Page("特写 1/2") }) {
            t.g14Page("1 / 2")
        }
        try t.tap(14,"gallery-close",before:{ t.g14Page("1 / 2") }) {
            t.ready("gallery-item-0") && t.absent("gallery-item-1") && t.label("gallery-groups") == "展开所有原画"
        }
        try t.tap(15,"panel-done",before:{ t.ready("gallery-item-0") && t.absent("gallery-item-1") && t.label("gallery-groups") == "展开所有原画" }) {
            t.ready("album") && t.present("replay-intro") && t.absent("gallery-count")
        }
        try t.finish()
    }

    @MainActor func testGalleryInspect503() throws {
        continueAfterFailure = false
        let t = EV14(503)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-MediaDemo"]) { t.ready("chapters") && t.absent("album") }
        try t.tap(1,"chapters",before:{ t.absent("album") }) {
            t.ready("album") && t.present("replay-intro") && t.absent("gallery-count")
        }
        try t.tap(2,"album",before:{ t.ready("album") && t.present("replay-intro") && t.absent("gallery-count") }) {
            t.g14MediaGrid()
        }
        try t.tap(3,"gallery-item-0",before:{ t.g14MediaGrid() }) {
            t.g14Page("1 / 2")
        }
        try t.tap(4,"gallery-inspect",before:{ t.g14Page("1 / 2") }) {
            t.value("gallery-focus-sheet") == "240%" && t.label("gallery-index") == "1 / 2" && t.label("gallery-inspect") == "原比例" && t.absent("gallery-viewer")
        }
        try t.tap(5,"gallery-hide-text",before:{ t.value("gallery-focus-sheet") == "240%" && t.label("gallery-index") == "1 / 2" && t.label("gallery-inspect") == "原比例" && t.absent("gallery-viewer") }) {
            t.value("gallery-focus-sheet") == "240%" && t.absent("gallery-index") && t.absent("gallery-inspect")
        }
        try t.tap(6,"gallery-focus-original",at:CGVector(dx:0.5,dy:0.5),before:{ t.value("gallery-focus-sheet") == "240%" && t.absent("gallery-index") && t.absent("gallery-inspect") }) {
            t.value("gallery-focus-sheet") == "240%" && t.label("gallery-index") == "1 / 2" && t.label("gallery-inspect") == "原比例" && t.absent("gallery-viewer")
        }
        try t.tap(7,"gallery-inspect",before:{ t.value("gallery-focus-sheet") == "240%" && t.label("gallery-index") == "1 / 2" && t.label("gallery-inspect") == "原比例" && t.absent("gallery-viewer") }) {
            t.absent("gallery-focus-sheet") && t.label("gallery-inspect") == "放大" && t.g14Page("1 / 2")
        }
        try t.tap(8,"gallery-close",before:{ t.g14Page("1 / 2") }) {
            t.g14MediaGrid()
        }
        try t.finish()
    }

    @MainActor func testGalleryPreviewOption504() throws {
        continueAfterFailure = false
        let t = EV14(504)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-MediaDemo"]) { t.ready("chapters") && t.absent("album") }
        try t.tap(1,"chapters",before:{ t.absent("album") }) {
            t.ready("album") && t.present("replay-intro") && t.absent("gallery-count")
        }
        try t.tap(2,"album",before:{ t.ready("album") && t.present("replay-intro") && t.absent("gallery-count") }) {
            t.g14MediaGrid()
        }
        try t.seek(3,"catalogue-options",in:"gallery-filters",.left) {
            t.g14MediaGrid()
        }
        try t.tap(4,"catalogue-options",before:{ t.absent("catalogue-options-close") && t.g14MediaGrid() }) {
            t.ready("catalogue-options-close") && t.value("catalogue-option-9993") == "开"
        }
        try t.tap(5,"catalogue-option-9993",before:{ t.ready("catalogue-options-close") && t.value("catalogue-option-9993") == "开" }) {
            t.ready("catalogue-options-close") && t.value("catalogue-option-9993") == "关"
        }
        try t.tap(6,"catalogue-options-close",before:{ t.ready("catalogue-options-close") && t.value("catalogue-option-9993") == "关" }) {
            t.absent("catalogue-options-close") && t.g14MediaGrid()
        }
        try t.tap(7,"catalogue-options",before:{ t.absent("catalogue-options-close") && t.g14MediaGrid() }) {
            t.ready("catalogue-options-close") && t.value("catalogue-option-9993") == "关"
        }
        try t.tap(8,"catalogue-option-9993",before:{ t.ready("catalogue-options-close") && t.value("catalogue-option-9993") == "关" }) {
            t.ready("catalogue-options-close") && t.value("catalogue-option-9993") == "开"
        }
        try t.tap(9,"catalogue-options-close",before:{ t.ready("catalogue-options-close") && t.value("catalogue-option-9993") == "开" }) {
            t.absent("catalogue-options-close") && t.g14MediaGrid()
        }
        try t.tap(10,"gallery-item-0",before:{ t.g14MediaGrid() }) {
            t.g14Page("1 / 2")
        }
        try t.tap(11,"gallery-close",before:{ t.g14Page("1 / 2") }) {
            t.g14MediaGrid()
        }
        try t.finish()
    }

}

private extension EV14 {
    @MainActor func g14Blocked(_ id: String) -> Bool {
        present(id) && !get(id).isEnabled
    }
    @MainActor func g14LockedGrid() -> Bool {
        ready("gallery-item-0") && value("gallery-item-0") == "1 / 2" &&
        g14Blocked("gallery-locked-2") && value("gallery-locked-2") == "0 / 1" &&
        absent("gallery-item-1") && absent("gallery-index")
    }
    @MainActor func g14MediaGrid() -> Bool {
        ready("gallery-item-0") && ready("gallery-item-1") && absent("gallery-index")
    }
    @MainActor func g14Page(_ title: String) -> Bool {
        label("gallery-index") == title && present("gallery-export") && get("gallery-export").isEnabled &&
        present("gallery-inspect") && get("gallery-inspect").isEnabled && present("gallery-viewer") &&
        absent("gallery-item-0")
    }
}
#endif

#if os(iOS) && targetEnvironment(simulator)
import XCTest
import UIKit

extension EV14Tests {
    @MainActor func testDetailJump515() throws {
        continueAfterFailure=false
        let t=EV14(515)
        defer {t.close()}
        try t.launch(["-ClassicDemo","-CollectionProof"],reset:true) { t.ready("start") && t.absent("gallery-item-0") }
        try t.tap(1,"start",before:{t.ready("start") && t.absent("gallery-item-0")}) {
            t.ready("reader-menu") && t.absent("start")
        }
        try t.tap(2,"reader-menu",before:{t.ready("reader-menu") && t.absent("start")}) {
            t.selected("menu-tab-0") && t.absent("gallery-count")
        }
        try t.tap(3,"menu-tab-1",before:{t.selected("menu-tab-0") && t.absent("gallery-count")}) {
            t.selected("menu-tab-1") && t.present("menu-actions")
        }
        try t.seek(4,"menu-gallery",in:"menu-actions",.up,limit:6) {
            t.selected("menu-tab-1") && t.present("menu-actions")
        }
        try t.tap(5,"menu-gallery",before:{t.selected("menu-tab-1") && t.present("menu-actions")}) {
            t.detailDetail14LockedGrid()
        }
        try t.tap(6,"gallery-item-0",before:{t.detailDetail14LockedGrid()}) {
            t.detailDetail14Page("1 / 2") && t.detailDetail14Blocked("gallery-next")
        }
        try t.tap(7,"gallery-index",before:{t.detailDetail14Page("1 / 2") && t.detailDetail14Blocked("gallery-next")}) {
            t.ready("gallery-jump-field") && t.detailDetail14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index")
        }
        try t.tap(8,"gallery-jump-field",before:{t.ready("gallery-jump-field") && t.detailDetail14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index")}) {
            t.ready("gallery-jump-field") && t.app.keyboards.count==1 && t.detailDetail14Blocked("gallery-jump-go")
        }
        try t.typeText(9,"gallery-jump-field","0",before:{t.ready("gallery-jump-field") && t.app.keyboards.count==1 && t.detailDetail14Blocked("gallery-jump-go")}) {
            t.value("gallery-jump-field")=="0" && t.absent("gallery-next") && t.detailDetail14Blocked("gallery-jump-go")
        }
        try t.tap(10,"gallery-jump-cancel",before:{t.value("gallery-jump-field")=="0" && t.absent("gallery-next") && t.detailDetail14Blocked("gallery-jump-go")}) {
            t.detailDetail14Page("1 / 2") && t.detailDetail14Blocked("gallery-next") && t.absent("gallery-jump-field")
        }
        try t.tap(11,"gallery-index",before:{t.detailDetail14Page("1 / 2") && t.detailDetail14Blocked("gallery-next")}) {
            t.ready("gallery-jump-field") && t.detailDetail14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index")
        }
        try t.tap(12,"gallery-jump-field",before:{t.ready("gallery-jump-field") && t.detailDetail14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index")}) {
            t.ready("gallery-jump-field") && t.app.keyboards.count==1 && t.detailDetail14Blocked("gallery-jump-go")
        }
        try t.typeText(13,"gallery-jump-field","000000000000000000002",before:{t.ready("gallery-jump-field") && t.app.keyboards.count==1 && t.detailDetail14Blocked("gallery-jump-go")}) {
            t.value("gallery-jump-field")=="000000000000000000002" && t.absent("gallery-next") && t.detailDetail14Blocked("gallery-jump-go")
        }
        try t.tap(14,"gallery-jump-cancel",before:{t.value("gallery-jump-field")=="000000000000000000002" && t.absent("gallery-next") && t.detailDetail14Blocked("gallery-jump-go")}) {
            t.detailDetail14Page("1 / 2") && t.detailDetail14Blocked("gallery-next") && t.absent("gallery-jump-field")
        }
        try t.tap(15,"gallery-index",before:{t.detailDetail14Page("1 / 2") && t.detailDetail14Blocked("gallery-next")}) {
            t.ready("gallery-jump-field") && t.detailDetail14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index")
        }
        try t.tap(16,"gallery-jump-field",before:{t.ready("gallery-jump-field") && t.detailDetail14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index")}) {
            t.ready("gallery-jump-field") && t.app.keyboards.count==1 && t.detailDetail14Blocked("gallery-jump-go")
        }
        try t.typeText(17,"gallery-jump-field","2",before:{t.ready("gallery-jump-field") && t.app.keyboards.count==1 && t.detailDetail14Blocked("gallery-jump-go")}) {
            t.value("gallery-jump-field")=="2" && t.absent("gallery-next") && t.ready("gallery-jump-go")
        }
        try t.tap(18,"gallery-jump-go",before:{t.value("gallery-jump-field")=="2" && t.absent("gallery-next") && t.ready("gallery-jump-go")}) {
            t.label("gallery-index")=="2 / 2" && t.detailDetail14Blocked("gallery-export") && t.detailDetail14Blocked("gallery-inspect") && t.ready("gallery-prev") && t.absent("gallery-jump-field")
        }
        try t.tap(19,"gallery-prev",before:{t.label("gallery-index")=="2 / 2" && t.detailDetail14Blocked("gallery-export") && t.detailDetail14Blocked("gallery-inspect") && t.ready("gallery-prev") && t.absent("gallery-jump-field")}) {
            t.detailDetail14Page("1 / 2") && t.detailDetail14Blocked("gallery-next")
        }
        try t.tap(20,"gallery-index",before:{t.detailDetail14Page("1 / 2") && t.detailDetail14Blocked("gallery-next")}) {
            t.ready("gallery-jump-field") && t.detailDetail14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index")
        }
        try t.tap(21,"gallery-jump-field",before:{t.ready("gallery-jump-field") && t.detailDetail14Blocked("gallery-jump-go") && t.present("可输入 1 至 2 之间的编号。") && t.absent("gallery-index")}) {
            t.ready("gallery-jump-field") && t.app.keyboards.count==1 && t.detailDetail14Blocked("gallery-jump-go")
        }
        try t.typeText(22,"gallery-jump-field","２",before:{t.ready("gallery-jump-field") && t.app.keyboards.count==1 && t.detailDetail14Blocked("gallery-jump-go")}) {
            t.value("gallery-jump-field")=="２" && t.absent("gallery-next") && t.ready("gallery-jump-go")
        }
        try t.tap(23,"gallery-jump-go",before:{t.value("gallery-jump-field")=="２" && t.absent("gallery-next") && t.ready("gallery-jump-go")}) {
            t.label("gallery-index")=="2 / 2" && t.detailDetail14Blocked("gallery-export") && t.detailDetail14Blocked("gallery-inspect") && t.ready("gallery-prev") && t.absent("gallery-jump-field")
        }
        try t.tap(24,"gallery-prev",before:{t.label("gallery-index")=="2 / 2" && t.detailDetail14Blocked("gallery-export") && t.detailDetail14Blocked("gallery-inspect") && t.ready("gallery-prev") && t.absent("gallery-jump-field")}) {
            t.detailDetail14Page("1 / 2") && t.detailDetail14Blocked("gallery-next")
        }
        try t.tap(25,"gallery-close",before:{t.detailDetail14Page("1 / 2") && t.detailDetail14Blocked("gallery-next")}) {
            t.detailDetail14LockedGrid()
        }
        try t.tap(26,"panel-done",before:{t.detailDetail14LockedGrid()}) {
            t.selected("menu-tab-1") && t.present("menu-actions")
        }
        try t.finish()
    }

    @MainActor func testDetailZoom516() throws {
        continueAfterFailure=false
        let t=EV14(516)
        defer {t.close()}
        try t.launch(["-ClassicDemo","-MediaDemo"],reset:true) { t.ready("chapters") && t.absent("album") }
        try t.tap(1,"chapters",before:{t.absent("album")}) {
            t.ready("album") && t.present("replay-intro") && t.absent("gallery-count")
        }
        try t.tap(2,"album",before:{t.ready("album") && t.present("replay-intro") && t.absent("gallery-count")}) {
            t.detailDetail14MediaGrid()
        }
        try t.tap(3,"gallery-item-0",before:{t.detailDetail14MediaGrid()}) {
            t.detailDetail14Page("1 / 2")
        }
        try t.tap(4,"gallery-inspect",before:{t.detailDetail14Page("1 / 2")}) {
            t.value("gallery-focus-sheet")=="240%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-focus-original") && t.absent("gallery-viewer")
        }
        try t.doubleTap(5,"gallery-focus-original",before:{t.value("gallery-focus-sheet")=="240%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-focus-original") && t.absent("gallery-viewer")}) {
            t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")
        }
        try t.doubleTap(6,"gallery-focus-sheet",before:{t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")}) {
            t.value("gallery-focus-sheet")=="300%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text") && t.absent("gallery-viewer")
        }
        try t.tap(7,"gallery-hide-text",before:{t.value("gallery-focus-sheet")=="300%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text") && t.absent("gallery-viewer")}) {
            t.value("gallery-focus-sheet")=="300%" && t.absent("gallery-index") && t.absent("gallery-close") && t.ready("gallery-focus-original")
        }
        try t.tap(8,"gallery-focus-original",at:CGVector(dx:0.5,dy:0.5),before:{t.value("gallery-focus-sheet")=="300%" && t.absent("gallery-index") && t.absent("gallery-close") && t.ready("gallery-focus-original")}) {
            t.value("gallery-focus-sheet")=="300%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text") && t.absent("gallery-viewer")
        }
        try t.doubleTap(9,"gallery-focus-original",before:{t.value("gallery-focus-sheet")=="300%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text") && t.absent("gallery-viewer")}) {
            t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")
        }
        try t.tap(10,"gallery-hide-text",before:{t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")}) {
            t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.absent("gallery-index")
        }
        try t.tap(11,"gallery-focus-sheet",before:{t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.absent("gallery-index")}) {
            t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")
        }
        try t.tap(12,"gallery-close",before:{t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")}) {
            t.detailDetail14Page("1 / 2") && t.absent("gallery-focus-sheet")
        }
        try t.tap(13,"gallery-close",before:{t.detailDetail14Page("1 / 2")}) {
            t.detailDetail14MediaGrid()
        }
        try t.tap(14,"gallery-item-0",before:{t.detailDetail14MediaGrid()}) {
            t.detailDetail14Page("1 / 2")
        }
        try t.tap(15,"gallery-inspect",before:{t.detailDetail14Page("1 / 2")}) {
            t.value("gallery-focus-sheet")=="240%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-focus-original") && t.absent("gallery-viewer")
        }
        try t.doubleTap(16,"gallery-focus-original",before:{t.value("gallery-focus-sheet")=="240%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-focus-original") && t.absent("gallery-viewer")}) {
            t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")
        }
        try t.doubleTap(17,"gallery-focus-sheet",before:{t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")}) {
            t.value("gallery-focus-sheet")=="300%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text") && t.absent("gallery-viewer")
        }
        try t.tap(18,"gallery-hide-text",before:{t.value("gallery-focus-sheet")=="300%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text") && t.absent("gallery-viewer")}) {
            t.value("gallery-focus-sheet")=="300%" && t.absent("gallery-index") && t.absent("gallery-close") && t.ready("gallery-focus-original")
        }
        try t.tap(19,"gallery-focus-original",at:CGVector(dx:0.5,dy:0.5),before:{t.value("gallery-focus-sheet")=="300%" && t.absent("gallery-index") && t.absent("gallery-close") && t.ready("gallery-focus-original")}) {
            t.value("gallery-focus-sheet")=="300%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text") && t.absent("gallery-viewer")
        }
        try t.doubleTap(20,"gallery-focus-original",before:{t.value("gallery-focus-sheet")=="300%" && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text") && t.absent("gallery-viewer")}) {
            t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")
        }
        try t.tap(21,"gallery-hide-text",before:{t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")}) {
            t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.absent("gallery-index")
        }
        try t.tap(22,"gallery-focus-sheet",before:{t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.absent("gallery-index")}) {
            t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")
        }
        try t.tap(23,"gallery-close",before:{t.value("gallery-focus-sheet")=="100%" && t.ready("gallery-focus-sheet") && t.label("gallery-index")=="1 / 2" && t.ready("gallery-hide-text")}) {
            t.detailDetail14Page("1 / 2") && t.absent("gallery-focus-sheet")
        }
        try t.tap(24,"gallery-close",before:{t.detailDetail14Page("1 / 2")}) {
            t.detailDetail14MediaGrid()
        }
        try t.tap(25,"panel-done",before:{t.detailDetail14MediaGrid()}) {
            t.ready("album") && t.present("replay-intro") && t.absent("gallery-count")
        }
        try t.finish()
    }

}
private extension EV14 {
    @MainActor func detailDetail14Blocked(_ id: String) -> Bool {
        present(id) && !get(id).isEnabled
    }
    @MainActor func detailDetail14LockedGrid() -> Bool {
        ready("gallery-item-0") && value("gallery-item-0") == "1 / 2" &&
        detailDetail14Blocked("gallery-locked-2") && value("gallery-locked-2") == "0 / 1" &&
        absent("gallery-item-1") && absent("gallery-index")
    }
    @MainActor func detailDetail14MediaGrid() -> Bool {
        ready("gallery-item-0") && ready("gallery-item-1") && absent("gallery-index")
    }
    @MainActor func detailDetail14Page(_ title: String) -> Bool {
        label("gallery-index") == title && present("gallery-export") && get("gallery-export").isEnabled &&
        present("gallery-inspect") && get("gallery-inspect").isEnabled && present("gallery-viewer") &&
        absent("gallery-item-0")
    }
}

#endif

import UIKit
import XCTest


extension EV14Tests {
    @MainActor func testAudioTranscriptRoot743() throws {
        continueAfterFailure = false
        let t = EV14(743)
        defer { t.close() }
        var done:XCUIElementQuery {t.app.buttons.matching(identifier:"panel-done")}
        var back:XCUIElementQuery {t.app.buttons.matching(identifier:"sheet-back")}
        var jump:XCUIElementQuery {t.app.buttons.matching(identifier:"历史记录")}
        let marker="铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
        let reading={ t.absent(done) && t.absent(back) && t.absent("generic-menu-list") && t.ready(jump) && t.ready("next-line") }
        let history={ t.ready(done) && t.absent(back) && t.absent("reader-menu") && t.absent("generic-menu-list") && t.present(t.app.staticTexts.matching(identifier:"当前")) && t.present(t.app.staticTexts.matching(identifier:marker)) && t.app.alerts.count == 0 }
        try t.launch(["-UITestDemo","-LongTextCheck"]) { reading() && t.absent("replay-recent") }
        try t.tap(1,"next-line",before:{ reading() && t.absent("replay-recent") }) { reading() && t.label("next-line") == marker && t.ready("replay-recent") }
        try t.tap(2,jump,before:{ reading() && t.label("next-line") == marker && t.ready("replay-recent") }) { history() }
        try t.tap(3,done,before:{ history() }) { reading() && t.label("next-line") == marker && t.ready("replay-recent") }
        try t.tap(4,jump,before:{ reading() && t.label("next-line") == marker && t.ready("replay-recent") }) { history() }
        try t.tap(5,done,before:{ history() }) { reading() && t.label("next-line") == marker && t.ready("replay-recent") }
        try t.tap(6,jump,before:{ reading() && t.label("next-line") == marker && t.ready("replay-recent") }) { history() }
        try t.tap(7,done,before:{ history() }) { reading() && t.label("next-line") == marker && t.ready("replay-recent") }
        try t.finish()
    }
}
