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
    private var sample=Reading(); private var trace18=Focus18(); private var last18=(0,0,0)
    private var now:Double { ProcessInfo.processInfo.systemUptime }
    private var live:Bool { app.state == .runningForeground }

    init(_ method:Int,app:XCUIApplication?=nil) {
        self.method=method
        self.app=app ?? XCUIApplication()
        original=XCUIDevice.shared.orientation
    }

    func query<T:EV14Target>(_ id:T)->XCUIElementQuery { id.ev14Query(app) }
    func count<T:EV14Target>(_ id:T)->Int { measured18(query(id).count) }
    func get<T:EV14Target>(_ id:T)->XCUIElement { query(id).firstMatch }
    func present<T:EV14Target>(_ id:T)->Bool { answer18(count(id)==1) }
    func absent<T:EV14Target>(_ id:T)->Bool { answer18(count(id)==0) }
    func selected<T:EV14Target>(_ id:T)->Bool { answer18(present(id) && get(id).isSelected) }
    func label<T:EV14Target>(_ id:T)->String { present(id) ? get(id).label : "" }
    func value<T:EV14Target>(_ id:T)->String { present(id) ? (get(id).value as? String ?? "") : "" }
    func rect<T:EV14Target>(_ id:T)->CGRect { rect18(present(id) ? get(id).frame : .zero) }
    func ready<T:EV14Target>(_ id:T,minSide:CGFloat=44)->Bool {
        let r=read(query(id),minSide)
        read18(r); return answer18(r.matches)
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
        let previous=phase;phase=next
        let f=observation.frame
        let coords=[f.minX,f.minY,f.width,f.height].map { Int(($0*100).rounded()) }
        let head=[token,method,round,serial,step,next,kind,Int((now-start)*1000),observation.count,observation.flags]
        let row=(head+coords).map(String.init).joined(separator:" ")
        FileHandle.standardOutput.write(Data(("EV14 \(row)\n"+note18(next,previous)).utf8))
    }
    private func begin(_ key:Int,_ action:Int)throws {
        guard !closed,(100...999).contains(method),(1...99).contains(round),
              phase == -1 || phase==3 && kind != 11 else {throw Fault.sequence}
        if key != 0 && key != 10000 {
            guard (1...9999).contains(key),steps.insert(key).inserted else {throw Fault.sequence}
        } else if key==0 ? !(1...2).contains(action) : action != 11 {throw Fault.sequence}
        clear18(0); if key==0 {last18=(0,0,0)};step=key;kind=action;sample=Reading()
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
            clear18(1); if predicate() {clear18(0);return}
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while now<until
        try fail()
    }
    private func before() {
        sample.flags |= 32
        write(1,sample)
    }
    private func post(_ timeout:Double,_ predicate:()->Bool)throws {
        try wait(timeout) { self.clear18(6); return self.live && self.predicate18(7,predicate) }
        clear18(8); guard live else {try fail()}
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
            self.clear18(2);self.sample=self.read(q,minSide);self.read18(self.sample)
            return self.sample.matches && self.predicate18(3,predicate)
        }
        clear18(4);let original=sample.frame
        let e=q.firstMatch
        let fresh=e.frame
        guard live,valid(fresh),abs(fresh.midX-original.midX)<=1,abs(fresh.midY-original.midY)<=1,
              abs(fresh.width-original.width)<=1,abs(fresh.height-original.height)<=1,q.count==1 else {try fail()}
        before()
        clear18(5);try operation(e,original)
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
            clear18(9);let hit=read(key,44);read18(hit)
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
            clear18(10);sample=read(rail,44);read18(sample)
            guard sample.matches else {try fail()}
            sample.flags |= 32
            if UIDevice.current.userInterfaceIdiom == .phone, direction == .up, (method==730 && step==2) || (method==731 && step==4), (id as? String)=="settings-voices" { if !(try voiceForm21(key,rail)) {break} } else { swipeElement(rail.firstMatch,direction) }
            write(2,sample)
            RunLoop.current.run(until:Date().addingTimeInterval(0.15))
        }
        try post(timeout) {visible() && self.predicate18(7,after)}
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
        let menu = { t.site18(37801,2).present("generic-menu-list") && t.site18(37802,1).ready(done) && t.site18(37803,3).absent(back) && t.number18(37804,t.app.alerts.count) == 0 }
        let reading = { (line:String) in
            t.site18(38001,3).absent("generic-menu-list") && t.site18(38002,3).absent(done) && t.site18(38003,3).absent(back)
                && t.site18(38101,1).ready("reader-menu") && t.site18(38102,1).ready("next-line") && t.site18(38103,6).label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.site18(38601,3).absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.site18(38701,1).ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.site18(38801,1).ready("replay-recent") }) { menu() && t.site18(38802,3).absent("next-line") }
            try t.tap(3,done,before:{ menu() }) { reading(second) }
        }
        try t.finish()
    }

























    @MainActor func testGenericSave602() throws {
        continueAfterFailure = false
        let t = EV14(602)
        defer { t.close() }
        var done:XCUIElementQuery { t.app.buttons.matching(identifier:"panel-done") }
        var back:XCUIElementQuery { t.app.buttons.matching(identifier:"sheet-back") }
        let menu = { t.site18(42401,2).present("generic-menu-list") && t.site18(42402,1).ready(done) && t.site18(42403,3).absent(back) && t.number18(42404,t.app.alerts.count) == 0 }
        let reading = { (line:String) in
            t.site18(42601,3).absent("generic-menu-list") && t.site18(42602,3).absent(done) && t.site18(42603,3).absent(back)
                && t.site18(42701,1).ready("reader-menu") && t.site18(42702,1).ready("next-line") && t.site18(42703,6).label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.site18(43201,3).absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.site18(43301,1).ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.site18(43401,1).ready("replay-recent") }) { menu() && t.site18(43402,3).absent("next-line") }
            try t.seek(3,"menu-saves",in:"generic-menu-list",.up,limit:5) { menu() && t.site18(43501,1).ready("menu-saves") }
            let child = { t.site18(43601,1).ready(back) && t.site18(43602,3).absent(done) && t.site18(43603,3).absent("generic-menu-list") && t.site18(43604,2).present("page-note") }
            try t.tap(4,"menu-saves",before:{ menu() }) { child() }
            try t.tap(5,back,before:{ child() }) { menu() && t.site18(43801,3).absent("next-line") }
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
        let menu = { t.site18(47601,2).present("generic-menu-list") && t.site18(47602,1).ready(done) && t.site18(47603,3).absent(back) && t.number18(47604,t.app.alerts.count) == 0 }
        let reading = { (line:String) in
            t.site18(47801,3).absent("generic-menu-list") && t.site18(47802,3).absent(done) && t.site18(47803,3).absent(back)
                && t.site18(47901,1).ready("reader-menu") && t.site18(47902,1).ready("next-line") && t.site18(47903,6).label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.site18(48401,3).absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.site18(48501,1).ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.site18(48601,1).ready("replay-recent") }) { menu() && t.site18(48602,3).absent("next-line") }
            try t.seek(3,"menu-settings",in:"generic-menu-list",.up,limit:5) { menu() && t.site18(48701,1).ready("menu-settings") }
            let child = { t.site18(48801,1).ready(back) && t.site18(48802,3).absent(done) && t.site18(48803,3).absent("generic-menu-list") && t.site18(48804,2).present(t.app.segmentedControls.matching(identifier:"language-selector")) }
            try t.tap(4,"menu-settings",before:{ menu() }) { child() }
            try t.tap(5,back,before:{ child() }) { menu() && t.site18(49001,3).absent("next-line") }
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
        let menu = { t.site18(50201,2).present("generic-menu-list") && t.site18(50202,1).ready(done) && t.site18(50203,3).absent(back) && t.number18(50204,t.app.alerts.count) == 0 }
        let reading = { (line:String) in
            t.site18(50401,3).absent("generic-menu-list") && t.site18(50402,3).absent(done) && t.site18(50403,3).absent(back)
                && t.site18(50501,1).ready("reader-menu") && t.site18(50502,1).ready("next-line") && t.site18(50503,6).label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.site18(51001,3).absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.site18(51101,1).ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.site18(51201,1).ready("replay-recent") }) { menu() && t.site18(51202,3).absent("next-line") }
            try t.seek(3,"menu-chapters",in:"generic-menu-list",.up,limit:5) { menu() && t.site18(51301,1).ready("menu-chapters") }
            let child = { t.site18(51401,1).ready(back) && t.site18(51402,3).absent(done) && t.site18(51403,3).absent("generic-menu-list") && t.site18(51404,2).present("chapter-search") }
            try t.tap(4,"menu-chapters",before:{ menu() }) { child() }
            try t.tap(5,back,before:{ child() }) { menu() && t.site18(51601,3).absent("next-line") }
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
        let menu = { t.site18(55401,2).present("generic-menu-list") && t.site18(55402,1).ready(done) && t.site18(55403,3).absent(back) && t.number18(55404,t.app.alerts.count) == 0 }
        let reading = { (line:String) in
            t.site18(55601,3).absent("generic-menu-list") && t.site18(55602,3).absent(done) && t.site18(55603,3).absent(back)
                && t.site18(55701,1).ready("reader-menu") && t.site18(55702,1).ready("next-line") && t.site18(55703,6).label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.site18(56201,3).absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.site18(56301,1).ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.site18(56401,1).ready("replay-recent") }) { menu() && t.site18(56402,3).absent("next-line") }
            try t.seek(3,"menu-voices",in:"generic-menu-list",.up,limit:5) { menu() && t.site18(56501,1).ready("menu-voices") }
            let child = { t.site18(56601,1).ready(back) && t.site18(56602,3).absent(done) && t.site18(56603,3).absent("generic-menu-list") && t.site18(56604,2).present(t.app.buttons.matching(NSPredicate(format:"label CONTAINS %@","守钟人"))) }
            try t.tap(4,"menu-voices",before:{ menu() }) { child() }
            try t.tap(5,back,before:{ child() }) { menu() && t.site18(56801,3).absent("next-line") }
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
        let menu = { t.site18(60501,2).present("generic-menu-list") && t.site18(60502,1).ready(done) && t.site18(60503,3).absent(back) && t.number18(60504,t.app.alerts.count) == 0 }
        let reading = { (line:String) in
            t.site18(60701,3).absent("generic-menu-list") && t.site18(60702,3).absent(done) && t.site18(60703,3).absent(back)
                && t.site18(60801,1).ready("reader-menu") && t.site18(60802,1).ready("next-line") && t.site18(60803,6).label("next-line") == line
        }
        for _ in 1...2 {
            let first = "听见了吗？风从海上来，吹动了那只停了三年的钟。"
            let following = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            let visible = { (line:String) in reading(line) && t.site18(61301,1).ready("scene-surface") && t.site18(61302,3).absent("scene-retry") && t.site18(61303,6).label("scene-surface") == "继续阅读" }
            try t.launch(["-UITestDemo", "-RenderProof"]) { visible(first) }
            try t.tap(1,"scene-surface",at:CGVector(dx:0.5,dy:0.5),before:{ visible(first) }) { visible(following) }
            try t.swipe(2,"scene-surface",.right,before:{ visible(following) }) { visible(first) }
            try t.tap(3,t.app.buttons.matching(identifier:"隐藏对话框"),before:{ visible(first) }) { t.site18(61701,3).absent("next-line") && t.site18(61702,3).absent("reader-menu") && t.site18(61703,1).ready("scene-surface") && t.site18(61704,6).label("scene-surface") == "显示界面" }
            try t.tap(4,"scene-surface",before:{ t.site18(61801,3).absent("next-line") && t.site18(61802,6).label("scene-surface") == "显示界面" }) { visible(first) }
            try t.tap(5,"reader-menu",before:{ reading(first) }) { menu() && t.site18(61901,3).absent("next-line") }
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
        let menu = { t.site18(64101,2).present("generic-menu-list") && t.site18(64102,1).ready(done) && t.site18(64103,3).absent(back) && t.number18(64104,t.app.alerts.count) == 0 }
        let reading = { (line:String) in
            t.site18(64301,3).absent("generic-menu-list") && t.site18(64302,3).absent(done) && t.site18(64303,3).absent(back)
                && t.site18(64401,1).ready("reader-menu") && t.site18(64402,1).ready("next-line") && t.site18(64403,6).label("next-line") == line
        }
        for _ in 1...2 {
            let first = "海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。海风从塔楼的一侧穿过，吹动了铜质指针。这是最后一行。"
            let second = "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。"
            try t.launch(["-UITestDemo", "-LongTextCheck"]) { reading(first) && t.site18(64901,3).absent("replay-recent") }
            try t.tap(1,"next-line",before:{ reading(first) }) { reading(second) && t.site18(65001,1).ready("replay-recent") }
            try t.tap(2,"reader-menu",before:{ reading(second) && t.site18(65101,1).ready("replay-recent") }) { menu() && t.site18(65102,3).absent("next-line") }
            try t.seek(3,"return-title",in:"generic-menu-list",.up,limit:5) { menu() && t.site18(65201,1).ready("return-title") }
            let alert = t.app.alerts
            let cancel = alert.buttons.matching(NSPredicate(format:"label == %@", "取消"))
            let confirm = alert.buttons.matching(NSPredicate(format:"label == %@", "返回标题"))
            let asked = { t.number18(65601,alert.count) == 1 && t.site18(65602,2).present(alert.staticTexts.matching(identifier:"返回标题？")) && t.site18(65603,1).ready(cancel) && t.site18(65604,1).ready(confirm) && t.site18(65605,3).absent("start") }
            try t.tap(4,"return-title",before:{ menu() }) { asked() }
            try t.tap(5,cancel,before:{ asked() }) { menu() && t.site18(65801,3).absent("start") && t.site18(65802,3).absent("next-line") }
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
        t.site18(68001,3).absent(done) && t.site18(68002,3).absent(t.app.buttons.matching(identifier:"sheet-back")) && t.number18(68003,t.app.alerts.count)==0
    }
    func line(_ index:Int)->Bool {
        clear && t.site18(68301,1).ready("reader-menu") && t.site18(68302,1).ready("next-line") && t.site18(68303,6).label("next-line")==lines[index]
            && t.site18(68401,3).absent("decision-scroll") && t.site18(68402,3).absent("start")
    }
    var choice:Bool {
        clear && t.site18(68701,2).present("decision-scroll") && t.site18(68702,3).absent("next-line") && t.site18(68703,3).absent("ending-scene-title")
            && t.site18(68801,6).label("choice-prompt-primary")==lines[2] && t.site18(68802,6).label("choice-0").contains(choices[0])
            && t.site18(68901,6).label("choice-1").contains(choices[1]) && t.site18(68902,3).absent("choice-2")
    }
    func ending(_ index:Int)->Bool {
        clear && t.site18(69201,2).present("decision-scroll") && t.site18(69202,6).label("ending-scene-title")==endings[index]
            && t.site18(69301,3).absent("choice-0") && t.site18(69302,3).absent("choice-1") && t.site18(69303,3).absent("choice-prompt-primary")
            && t.site18(69401,3).absent("next-line") && t.site18(69402,2).present("ending-title")
    }
    var hidden:Bool {
        clear && t.site18(69701,1).ready("scene-surface") && t.site18(69702,6).label("scene-surface")=="显示界面"
            && t.site18(69801,3).absent("decision-scroll") && t.site18(69802,3).absent("choice-hide") && t.site18(69803,3).absent("choice-0") && t.site18(69804,3).absent("choice-1")
            && t.site18(69901,3).absent("ending-scene-title") && t.site18(69902,3).absent("next-line") && t.site18(69903,3).absent("reader-menu")
    }
    private var rootSheet:Bool {
        t.site18(70201,1).ready(done) && t.site18(70202,3).absent(t.app.buttons.matching(identifier:"sheet-back")) && t.number18(70203,t.app.alerts.count)==0
    }
    func history(_ branch:Int)->Bool {
        rootSheet && t.site18(70501,2).present(t.app.staticTexts.matching(identifier:"当前"))
            && t.site18(70601,5).count(t.app.staticTexts.matching(identifier:lines[branch+3]))>0 && t.site18(70602,3).absent("chapter-search")
    }
    var directory:Bool {
        rootSheet && t.site18(70901,2).present("chapter-search") && t.site18(70902,3).absent(t.app.staticTexts.matching(identifier:"当前"))
    }
    var title:Bool {
        clear && t.site18(71201,1).ready("start") && t.site18(71202,3).absent("resume") && t.site18(71203,3).absent("restart-new")
            && t.site18(71301,3).absent("decision-scroll") && t.site18(71302,3).absent("ending-title") && t.site18(71303,3).absent("next-line")
    }
}

extension EV14Tests {


















































































































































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
        guard t.site18(87601,1).ready(buttons) else { return false }
        let count = t.site18(87701,5).count(id)
        if count == 1 { return true }
        let hosts = t.app.otherElements.matching(identifier: id)
        let bar = t.app.navigationBars.buttons.matching(identifier: id)
        guard count == 2, t.site18(88101,2).present(hosts), t.site18(88102,2).present(bar) else { return false }
        let frame = t.site18(88201,8).rect(buttons)
        return !frame.isEmpty && frame == t.site18(88301,8).rect(hosts) && frame == t.site18(88302,8).rect(bar)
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
    var root: Bool { t.site18(97101,1).ready(done) && t.site18(97102,3).absent(back) }
    var child: Bool { t.site18(97201,1).ready(back) && t.site18(97202,3).absent(done) }
    var title: Bool {
        t.site18(97401,1).ready("title-settings") && t.site18(97402,2).present("start") && t.site18(97403,3).absent(done) && t.site18(97404,3).absent(back)
    }
    var reader: Bool {
        t.site18(97701,1).ready("reader-menu") && t.site18(97702,1).ready("next-line") && t.site18(97703,3).absent(done) && t.site18(97704,3).absent(back) &&
            t.site18(97801,6).label("next-line") == "听见了吗？风从海上来，吹动了那只停了三年的钟。"
    }
    var menu: Bool { root && t.site18(98001,2).present("generic-menu-list") && t.site18(98002,3).absent("next-line") }
    var speakers: Bool { child && t.site18(98101,1).ready(actor) && t.site18(98102,3).absent("inspector-gain") && t.site18(98103,3).absent("settings-voices") }
    func inspector(_ level: String) -> Bool {
        child && t.site18(98301,2).present("inspector-stop") && !t.bool18(98302,10,t.get("inspector-stop").isEnabled) &&
            t.site18(98401,7).value("inspector-gain") == level && t.site18(98402,6).label("inspector-gain-value") == level
    }
}

extension EV14Tests {





























































}

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import XCTest

extension EV14Tests {


























































































































































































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
    var rail: XCUIElementQuery { t.app.scrollViews.matching(identifier: "bookmark-cards") }

    func prompt(_ verb: String, _ slot: String) -> Bool {
        let expected = verb + slot + "？"
        let a = t.app.alerts
        guard t.number18(127601,a.count) == 1, t.number18(127602,a.buttons.count) == 2,
              t.bool18(127701,11,a.firstMatch.label == expected) || t.site18(127702,2).present(named(a.staticTexts, expected)) else { return false }
        return t.site18(127801,2).present(named(a.buttons,verb)) && t.site18(127802,1).ready(no)
    }
    func reader(_ target: String? = nil) -> Bool {
        guard t.number18(128101,t.app.alerts.count) == 0, t.site18(128102,3).absent(done), t.site18(128103,3).absent(back),
              t.site18(128201,1).ready("reader-menu"), t.site18(128202,1).ready("next-line"), t.site18(128203,1).ready(open) else { return false }
        let line = t.site18(128301,6).label("next-line")
        return !line.isEmpty && (target == nil || target == line)
    }
    func menu() -> Bool {
        t.number18(128701,t.app.alerts.count) == 0 && t.site18(128702,1).ready(done) && t.site18(128703,3).absent(back) &&
        t.site18(128801,2).present("generic-menu-list") && t.site18(128802,3).absent("pick-page") && t.site18(128803,3).absent("next-line")
    }
    func page(_ n: Int, child: Bool = false) -> Bool {
        guard t.number18(129101,t.app.alerts.count) == 0, t.site18(129102,2).present("page-note"), t.site18(129103,3).absent("generic-menu-list"),
              t.site18(129201,6).label("pick-page").filter({ !$0.isWhitespace }) == "第\(n)页" else { return false }
        return child ? t.site18(129301,1).ready(back) && t.site18(129302,3).absent(done) : t.site18(129303,1).ready(done) && t.site18(129304,3).absent(back)
    }
    func pageList(_ n: Int) -> Bool {
        t.site18(129601,1).ready("type-page") && t.site18(129602,4).selected("file-page-\(n)") && t.site18(129603,3).absent("pick-page")
    }
    func typing(_ id: String) -> Bool {
        t.number18(129901,t.app.keyboards.count) == 1 && t.site18(129902,1).ready(id)
    }
    func one() -> Bool {
        page(1) && t.site18(130201,1).ready("load-1") && t.site18(130202,1).ready("slot-actions-1") && t.site18(130203,6).label("slot-actions-1") == "存档 1操作"
    }
    func quick() -> Bool {
        page(1) && t.site18(130501,1).ready("quick-load") && t.site18(130502,1).ready("slot-actions--1") && t.site18(130503,6).label("slot-actions--1") == "快速档操作"
    }
    func changed(_ original: String) -> Bool {
        reader() && t.site18(130801,6).label("next-line") != original
    }
    func namedCard(_ value: String) -> Bool {
        one() && t.site18(131101,2).present(named(t.app.staticTexts,value))
    }
}

extension EV14Tests {







































































































































































































































}
#endif

#if os(iOS) && targetEnvironment(simulator)
extension EV14 {
    private struct Focus18 {
        var gate=0, site=0, op=0, n = -1, flags=0, mask=0, result = -1
        var frame=CGRect.zero
    }
    private func clear18(_ gate:Int) { trace18=Focus18(gate:gate) }
    @discardableResult func site18(_ site:Int,_ op:Int)->EV14 {
        trace18=Focus18(gate:trace18.gate,site:site,op:op)
        return self
    }
    private func measured18(_ n:Int)->Int {
        trace18.n=n
        trace18.mask |= 1
        return n
    }
    func number18(_ site:Int,_ n:Int)->Int {
        site18(site,9)
        return measured18(n)
    }
    func bool18(_ site:Int,_ op:Int,_ value:Bool)->Bool {
        site18(site,op)
        return answer18(value)
    }
    private func answer18(_ value:Bool)->Bool {
        if !(6...8).contains(trace18.op) {trace18.result=value ? 1:0}
        return value
    }
    private func rect18(_ frame:CGRect)->CGRect {
        if trace18.n==1 && valid(frame) {
            trace18.mask |= 2
            trace18.frame=frame
        }
        return frame
    }
    private func read18(_ value:Reading) {
        trace18.flags=value.flags
        if value.flags & 16 != 0 { _=measured18(value.count) }
        if valid(value.frame) { _=rect18(value.frame) }
        if value.flags & 8 != 0 { trace18.mask |= 4 }
    }
    private func predicate18(_ gate:Int,_ predicate:()->Bool)->Bool {
        clear18(gate)
        return predicate()
    }
    private func note18(_ next:Int,_ previous:Int)->String {
        if next==2 && (4...18).contains(kind) && kind != 11 {
            last18=(serial,step,kind)
        }
        guard next==4 else {return ""}
        let q=trace18,f=q.frame
        let position=[f.minX,f.minY,f.width,f.height].map { Int(($0*100).rounded()) }
        let a=[token,method,round,serial,step,kind,previous,q.gate]
        let b=[last18.0,last18.1,last18.2,q.site,q.op,q.n,q.flags,q.mask,q.result]
        return "EVWHY18 " + (a+b+position).map(String.init).joined(separator:" ") + "\n"
    }
}
#endif

#if os(iOS) && targetEnvironment(simulator)
// Bounds and direction from the reviewed, neutral phone6 preview18 planner.
private enum SpeakerPlan18 {
    enum Decision:Equatable { case wait, ready, earlier, later, unsafe }
    static func visible(_ list:CGRect, _ window:CGRect, _ bar:CGRect) -> CGRect? {
        guard [list,window,bar].allSatisfy({ !$0.isEmpty && $0.minX.isFinite && $0.minY.isFinite
            && $0.maxX.isFinite && $0.maxY.isFinite }),
            window.width>window.height,window.contains(bar),bar.width>=44,bar.height>=44 else { return nil }
        let host=list.intersection(window)
        let y=max(host.minY,bar.maxY)
        guard host.width>=44,host.maxY-y>=44 else { return nil }
        return CGRect(x:host.minX,y:y,width:host.width,height:host.maxY-y)
    }

    static func destination(_ visible:CGRect,_ row:CGRect?,_ search:Bool,_ live:Bool) -> Decision {
        guard let row else { return search ? .later:.earlier }
        guard !row.isEmpty,row.minX.isFinite,row.minY.isFinite,
              row.maxX.isFinite,row.maxY.isFinite else { return .wait }
        guard row.minX>=visible.minX,row.maxX<=visible.maxX,row.height<=visible.height else { return .unsafe }
        if row.minY<visible.minY { return .earlier }
        if row.maxY>visible.maxY { return .later }
        return live ? .ready:.wait
    }
}

// Called only after the original navigation postcondition failed. Never
// acknowledges a step. The next normal poll must still pass g.speakers.
@MainActor private final class SpeakerList18 {
    private struct Position: Equatable {
        let window, list, clip: CGRect
        let row: CGRect?
        let direction: SpeakerPlan18.Decision
    }
    private var previous: Position?
    private var count = 0
    private var start: TimeInterval?
    func post(_ app: XCUIApplication, _ ready: Bool) -> Bool {
        if ready { return true }
        let prior = previous
        previous = nil
        let now = ProcessInfo.processInfo.systemUptime
        if start == nil { start = now }
        guard let start, now - start < 18, count < 4,
              app.state == .runningForeground, app.alerts.count == 0, app.keyboards.count == 0 else { return false }
        let key = "speaker-list"
        let lists = app.descendants(matching:.any).matching(identifier:key)
        let windows = app.windows.containing(.any,identifier:key)
        guard lists.count == 1, windows.count == 1 else { return false }
        let list = lists.firstMatch, owner = windows.firstMatch
        let back = owner.buttons.matching(identifier:"sheet-back")
        guard back.count == 1, back.firstMatch.isEnabled, back.firstMatch.isHittable else { return false }
        let screen = owner.frame, bounds = list.frame
        guard let visible = SpeakerPlan18.visible(bounds, screen, back.firstMatch.frame) else { return false }
        let role = NSPredicate(format:"label CONTAINS %@", "守钟人")
        let global = app.buttons.matching(role), local = list.buttons.matching(role)
        let n = global.count
        guard n <= 1, local.count == n else { return false }
        let row = n == 1 ? local.firstMatch.frame : nil
        if let row, global.firstMatch.frame != row { return false }
        let search = list.descendants(matching:.any).matching(identifier:"speaker-search")
        let nearTop = n == 0 && search.count == 1 && visible.intersects(search.firstMatch.frame)
        guard n == 1 || nearTop else { return false }
        let live = n == 1 && local.firstMatch.isEnabled && local.firstMatch.isHittable
        let direction = SpeakerPlan18.destination(visible,row,nearTop,live)
        guard direction == .earlier || direction == .later else { return false }
        let position = Position(window:screen,list:bounds,clip:visible,row:row,direction:direction)
        guard prior == position else { previous = position; return false }
        let band = visible.intersection(screen.insetBy(dx:min(82,screen.width*0.16),dy:22))
        guard band.width >= 44, band.height >= 44 else { return false }
        let first = direction == .earlier ? 0.24 : 0.76
        func at(_ fraction: CGFloat) -> XCUICoordinate {
            let x = (band.midX - bounds.minX) / bounds.width
            let y = (band.minY + band.height * fraction - bounds.minY) / bounds.height
            return list.coordinate(withNormalizedOffset:CGVector(dx:x,dy:y))
        }
        let a = at(CGFloat(first)), b = at(CGFloat(1-first))
        guard lists.count == 1, list.frame == bounds, owner.frame == screen,
              list.isEnabled, list.isHittable, back.count == 1, back.firstMatch.isHittable,
              SpeakerPlan18.visible(bounds,screen,back.firstMatch.frame) == visible,
              global.count == n, local.count == n, n == 0 || local.firstMatch.frame == row,
              n == 1 || (search.count == 1 && visible.intersects(search.firstMatch.frame)),
              app.state == .runningForeground, app.alerts.count == 0, app.keyboards.count == 0,
              ProcessInfo.processInfo.systemUptime - start < 18 else { return false }
        count += 1
        a.press(forDuration:0.08,thenDragTo:b,withVelocity:.slow,thenHoldForDuration:0.16)
        return false
    }
}
#endif

#if os(iOS) && targetEnvironment(simulator)
@MainActor private enum EV14FilmReturnFailure {
    case done, album, index, replay, surface, skip, title, deadline

    static func evaluate(_ t: EV14, since start: TimeInterval, base: Int) -> Self? {
        guard t.site18(base+1,1).ready("panel-done") else { return .done }
        guard t.site18(base+2,2).present("album") else { return .album }
        guard t.site18(base+3,2).present("chapters-index") else { return .index }
        guard t.site18(base+4,1).ready("replay-intro") else { return .replay }
        guard t.site18(base+5,3).absent("film-surface") else { return .surface }
        guard t.site18(base+6,3).absent("film-skip") else { return .skip }
        guard t.site18(base+7,3).absent("start") else { return .title }
        guard ProcessInfo.processInfo.systemUptime - start < 12 else { return .deadline }
        return nil
    }

    func recordFailure() {
        switch self {
        case .done: XCTFail("EV14-SKIP-01")
        case .album: XCTFail("EV14-SKIP-02")
        case .index: XCTFail("EV14-SKIP-03")
        case .replay: XCTFail("EV14-SKIP-04")
        case .surface: XCTFail("EV14-SKIP-05")
        case .skip: XCTFail("EV14-SKIP-06")
        case .title: XCTFail("EV14-SKIP-07")
        case .deadline: XCTFail("EV14-SKIP-08")
        }
    }
}

#endif

#if os(iOS) && targetEnvironment(simulator)
// Helper movement only. Do not synthesize an event when already at the row.
private extension EV14 {
    func voiceForm21(_ key:XCUIElementQuery, _ rail:XCUIElementQuery) throws -> Bool {
        let toolbar=app.buttons.matching(identifier:method==730 ? "panel-done":"sheet-back")
        let window=app.frame, bounds=sample.frame, n=key.count
        guard live, app.alerts.count==0, app.keyboards.count==0,
              toolbar.count==1, toolbar.firstMatch.isHittable, rail.count==1,
              n==0 || n==1 else {try fail()}
        let bar=toolbar.firstMatch.frame
        guard let clip=SpeakerPlan18.visible(bounds,window,bar) else {try fail()}
        let row=n==1 ? key.firstMatch.frame:nil
        guard let movement=VoiceForm21.drag(clip,row) else {return false}
        let owner=rail.firstMatch
        let a=try point(owner,bounds,CGVector(dx:0.94,dy:(movement.start-bounds.minY)/bounds.height))
        let b=try point(owner,bounds,CGVector(dx:0.94,dy:(movement.end-bounds.minY)/bounds.height))
        guard live, rail.count==1, owner.frame==bounds, app.frame==window,
              toolbar.count==1, toolbar.firstMatch.frame==bar,
              app.alerts.count==0, app.keyboards.count==0 else {try fail()}
        guard key.count==n, n==0 || key.firstMatch.frame==row else {return false}
        a.press(forDuration:0.08,thenDragTo:b,withVelocity:.slow,thenHoldForDuration:0.18)
        return true
    }

    // One fresh tree per evaluation of the six preconditions. Only static label
    // reads share it. Count, frame, enabled and hittable queries remain live.
    func filmBefore21(_ check:([String:String])->Bool)->Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone,
              let root=try? app.snapshot() else {return check([:])}
        let keys:Set<String>=["film-surface","film-pause","film-captions","film-caption"]
        var found=[String:String](), nodes=0, complete=true
        @MainActor func collect(_ item:any XCUIElementSnapshot,_ depth:Int) {
            guard complete,depth<96,nodes<4096 else {complete=false;return}
            nodes+=1
            let key=item.identifier
            if keys.contains(key) {
                guard found[key]==nil else {complete=false;return}
                found[key]=item.label
            }
            for child in item.children { collect(child,depth+1) }
        }
        collect(root,0)
        return check(complete && found.count==keys.count ? found:[:])
    }
    func filmLabel21(_ key:String,_ fields:[String:String])->String {
        guard let value=fields[key] else {return label(key)}
        return present(key) ? value:""
    }
}

private enum VoiceForm21 {
    static func drag(_ area:CGRect,_ row:CGRect?)->(start:CGFloat,end:CGFloat)? {
        guard !area.isEmpty,area.width>=80,area.height>=100,
              [area.minX,area.maxX,area.minY,area.maxY].allSatisfy({ $0.isFinite }) else {return nil}
        // Avoid the navigation bar and the home indicator. The vertical span
        // stays smaller than the viewport, even when a lazy row is absent.
        let bottom=area.maxY-26
        let cap=min(0.74*area.height,bottom-area.minY-16)
        let delta:CGFloat
        if let row,!row.isEmpty {
            guard row.minY.isFinite,row.maxY.isFinite,row.height<=area.height,
                  row.maxY>area.maxY else {return nil}
            delta=min(cap,max(28,row.maxY-area.maxY+36))
        } else { delta=cap }
        return (bottom,bottom-delta)
    }
}
#endif
