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
        guard minimum.isFinite,minimum>0,valid(window),short>=minimum-0.01,
              window.insetBy(dx:-0.6,dy:-0.6).contains(box) else {return r}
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
            if rail.count==1 {return rail.firstMatch.frame.insetBy(dx:-0.6,dy:-0.6).contains(hit.frame)}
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

// Generated by Title/build.py. The only inputs are the public AX controls and
// the team's neutral story. No checkpoints or unlocks are passed to the app.
@MainActor private struct EV14TitleState {
    let t: EV14
    func cover() -> Bool {
        t.ready("start") && t.ready("title-hide") && t.absent("reader-menu")
    }
    func at(_ caption: String) -> Bool {
        t.ready("next-line") && t.label("next-line").contains(caption) && t.ready("reader-menu")
    }
    func group(_ index: Int) -> Bool {
        let id = "menu-tab-" + String(index)
        return t.ready(id) && t.selected(id) && t.present("menu-actions") && t.absent("next-line")
    }
    func options(_ selected: Int) -> Bool {
        guard t.ready("launch-confirm"), t.absent("reader-menu"),
              t.label("launch-picture") == "Test " + String(selected) else { return false }
        for i in 0..<4 {
            let key = "launch-option-" + String(i)
            guard t.present(key), t.selected(key) == (i == selected) else { return false }
        }
        return true
    }
    func prompt() -> Bool {
        t.ready("resume-auto") && t.ready("restart-new") && t.absent("start")
    }
    func returnQuestion() -> Bool {
        t.ready("confirm") && t.ready("cancel") && t.absent("menu-tab-1") && t.absent("start")
    }
}

extension EV14Tests {
    @MainActor func testTitleDirect101() throws {
        continueAfterFailure = false
        let t = EV14(101)
        defer { t.close() }
        let s = EV14TitleState(t: t)
        let args = ["-SessionCheck", "-TitleNavigation", "-EV14Title"]
        try t.launch(args) { s.cover() && t.absent("resume") }
        try t.tap(3, "load", before: { s.cover() && t.absent("resume") }) {
            t.absent("start") && t.ready("panel-done") && t.ready("pick-page") && t.present("load-1") && t.absent("switch-slots")
        }
        try t.tap(1001, "panel-done", before: { t.absent("start") && t.ready("pick-page") && t.present("load-1") && t.absent("switch-slots") }) {
            s.cover() && t.absent("panel-done")
        }
        try t.tap(4, "settings", before: { s.cover() && t.absent("resume") }) {
            t.absent("start") && t.ready("panel-done") && t.ready("settings-tab-0")
        }
        try t.tap(1002, "panel-done", before: { t.absent("start") && t.ready("settings-tab-0") }) {
            s.cover() && t.absent("panel-done")
        }
        try t.tap(5, "chapters", before: { s.cover() && t.absent("resume") }) {
            t.absent("start") && t.ready("panel-done") && t.ready("album")
        }
        try t.tap(1003, "panel-done", before: { t.absent("start") && t.ready("album") }) {
            s.cover() && t.absent("panel-done")
        }
        try t.tap(9, "manage", before: { s.cover() && t.absent("resume") }) {
            t.absent("start") && t.ready("panel-done") && t.ready("update-pack")
        }
        try t.tap(1004, "panel-done", before: { t.absent("start") && t.ready("update-pack") }) {
            s.cover() && t.absent("panel-done")
        }
        try t.tap(1, "show-guide", before: { s.cover() && t.absent("resume") }) {
            t.absent("start") && t.ready("guide-close")
        }
        try t.tap(1005, "guide-close", before: { t.absent("start") && t.ready("guide-close") }) {
            s.cover() && t.absent("guide-close")
        }
        try t.finish()
    }

    @MainActor func testTitlePicture102() throws {
        continueAfterFailure = false
        let t = EV14(102)
        defer { t.close() }
        let s = EV14TitleState(t: t)
        let args = ["-SessionCheck", "-TitleNavigation", "-EV14Title"]
        try t.launch(args) { s.cover() && t.absent("resume") }
        try t.tap(12, "title-text", before: { s.cover() && t.label("title-text") == "隐字" && t.ready("title-source") }) {
            s.cover() && t.label("title-text") == "显字" && t.ready("title-source")
        }
        try t.tap(11, "title-hide", before: { s.cover() && t.label("title-text") == "显字" }) {
            t.ready("title-picture") && t.absent("start") && t.absent("manage") && t.absent("title-text")
        }
        try t.tap(397, "title-picture", before: { t.absent("start") && t.absent("title-hide") && t.label("title-picture") == "显示操作栏" }) {
            s.cover() && t.ready("manage") && t.ready("title-text") && t.label("title-text") == "显字"
        }
        try t.tap(1001, "title-text", before: { s.cover() && t.label("title-text") == "显字" }) {
            s.cover() && t.label("title-text") == "隐字"
        }
        try t.finish()
    }

    @MainActor func testTitleSelector103() throws {
        continueAfterFailure = false
        let t = EV14(103)
        defer { t.close() }
        let s = EV14TitleState(t: t)
        let args = ["-SessionCheck", "-TitleNavigation", "-EV14Title", "-SelectorNavigation"]
        try t.launch(args) { s.cover() && t.absent("resume") }
        try t.tap(1001, "start", before: { s.cover() && t.absent("resume") }) {
            s.at("清晨到站") && t.absent("start") && t.absent("launch-picture")
        }
        try t.tap(1002, "next-line", before: { s.at("清晨到站") }) {
            s.at("钟表校准")
        }
        try t.tap(1003, "next-line", before: { s.at("钟表校准") }) {
            s.at("请选择观测塔")
        }
        try t.tap(1004, "next-line", before: { s.at("请选择观测塔") }) {
            t.present("decision-scroll") && t.present("choice-0") && t.present("choice-1") && t.absent("next-line")
        }
        try t.seek(1005, "choice-1", in: "decision-scroll", .up) { t.present("decision-scroll") }
        try t.tap(1006, "choice-1", before: { t.present("decision-scroll") && t.absent("next-line") }) {
            s.at("南塔见海面") && t.absent("decision-scroll")
        }
        try t.tap(1007, "next-line", before: { s.at("南塔见海面") }) {
            t.present("decision-scroll") && t.present("choice-hide") && t.absent("choice-0") && t.absent("next-line")
        }
        try t.seek(1008, "ending-title", in: "decision-scroll", .up) { t.present("decision-scroll") }
        try t.tap(1009, "ending-title", before: { t.present("decision-scroll") && t.absent("choice-0") }) {
            s.cover() && t.absent("resume")
        }
        try t.tap(1010, "start", before: { s.cover() && t.absent("resume") }) {
            s.at("清晨到站") && t.absent("start") && t.absent("launch-picture")
        }
        try t.tap(1011, "next-line", before: { s.at("清晨到站") }) {
            s.at("钟表校准")
        }
        try t.tap(1012, "next-line", before: { s.at("钟表校准") }) {
            s.at("请选择观测塔")
        }
        try t.tap(1013, "next-line", before: { s.at("请选择观测塔") }) {
            t.present("decision-scroll") && t.present("choice-0") && t.present("choice-1") && t.absent("next-line")
        }
        try t.seek(1014, "choice-0", in: "decision-scroll", .up) { t.present("decision-scroll") }
        try t.tap(1015, "choice-0", before: { t.present("decision-scroll") && t.absent("next-line") }) {
            s.at("北塔见日出") && t.absent("decision-scroll")
        }
        try t.tap(1016, "next-line", before: { s.at("北塔见日出") }) {
            t.present("decision-scroll") && t.present("choice-hide") && t.absent("choice-0") && t.absent("next-line")
        }
        try t.seek(1017, "ending-title", in: "decision-scroll", .up) { t.present("decision-scroll") }
        try t.tap(1018, "ending-title", before: { t.present("decision-scroll") && t.absent("choice-0") }) {
            s.cover() && t.absent("resume")
        }
        try t.tap(1019, "start", before: { s.cover() && t.absent("resume") }) {
            s.options(0) && t.absent("start")
        }
        try t.tap(20, "launch-option-1", before: { s.options(0) }) {
            s.options(1)
        }
        try t.tap(19, "launch-option-0", before: { s.options(1) }) {
            s.options(0)
        }
        try t.tap(21, "launch-option-2", before: { s.options(0) }) {
            s.options(2)
        }
        try t.tap(22, "launch-option-3", before: { s.options(2) }) {
            s.options(3)
        }
        try t.tap(25, "launch-text", before: { s.options(3) && t.label("launch-text") == "隐字" }) {
            s.options(3) && t.label("launch-text") == "显字"
        }
        try t.tap(24, "launch-hide", before: { s.options(3) && t.label("launch-text") == "显字" }) {
            t.ready("launch-picture") && t.absent("launch-confirm") && t.absent("launch-option-3") && t.absent("launch-text")
        }
        try t.tap(398, "launch-picture", before: { t.absent("launch-confirm") && t.label("launch-picture") == "显示操作栏" }) {
            s.options(3) && t.ready("launch-text") && t.label("launch-text") == "显字"
        }
        try t.tap(17, "launch-cancel", before: { s.options(3) }) {
            s.cover() && t.absent("launch-confirm") && t.absent("resume")
        }
        try t.tap(1020, "start", before: { s.cover() }) {
            s.options(0)
        }
        try t.tap(1021, "launch-option-2", before: { s.options(0) }) {
            s.options(2)
        }
        try t.tap(18, "launch-confirm", before: { s.options(2) }) {
            s.at("清晨到站") && t.absent("launch-picture") && t.absent("launch-confirm")
        }
        try t.finish()
    }

    @MainActor func testTitleMenu104() throws {
        continueAfterFailure = false
        let t = EV14(104)
        defer { t.close() }
        let s = EV14TitleState(t: t)
        let args = ["-SessionCheck", "-TitleNavigation", "-EV14Title"]
        try t.launch(args) { s.cover() && t.absent("resume") }
        try t.tap(2, "start", before: { s.cover() && t.absent("resume") }) {
            s.at("清晨到站") && t.absent("start") && t.absent("launch-picture")
        }
        try t.tap(1001, "next-line", before: { s.at("清晨到站") }) {
            s.at("钟表校准")
        }
        try t.tap(1002, "reader-menu", before: { s.at("钟表校准") }) {
            s.group(0) && t.ready("menu-saves")
        }
        try t.tap(85, "menu-tab-1", before: { s.group(0) && !t.selected("menu-tab-1") }) {
            s.group(1) && t.ready("menu-saves") && t.absent("menu-history")
        }
        try t.tap(68, "menu-saves", before: { s.group(1) }) {
            t.absent("menu-tab-1") && t.ready("panel-done") && t.ready("switch-slots") && t.ready("save-1") && t.absent("load-1")
        }
        try t.tap(1003, "panel-done", before: { t.absent("menu-tab-1") && t.ready("switch-slots") && t.ready("save-1") && t.absent("load-1") }) {
            s.group(1)
        }
        try t.tap(69, "menu-load", before: { s.group(1) }) {
            t.absent("menu-tab-1") && t.ready("panel-done") && t.ready("switch-slots") && t.present("load-1") && t.absent("save-1")
        }
        try t.tap(1004, "panel-done", before: { t.absent("menu-tab-1") && t.ready("switch-slots") && t.present("load-1") && t.absent("save-1") }) {
            s.group(1)
        }
        try t.tap(75, "game-settings", before: { s.group(1) }) {
            t.absent("menu-tab-1") && t.ready("panel-done") && t.ready("settings-tab-0")
        }
        try t.tap(1005, "panel-done", before: { t.absent("menu-tab-1") && t.ready("settings-tab-0") }) {
            s.group(1)
        }
        try t.tap(86, "menu-tab-2", before: { s.group(1) && !t.selected("menu-tab-2") }) {
            s.group(2) && t.ready("menu-history") && t.absent("menu-saves")
        }
        try t.tap(72, "menu-history", before: { s.group(2) }) {
            t.absent("menu-tab-2") && t.ready("panel-done") && t.present("current-transcript") && t.present("history-feedback")
        }
        try t.tap(1006, "panel-done", before: { t.absent("menu-tab-2") && t.present("current-transcript") && t.present("history-feedback") }) {
            s.group(2)
        }
        try t.tap(84, "menu-tab-0", before: { s.group(2) && !t.selected("menu-tab-0") }) {
            s.group(0) && t.ready("menu-saves") && t.ready("menu-history")
        }
        try t.tap(1007, "menu-tab-1", before: { s.group(0) && !t.selected("menu-tab-1") }) {
            s.group(1) && t.ready("menu-saves") && t.absent("menu-history")
        }
        try t.seek(1008, "panel-done", in: "menu-actions", .up) { t.present("menu-actions") }
        try t.tap(80, "panel-done", before: { s.group(1) }) {
            s.at("钟表校准") && t.absent("menu-actions")
        }
        try t.finish()
    }

    @MainActor func testTitleReturn105() throws {
        continueAfterFailure = false
        let t = EV14(105)
        defer { t.close() }
        let s = EV14TitleState(t: t)
        let args = ["-SessionCheck", "-TitleNavigation", "-EV14Title"]
        try t.launch(args) { s.cover() && t.absent("resume") }
        try t.tap(1001, "start", before: { s.cover() && t.absent("resume") }) {
            s.at("清晨到站") && t.absent("start") && t.absent("launch-picture")
        }
        try t.tap(1002, "next-line", before: { s.at("清晨到站") }) {
            s.at("钟表校准")
        }
        let position = t.label("next-line")
        try t.tap(1003, "reader-menu", before: { s.at("钟表校准") }) {
            s.group(0) && t.ready("menu-saves")
        }
        try t.tap(1004, "menu-tab-1", before: { s.group(0) && !t.selected("menu-tab-1") }) {
            s.group(1) && t.ready("menu-saves") && t.absent("menu-history")
        }
        try t.seek(1005, "return-home", in: "menu-actions", .up) { t.present("menu-actions") }
        try t.tap(79, "return-home", before: { s.group(1) && t.absent("confirm") }) {
            s.returnQuestion()
        }
        try t.tap(403, "cancel", before: { s.returnQuestion() }) {
            s.group(1) && t.absent("confirm") && t.absent("cancel") && t.absent("start")
        }
        try t.seek(1006, "return-home", in: "menu-actions", .up) { t.present("menu-actions") }
        try t.tap(1007, "return-home", before: { s.group(1) && t.absent("confirm") }) {
            s.returnQuestion()
        }
        try t.tap(402, "confirm", before: { s.returnQuestion() }) {
            s.cover() && t.ready("resume") && t.absent("confirm")
        }
        try t.tap(7, "resume", before: { s.cover() && !position.isEmpty }) {
            s.at("钟表校准") && t.label("next-line") == position && t.absent("resume") && t.absent("start")
        }
        try t.finish()
    }

    @MainActor func testTitleColdResume106() throws {
        continueAfterFailure = false
        let t = EV14(106)
        defer { t.close() }
        let s = EV14TitleState(t: t)
        let args = ["-SessionCheck", "-TitleNavigation", "-EV14Title"]
        try t.launch(args) { s.cover() && t.absent("resume") }
        try t.tap(1001, "start", before: { s.cover() && t.absent("resume") }) {
            s.at("清晨到站") && t.absent("start") && t.absent("launch-picture")
        }
        try t.tap(1002, "next-line", before: { s.at("清晨到站") }) {
            s.at("钟表校准")
        }
        let position = t.label("next-line")
        try t.tap(1003, "history", before: { s.at("钟表校准") }) {
            t.present("current-transcript") && t.ready("panel-done")
        }
        try t.tap(1004, "panel-done", before: { t.present("current-transcript") }) {
            s.at("钟表校准") && t.label("next-line") == position
        }
        try t.launch(args, reset: false) { s.prompt() }
        try t.tap(15, "archive-list", before: { s.prompt() }) {
            t.absent("resume-auto") && t.ready("pick-page") && t.ready("panel-done") && t.present("load-1")
        }
        try t.tap(1005, "panel-done", before: { t.ready("pick-page") && t.absent("resume-auto") }) {
            s.prompt() && t.absent("pick-page")
        }
        try t.tap(16, "resume-title", before: { s.prompt() }) {
            s.cover() && t.ready("resume") && t.absent("resume-auto")
        }
        try t.tap(1006, "resume", before: { s.cover() && !position.isEmpty }) {
            s.at("钟表校准") && t.label("next-line") == position
        }
        try t.launch(args, reset: false) { s.prompt() }
        try t.tap(13, "resume-auto", before: { s.prompt() }) {
            s.at("钟表校准") && t.label("next-line") == position && t.absent("restart-new")
        }
        try t.tap(1007, "next-line", before: { s.at("钟表校准") }) {
            s.at("请选择观测塔")
        }
        try t.launch(args, reset: false) { s.prompt() }
        try t.tap(14, "restart-new", before: { s.prompt() }) {
            s.at("清晨到站") && t.absent("resume-auto") && t.label("next-line") != position
        }
        try t.tap(1008, "reader-menu", before: { s.at("清晨到站") }) {
            s.group(0) && t.ready("menu-saves")
        }
        try t.tap(1009, "menu-tab-1", before: { s.group(0) && !t.selected("menu-tab-1") }) {
            s.group(1) && t.ready("menu-saves") && t.absent("menu-history")
        }
        try t.tap(1010, "menu-load", before: { s.group(1) }) {
            t.ready("load-1") && t.ready("load-2") && t.value("load-1").contains("钟楼") && t.ready("panel-done")
        }
        try t.tap(1011, "panel-done", before: { t.ready("load-1") && t.ready("load-2") }) {
            s.group(1)
        }
        try t.tap(1012, "panel-done", before: { s.group(1) }) {
            s.at("清晨到站") && t.absent("menu-actions")
        }
        try t.finish()
    }

    @MainActor func testTitleExtras107() throws {
        continueAfterFailure = false
        let t = EV14(107)
        defer { t.close() }
        let s = EV14TitleState(t: t)
        let args = ["-SessionCheck", "-TitleNavigation", "-EV14Title"]
        try t.launch(args) { s.cover() && t.absent("resume") }
        try t.tap(1001, "start", before: { s.cover() && t.absent("resume") }) {
            s.at("清晨到站") && t.absent("start") && t.absent("launch-picture")
        }
        try t.tap(1002, "next-line", before: { s.at("清晨到站") }) {
            s.at("钟表校准")
        }
        try t.tap(1003, "reader-menu", before: { s.at("钟表校准") }) {
            s.group(0) && t.ready("menu-saves")
        }
        try t.tap(87, "menu-tab-3", before: { s.group(0) && !t.selected("menu-tab-3") }) {
            s.group(3) && t.ready("menu-speakers") && t.absent("menu-history")
        }
        try t.tap(74, "menu-speakers", before: { s.group(3) }) {
            t.absent("menu-tab-3") && t.ready("panel-done") && t.ready("settings-tab-3") && t.selected("settings-tab-3")
        }
        try t.tap(1004, "panel-done", before: { t.absent("menu-tab-3") && t.ready("settings-tab-3") && t.selected("settings-tab-3") }) {
            s.group(3)
        }
        try t.tap(76, "menu-library", before: { s.group(3) }) {
            t.absent("menu-tab-3") && t.ready("panel-done") && t.present("chapter-search")
        }
        try t.tap(1005, "panel-done", before: { t.absent("menu-tab-3") && t.present("chapter-search") }) {
            s.group(3)
        }
        try t.tap(77, "menu-chronicle", before: { s.group(3) }) {
            t.absent("menu-tab-3") && t.ready("panel-done") && t.ready("album")
        }
        try t.tap(1006, "panel-done", before: { t.absent("menu-tab-3") && t.ready("album") }) {
            s.group(3)
        }
        try t.seek(1007, "menu-help", in: "menu-actions", .up) { t.present("menu-actions") }
        try t.tap(81, "menu-help", before: { s.group(3) }) {
            t.absent("menu-tab-3") && t.ready("help-done") && t.ready("help-original")
        }
        try t.tap(1008, "help-done", before: { t.absent("menu-tab-3") && t.ready("help-original") }) {
            s.group(3)
        }
        try t.seek(1009, "live-opacity", in: "menu-actions", .up) { t.present("menu-actions") }
        try t.tap(91, "live-opacity", before: { s.group(3) }) {
            t.absent("menu-tab-3") && t.ready("live-opacity-back") && t.ready("live-opacity-move") && t.ready("live-opacity-reset")
        }
        try t.tap(1010, "live-opacity-back", before: { t.absent("menu-tab-3") && t.ready("live-opacity-move") && t.ready("live-opacity-reset") }) {
            s.group(3)
        }
        try t.seek(1011, "panel-done", in: "menu-actions", .up) { t.present("menu-actions") }
        try t.tap(1012, "panel-done", before: { s.group(3) }) {
            s.at("钟表校准") && t.absent("menu-actions")
        }
        try t.finish()
    }

    @MainActor func testTitleQuickSlot108() throws {
        continueAfterFailure = false
        let t = EV14(108)
        defer { t.close() }
        let s = EV14TitleState(t: t)
        let args = ["-SessionCheck", "-TitleNavigation", "-EV14Title"]
        try t.launch(args) { s.cover() && t.absent("resume") }
        try t.tap(1001, "start", before: { s.cover() && t.absent("resume") }) {
            s.at("清晨到站") && t.absent("start") && t.absent("launch-picture")
        }
        let first = t.label("next-line")
        try t.tap(1002, "reader-menu", before: { s.at("清晨到站") }) {
            s.group(0) && t.ready("menu-saves")
        }
        try t.tap(1003, "menu-tab-1", before: { s.group(0) && !t.selected("menu-tab-1") }) {
            s.group(1) && t.ready("menu-saves") && t.absent("menu-history")
        }
        try t.tap(70, "quick-save", before: { s.group(1) && t.present("quick-load") && !t.get("quick-load").isEnabled }) {
            s.at("清晨到站") && t.absent("cancel") && t.label("next-line") == first
        }
        try t.tap(1004, "next-line", before: { s.at("清晨到站") }) {
            s.at("钟表校准")
        }
        try t.tap(1005, "reader-menu", before: { s.at("钟表校准") }) {
            s.group(0) && t.ready("menu-saves")
        }
        try t.tap(1006, "menu-tab-1", before: { s.group(0) && !t.selected("menu-tab-1") }) {
            s.group(1) && t.ready("menu-saves") && t.absent("menu-history")
        }
        try t.tap(71, "quick-load", before: { s.group(1) && !first.isEmpty && t.ready("quick-save") }) {
            s.at("清晨到站") && t.label("next-line") == first && t.absent("confirm") && t.absent("menu-actions")
        }
        try t.finish()
    }
}
#endif

import XCTest
import UIKit

// Neutral navigation overlay only. Never accept a shared id without its settings owner.
@MainActor private struct S14Settings {
    let t: EV14
    let third: Bool
    init(_ t:EV14, third:Bool = false) { self.t=t; self.third=third }
    var args:[String] {
        ["-ClassicDemo","-R8Views","-InsertNavigation"] + (third ? ["-ThirdNavigation"] : [])
    }
    func title() -> Bool {
        t.ready("settings") && t.present("start") && t.absent("settings-tab-0") &&
            t.absent("settings-tab-1") && t.absent("reader-menu") && t.absent("panel-done")
    }
    func section(_ n:Int) -> Bool {
        let owners=["settings-preview-music","subtitle-controls","touch-controls","tuning-reference",
                    "visual-controls","default-heading-choice1","confirmation-controls"]
        let key="settings-tab-"+String(n)
        guard t.selected(key),t.ready("panel-done"),t.present("settings-reset"),t.present("settings-revert") else {return false}
        if third {
            let page = [0,1,1,0,1,2,2][n]
            guard t.selected("third-settings-page-"+String(page)) else {return false}
        } else if !t.absent("third-settings-page-0") {return false}
        if n==3 {
            return t.present(owners[n]) || t.present("narration-follow") ||
                t.app.staticTexts.matching(NSPredicate(format:"label == %@","导入含有角色语音的资源后即可调音。")).count==1
        }
        if n==5 {
            return t.present(owners[n]) || t.app.staticTexts.matching(
                NSPredicate(format:"label == %@","当前作品没有可预设的选项。")).count==1
        }
        return t.present(owners[n])
    }
    func enter(_ id:Int) throws {
        try t.tap(id,"settings",before:{title()}) {section(0)}
    }
    func leave(_ id:Int,_ n:Int) throws {
        try t.tap(id,"panel-done",before:{section(n)}) {title()}
    }
    func tab(_ id:Int,_ from:Int,_ to:Int) throws {
        let old = "settings-tab-"+String(from), next = "settings-tab-"+String(to)
        try t.tap(id,next,before:{section(from) && !t.selected(next)}) {
            section(to) && !t.selected(old)
        }
    }
    func page(_ id:Int,_ from:Int,_ to:Int) throws {
        let next = "third-settings-page-"+String(to)
        try t.tap(id,next,before:{third && section(from) && !t.selected(next)}) {
            section([0,1,5][to]) && t.absent("settings-tab-"+String(from))
        }
    }
    func preview(_ lang:String) -> Bool {
        let a="settings-preview-primary", b="settings-preview-secondary"
        guard t.selected("settings-language-"+lang),
              ["zh","ja","both"].filter({$0 != lang}).allSatisfy({!t.selected("settings-language-"+$0)}),
              t.label(a)==(lang=="ja" ? "早朝、駅に着いた。" : "清晨到站。") else {return false}
        if lang != "both" {return t.absent(b)}
        guard t.label(b)=="早朝、駅に着いた。" else {return false}
        let first=t.rect(a), second=t.rect(b)
        return !first.isEmpty && !second.isEmpty && !first.insetBy(dx:0.5,dy:0.5).intersects(second)
    }
    func layout(_ margin:Bool) -> Bool {
        t.selected(margin ? "layout-margin":"layout-overlay") &&
            !t.selected(margin ? "layout-overlay":"layout-margin")
    }
    func language(_ id:Int,_ from:String,_ to:String,_ margin:Bool) throws {
        try t.tap(id,"settings-language-"+to,before:{section(1) && preview(from) && layout(margin)}) {
            preview(to) && layout(margin) && t.selected("settings-tab-1")
        }
    }
}

extension EV14Tests {
    @MainActor func testSettingsCaption301() throws {
        continueAfterFailure=false
        let t=EV14(301), s=S14Settings(t)
        defer { t.close() }
        try t.launch(s.args) {s.title()}
        try s.enter(1)
        try s.tab(2,0,1)
        try s.language(3,"zh","ja",true)
        try s.language(4,"ja","both",true)
        try s.language(5,"both","zh",true)
        try s.language(6,"zh","both",true)
        try t.tap(7,"layout-overlay",before:{s.section(1) && s.preview("both") && s.layout(true)}) {
            s.layout(false) && s.preview("both")
        }
        try s.leave(8,1)
        try s.enter(9)
        try s.tab(10,0,1)
        try t.check(11) {s.layout(false) && s.preview("both")}
        try s.leave(12,1)
        try t.launch(s.args,reset:false) {s.title()}
        try s.enter(1)
        try s.tab(2,0,1)
        try t.check(3) {s.layout(false) && s.preview("both")}
        try t.tap(4,"layout-margin",before:{s.section(1) && s.layout(false) && s.preview("both")}) {
            s.layout(true) && s.preview("both")
        }
        try s.language(5,"both","ja",true)
        try s.language(6,"ja","zh",true)
        try s.leave(7,1)
        try t.launch(s.args,reset:false) {s.title()}
        try s.enter(1)
        try s.tab(2,0,1)
        try t.check(3) {s.layout(true) && s.preview("zh")}
        try s.leave(4,1)
        try t.finish()
    }

    @MainActor func testThirdSettingsTabs302() throws {
        continueAfterFailure=false
        let t=EV14(302), s=S14Settings(t,third:true)
        defer { t.close() }
        // This tests third-title chrome, not the separately loaded ten-level story.
        // Page 2 opens on tab 5. Its empty preset list is checked as such.
        for round in 0..<2 {
            try t.launch(s.args,reset:round==0) {s.title()}
            try s.enter(1)
            try s.page(2,0,1)
            try s.tab(3,1,2)
            try s.tab(4,2,4)
            try s.tab(5,4,1)
            try s.page(6,1,2)
            try s.tab(7,5,6)
            try s.tab(8,6,5)
            try s.page(9,5,0)
            try s.tab(10,0,3)
            try s.tab(11,3,0)
            try s.leave(12,0)
        }
        try t.finish()
    }

    @MainActor func testSettingsDialog303() throws {
        continueAfterFailure=false
        let t=EV14(303), s=S14Settings(t)
        defer { t.close() }
        func prompt(_ text:String) -> Bool {
            t.ready("cancel") && t.ready("confirm") && t.label("confirm")==text
        }
        for round in 0..<2 {
            try t.launch(s.args,reset:round==0) {s.title()}
            try s.enter(1)
            try t.tap(2,"settings-help",before:{s.section(0) && t.absent("settings-help-close")}) {
                t.ready("settings-help-close") && t.present("help-row-settings-music") && t.absent("help-row-graphicEffect")
            }
            try t.tap(3,"settings-help-close") {s.section(0) && t.absent("settings-help-close")}
            try s.tab(4,0,1)
            try t.tap(5,"layout-overlay",before:{s.section(1) && s.layout(true) && s.preview("zh")}) {
                s.layout(false) && t.ready("settings-revert")
            }
            try t.tap(6,"settings-revert",before:{s.section(1) && s.layout(false) && t.absent("confirm")}) {prompt("还原")}
            try t.tap(7,"cancel",before:{prompt("还原")}) {s.section(1) && s.layout(false) && t.absent("confirm")}
            try t.tap(8,"settings-revert",before:{s.section(1) && s.layout(false)}) {prompt("还原")}
            try t.tap(9,"confirm",before:{prompt("还原")}) {s.section(1) && s.layout(true) && t.absent("cancel")}
            try t.tap(10,"layout-overlay",before:{s.section(1) && s.layout(true)}) {s.layout(false)}
            try t.tap(11,"settings-reset",before:{s.section(1) && s.layout(false)}) {prompt("重置")}
            try t.tap(12,"cancel",before:{prompt("重置")}) {s.section(1) && s.layout(false) && t.absent("confirm")}
            try t.tap(13,"settings-reset",before:{s.section(1) && s.layout(false)}) {prompt("重置")}
            try t.tap(14,"confirm",before:{prompt("重置")}) {s.section(1) && s.layout(true) && t.absent("cancel")}
            try s.leave(15,1)
        }
        try t.finish()
    }
}

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import XCTest

extension EV14Tests {
    @MainActor private func filesMenu(_ t: EV14, _ id: String, _ title: String) -> XCUIElementQuery {
        // UIKit can re-export a SwiftUI Menu item without its original identifier.
        // Select the unique button for this title only inside the open native menu.
        t.app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", id, title))
    }

    @MainActor private func filesPage(_ t: EV14, _ page: Int, writing: Bool = true) -> Bool {
        let slot = page == 1 ? "1" : "19"
        let mode = writing ? "save-" : "load-"
        return t.label("pick-page").contains("第\(page)页") &&
               t.present(mode + slot) && t.absent(mode + (page == 1 ? "19" : "1"))
    }

    @MainActor private func filesOpen(_ t: EV14) throws -> String {
        try t.launch(["-ClassicDemo", "-R8Views"]) { t.ready("start") }
        try t.tap(1, "start", before: { t.absent("classic-save") }) {
            t.absent("start") && t.ready("classic-save") && !t.label("next-line").isEmpty
        }
        let line = t.label("next-line")
        try t.tap(2, "classic-save", before: { !line.isEmpty && t.absent("pick-page") }) {
            self.filesPage(t, 1) && t.ready("save-1") && t.value("save-1").isEmpty
        }
        return line
    }

    @MainActor private func filesNewPrompt(_ t: EV14) -> Bool {
        t.ready("save-and-stay") && t.present("slot-comment-field") &&
        t.label("slot-comment-length") == "0/84" && t.absent("pick-page")
    }

    @MainActor private func filesBack(_ t: EV14, _ line: String) -> Bool {
        t.absent("pick-page") && t.ready("classic-save") && t.label("next-line") == line
    }

    @MainActor func testFilesSecondPageFrame400() throws {
        continueAfterFailure = false
        let t = EV14(400)
        defer { t.close() }
        let line = try filesOpen(t)
        try t.tap(3, "next-page", before: { self.filesPage(t, 1) }) {
            self.filesPage(t, 2) && t.ready("save-19") && t.value("save-19").isEmpty
        }
        let page = t.label("pick-page")
        try t.tap(4, "save-19", before: { t.value("save-19").isEmpty }) {
            self.filesNewPrompt(t)
        }
        try t.tap(5, "save-and-stay", before: { self.filesNewPrompt(t) }) {
            self.filesPage(t, 2) && !t.value("save-19").isEmpty && t.absent("slot-comment-field")
        }
        let card = t.value("save-19")
        let pictures = filesMenu(t, "saved-pictures", "查看存档画面")
        let item = filesMenu(t, "saved-picture-19", "存档 19")
        try t.tap(6, "pick-page", before: { !card.isEmpty && t.label("pick-page") == page }) {
            t.ready(pictures) && t.present(self.filesMenu(t, "type-page", "输入页码…"))
        }
        try t.tap(7, pictures, before: { t.absent(item) }) {
            t.ready(item) && t.absent(self.filesMenu(t, "saved-picture-1", "存档 1"))
        }
        try t.tap(8, item, before: { t.absent("saved-frame-close") }) {
            t.ready("saved-frame-close") && t.ready("saved-frame-export") &&
            t.label("saved-frame-label") == "存档 19" && t.absent("save-19") && t.absent("pick-page")
        }
        try t.tap(9, "saved-frame-close", before: { t.label("saved-frame-label") == "存档 19" }) {
            t.absent("saved-frame-close") && self.filesPage(t, 2) &&
            t.label("pick-page") == page && t.value("save-19") == card
        }
        try t.tap(10, "panel-done", before: { t.value("save-19") == card && t.absent("slot-comment-field") }) {
            self.filesBack(t, line)
        }
        try t.finish()
    }

    @MainActor func testFilesSlotModeAndLoadCancel401() throws {
        continueAfterFailure = false
        let t = EV14(401)
        defer { t.close() }
        let line = try filesOpen(t)
        try t.tap(3, "save-1", before: { t.value("save-1").isEmpty }) { self.filesNewPrompt(t) }
        try t.tap(4, "save-and-stay", before: { self.filesNewPrompt(t) }) {
            self.filesPage(t, 1) && !t.value("save-1").isEmpty && t.absent("slot-comment-field")
        }
        let card = t.value("save-1")
        try t.tap(5, "next-page", before: { !card.isEmpty && t.value("save-1") == card }) {
            self.filesPage(t, 2) && t.value("save-19").isEmpty
        }
        try t.tap(6, "previous-page", before: { self.filesPage(t, 2) }) {
            self.filesPage(t, 1) && t.value("save-1") == card
        }
        try t.tap(7, "rename-mode", before: { t.label("rename-mode") == "改名" }) {
            t.label("rename-mode") == "取消" && t.label("delete-mode") == "删除" &&
            t.value("save-1") == card
        }
        try t.tap(8, "delete-mode", before: { t.label("rename-mode") == "取消" }) {
            t.label("delete-mode") == "取消" && t.label("rename-mode") == "改名" &&
            t.value("save-1") == card
        }
        // Leave delete mode through a mode switch. No slot is pressed while delete is selected.
        try t.tap(9, "switch-slots", before: { t.label("delete-mode") == "取消" }) {
            self.filesPage(t, 1, writing:false) && t.absent("save-1") && t.value("load-1") == card &&
            t.label("delete-mode") == "删除" && t.label("rename-mode") == "改名"
        }
        try t.tap(10, "load-1", before: { t.value("load-1") == card && t.absent("confirm") }) {
            t.ready("cancel") && t.label("confirm") == "读取" && t.absent("pick-page")
        }
        try t.tap(11, "cancel", before: { t.label("confirm") == "读取" }) {
            t.absent("confirm") && self.filesPage(t, 1, writing:false) && t.value("load-1") == card
        }
        try t.tap(12, "panel-done", before: { t.value("load-1") == card }) {
            self.filesBack(t, line)
        }
        try t.finish()
    }

    @MainActor private func filesTyping(_ t: EV14, _ id: String) -> Bool {
        t.app.keyboards.count == 1 && t.ready(id)
    }

    @MainActor func testFilesPageNote402() throws {
        continueAfterFailure = false
        let t = EV14(402)
        defer { t.close() }
        let line = try filesOpen(t)
        let note = "7284"
        try t.tap(3, "page-note", before: { self.filesPage(t, 1) && t.value("page-note").isEmpty }) {
            t.ready("page-note-field") && t.ready("page-note-save") && t.absent("pick-page")
        }
        try t.tap(4, "page-note-field", before: { t.present("page-note-save") }) {
            self.filesTyping(t, "page-note-field")
        }
        try t.typeText(5, "page-note-field", note, before: { self.filesTyping(t, "page-note-field") }) {
            t.value("page-note-field") == note && t.ready("page-note-save")
        }
        try t.tap(6, "page-note-save", before: { t.value("page-note-field") == note }) {
            self.filesPage(t, 1) && t.value("page-note") == note && t.absent("page-note-field")
        }
        try t.tap(7, "next-page", before: { t.value("page-note") == note }) {
            self.filesPage(t, 2) && t.present("page-note") && t.value("page-note").isEmpty
        }
        try t.tap(8, "page-note", before: { self.filesPage(t, 2) && t.value("page-note").isEmpty }) {
            t.ready("page-note-field") && t.ready("file-edit-cancel") && t.absent("pick-page")
        }
        try t.tap(9, "page-note-field", before: { t.present("page-note-save") }) {
            self.filesTyping(t, "page-note-field")
        }
        try t.typeText(10, "page-note-field", "915", before: { self.filesTyping(t, "page-note-field") }) {
            t.value("page-note-field") == "915" && t.ready("file-edit-cancel")
        }
        try t.tap(11, "file-edit-cancel", before: { t.value("page-note-field") == "915" }) {
            self.filesPage(t, 2) && t.present("page-note") && t.value("page-note").isEmpty && t.absent("page-note-field")
        }
        try t.tap(12, "previous-page", before: { self.filesPage(t, 2) }) {
            self.filesPage(t, 1) && t.value("page-note") == note
        }
        try t.tap(13, "panel-done", before: { t.value("page-note") == note }) {
            self.filesBack(t, line)
        }
        try t.finish()
    }

    @MainActor func testFilesSlotCommentAndRename403() throws {
        continueAfterFailure = false
        let t = EV14(403)
        defer { t.close() }
        let line = try filesOpen(t)
        let note = "7294", marker = "74951"
        try t.tap(3, "save-1", before: { t.value("save-1").isEmpty }) { self.filesNewPrompt(t) }
        try t.tap(4, "slot-comment-field", before: { self.filesNewPrompt(t) }) {
            self.filesTyping(t, "slot-comment-field")
        }
        try t.typeText(5, "slot-comment-field", note, before: { self.filesTyping(t, "slot-comment-field") }) {
            t.value("slot-comment-field") == note && t.label("slot-comment-length") == "4/84"
        }
        try t.tap(6, "save-and-stay", before: { t.value("slot-comment-field") == note }) {
            self.filesPage(t, 1) && t.value("save-1").hasSuffix(note) && t.absent("slot-comment-field")
        }
        let initial = t.label("save-1")
        try t.tap(7, "rename-mode", before: { t.label("rename-mode") == "改名" && !initial.isEmpty }) {
            t.label("rename-mode") == "取消" && t.label("save-1") == initial
        }
        try t.tap(8, "save-1", before: { t.label("rename-mode") == "取消" && t.value("save-1").hasSuffix(note) }) {
            t.ready("save-name") && t.ready("rename-done") && t.absent("pick-page") &&
            !t.value("save-name").isEmpty && initial == "存档 1 " + t.value("save-name")
        }
        try t.tap(9, "save-name", before: { t.present("rename-done") }) {
            self.filesTyping(t, "save-name")
        }
        // The insertion point may differ between devices. Read the actual edited name before committing.
        try t.typeText(10, "save-name", marker, before: { self.filesTyping(t, "save-name") }) {
            t.value("save-name").contains(marker) && initial != "存档 1 " + t.value("save-name") && t.ready("rename-done")
        }
        let renamed = t.value("save-name")
        try t.tap(11, "rename-done", before: { renamed.contains(marker) && t.value("save-name") == renamed }) {
            self.filesPage(t, 1) && t.label("save-1") == "存档 1 " + renamed &&
            t.label("rename-mode") == "改名" && t.value("save-1").hasSuffix(note)
        }
        let card = t.value("save-1")
        try t.tap(12, "save-1", before: { t.label("save-1") == "存档 1 " + renamed && card.hasSuffix(note) }) {
            t.value("slot-comment-field") == note && t.label("slot-comment-length") == "4/84" &&
            t.ready("cancel") && t.absent("pick-page")
        }
        try t.tap(13, "cancel", before: { t.value("slot-comment-field") == note }) {
            self.filesPage(t, 1) && t.value("save-1") == card && t.label("save-1") == "存档 1 " + renamed
        }
        try t.tap(14, "panel-done", before: { t.value("save-1") == card && t.absent("slot-comment-field") }) {
            self.filesBack(t, line)
        }
        try t.finish()
    }

    @MainActor func testFilesPageNumber404() throws {
        continueAfterFailure = false
        let t = EV14(404)
        defer { t.close() }
        let line = try filesOpen(t)
        let jump = filesMenu(t, "type-page", "输入页码…")
        try t.tap(3, "pick-page", before: { self.filesPage(t, 1) && t.absent(jump) }) { t.ready(jump) }
        try t.tap(4, jump, before: { t.absent("page-jump-field") }) {
            t.ready("page-jump-field") && t.present("page-jump-go") && !t.get("page-jump-go").isEnabled && t.absent("pick-page")
        }
        try t.tap(5, "page-jump-field", before: { t.present("page-jump-go") }) {
            self.filesTyping(t, "page-jump-field")
        }
        try t.typeText(6, "page-jump-field", "0", before: { self.filesTyping(t, "page-jump-field") }) {
            t.value("page-jump-field") == "0" && t.present("page-jump-go") && !t.get("page-jump-go").isEnabled
        }
        try t.tap(7, "file-edit-cancel", before: { t.value("page-jump-field") == "0" }) {
            self.filesPage(t, 1) && t.absent("page-jump-field") && t.value("save-1").isEmpty
        }
        try t.tap(8, "pick-page", before: { self.filesPage(t, 1) && t.absent(jump) }) { t.ready(jump) }
        try t.tap(9, jump, before: { t.absent("page-jump-field") }) {
            t.ready("page-jump-field") && t.present("page-jump-go") && !t.get("page-jump-go").isEnabled &&
            t.value("page-jump-field") != "0" && t.absent("pick-page")
        }
        try t.tap(10, "page-jump-field", before: { t.present("page-jump-go") }) {
            self.filesTyping(t, "page-jump-field")
        }
        try t.typeText(11, "page-jump-field", "2", before: { self.filesTyping(t, "page-jump-field") }) {
            t.value("page-jump-field") == "2" && t.ready("page-jump-go")
        }
        try t.tap(12, "page-jump-go", before: { t.value("page-jump-field") == "2" }) {
            self.filesPage(t, 2) && t.absent("page-jump-field") && t.value("save-19").isEmpty
        }
        try t.tap(13, "previous-page", before: { self.filesPage(t, 2) }) {
            self.filesPage(t, 1) && t.value("save-1").isEmpty
        }
        try t.tap(14, "panel-done", before: { self.filesPage(t, 1) }) {
            self.filesBack(t, line)
        }
        try t.finish()
    }

    @MainActor func testFilesLoadOtherLine405() throws {
        continueAfterFailure = false
        let t = EV14(405)
        defer { t.close() }
        let line = try filesOpen(t)
        try t.tap(3, "next-page", before: { self.filesPage(t, 1) }) {
            self.filesPage(t, 2) && t.ready("save-19") && t.value("save-19").isEmpty
        }
        try t.tap(4, "save-19", before: { t.value("save-19").isEmpty }) { self.filesNewPrompt(t) }
        try t.tap(5, "confirm", before: { self.filesNewPrompt(t) && t.label("confirm") == "保存并继续" }) {
            self.filesBack(t, line) && t.absent("slot-comment-field")
        }
        // A successful load must undo a real line change. Keep both labels in memory only.
        try t.tap(6, "next-line", before: { t.label("next-line") == line && line.hasPrefix("下页，") }) {
            let now = t.label("next-line")
            return now.hasPrefix("下页，") && now != line && t.ready("classic-load")
        }
        let later = t.label("next-line")
        try t.tap(7, "classic-load", before: { later != line && t.label("next-line") == later }) {
            self.filesPage(t, 2, writing:false) && t.ready("load-19") && !t.value("load-19").isEmpty
        }
        let card = t.value("load-19")
        try t.tap(8, "load-19", before: { !card.isEmpty && t.value("load-19") == card }) {
            t.label("confirm") == "读取" && t.ready("cancel") && t.absent("pick-page")
        }
        try t.tap(9, "confirm", before: { t.label("confirm") == "读取" && t.absent("load-19") }) {
            self.filesBack(t, line) && t.absent("confirm") && t.label("next-line") != later
        }
        try t.tap(10, "classic-load", before: { t.label("next-line") == line }) {
            self.filesPage(t, 2, writing:false) && t.value("load-19") == card && t.absent("confirm")
        }
        try t.tap(11, "panel-done", before: { t.value("load-19") == card }) {
            self.filesBack(t, line)
        }
        try t.finish()
    }

    @MainActor func testFilesLongCommentCancel406() throws {
        continueAfterFailure = false
        let t = EV14(406)
        defer { t.close() }
        let line = try filesOpen(t)
        let limit = "726489" + String(repeating: "3", count: 78)
        try t.tap(3, "save-1", before: { t.value("save-1").isEmpty }) { self.filesNewPrompt(t) }
        try t.tap(4, "slot-comment-field", before: { self.filesNewPrompt(t) }) {
            self.filesTyping(t, "slot-comment-field")
        }
        try t.typeText(5, "slot-comment-field", limit, before: { self.filesTyping(t, "slot-comment-field") }) {
            t.value("slot-comment-field") == limit && t.label("slot-comment-length") == "84/84" &&
            t.ready("confirm") && t.ready("save-and-stay")
        }
        try t.typeText(6, "slot-comment-field", "9", before: { t.value("slot-comment-field") == limit && self.filesTyping(t, "slot-comment-field") }) {
            t.value("slot-comment-field") == limit + "9" && t.label("slot-comment-length") == "85/84" &&
            t.present("confirm") && !t.get("confirm").isEnabled && t.present("save-and-stay") &&
            !t.get("save-and-stay").isEnabled && t.ready("cancel")
        }
        try t.tap(7, "cancel", before: { t.label("slot-comment-length") == "85/84" }) {
            self.filesPage(t, 1) && t.value("save-1").isEmpty && t.absent("slot-comment-field")
        }
        try t.tap(8, "save-1", before: { t.value("save-1").isEmpty }) { self.filesNewPrompt(t) }
        try t.tap(9, "cancel", before: { self.filesNewPrompt(t) }) {
            self.filesPage(t, 1) && t.value("save-1").isEmpty && t.absent("slot-comment-field")
        }
        try t.tap(10, "panel-done", before: { t.value("save-1").isEmpty && self.filesPage(t, 1) }) {
            self.filesBack(t, line)
        }
        try t.finish()
    }
}
#endif

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import XCTest

extension EV14Tests {
    @MainActor func testHelpKeys800() throws {
        continueAfterFailure = false
        let t = EV14(800)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-R8Views"]) { t.ready("start") && t.absent("reader-menu") }
        try t.tap(1, "start", before: { t.absent("reader-menu") }) {
            t.absent("start") && t.ready("reader-menu") && t.label("next-line").count > 3
        }
        let line = t.label("next-line")
        try t.tap(2, "reader-menu", before: { t.absent("menu-actions") && t.label("next-line") == line }) {
            t.selected("menu-tab-0") && t.present("menu-actions")
        }
        try t.tap(3, "menu-tab-3", before: { t.selected("menu-tab-0") && !t.selected("menu-tab-3") }) {
             !t.selected("menu-tab-0") && t.selected("menu-tab-3") && t.present("menu-help")
        }
        try t.seek(4, "menu-help", in: "menu-actions", .up) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(5, "menu-help", before: { t.selected("menu-tab-3") && t.present("menu-help") && t.absent("help-done") }) {
            t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(6, "help-original", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("desktop-sheet") }) {
            t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.ready("original-help-text")
        }
        try t.tap(7, "original-help-opacity", before: { t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.absent("live-opacity-move") }) {
            t.ready("live-opacity-move") && t.ready("live-opacity-back") && t.present("live-opacity-buttons-value") && t.present("live-opacity-plate") && t.present("live-opacity-border")
        }
        let top = t.rect("live-opacity-move")
        try t.tap(8, "live-opacity-move", before: { top.height >= 44 && abs(t.rect("live-opacity-move").midY - top.midY) < 3 && t.label("live-opacity-move") == "移到底部" }) {
            t.rect("live-opacity-move").midY > top.midY + 30 && t.label("live-opacity-move") == "移到顶部" && t.ready("live-opacity-back")
        }
        try t.tap(9, "live-opacity-move", before: { t.rect("live-opacity-move").midY > top.midY + 30 && t.label("live-opacity-move") == "移到顶部" }) {
            abs(t.rect("live-opacity-move").midY - top.midY) < 3 && t.label("live-opacity-move") == "移到底部"
        }
        try t.tap(10, "live-opacity-back", before: { t.ready("live-opacity-move") && t.ready("live-opacity-back") && t.present("live-opacity-buttons-value") }) {
            t.absent("live-opacity-move") && t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label")
        }
        try t.tap(11, "original-help-back", before: { t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.absent("live-opacity-move") }) {
            t.absent("desktop-sheet") && t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(12, "help-done", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("about-back") && t.absent("original-help-back") && t.absent("live-opacity-move") }) {
            t.absent("help-done") && t.selected("menu-tab-3") && t.present("menu-help")
        }
        try t.seek(13, "panel-done", in: "menu-actions", .down) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(14, "panel-done", before: { t.selected("menu-tab-3") && t.present("menu-help") && t.absent("help-done") && t.absent("history-feedback") }) {
            t.absent("menu-actions") && t.ready("reader-menu") && t.label("next-line") == line
        }
        try t.finish()
    }

    @MainActor func testHelpAbout801() throws {
        continueAfterFailure = false
        let t = EV14(801)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-R8Views"]) { t.ready("start") && t.absent("reader-menu") }
        try t.tap(1, "start", before: { t.absent("reader-menu") }) {
            t.absent("start") && t.ready("reader-menu") && t.label("next-line").count > 3
        }
        let line = t.label("next-line")
        try t.tap(2, "reader-menu", before: { t.absent("menu-actions") && t.label("next-line") == line }) {
            t.selected("menu-tab-0") && t.present("menu-actions")
        }
        try t.tap(3, "menu-tab-3", before: { t.selected("menu-tab-0") && !t.selected("menu-tab-3") }) {
             !t.selected("menu-tab-0") && t.selected("menu-tab-3") && t.present("menu-help")
        }
        try t.seek(4, "menu-help", in: "menu-actions", .up) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(5, "menu-help", before: { t.selected("menu-tab-3") && t.present("menu-help") && t.absent("help-done") }) {
            t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(6, "help-about", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("about-back") }) {
            t.ready("about-back") && t.present("about-picture") && !t.label("about-name").isEmpty && t.ready("about-text")
        }
        try t.tap(7, "about-text", before: { t.ready("about-back") && t.present("about-picture") && !t.label("about-name").isEmpty && t.label("about-text") == "隐字" }) {
            t.absent("about-name") && t.label("about-text") == "显字" && t.ready("about-hide")
        }
        try t.tap(8, "about-hide", before: { t.label("about-text") == "显字" && t.absent("about-name") }) {
            t.absent("about-back") && t.absent("about-text") && t.absent("about-hide") && t.present("about-picture")
        }
        try t.tap(9, "about-picture", at: CGVector(dx: 0.5, dy: 0.5), before: { t.absent("about-back") && t.absent("about-text") && t.absent("about-hide") }) {
            t.ready("about-back") && t.label("about-text") == "显字" && t.absent("about-name")
        }
        try t.tap(10, "about-text", before: { t.absent("about-name") && t.label("about-text") == "显字" }) {
            t.ready("about-back") && t.present("about-picture") && !t.label("about-name").isEmpty && t.label("about-text") == "隐字"
        }
        try t.tap(11, "about-source", before: { t.ready("about-back") && t.present("about-picture") && !t.label("about-name").isEmpty && t.value("about-source") == "适配" && t.present("about-export") }) {
            t.value("about-source") == "原图" && t.present("about-original-export") && t.absent("about-export") && t.present("about-text") && !t.get("about-text").isEnabled
        }
        try t.tap(12, "about-source", before: { t.value("about-source") == "原图" && t.present("about-original-export") }) {
            t.ready("about-back") && t.present("about-picture") && !t.label("about-name").isEmpty && t.value("about-source") == "适配" && t.ready("about-text") && t.absent("about-original-export")
        }
        try t.tap(13, "about-back", before: { t.ready("about-back") && t.present("about-picture") && !t.label("about-name").isEmpty }) {
            t.absent("about-back") && t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(14, "help-about", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("about-back") }) {
            t.ready("about-back") && t.present("about-picture") && !t.label("about-name").isEmpty && t.ready("about-text")
        }
        try t.tap(15, "about-back", before: { t.ready("about-back") && t.present("about-picture") && !t.label("about-name").isEmpty }) {
            t.absent("about-back") && t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(16, "help-done", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("about-back") && t.absent("original-help-back") && t.absent("live-opacity-move") }) {
            t.absent("help-done") && t.selected("menu-tab-3") && t.present("menu-help")
        }
        try t.seek(17, "panel-done", in: "menu-actions", .down) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(18, "panel-done", before: { t.selected("menu-tab-3") && t.present("menu-help") && t.absent("help-done") && t.absent("history-feedback") }) {
            t.absent("menu-actions") && t.ready("reader-menu") && t.label("next-line") == line
        }
        try t.finish()
    }

    @MainActor func testHelpPrint802() throws {
        continueAfterFailure = false
        let t = EV14(802)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-R8Views"]) { t.ready("start") && t.absent("reader-menu") }
        try t.tap(1, "start", before: { t.absent("reader-menu") }) {
            t.absent("start") && t.ready("reader-menu") && t.label("next-line").count > 3
        }
        let line = t.label("next-line")
        try t.tap(2, "reader-menu", before: { t.absent("menu-actions") && t.label("next-line") == line }) {
            t.selected("menu-tab-0") && t.present("menu-actions")
        }
        try t.tap(3, "menu-tab-3", before: { t.selected("menu-tab-0") && !t.selected("menu-tab-3") }) {
             !t.selected("menu-tab-0") && t.selected("menu-tab-3") && t.present("menu-help")
        }
        try t.seek(4, "menu-help", in: "menu-actions", .up) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(5, "menu-help", before: { t.selected("menu-tab-3") && t.present("menu-help") && t.absent("help-done") }) {
            t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(6, "help-original", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("desktop-sheet") }) {
            t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.ready("original-help-text")
        }
        try t.tap(7, "original-help-text", before: { t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.label("original-help-text") == "隐字" }) {
            t.absent("original-help-label") && t.label("original-help-text") == "显字" && t.ready("original-help-hide")
        }
        try t.tap(8, "original-help-hide", before: { t.label("original-help-text") == "显字" && t.absent("original-help-label") }) {
            t.absent("original-help-back") && t.absent("original-help-text") && t.absent("original-help-hide") && t.present("desktop-sheet")
        }
        try t.tap(9, "desktop-sheet", at: CGVector(dx: 0.5, dy: 0.5), before: { t.absent("original-help-back") && t.absent("original-help-text") && t.absent("original-help-hide") }) {
            t.ready("original-help-back") && t.label("original-help-text") == "显字" && t.absent("original-help-label")
        }
        try t.tap(10, "original-help-text", before: { t.absent("original-help-label") && t.label("original-help-text") == "显字" }) {
            t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.label("original-help-text") == "隐字"
        }
        try t.tap(11, "original-help-source", before: { t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.value("original-help-source") == "适配" && t.present("original-help-export") }) {
            t.value("original-help-source") == "原图" && t.present("original-help-original-export") && t.absent("original-help-export") && t.present("original-help-text") && !t.get("original-help-text").isEnabled
        }
        try t.tap(12, "original-help-source", before: { t.value("original-help-source") == "原图" && t.present("original-help-original-export") }) {
            t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.value("original-help-source") == "适配" && t.ready("original-help-text") && t.absent("original-help-original-export")
        }
        try t.tap(13, "original-help-back", before: { t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.absent("live-opacity-move") }) {
            t.absent("desktop-sheet") && t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(14, "help-original", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("desktop-sheet") }) {
            t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.ready("original-help-text")
        }
        try t.tap(15, "original-help-back", before: { t.ready("original-help-back") && t.present("desktop-sheet") && t.present("original-help-label") && t.absent("live-opacity-move") }) {
            t.absent("desktop-sheet") && t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(16, "help-done", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("about-back") && t.absent("original-help-back") && t.absent("live-opacity-move") }) {
            t.absent("help-done") && t.selected("menu-tab-3") && t.present("menu-help")
        }
        try t.seek(17, "panel-done", in: "menu-actions", .down) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(18, "panel-done", before: { t.selected("menu-tab-3") && t.present("menu-help") && t.absent("help-done") && t.absent("history-feedback") }) {
            t.absent("menu-actions") && t.ready("reader-menu") && t.label("next-line") == line
        }
        try t.finish()
    }

    @MainActor func testHelpOpacity803() throws {
        continueAfterFailure = false
        let t = EV14(803)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-R8Views"]) { t.ready("start") && t.absent("reader-menu") }
        try t.tap(1, "start", before: { t.absent("reader-menu") }) {
            t.absent("start") && t.ready("reader-menu") && t.label("next-line").count > 3
        }
        let line = t.label("next-line")
        try t.tap(2, "reader-menu", before: { t.absent("menu-actions") && t.label("next-line") == line }) {
            t.selected("menu-tab-0") && t.present("menu-actions")
        }
        try t.tap(3, "menu-tab-3", before: { t.selected("menu-tab-0") && !t.selected("menu-tab-3") }) {
             !t.selected("menu-tab-0") && t.selected("menu-tab-3") && t.present("menu-help")
        }
        try t.seek(4, "menu-help", in: "menu-actions", .up) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(5, "menu-help", before: { t.selected("menu-tab-3") && t.present("menu-help") && t.absent("help-done") }) {
            t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(6, "help-opacity", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("live-opacity-move") }) {
            t.ready("live-opacity-move") && t.ready("live-opacity-back") && t.present("live-opacity-buttons-value") && t.present("live-opacity-plate") && t.present("live-opacity-border")
        }
        let tracks = ["live-opacity-plate", "live-opacity-border", "live-opacity-buttons"]
        @MainActor func values(_ expected: [Int]) -> Bool {
            guard expected.count == tracks.count else { return false }
            for (i, id) in tracks.enumerated() {
                let stamp = "\(expected[i])/255"
                guard t.value(id).replacingOccurrences(of: " ", with: "") == stamp,
                    t.label(id + "-value").replacingOccurrences(of: " ", with: "") == stamp else { return false }
            }
            return true
        }
        let boxes = tracks.map { t.rect($0) }
        @MainActor func stable() -> Bool {
            for (i, id) in tracks.enumerated() {
                let box = t.rect(id), origin = boxes[i]
                guard min(box.width,box.height) >= 43.99, abs(box.midX - origin.midX) < 2,
                    abs(box.midY - origin.midY) < 2, abs(box.width - origin.width) < 2 else { return false }
            }
            return true
        }
        try t.drag(7, "live-opacity-plate", from: CGVector(dx: 0.30, dy: 0.5), to: CGVector(dx: 0.012, dy: 0.5), before: { stable() && values([128, 200, 200]) }) {
            stable() && values([0, 200, 200]) && t.ready("live-opacity-back")
        }
        try t.drag(8, "live-opacity-border", from: CGVector(dx: 0.30, dy: 0.5), to: CGVector(dx: 0.012, dy: 0.5), before: { stable() && values([0, 200, 200]) }) {
            stable() && values([0, 0, 200]) && t.ready("live-opacity-back")
        }
        try t.drag(9, "live-opacity-buttons", from: CGVector(dx: 0.30, dy: 0.5), to: CGVector(dx: 0.012, dy: 0.5), before: { stable() && values([0, 0, 200]) }) {
            stable() && values([0, 0, 0]) && t.ready("live-opacity-back")
        }
        try t.tap(10, "live-opacity-back", before: { t.ready("live-opacity-move") && t.ready("live-opacity-back") && t.present("live-opacity-buttons-value") }) {
            t.absent("live-opacity-move") && t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(11, "help-opacity", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("live-opacity-move") }) {
            t.ready("live-opacity-move") && t.ready("live-opacity-back") && t.present("live-opacity-buttons-value") && t.present("live-opacity-plate") && t.present("live-opacity-border")
        }
        try t.tap(12, "live-opacity-reset", before: { stable() && values([0, 0, 0]) }) {
            stable() && values([128, 200, 200]) && t.ready("live-opacity-back")
        }
        try t.tap(13, "live-opacity-back", before: { t.ready("live-opacity-move") && t.ready("live-opacity-back") && t.present("live-opacity-buttons-value") }) {
            t.absent("live-opacity-move") && t.ready("help-original") && t.ready("help-done") && t.present("reading-help")
        }
        try t.tap(14, "help-done", before: { t.ready("help-original") && t.ready("help-done") && t.present("reading-help") && t.absent("about-back") && t.absent("original-help-back") && t.absent("live-opacity-move") }) {
            t.absent("help-done") && t.selected("menu-tab-3") && t.present("menu-help")
        }
        try t.seek(15, "panel-done", in: "menu-actions", .down) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(16, "panel-done", before: { t.selected("menu-tab-3") && t.present("menu-help") && t.absent("help-done") && t.absent("history-feedback") }) {
            t.absent("menu-actions") && t.ready("reader-menu") && t.label("next-line") == line
        }
        try t.finish()
    }

    @MainActor func testHelpBacklog804() throws {
        continueAfterFailure = false
        let t = EV14(804)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-R8Views"]) { t.ready("start") && t.absent("reader-menu") }
        try t.tap(1, "start", before: { t.absent("reader-menu") }) {
            t.absent("start") && t.ready("reader-menu") && t.label("next-line").count > 3
        }
        let line = t.label("next-line")
        try t.tap(2, "next-line", before: { t.label("next-line") == line && t.absent("menu-actions") }) {
            t.ready("reader-menu") && t.label("next-line").count > 3 && t.label("next-line") != line
        }
        let second = t.label("next-line")
        try t.tap(3, "history", before: { t.label("next-line") == second && t.absent("history-feedback") }) {
            t.ready("panel-done") && t.ready("rewind-0") && t.present("history-feedback") && t.absent("rewind-1")
        }
        try t.tap(4, "panel-done", before: { t.ready("panel-done") && t.ready("rewind-0") && t.present("history-feedback") && t.absent("rewind-1") }) {
            t.absent("history-feedback") && t.absent("menu-actions") && t.ready("reader-menu") && t.label("next-line") == second
        }
        try t.tap(5, "reader-menu", before: { t.absent("menu-actions") && t.label("next-line") == second }) {
            t.selected("menu-tab-0") && t.present("menu-actions")
        }
        try t.tap(6, "menu-tab-2", before: { t.selected("menu-tab-0") && !t.selected("menu-tab-2") }) {
             !t.selected("menu-tab-0") && t.selected("menu-tab-2") && t.present("menu-history")
        }
        try t.seek(7, "menu-history", in: "menu-actions", .up) { t.selected("menu-tab-2") && t.present("menu-history") }
        try t.tap(8, "menu-history", before: { t.selected("menu-tab-2") && t.present("menu-history") && t.absent("rewind-0") }) {
            t.ready("panel-done") && t.ready("rewind-0") && t.present("history-feedback") && t.absent("rewind-1")
        }
        try t.tap(9, "panel-done", before: { t.ready("panel-done") && t.ready("rewind-0") && t.present("history-feedback") && t.absent("rewind-1") }) {
            t.absent("history-feedback") && t.selected("menu-tab-2") && t.present("menu-history")
        }
        try t.seek(10, "panel-done", in: "menu-actions", .up) { t.selected("menu-tab-2") && t.present("menu-history") }
        try t.tap(11, "panel-done", before: { t.selected("menu-tab-2") && t.present("menu-history") && t.absent("help-done") && t.absent("history-feedback") }) {
            t.absent("menu-actions") && t.ready("reader-menu") && t.label("next-line") == second
        }
        try t.tap(12, "reader-menu", before: { t.absent("menu-actions") && t.label("next-line") == second }) {
            t.selected("menu-tab-0") && t.present("menu-actions")
        }
        try t.tap(13, "menu-tab-2", before: { t.selected("menu-tab-0") && !t.selected("menu-tab-2") }) {
             !t.selected("menu-tab-0") && t.selected("menu-tab-2") && t.present("menu-history")
        }
        try t.seek(14, "menu-history", in: "menu-actions", .up) { t.selected("menu-tab-2") && t.present("menu-history") }
        try t.tap(15, "menu-history", before: { t.selected("menu-tab-2") && t.present("menu-history") && t.absent("rewind-0") }) {
            t.ready("panel-done") && t.ready("rewind-0") && t.present("history-feedback") && t.absent("rewind-1")
        }
        try t.tap(16, "rewind-0", before: { t.ready("panel-done") && t.ready("rewind-0") && t.present("history-feedback") && t.absent("rewind-1") }) {
            t.absent("history-feedback") && t.absent("menu-actions") && t.absent("rewind-0") && t.ready("reader-menu") && t.label("next-line") == line
        }
        try t.finish()
    }

    @MainActor func testHelpMenuMeter805() throws {
        continueAfterFailure = false
        let t = EV14(805)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-R8Views"]) { t.ready("start") && t.absent("reader-menu") }
        try t.tap(1, "start", before: { t.absent("reader-menu") }) {
            t.absent("start") && t.ready("reader-menu") && t.label("next-line").count > 3
        }
        let line = t.label("next-line")
        try t.tap(2, "reader-menu", before: { t.absent("menu-actions") && t.label("next-line") == line }) {
            t.selected("menu-tab-0") && t.present("menu-actions")
        }
        try t.tap(3, "menu-tab-3", before: { t.selected("menu-tab-0") && !t.selected("menu-tab-3") }) {
             !t.selected("menu-tab-0") && t.selected("menu-tab-3") && t.present("menu-help")
        }
        try t.seek(4, "live-opacity", in: "menu-actions", .up) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(5, "live-opacity", before: { t.selected("menu-tab-3") && t.present("menu-help") && t.absent("live-opacity-move") }) {
            t.ready("live-opacity-move") && t.ready("live-opacity-back") && t.present("live-opacity-buttons-value") && t.present("live-opacity-plate") && t.present("live-opacity-border")
        }
        try t.tap(6, "live-opacity-back", before: { t.ready("live-opacity-move") && t.ready("live-opacity-back") && t.present("live-opacity-buttons-value") }) {
            t.absent("live-opacity-move") && t.selected("menu-tab-3") && t.present("menu-help")
        }
        try t.seek(7, "panel-done", in: "menu-actions", .down) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(8, "panel-done", before: { t.selected("menu-tab-3") && t.present("menu-help") && t.absent("help-done") && t.absent("history-feedback") }) {
            t.absent("menu-actions") && t.ready("reader-menu") && t.label("next-line") == line
        }
        try t.finish()
    }

}
#endif
