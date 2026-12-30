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
import Foundation
import UIKit
import XCTest

// No script injection. Only pre-existing neutral Demo switches are used.
extension EV14Tests {
    @MainActor func testGenericMenuEntry600() throws {
        continueAfterFailure = false
        let t = EV14(600)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.ready("replay-recent") }) { menu() && t.absent("next-line") }
            try t.tap(3,done,before:{ menu() }) { reading(second) }
        }
        try t.finish()
    }

    @MainActor func testGenericTextTurn601() throws {
        continueAfterFailure = false
        let t = EV14(601)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.ready("replay-recent") }
            let third = "天快亮了。你想去哪里看日出？"
            try t.tap(2,"next-line",before:{ reading(second) && t.ready("replay-recent") }) { reading(third) && t.absent("decision-scroll") }
            try t.tap(3,"reader-menu",before:{ reading(third) }) { menu() && t.absent("next-line") }
            try t.tap(4,done,before:{ menu() }) { reading(third) }
        }
        try t.finish()
    }

    @MainActor func testGenericSave602() throws {
        continueAfterFailure = false
        let t = EV14(602)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.ready("replay-recent") }) { menu() && t.absent("next-line") }
            try t.seek(3,"menu-saves",in:"generic-menu-list",.up,limit:5) { menu() && t.ready("menu-saves") }
            let child = { t.ready(back) && t.absent(done) && t.absent("generic-menu-list") && t.present("page-note") }
            try t.tap(4,"menu-saves",before:{ menu() }) { child() }
            try t.tap(5,back,before:{ child() }) { menu() && t.absent("next-line") }
            try t.tap(6,done,before:{ menu() }) { reading(second) }
        }
        try t.finish()
    }

    @MainActor func testGenericHelp603() throws {
        continueAfterFailure = false
        let t = EV14(603)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.ready("replay-recent") }) { menu() && t.absent("next-line") }
            try t.seek(3,"menu-help",in:"generic-menu-list",.up,limit:5) { menu() && t.ready("menu-help") }
            let child = { t.ready(back) && t.absent(done) && t.absent("generic-menu-list") && t.present(t.app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@ AND label CONTAINS %@", "翻页手势","向左滑前进一页"))) }
            try t.tap(4,"menu-help",before:{ menu() }) { child() }
            try t.tap(5,back,before:{ child() }) { menu() && t.absent("next-line") }
            try t.tap(6,done,before:{ menu() }) { reading(second) }
        }
        try t.finish()
    }

    @MainActor func testGenericPreferences604() throws {
        continueAfterFailure = false
        let t = EV14(604)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.ready("replay-recent") }) { menu() && t.absent("next-line") }
            try t.seek(3,"menu-settings",in:"generic-menu-list",.up,limit:5) { menu() && t.ready("menu-settings") }
            let child = { t.ready(back) && t.absent(done) && t.absent("generic-menu-list") && t.present(t.app.segmentedControls.matching(identifier:"language-selector")) }
            try t.tap(4,"menu-settings",before:{ menu() }) { child() }
            try t.tap(5,back,before:{ child() }) { menu() && t.absent("next-line") }
            try t.tap(6,done,before:{ menu() }) { reading(second) }
        }
        try t.finish()
    }

    @MainActor func testGenericChapters605() throws {
        continueAfterFailure = false
        let t = EV14(605)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.ready("replay-recent") }) { menu() && t.absent("next-line") }
            try t.seek(3,"menu-chapters",in:"generic-menu-list",.up,limit:5) { menu() && t.ready("menu-chapters") }
            let child = { t.ready(back) && t.absent(done) && t.absent("generic-menu-list") && t.present("chapter-search") }
            try t.tap(4,"menu-chapters",before:{ menu() }) { child() }
            try t.tap(5,back,before:{ child() }) { menu() && t.absent("next-line") }
            try t.tap(6,done,before:{ menu() }) { reading(second) }
        }
        try t.finish()
    }

    @MainActor func testGenericHistory606() throws {
        continueAfterFailure = false
        let t = EV14(606)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.ready("replay-recent") }) { menu() && t.absent("next-line") }
            try t.seek(3,"menu-history",in:"generic-menu-list",.up,limit:5) { menu() && t.ready("menu-history") }
            let child = { t.ready(back) && t.absent(done) && t.absent("generic-menu-list") && t.present(t.app.staticTexts.matching(identifier:"当前")) && t.present(t.app.staticTexts.matching(identifier:second)) }
            try t.tap(4,"menu-history",before:{ menu() }) { child() }
            try t.tap(5,back,before:{ child() }) { menu() && t.absent("next-line") }
            try t.tap(6,done,before:{ menu() }) { reading(second) }
        }
        try t.finish()
    }

    @MainActor func testGenericSpeakers607() throws {
        continueAfterFailure = false
        let t = EV14(607)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.ready("replay-recent") }) { menu() && t.absent("next-line") }
            try t.seek(3,"menu-voices",in:"generic-menu-list",.up,limit:5) { menu() && t.ready("menu-voices") }
            let child = { t.ready(back) && t.absent(done) && t.absent("generic-menu-list") && t.present(t.app.buttons.matching(NSPredicate(format:"label CONTAINS %@","守钟人"))) }
            try t.tap(4,"menu-voices",before:{ menu() }) { child() }
            try t.tap(5,back,before:{ child() }) { menu() && t.absent("next-line") }
            try t.tap(6,done,before:{ menu() }) { reading(second) }
        }
        try t.finish()
    }

    @MainActor func testGenericCloseReopen608() throws {
        continueAfterFailure = false
        let t = EV14(608)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.ready("replay-recent") }) { menu() && t.absent("next-line") }
            try t.tap(3,done,before:{ menu() }) { reading(second) }
            try t.tap(4,"reader-menu",before:{ reading(second) && t.ready("replay-recent") }) { menu() && t.absent("next-line") }
            try t.check(5) { menu() && t.absent("next-line") }
            try t.tap(6,done,before:{ menu() }) { reading(second) }
        }
        try t.finish()
    }

    @MainActor func testGenericSceneTurn609() throws {
        continueAfterFailure = false
        let t = EV14(609)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "听见了吗？风从海上来，吹动了那只停了三年的钟。"
            let following = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            let visible = { (line:String) in reading(line) && t.ready("scene-surface") && t.absent("scene-retry") && t.label("scene-surface") == "继续阅读" }
            try t.launch(["-UITestDemo", "-RenderProof"]) { visible(first) }
            try t.tap(1,"scene-surface",at:CGVector(dx:0.5,dy:0.5),before:{ visible(first) }) { visible(following) }
            try t.swipe(2,"scene-surface",.right,before:{ visible(following) }) { visible(first) }
            try t.tap(3,t.app.buttons.matching(identifier:"隐藏对话框"),before:{ visible(first) }) { t.absent("next-line") && t.absent("reader-menu") && t.ready("scene-surface") && t.label("scene-surface") == "显示界面" }
            try t.tap(4,"scene-surface",before:{ t.absent("next-line") && t.label("scene-surface") == "显示界面" }) { visible(first) }
            try t.tap(5,"reader-menu",before:{ reading(first) }) { menu() && t.absent("next-line") }
            try t.tap(6,done,before:{ menu() }) { reading(first) }
        }
        try t.finish()
    }

}
#endif

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

// No script injection. Only pre-existing neutral Demo switches are used.
extension EV14Tests {
    @MainActor func testGenericCancelTitle610() throws {
        continueAfterFailure = false
        let t = EV14(610)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.present("generic-menu-list") && t.ready(done) && t.absent(back) && t.app.alerts.count == 0 }
        let reading = { (line:String) in
            t.absent("generic-menu-list") && t.absent(done) && t.absent(back)
                && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.ready("replay-recent") }) { menu() && t.absent("next-line") }
            try t.seek(3,"return-title",in:"generic-menu-list",.up,limit:5) { menu() && t.ready("return-title") }
            let alert = t.app.alerts
            let cancel = alert.buttons.matching(NSPredicate(format:"label == %@", "取消"))
            let confirm = alert.buttons.matching(NSPredicate(format:"label == %@", "返回标题"))
            let asked = { alert.count == 1 && t.present(alert.staticTexts.matching(identifier:"返回标题？")) && t.ready(cancel) && t.ready(confirm) && t.absent("start") }
            try t.tap(4,"return-title",before:{ menu() }) { asked() }
            try t.tap(5,cancel,before:{ asked() }) { menu() && t.absent("start") && t.absent("next-line") }
            try t.tap(6,done,before:{ menu() }) { reading(second) }
        }
        try t.finish()
    }

}
#endif

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

// No script injection. Only pre-existing neutral Demo switches are used.
@MainActor private struct GenericDecision14 {
    let t:EV14
    private let lines=["听见了吗？风从海上来，吹动了那只停了三年的钟。", "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。", "天快亮了。你想去哪里看日出？", "第一缕阳光照在风向标上。我们站得那么高，影子落在遥远的屋顶。", "摆渡人收起缆绳。远处的塔顶传来新的一声钟响。"]
    private let choices=["沿着石阶登上塔顶", "去海边等第一艘渡船"]
    private let endings=["塔尖上的风", "晨渡"]
    var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
    private var clear:Bool {
        t.absent(done) && t.absent(t.app.buttons.matching(identifier:"sheet-back")) && t.app.alerts.count==0
    }
    func line(_ index:Int)->Bool {
        clear && t.ready("reader-menu") && t.ready("next-line") && t.label("next-line")==lines[index]
            && t.absent("decision-scroll") && t.absent("start")
    }
    var choice:Bool {
        clear && t.present("decision-scroll") && t.absent("next-line") && t.absent("ending-scene-title")
            && t.label("choice-prompt-primary")==lines[2] && t.label("choice-0").contains(choices[0])
            && t.label("choice-1").contains(choices[1]) && t.absent("choice-2")
    }
    func ending(_ index:Int)->Bool {
        clear && t.present("decision-scroll") && t.label("ending-scene-title")==endings[index]
            && t.absent("choice-0") && t.absent("choice-1") && t.absent("choice-prompt-primary")
            && t.absent("next-line") && t.present("ending-title")
    }
    var hidden:Bool {
        clear && t.ready("scene-surface") && t.label("scene-surface")=="显示界面"
            && t.absent("decision-scroll") && t.absent("choice-hide") && t.absent("choice-0") && t.absent("choice-1")
            && t.absent("ending-scene-title") && t.absent("next-line") && t.absent("reader-menu")
    }
    private var rootSheet:Bool {
        t.ready(done) && t.absent(t.app.buttons.matching(identifier:"sheet-back")) && t.app.alerts.count==0
    }
    func history(_ branch:Int)->Bool {
        rootSheet && t.present(t.app.staticTexts.matching(identifier:"当前"))
            && t.count(t.app.staticTexts.matching(identifier:lines[branch+3]))>0 && t.absent("chapter-search")
    }
    var directory:Bool {
        rootSheet && t.present("chapter-search") && t.absent(t.app.staticTexts.matching(identifier:"当前"))
    }
    var title:Bool {
        clear && t.ready("start") && t.absent("resume") && t.absent("restart-new")
            && t.absent("decision-scroll") && t.absent("ending-title") && t.absent("next-line")
    }
}

extension EV14Tests {
    @MainActor func testGenericChoiceHide620() throws {
        continueAfterFailure = false
        let t = EV14(620)
        defer { t.close() }
        let u = GenericDecision14(t:t)
        for _ in 1...2 {
            try t.launch(["-UITestDemo"]) { u.line(0) }
            try t.tap(1,"next-line",before:{ u.line(0) }) { u.line(1) }
            try t.tap(2,"next-line",before:{ u.line(1) }) { u.line(2) }
            try t.tap(3,"next-line",before:{ u.line(2) }) { u.choice }
            try t.seek(4,"choice-hide",in:"decision-scroll",.down,limit:5) { u.choice && t.ready("choice-hide") }
            try t.tap(5,"choice-hide",before:{ u.choice }) { u.hidden }
            try t.tap(6,"scene-surface",at:CGVector(dx:0.5,dy:0.5),before:{ u.hidden }) { u.choice }
            try t.seek(7,"choice-0",in:"decision-scroll",.up,limit:5) { u.choice && t.ready("choice-0") }
            try t.tap(8,"choice-0",before:{ u.choice }) { u.line(3) && t.ready("scene-surface") }
            try t.swipe(9,"scene-surface",.right,before:{ u.line(3) }) { u.choice }
            try t.seek(10,"choice-hide",in:"decision-scroll",.down,limit:5) { u.choice && t.ready("choice-hide") }
        }
        try t.finish()
    }

    @MainActor func testGenericChoiceFirst621() throws {
        continueAfterFailure = false
        let t = EV14(621)
        defer { t.close() }
        let u = GenericDecision14(t:t)
        for _ in 1...2 {
            try t.launch(["-UITestDemo"]) { u.line(0) }
            try t.tap(1,"next-line",before:{ u.line(0) }) { u.line(1) }
            try t.tap(2,"next-line",before:{ u.line(1) }) { u.line(2) }
            try t.tap(3,"next-line",before:{ u.line(2) }) { u.choice }
            try t.seek(4,"choice-0",in:"decision-scroll",.up,limit:5) { u.choice && t.ready("choice-0") }
            try t.tap(5,"choice-0",before:{ u.choice }) { u.line(3) && t.ready("scene-surface") }
            try t.swipe(6,"scene-surface",.right,before:{ u.line(3) }) { u.choice }
            try t.seek(7,"choice-hide",in:"decision-scroll",.down,limit:5) { u.choice && t.ready("choice-hide") }
        }
        try t.finish()
    }

    @MainActor func testGenericChoiceSecond622() throws {
        continueAfterFailure = false
        let t = EV14(622)
        defer { t.close() }
        let u = GenericDecision14(t:t)
        for _ in 1...2 {
            try t.launch(["-UITestDemo"]) { u.line(0) }
            try t.tap(1,"next-line",before:{ u.line(0) }) { u.line(1) }
            try t.tap(2,"next-line",before:{ u.line(1) }) { u.line(2) }
            try t.tap(3,"next-line",before:{ u.line(2) }) { u.choice }
            try t.seek(4,"choice-1",in:"decision-scroll",.up,limit:5) { u.choice && t.ready("choice-1") }
            try t.tap(5,"choice-1",before:{ u.choice }) { u.line(4) && t.ready("scene-surface") }
            try t.swipe(6,"scene-surface",.right,before:{ u.line(4) }) { u.choice }
            try t.seek(7,"choice-hide",in:"decision-scroll",.down,limit:5) { u.choice && t.ready("choice-hide") }
        }
        try t.finish()
    }

    @MainActor func testGenericEndHide623() throws {
        continueAfterFailure = false
        let t = EV14(623)
        defer { t.close() }
        let u = GenericDecision14(t:t)
        for _ in 1...2 {
            try t.launch(["-UITestDemo"]) { u.line(0) }
            try t.tap(1,"next-line",before:{ u.line(0) }) { u.line(1) }
            try t.tap(2,"next-line",before:{ u.line(1) }) { u.line(2) }
            try t.tap(3,"next-line",before:{ u.line(2) }) { u.choice }
            try t.seek(4,"choice-0",in:"decision-scroll",.up,limit:5) { u.choice && t.ready("choice-0") }
            try t.tap(5,"choice-0",before:{ u.choice }) { u.line(3) && t.ready("scene-surface") }
            try t.tap(6,"next-line",before:{ u.line(3) }) { u.ending(0) }
            try t.seek(7,"choice-hide",in:"decision-scroll",.down,limit:5) { u.ending(0) && t.ready("choice-hide") }
            try t.tap(8,"choice-hide",before:{ u.ending(0) }) { u.hidden }
            try t.tap(9,"scene-surface",at:CGVector(dx:0.5,dy:0.5),before:{ u.hidden }) { u.ending(0) }
            try t.seek(10,"ending-title",in:"decision-scroll",.up,limit:5) { u.ending(0) && t.ready("ending-title") }
            try t.tap(11,"ending-title",before:{ u.ending(0) }) { u.title }
            try t.tap(12,"start",before:{ u.title }) { u.line(0) }
        }
        try t.finish()
    }

    @MainActor func testGenericEndHistory624() throws {
        continueAfterFailure = false
        let t = EV14(624)
        defer { t.close() }
        let u = GenericDecision14(t:t)
        for _ in 1...2 {
            try t.launch(["-UITestDemo"]) { u.line(0) }
            try t.tap(1,"next-line",before:{ u.line(0) }) { u.line(1) }
            try t.tap(2,"next-line",before:{ u.line(1) }) { u.line(2) }
            try t.tap(3,"next-line",before:{ u.line(2) }) { u.choice }
            try t.seek(4,"choice-0",in:"decision-scroll",.up,limit:5) { u.choice && t.ready("choice-0") }
            try t.tap(5,"choice-0",before:{ u.choice }) { u.line(3) && t.ready("scene-surface") }
            try t.tap(6,"next-line",before:{ u.line(3) }) { u.ending(0) }
            try t.seek(7,"ending-history",in:"decision-scroll",.up,limit:5) { u.ending(0) && t.ready("ending-history") }
            try t.tap(8,"ending-history",before:{ u.ending(0) }) { u.history(0) }
            try t.tap(9,u.done,before:{ u.history(0) }) { u.ending(0) }
            try t.seek(10,"ending-title",in:"decision-scroll",.up,limit:5) { u.ending(0) && t.ready("ending-title") }
            try t.tap(11,"ending-title",before:{ u.ending(0) }) { u.title }
            try t.tap(12,"start",before:{ u.title }) { u.line(0) }
        }
        try t.finish()
    }

    @MainActor func testGenericEndDirectory625() throws {
        continueAfterFailure = false
        let t = EV14(625)
        defer { t.close() }
        let u = GenericDecision14(t:t)
        for _ in 1...2 {
            try t.launch(["-UITestDemo"]) { u.line(0) }
            try t.tap(1,"next-line",before:{ u.line(0) }) { u.line(1) }
            try t.tap(2,"next-line",before:{ u.line(1) }) { u.line(2) }
            try t.tap(3,"next-line",before:{ u.line(2) }) { u.choice }
            try t.seek(4,"choice-1",in:"decision-scroll",.up,limit:5) { u.choice && t.ready("choice-1") }
            try t.tap(5,"choice-1",before:{ u.choice }) { u.line(4) && t.ready("scene-surface") }
            try t.tap(6,"next-line",before:{ u.line(4) }) { u.ending(1) }
            try t.seek(7,"ending-directory",in:"decision-scroll",.up,limit:5) { u.ending(1) && t.ready("ending-directory") }
            try t.tap(8,"ending-directory",before:{ u.ending(1) }) { u.directory }
            try t.tap(9,u.done,before:{ u.directory }) { u.ending(1) }
            try t.seek(10,"ending-title",in:"decision-scroll",.up,limit:5) { u.ending(1) && t.ready("ending-title") }
            try t.tap(11,"ending-title",before:{ u.ending(1) }) { u.title }
            try t.tap(12,"start",before:{ u.title }) { u.line(0) }
        }
        try t.finish()
    }

    @MainActor func testGenericEndTitle626() throws {
        continueAfterFailure = false
        let t = EV14(626)
        defer { t.close() }
        let u = GenericDecision14(t:t)
        for _ in 1...2 {
            try t.launch(["-UITestDemo"]) { u.line(0) }
            try t.tap(1,"next-line",before:{ u.line(0) }) { u.line(1) }
            try t.tap(2,"next-line",before:{ u.line(1) }) { u.line(2) }
            try t.tap(3,"next-line",before:{ u.line(2) }) { u.choice }
            try t.seek(4,"choice-1",in:"decision-scroll",.up,limit:5) { u.choice && t.ready("choice-1") }
            try t.tap(5,"choice-1",before:{ u.choice }) { u.line(4) && t.ready("scene-surface") }
            try t.tap(6,"next-line",before:{ u.line(4) }) { u.ending(1) }
            try t.seek(7,"ending-title",in:"decision-scroll",.up,limit:5) { u.ending(1) && t.ready("ending-title") }
            try t.tap(8,"ending-title",before:{ u.ending(1) }) { u.title }
            try t.tap(9,"start",before:{ u.title }) { u.line(0) }
        }
        try t.finish()
    }

}
#endif

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import XCTest

extension EV14Tests {
    // iOS 26 can export both a SwiftUI toolbar container and the actual button.
    // Keep the button query unique. A second match must be its identical host.
    @MainActor private func helpBar(_ t: EV14, _ id: String) -> Bool {
        let buttons = t.app.buttons.matching(identifier: id)
        guard t.ready(buttons) else { return false }
        let count = t.count(id)
        if count == 1 { return true }
        let hosts = t.app.otherElements.matching(identifier: id)
        let bar = t.app.navigationBars.buttons.matching(identifier: id)
        guard count == 2, t.present(hosts), t.present(bar) else { return false }
        let frame = t.rect(buttons)
        return !frame.isEmpty && frame == t.rect(hosts) && frame == t.rect(bar)
    }
    @MainActor func testHelpGenericHelp810() throws {
        continueAfterFailure = false
        let t = EV14(810)
        defer { t.close() }
        try t.launch(["-UITestDemo"]) { t.ready("reader-menu") && !t.label("next-line").isEmpty && t.absent("generic-menu-list") }
        let line = t.label("next-line")
        try t.tap(1, "reader-menu", before: { t.absent("generic-menu-list") && t.label("next-line") == line }) {
            self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back")
        }
        try t.seek(2, "menu-help", in: "generic-menu-list", .up) { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") }
        try t.tap(3, "menu-help", before: { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") && t.absent("reading-help") }) {
            self.helpBar(t, "sheet-back") && t.present("reading-help")
        }
        try t.tap(4, t.app.buttons.matching(identifier: "sheet-back"), before: { self.helpBar(t, "sheet-back") && t.present("reading-help") }) {
            self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") && t.absent("reading-help")
        }
        try t.tap(5, t.app.buttons.matching(identifier: "panel-done"), before: { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") }) {
            t.absent("generic-menu-list") && t.absent("panel-done") && t.ready("reader-menu") && t.label("next-line") == line
        }
        try t.tap(6, "reader-menu", before: { t.absent("generic-menu-list") && t.label("next-line") == line }) {
            self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back")
        }
        try t.seek(7, "menu-help", in: "generic-menu-list", .up) { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") }
        try t.tap(8, "menu-help", before: { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") && t.absent("reading-help") }) {
            self.helpBar(t, "sheet-back") && t.present("reading-help")
        }
        try t.tap(9, t.app.buttons.matching(identifier: "sheet-back"), before: { self.helpBar(t, "sheet-back") && t.present("reading-help") }) {
            self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") && t.absent("reading-help")
        }
        try t.tap(10, t.app.buttons.matching(identifier: "panel-done"), before: { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") }) {
            t.absent("generic-menu-list") && t.absent("panel-done") && t.ready("reader-menu") && t.label("next-line") == line
        }
        try t.finish()
    }

    @MainActor func testHelpGenericHistory811() throws {
        continueAfterFailure = false
        let t = EV14(811)
        defer { t.close() }
        try t.launch(["-UITestDemo"]) { t.ready("reader-menu") && !t.label("next-line").isEmpty && t.absent("generic-menu-list") }
        let line = t.label("next-line")
        let current = t.app.staticTexts.matching(NSPredicate(format: "label == %@", "当前"))
        try t.tap(1, "reader-menu", before: { t.absent("generic-menu-list") && t.label("next-line") == line }) {
            self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back")
        }
        try t.seek(2, "menu-history", in: "generic-menu-list", .up) { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") }
        try t.tap(3, "menu-history", before: { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") && t.absent("reading-help") }) {
            self.helpBar(t, "sheet-back") && t.present(current) && t.absent("reading-help")
        }
        try t.tap(4, t.app.buttons.matching(identifier: "sheet-back"), before: { self.helpBar(t, "sheet-back") && t.present(current) && t.absent("reading-help") }) {
            self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") && t.absent("reading-help") && t.absent(current)
        }
        try t.tap(5, t.app.buttons.matching(identifier: "panel-done"), before: { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") }) {
            t.absent("generic-menu-list") && t.absent("panel-done") && t.ready("reader-menu") && t.label("next-line") == line
        }
        try t.tap(6, "reader-menu", before: { t.absent("generic-menu-list") && t.label("next-line") == line }) {
            self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back")
        }
        try t.seek(7, "menu-history", in: "generic-menu-list", .up) { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") }
        try t.tap(8, "menu-history", before: { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") && t.absent("reading-help") }) {
            self.helpBar(t, "sheet-back") && t.present(current) && t.absent("reading-help")
        }
        try t.tap(9, t.app.buttons.matching(identifier: "sheet-back"), before: { self.helpBar(t, "sheet-back") && t.present(current) && t.absent("reading-help") }) {
            self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") && t.absent("reading-help") && t.absent(current)
        }
        try t.tap(10, t.app.buttons.matching(identifier: "panel-done"), before: { self.helpBar(t, "panel-done") && t.present("generic-menu-list") && t.absent("sheet-back") }) {
            t.absent("generic-menu-list") && t.absent("panel-done") && t.ready("reader-menu") && t.label("next-line") == line
        }
        try t.finish()
    }

}
#endif

import UIKit
import XCTest

@MainActor private struct Audio14Browser {
    let t: EV14
    var done: XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
    var back: XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
    var actor: XCUIElementQuery {
        t.app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "守钟人"))
    }
    var form: XCUIElementQuery { t.app.collectionViews }
    var picker: XCUIElementQuery { t.app.segmentedControls.matching(identifier:"language-selector") }
    var root: Bool { t.ready(done) && t.absent(back) }
    var child: Bool { t.ready(back) && t.absent(done) }
    var title: Bool {
        t.ready("title-settings") && t.present("start") && t.absent(done) && t.absent(back)
    }
    var reader: Bool {
        t.ready("reader-menu") && t.ready("next-line") && t.absent(done) && t.absent(back) &&
            t.label("next-line") == "听见了吗？风从海上来，吹动了那只停了三年的钟。"
    }
    var menu: Bool { root && t.present("generic-menu-list") && t.absent("next-line") }
    var speakers: Bool { child && t.ready(actor) && t.absent("inspector-gain") && t.absent("settings-voices") }
    func inspector(_ level: String) -> Bool {
        child && t.present("inspector-stop") && !t.get("inspector-stop").isEnabled &&
            t.value("inspector-gain") == level && t.label("inspector-gain-value") == level
    }
}

extension EV14Tests {
    @MainActor func testAudioHomeSpeaker730() throws {
        continueAfterFailure = false
        let t = EV14(730)
        defer { t.close() }
        let g = Audio14Browser(t:t)
        try t.launch(["-UITestDemoHome"]) { g.title }
        try t.tap(1,"title-settings",before:{ g.title }) { g.root && t.absent("generic-menu-list") && t.present(g.picker) }
        try t.seek(2,"settings-voices",in:g.form,.up,limit:4) { g.root && t.absent("generic-menu-list") }
        try t.tap(3,"settings-voices",before:{ g.root && t.absent("generic-menu-list") && t.ready("settings-voices") }) { g.speakers }
        try t.tap(4,g.actor,before:{ g.speakers }) { g.inspector("100%") }
        try t.seek(5,"inspector-gain-min",in:t.app.scrollViews.containing(.any,identifier:"inspector-gain-min"),.up,limit:4) { g.inspector("100%") }
        try t.tap(6,"inspector-gain-min",before:{ g.inspector("100%") }) { g.inspector("0%") }
        try t.tap(7,g.back,before:{ g.inspector("0%") }) { g.speakers }
        try t.tap(8,g.back,before:{ g.speakers && t.app.keyboards.count == 0 && t.app.alerts.count == 0 }) { g.root && t.absent("generic-menu-list") && t.ready("settings-voices") }
        try t.tap(9,g.done,before:{ g.root && t.absent("generic-menu-list") && t.ready("settings-voices") }) { g.title }
        try t.launch(["-UITestDemoHome"],reset:false) { g.title }
        try t.tap(1,"title-settings",before:{ g.title }) { g.root && t.absent("generic-menu-list") && t.present(g.picker) }
        try t.seek(2,"settings-voices",in:g.form,.up,limit:4) { g.root && t.absent("generic-menu-list") }
        try t.tap(3,"settings-voices",before:{ g.root && t.absent("generic-menu-list") && t.ready("settings-voices") }) { g.speakers }
        try t.tap(4,g.actor,before:{ g.speakers }) { g.inspector("0%") }
        try t.seek(5,"inspector-gain-max",in:t.app.scrollViews.containing(.any,identifier:"inspector-gain-max"),.up,limit:4) { g.inspector("0%") }
        try t.tap(6,"inspector-gain-max",before:{ g.inspector("0%") }) { g.inspector("100%") }
        try t.tap(7,g.back,before:{ g.inspector("100%") }) { g.speakers }
        try t.tap(8,g.back,before:{ g.speakers && t.app.keyboards.count == 0 && t.app.alerts.count == 0 }) { g.root && t.absent("generic-menu-list") && t.ready("settings-voices") }
        try t.tap(9,g.done,before:{ g.root && t.absent("generic-menu-list") && t.ready("settings-voices") }) { g.title }
        try t.finish()
    }

    @MainActor func testAudioReaderSpeaker731() throws {
        continueAfterFailure = false
        let t = EV14(731)
        defer { t.close() }
        let g = Audio14Browser(t:t)
        try t.launch(["-UITestDemo"]) { g.reader }
        try t.tap(1,"reader-menu",before:{ g.reader }) { g.menu }
        try t.seek(2,"menu-settings",in:"generic-menu-list",.up,limit:4) { g.menu }
        try t.tap(3,"menu-settings",before:{ g.menu }) { g.child && t.absent("generic-menu-list") && t.present(g.picker) }
        try t.seek(4,"settings-voices",in:g.form,.up,limit:4) { g.child && t.absent("generic-menu-list") }
        try t.tap(5,"settings-voices",before:{ g.child && t.absent("generic-menu-list") && t.ready("settings-voices") }) { g.speakers }
        try t.tap(6,g.actor,before:{ g.speakers }) { g.inspector("100%") }
        try t.seek(7,"inspector-gain-min",in:t.app.scrollViews.containing(.any,identifier:"inspector-gain-min"),.up,limit:4) { g.inspector("100%") }
        try t.tap(8,"inspector-gain-min",before:{ g.inspector("100%") }) { g.inspector("0%") }
        try t.tap(9,g.back,before:{ g.inspector("0%") }) { g.speakers }
        try t.tap(10,g.back,before:{ g.speakers && t.app.keyboards.count == 0 && t.app.alerts.count == 0 }) { g.child && t.absent("generic-menu-list") && t.ready("settings-voices") }
        try t.tap(11,g.back,before:{ g.child && t.absent("generic-menu-list") && t.ready("settings-voices") }) { g.menu }
        try t.tap(12,g.done,before:{ g.menu }) { g.reader }
        try t.launch(["-UITestDemo"],reset:false) { g.reader }
        try t.tap(1,"reader-menu",before:{ g.reader }) { g.menu }
        try t.seek(2,"menu-settings",in:"generic-menu-list",.up,limit:4) { g.menu }
        try t.tap(3,"menu-settings",before:{ g.menu }) { g.child && t.absent("generic-menu-list") && t.present(g.picker) }
        try t.seek(4,"settings-voices",in:g.form,.up,limit:4) { g.child && t.absent("generic-menu-list") }
        try t.tap(5,"settings-voices",before:{ g.child && t.absent("generic-menu-list") && t.ready("settings-voices") }) { g.speakers }
        try t.tap(6,g.actor,before:{ g.speakers }) { g.inspector("0%") }
        try t.seek(7,"inspector-gain-max",in:t.app.scrollViews.containing(.any,identifier:"inspector-gain-max"),.up,limit:4) { g.inspector("0%") }
        try t.tap(8,"inspector-gain-max",before:{ g.inspector("0%") }) { g.inspector("100%") }
        try t.tap(9,g.back,before:{ g.inspector("100%") }) { g.speakers }
        try t.tap(10,g.back,before:{ g.speakers && t.app.keyboards.count == 0 && t.app.alerts.count == 0 }) { g.child && t.absent("generic-menu-list") && t.ready("settings-voices") }
        try t.tap(11,g.back,before:{ g.child && t.absent("generic-menu-list") && t.ready("settings-voices") }) { g.menu }
        try t.tap(12,g.done,before:{ g.menu }) { g.reader }
        try t.finish()
    }
}

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import XCTest

extension EV14Tests {
    @MainActor func testGuideFilmReplay833() throws {
        continueAfterFailure = false
        let t = EV14(833)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-MediaDemo"]) { t.ready("chapters") && t.ready("start") && t.absent("panel-done") }
        try t.tap(1, "chapters", before: { t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro")
        }
        try t.tap(2, "replay-intro", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("film-surface") }) {
            t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") && t.ready("film-pause") && t.label("film-pause") == "暂停" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近"
        }
        try t.tap(3, "film-pause", before: { t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") && t.ready("film-pause") && t.label("film-pause") == "暂停" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近" }) {
            t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") && t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近"
        }
        let skipWindow3 = ProcessInfo.processInfo.systemUptime
        try t.tap(4, "film-skip", before: { t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") && t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近" }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("film-surface") && t.absent("film-skip") && t.absent("start") && ProcessInfo.processInfo.systemUptime - skipWindow3 < 12
        }
        try t.tap(5, "replay-intro", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("film-surface") }) {
            t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") && t.ready("film-pause") && t.label("film-pause") == "暂停" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近"
        }
        let skipWindow5 = ProcessInfo.processInfo.systemUptime
        try t.tap(6, "film-skip", before: { t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") && t.ready("film-pause") && t.label("film-pause") == "暂停" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近" }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("film-surface") && t.absent("film-skip") && t.absent("start") && ProcessInfo.processInfo.systemUptime - skipWindow5 < 12
        }
        try t.tap(7, "panel-done", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("confirm") && t.absent("film-surface") }) {
            t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") && t.absent("replay-intro")
        }
        try t.finish()
    }

    @MainActor func testGuideFilmControls834() throws {
        continueAfterFailure = false
        let t = EV14(834)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-MediaDemo"]) { t.ready("chapters") && t.ready("start") && t.absent("panel-done") }
        try t.tap(1, "chapters", before: { t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro")
        }
        try t.tap(2, "replay-intro", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("film-surface") }) {
            t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") && t.ready("film-pause") && t.label("film-pause") == "暂停" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近"
        }
        try t.tap(3, "film-pause", before: { t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") && t.ready("film-pause") && t.label("film-pause") == "暂停" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近" }) {
            t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") && t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近"
        }
        try t.tap(4, "film-captions", before: { t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近" }) {
            t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "显字" && t.absent("film-caption")
        }
        try t.tap(5, "film-hide", before: { t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "显字" && t.absent("film-caption") && t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") }) {
            t.label("film-surface") == "显示影片控制" && t.absent("film-pause") && t.absent("film-caption") && t.absent("film-skip")
        }
        try t.tap(6, "film-surface", at: CGVector(dx: 0.5, dy: 0.5), before: { t.label("film-surface") == "显示影片控制" && t.absent("film-pause") && t.absent("film-caption") && t.absent("film-skip") }) {
            t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "显字" && t.absent("film-caption") && t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip")
        }
        try t.tap(7, "film-captions", before: { t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "显字" && t.absent("film-caption") }) {
            t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近"
        }
        try t.tap(8, "film-hide", before: { t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近" && t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") }) {
            t.label("film-surface") == "显示影片控制" && t.absent("film-pause") && t.absent("film-caption") && t.absent("film-skip")
        }
        try t.tap(9, "film-surface", at: CGVector(dx: 0.5, dy: 0.5), before: { t.label("film-surface") == "显示影片控制" && t.absent("film-pause") && t.absent("film-caption") && t.absent("film-skip") }) {
            t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近" && t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip")
        }
        try t.tap(10, "film-pause", before: { t.ready("film-pause") && t.label("film-pause") == "播放" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近" }) {
            t.ready("film-pause") && t.label("film-pause") == "暂停" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近" && t.ready("film-skip")
        }
        let skipWindow10 = ProcessInfo.processInfo.systemUptime
        try t.tap(11, "film-skip", before: { t.label("film-surface") == "隐藏控制与字幕" && t.ready("film-skip") && t.ready("film-pause") && t.label("film-pause") == "暂停" && t.label("film-captions") == "隐字" && t.label("film-caption") == "潮声渐近" }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("film-surface") && t.absent("film-skip") && t.absent("start") && ProcessInfo.processInfo.systemUptime - skipWindow10 < 12
        }
        try t.tap(12, "panel-done", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("confirm") && t.absent("film-surface") }) {
            t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") && t.absent("replay-intro")
        }
        try t.finish()
    }

    @MainActor func testGuideChronicle835() throws {
        continueAfterFailure = false
        let t = EV14(835)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-MediaDemo"]) { t.ready("chapters") && t.ready("start") && t.absent("panel-done") }
        try t.tap(1, "chapters", before: { t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro")
        }
        try t.seek(2, "music", in: t.app.scrollViews.containing(.any, identifier: "music"), .up) { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") }
        try t.tap(3, "music", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.present("music") }) {
            t.present("music-volume-value") && t.absent("replay-intro") && t.ready("panel-done")
        }
        try t.tap(4, "panel-done", before: { t.present("music-volume-value") && t.absent("replay-intro") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.present("music") && !(t.present("music-volume-value") && t.absent("replay-intro"))
        }
        try t.seek(5, "chapters-index", in: t.app.scrollViews.containing(.any, identifier: "chapters-index"), .up) { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") }
        try t.tap(6, "chapters-index", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.present("chapters-index") }) {
            t.present("chapter-list") && t.absent("replay-intro") && t.ready("panel-done")
        }
        try t.tap(7, "panel-done", before: { t.present("chapter-list") && t.absent("replay-intro") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.present("chapters-index") && !(t.present("chapter-list") && t.absent("replay-intro"))
        }
        try t.tap(8, "panel-done", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("confirm") && t.absent("film-surface") }) {
            t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") && t.absent("replay-intro")
        }
        try t.finish()
    }

    @MainActor func testGuideCastVisit836() throws {
        continueAfterFailure = false
        let t = EV14(836)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-MediaDemo"]) { t.ready("chapters") && t.ready("start") && t.absent("panel-done") }
        try t.tap(1, "chapters", before: { t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro")
        }
        try t.seek(2, "show-cast", in: t.app.scrollViews.containing(.any, identifier: "show-cast"), .up) { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") }
        try t.tap(3, "show-cast", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.present("show-cast") }) {
            t.present("portrait-stage") && t.ready("portrait-close") && t.ready("portrait-close")
        }
        try t.tap(4, "portrait-close", before: { t.present("portrait-stage") && t.ready("portrait-close") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.present("show-cast") && !(t.present("portrait-stage") && t.ready("portrait-close"))
        }
        try t.tap(5, "panel-done", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("confirm") && t.absent("film-surface") }) {
            t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") && t.absent("replay-intro")
        }
        try t.finish()
    }

    @MainActor func testGuideManagement837() throws {
        continueAfterFailure = false
        let t = EV14(837)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-MediaDemo"]) { t.ready("chapters") && t.ready("start") && t.absent("panel-done") }
        try t.tap(1, "chapters", before: { t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro")
        }
        let fileControls = ["update-pack", "export-saves", "import-saves", "read-settings"]
        @MainActor func manager() -> Bool {
            t.ready("panel-done") && t.present("files-report") && t.absent("replay-intro") &&
                fileControls.allSatisfy { t.present($0) && !t.get($0).isEnabled }
        }
        try t.seek(2, "manage-works", in: t.app.scrollViews.containing(.any, identifier: "manage-works"), .up) { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") }
        try t.tap(3, "manage-works", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("files-report") }) {
            manager()
        }
        try t.tap(4, "panel-done", before: { manager() }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.present("manage-works") && t.absent("files-report")
        }
        try t.seek(5, "manage-works", in: t.app.scrollViews.containing(.any, identifier: "manage-works"), .up) { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") }
        try t.tap(6, "manage-works", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("files-report") }) {
            manager()
        }
        try t.tap(7, "panel-done", before: { manager() }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.present("manage-works") && t.absent("files-report")
        }
        try t.tap(8, "panel-done", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("confirm") && t.absent("film-surface") }) {
            t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") && t.absent("replay-intro")
        }
        try t.finish()
    }

    @MainActor func testGuideRegistrationCancel838() throws {
        continueAfterFailure = false
        let t = EV14(838)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-MediaDemo", "-CollectionProof"]) { t.ready("chapters") && t.ready("start") && t.absent("panel-done") }
        try t.tap(1, "chapters", before: { t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro")
        }
        try t.seek(2, "chronicle-unlock-all", in: t.app.scrollViews.containing(.any, identifier: "chronicle-unlock-all"), .up) { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") }
        try t.tap(3, "chronicle-unlock-all", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.label("chronicle-unlock-all") == "全部开放" && t.absent("confirm") && t.absent("cancel") }) {
            t.ready("cancel") && t.ready("confirm") && t.label("confirm") == "全部开放" && t.present("开放全部图鉴？") && !t.ready("replay-intro")
        }
        try t.tap(4, "cancel", before: { t.ready("cancel") && t.ready("confirm") && t.label("confirm") == "全部开放" && t.present("开放全部图鉴？") && !t.ready("replay-intro") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.label("chronicle-unlock-all") == "全部开放" && t.absent("confirm") && t.absent("cancel") && t.absent("开放全部图鉴？")
        }
        try t.seek(5, "chronicle-reset", in: t.app.scrollViews.containing(.any, identifier: "chronicle-reset"), .up) { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") }
        try t.tap(6, "chronicle-reset", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.label("chronicle-unlock-all") == "全部开放" && t.absent("confirm") && t.absent("cancel") }) {
            t.ready("cancel") && t.ready("confirm") && t.label("confirm") == "继续" && t.present("重置图鉴？") && !t.ready("replay-intro")
        }
        try t.tap(7, "cancel", before: { t.ready("cancel") && t.ready("confirm") && t.label("confirm") == "继续" && t.present("重置图鉴？") && !t.ready("replay-intro") }) {
            t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.label("chronicle-unlock-all") == "全部开放" && t.absent("confirm") && t.absent("cancel") && t.absent("重置图鉴？")
        }
        try t.tap(8, "panel-done", before: { t.ready("panel-done") && t.present("album") && t.present("chapters-index") && t.ready("replay-intro") && t.absent("confirm") && t.absent("film-surface") }) {
            t.ready("chapters") && t.ready("start") && t.absent("panel-done") && t.absent("album") && t.absent("replay-intro")
        }
        try t.finish()
    }

}
#endif

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import XCTest

// The only launch mode used here is the built-in neutral, in-memory story.
// Label-only selectors are auxiliary. The alert title must identify the intended slot.
@MainActor private struct Storage14 {
    let t: EV14
    init(_ t: EV14) { self.t = t }

    private func named(_ list: XCUIElementQuery, _ name: String) -> XCUIElementQuery {
        list.matching(NSPredicate(format: "label == %@", name))
    }
    private func menuAction(_ id: String, _ title: String) -> XCUIElementQuery {
        t.app.buttons.matching(NSPredicate(format:"identifier == %@ OR label == %@",id,title))
    }
    var open: XCUIElementQuery { named(t.app.buttons, "存档和读取") }
    var done: XCUIElementQuery { t.app.buttons.matching(identifier: "panel-done") }
    var back: XCUIElementQuery { t.app.buttons.matching(identifier: "sheet-back") }
    var rename: XCUIElementQuery { menuAction("rename-1","改名") }
    var deleteOne: XCUIElementQuery { menuAction("delete-1","删除") }
    var deleteQuick: XCUIElementQuery { menuAction("delete-quick","删除") }
    var no: XCUIElementQuery { named(t.app.alerts.buttons, "取消") }
    var store: XCUIElementQuery { named(t.app.alerts.buttons, "写入") }
    var read: XCUIElementQuery { named(t.app.alerts.buttons, "读取") }
    var rail: XCUIElementQuery { t.app.scrollViews.containing(.button, identifier: "quick-save") }

    func prompt(_ verb: String, _ slot: String) -> Bool {
        let expected = verb + slot + "？"
        let a = t.app.alerts
        guard a.count == 1, a.buttons.count == 2,
              a.firstMatch.label == expected || t.present(named(a.staticTexts, expected)) else { return false }
        return t.present(named(a.buttons,verb)) && t.ready(no)
    }
    func reader(_ target: String? = nil) -> Bool {
        guard t.app.alerts.count == 0, t.absent(done), t.absent(back),
              t.ready("reader-menu"), t.ready("next-line"), t.ready(open) else { return false }
        let line = t.label("next-line")
        return !line.isEmpty && (target == nil || target == line)
    }
    func menu() -> Bool {
        t.app.alerts.count == 0 && t.ready(done) && t.absent(back) &&
        t.present("generic-menu-list") && t.absent("pick-page") && t.absent("next-line")
    }
    func page(_ n: Int, child: Bool = false) -> Bool {
        guard t.app.alerts.count == 0, t.present("page-note"), t.absent("generic-menu-list"),
              t.label("pick-page").filter({ !$0.isWhitespace }) == "第\(n)页" else { return false }
        return child ? t.ready(back) && t.absent(done) : t.ready(done) && t.absent(back)
    }
    func pageList(_ n: Int) -> Bool {
        t.ready("type-page") && t.selected("file-page-\(n)") && t.absent("pick-page")
    }
    func typing(_ id: String) -> Bool {
        t.app.keyboards.count == 1 && t.ready(id)
    }
    func one() -> Bool {
        page(1) && t.ready("load-1") && t.ready("slot-actions-1") && t.label("slot-actions-1") == "存档 1操作"
    }
    func quick() -> Bool {
        page(1) && t.ready("quick-load") && t.ready("slot-actions--1") && t.label("slot-actions--1") == "快速档操作"
    }
    func changed(_ original: String) -> Bool {
        reader() && t.label("next-line") != original
    }
    func namedCard(_ value: String) -> Bool {
        one() && t.present(named(t.app.staticTexts,value))
    }
}

extension EV14Tests {
    @MainActor func testStoragePages410() throws {
        continueAfterFailure = false
        let t = EV14(410), s = Storage14(t)
        defer { t.close() }
        try t.launch(["-UITestDemo"]) { s.reader() }
        let line = t.label("next-line")
        try t.tap(1, s.open, before: { s.reader(line) }) {
            s.page(1) && t.present("previous-page") && !t.get("previous-page").isEnabled
        }
        try t.tap(2, "next-page", before: { s.page(1) }) {
            s.page(2) && t.ready("previous-page")
        }
        try t.tap(3, "previous-page", before: { s.page(2) }) {
            s.page(1) && t.present("previous-page") && !t.get("previous-page").isEnabled
        }
        try t.tap(4, "pick-page", before: { s.page(1) }) {
            s.pageList(1) && t.present("file-page-2") && !t.selected("file-page-2")
        }
        try t.tap(5, "type-page", before: { s.pageList(1) }) {
            t.ready("page-jump-field") && t.present("page-jump-go") && !t.get("page-jump-go").isEnabled && t.absent("type-page")
        }
        try t.tap(6, "page-jump-field", before: { t.present("page-jump-go") }) {
            s.typing("page-jump-field")
        }
        try t.typeText(7, "page-jump-field", "2", before: { s.typing("page-jump-field") }) {
            t.value("page-jump-field") == "2" && t.ready("page-jump-go")
        }
        try t.tap(8, "page-jump-go", before: { t.value("page-jump-field") == "2" }) {
            s.page(2) && t.absent("page-jump-field") && t.ready("previous-page")
        }
        try t.tap(9, "pick-page", before: { s.page(2) }) {
            s.pageList(2) && t.ready("file-page-1") && !t.selected("file-page-1")
        }
        try t.tap(10, "file-page-1", before: { s.pageList(2) }) {
            s.page(1) && t.absent("type-page") && t.present("previous-page") && !t.get("previous-page").isEnabled
        }
        try t.tap(11, s.done, before: { s.page(1) }) { s.reader(line) }
        try t.finish()
    }

    @MainActor func testStorageNestedMemo411() throws {
        continueAfterFailure = false
        let t = EV14(411), s = Storage14(t)
        defer { t.close() }
        try t.launch(["-UITestDemo"]) { s.reader() }
        let line = t.label("next-line"), note = "9163"
        try t.tap(1, "reader-menu", before: { s.reader(line) }) { s.menu() }
        try t.seek(2, "menu-saves", in: "generic-menu-list", .up, limit: 5) {
            s.menu() && t.ready("menu-saves")
        }
        try t.tap(3, "menu-saves", before: { s.menu() }) {
            s.page(1,child:true) && t.value("page-note").isEmpty
        }
        try t.tap(4, "page-note", before: { s.page(1,child:true) }) {
            t.ready("page-note-field") && t.ready("page-note-save") && t.absent("pick-page")
        }
        try t.tap(5, "page-note-field", before: { t.present("page-note-save") }) {
            s.typing("page-note-field")
        }
        try t.typeText(6, "page-note-field", note, before: { s.typing("page-note-field") }) {
            t.value("page-note-field") == note && t.ready("page-note-save")
        }
        try t.tap(7, "page-note-save", before: { t.value("page-note-field") == note }) {
            s.page(1,child:true) && t.value("page-note") == note && t.absent("page-note-field")
        }
        try t.tap(8, "next-page", before: { s.page(1,child:true) && t.value("page-note") == note }) {
            s.page(2,child:true) && t.value("page-note").isEmpty
        }
        try t.tap(9, "page-note", before: { s.page(2,child:true) }) {
            t.ready("page-note-field") && t.ready("file-edit-cancel") && t.absent("pick-page")
        }
        try t.tap(10, "page-note-field", before: { t.present("file-edit-cancel") }) {
            s.typing("page-note-field")
        }
        try t.typeText(11, "page-note-field", "853", before: { s.typing("page-note-field") }) {
            t.value("page-note-field") == "853" && t.ready("file-edit-cancel")
        }
        try t.tap(12, "file-edit-cancel", before: { t.value("page-note-field") == "853" }) {
            s.page(2,child:true) && t.value("page-note").isEmpty && t.absent("page-note-field")
        }
        try t.tap(13, "previous-page", before: { s.page(2,child:true) }) {
            s.page(1,child:true) && t.value("page-note") == note
        }
        try t.tap(14, s.back, before: { s.page(1,child:true) && t.value("page-note") == note }) { s.menu() }
        try t.tap(15, s.done, before: { s.menu() }) { s.reader(line) }
        try t.tap(16, s.open, before: { s.reader(line) }) {
            s.page(1) && t.value("page-note") == note
        }
        try t.tap(17, s.done, before: { s.page(1) && t.value("page-note") == note }) { s.reader(line) }
        try t.finish()
    }

    @MainActor func testStorageQuickRestore412() throws {
        continueAfterFailure = false
        let t = EV14(412), s = Storage14(t)
        defer { t.close() }
        try t.launch(["-UITestDemo"]) { s.reader() }
        let line = t.label("next-line")
        try t.tap(1, s.open, before: { s.reader(line) }) {
            s.page(1) && t.ready("quick-save") && t.absent("quick-load")
        }
        try t.tap(2, "quick-save", before: { s.page(1) && t.absent("slot-actions--1") }) {
            s.reader(line)
        }
        try t.tap(3, "next-line", before: { s.reader(line) }) { s.changed(line) }
        let later = t.label("next-line")
        try t.tap(4, s.open, before: { later != line && s.reader(later) }) { s.quick() }
        try t.tap(5, "quick-load", before: { s.quick() }) {
            s.reader(line) && t.label("next-line") != later
        }
        try t.tap(6, s.open, before: { s.reader(line) }) { s.quick() }
        try t.tap(7, s.done, before: { s.quick() }) { s.reader(line) }
        try t.finish()
    }

    @MainActor func testStorageQuickDeleteCancelled413() throws {
        continueAfterFailure = false
        let t = EV14(413), s = Storage14(t)
        defer { t.close() }
        try t.launch(["-UITestDemo"]) { s.reader() }
        let line = t.label("next-line")
        try t.tap(1, s.open, before: { s.reader(line) }) {
            s.page(1) && t.ready("quick-save") && t.absent("quick-load")
        }
        try t.tap(2, "quick-save", before: { s.page(1) && t.absent("slot-actions--1") }) {
            s.reader(line)
        }
        try t.tap(3, "next-line", before: { s.reader(line) }) { s.changed(line) }
        let later = t.label("next-line")
        try t.tap(4, s.open, before: { later != line && s.reader(later) }) { s.quick() }
        try t.tap(5, "slot-actions--1", before: { s.quick() && t.absent(s.deleteQuick) }) {
            t.ready(s.deleteQuick) && t.absent(s.rename) && t.app.alerts.count == 0
        }
        // The menu item requests a confirmation. Only the alert's Cancel button can be pressed.
        try t.tap(6, s.deleteQuick, before: { t.app.alerts.count == 0 && t.absent(s.rename) }) {
            s.prompt("删除","快速档")
        }
        try t.tap(7, s.no, before: { s.prompt("删除","快速档") }) {
            s.quick() && t.absent(s.deleteQuick)
        }
        try t.tap(8, "quick-load", before: { s.quick() }) {
            s.reader(line) && t.label("next-line") != later
        }
        try t.finish()
    }

    @MainActor func testStorageManualRestore414() throws {
        continueAfterFailure = false
        let t = EV14(414), s = Storage14(t)
        defer { t.close() }
        try t.launch(["-UITestDemo"]) { s.reader() }
        let line = t.label("next-line")
        try t.tap(1, s.open, before: { s.reader(line) }) { s.page(1) }
        try t.seek(2, "save-1", in: s.rail, .up, limit: 2) {
            s.page(1) && t.ready("save-1") && t.absent("load-1") && t.absent("slot-actions-1")
        }
        try t.tap(3, "save-1", before: { s.page(1) && t.absent("load-1") }) {
            s.prompt("写入","存档 1") && t.ready(s.store)
        }
        try t.tap(4, s.store, before: { s.prompt("写入","存档 1") }) { s.reader(line) }
        try t.tap(5, "next-line", before: { s.reader(line) }) { s.changed(line) }
        let later = t.label("next-line")
        try t.tap(6, s.open, before: { later != line && s.reader(later) }) { s.page(1) }
        try t.seek(7, "load-1", in: s.rail, .up, limit: 2) { s.one() }
        try t.tap(8, "load-1", before: { s.one() }) {
            s.prompt("读取","存档 1") && t.ready(s.read)
        }
        try t.tap(9, s.no, before: { s.prompt("读取","存档 1") }) { s.one() }
        try t.tap(10, s.done, before: { s.one() }) { s.reader(later) }
        try t.tap(11, s.open, before: { s.reader(later) }) { s.page(1) }
        try t.seek(12, "load-1", in: s.rail, .up, limit: 2) { s.one() }
        try t.tap(13, "load-1", before: { s.one() }) {
            s.prompt("读取","存档 1") && t.ready(s.read)
        }
        try t.tap(14, s.read, before: { s.prompt("读取","存档 1") }) {
            s.reader(line) && t.label("next-line") != later
        }
        try t.finish()
    }

    @MainActor func testStorageRenameDeleteCancelled415() throws {
        continueAfterFailure = false
        let t = EV14(415), s = Storage14(t)
        defer { t.close() }
        try t.launch(["-UITestDemo"]) { s.reader() }
        let line = t.label("next-line"), name = "73196"
        try t.tap(1, s.open, before: { s.reader(line) }) { s.page(1) }
        try t.seek(2, "save-1", in: s.rail, .up, limit: 2) {
            s.page(1) && t.ready("save-1") && t.absent("load-1") && t.absent("slot-actions-1")
        }
        try t.tap(3, "save-1", before: { s.page(1) && t.absent("load-1") }) {
            s.prompt("写入","存档 1") && t.ready(s.store)
        }
        try t.tap(4, s.store, before: { s.prompt("写入","存档 1") }) { s.reader(line) }
        try t.tap(5, "next-line", before: { s.reader(line) }) { s.changed(line) }
        let later = t.label("next-line")
        try t.tap(6, s.open, before: { later != line && s.reader(later) }) { s.page(1) }
        try t.seek(7, "slot-actions-1", in: s.rail, .up, limit: 2) { s.one() }
        try t.tap(8, "slot-actions-1", before: { s.one() && t.absent(s.rename) }) {
            t.ready(s.rename) && t.present(s.deleteOne) && t.app.alerts.count == 0
        }
        try t.tap(9, s.rename, before: { t.present(s.deleteOne) && t.app.alerts.count == 0 }) {
            t.ready("save-name") && t.ready("rename-done") && t.absent("pick-page")
        }
        try t.tap(10, "save-name", before: { t.present("rename-done") }) {
            s.typing("save-name")
        }
        try t.typeText(11, "save-name", name, before: { s.typing("save-name") }) {
            t.value("save-name") == name && t.ready("rename-done")
        }
        try t.tap(12, "rename-done", before: { t.value("save-name") == name }) {
            s.page(1) && t.absent("save-name")
        }
        try t.seek(13, "slot-actions-1", in: s.rail, .up, limit: 2) { s.namedCard(name) }
        try t.tap(14, "slot-actions-1", before: { s.namedCard(name) && t.absent(s.deleteOne) }) {
            t.ready(s.deleteOne) && t.present(s.rename) && t.app.alerts.count == 0
        }
        try t.tap(15, s.deleteOne, before: { t.present(s.rename) && t.app.alerts.count == 0 }) {
            s.prompt("删除","存档 1")
        }
        try t.tap(16, s.no, before: { s.prompt("删除","存档 1") }) {
            s.namedCard(name) && t.absent(s.deleteOne)
        }
        try t.tap(17, "load-1", before: { s.namedCard(name) }) {
            s.prompt("读取","存档 1") && t.ready(s.read)
        }
        try t.tap(18, s.read, before: { s.prompt("读取","存档 1") }) {
            s.reader(line) && t.label("next-line") != later
        }
        try t.finish()
    }
}
#endif
