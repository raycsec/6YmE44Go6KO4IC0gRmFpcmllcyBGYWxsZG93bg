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
    private var sample=Reading(); private var ready17=Reading(); private var site17=0,channel17=0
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
        ready17=r; return r.matches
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
        try t.tap(3, "load", before: { t.check17(1,false,s.cover()) && t.check17(2,false,t.absent("resume")) }) {
            t.check17(3,false,t.absent("start")) && t.check17(4,true,t.ready("panel-done")) && t.check17(5,true,t.ready("pick-page")) && t.check17(6,false,t.present("load-1")) && t.check17(7,false,t.absent("switch-slots"))
        }
        try t.tap(1001, "panel-done", before: { t.check17(8,false,t.absent("start")) && t.check17(9,true,t.ready("pick-page")) && t.check17(10,false,t.present("load-1")) && t.check17(11,false,t.absent("switch-slots")) }) {
            t.check17(12,false,s.cover()) && t.check17(13,false,t.absent("panel-done"))
        }
        try t.tap(4, "settings", before: { t.check17(14,false,s.cover()) && t.check17(15,false,t.absent("resume")) }) {
            t.check17(16,false,t.absent("start")) && t.check17(17,true,t.ready("panel-done")) && t.check17(18,true,t.ready("settings-tab-0"))
        }
        try t.tap(1002, "panel-done", before: { t.check17(19,false,t.absent("start")) && t.check17(20,true,t.ready("settings-tab-0")) }) {
            t.check17(21,false,s.cover()) && t.check17(22,false,t.absent("panel-done"))
        }
        try t.tap(5, "chapters", before: { t.check17(23,false,s.cover()) && t.check17(24,false,t.absent("resume")) }) {
            t.check17(25,false,t.absent("start")) && t.check17(26,true,t.ready("panel-done")) && t.check17(27,true,t.ready("album"))
        }
        try t.tap(1003, "panel-done", before: { t.check17(28,false,t.absent("start")) && t.check17(29,true,t.ready("album")) }) {
            t.check17(30,false,s.cover()) && t.check17(31,false,t.absent("panel-done"))
        }
        try t.tap(9, "manage", before: { t.check17(32,false,s.cover()) && t.check17(33,false,t.absent("resume")) }) {
            t.check17(34,false,t.absent("start")) && t.check17(35,true,t.ready("panel-done")) && t.check17(36,true,t.ready("update-pack"))
        }
        try t.tap(1004, "panel-done", before: { t.check17(37,false,t.absent("start")) && t.check17(38,true,t.ready("update-pack")) }) {
            t.check17(39,false,s.cover()) && t.check17(40,false,t.absent("panel-done"))
        }
        try t.tap(1, "show-guide", before: { t.check17(41,false,s.cover()) && t.check17(42,false,t.absent("resume")) }) {
            t.check17(43,false,t.absent("start")) && t.check17(44,true,t.ready("guide-close"))
        }
        try t.tap(1005, "guide-close", before: { t.check17(45,false,t.absent("start")) && t.check17(46,true,t.ready("guide-close")) }) {
            t.check17(47,false,s.cover()) && t.check17(48,false,t.absent("guide-close"))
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
        try t.tap(3, "next-page", before: { t.check17(49,false,self.filesPage(t, 1)) }) {
            t.check17(50,false,self.filesPage(t, 2)) && t.check17(51,true,t.ready("save-19")) && t.check17(52,false,t.value("save-19").isEmpty)
        }
        let page = t.label("pick-page")
        try t.tap(4, "save-19", before: { t.check17(53,false,t.value("save-19").isEmpty) }) {
            t.check17(54,false,self.filesNewPrompt(t))
        }
        try t.tap(5, "save-and-stay", before: { t.check17(55,false,self.filesNewPrompt(t)) }) {
            t.check17(56,false,self.filesPage(t, 2)) && t.check17(57,false,!t.value("save-19").isEmpty) && t.check17(58,false,t.absent("slot-comment-field"))
        }
        let card = t.value("save-19")
        let pictures = filesMenu(t, "saved-pictures", "查看存档画面")
        let item = filesMenu(t, "saved-picture-19", "存档 19")
        try t.tap(6, "pick-page", before: { t.check17(59,false,!card.isEmpty) && t.check17(60,false,t.label("pick-page") == page) }) {
            t.check17(61,true,t.ready(pictures)) && t.check17(62,false,t.present(self.filesMenu(t, "type-page", "输入页码…")))
        }
        try t.tap(7, pictures, before: { t.check17(63,false,t.absent(item)) }) {
            t.check17(64,true,t.ready(item)) && t.check17(65,false,t.absent(self.filesMenu(t, "saved-picture-1", "存档 1")))
        }
        try t.tap(8, item, before: { t.check17(66,false,t.absent("saved-frame-close")) }) {
            t.check17(67,true,t.ready("saved-frame-close")) && t.check17(68,true,t.ready("saved-frame-export")) &&
            t.check17(69,false,t.label("saved-frame-label") == "存档 19") && t.check17(70,false,t.absent("save-19")) && t.check17(71,false,t.absent("pick-page"))
        }
        try t.tap(9, "saved-frame-close", before: { t.check17(72,false,t.label("saved-frame-label") == "存档 19") }) {
            t.check17(73,false,t.absent("saved-frame-close")) && t.check17(74,false,self.filesPage(t, 2)) &&
            t.check17(75,false,t.label("pick-page") == page) && t.check17(76,false,t.value("save-19") == card)
        }
        try t.tap(10, "panel-done", before: { t.check17(77,false,t.value("save-19") == card) && t.check17(78,false,t.absent("slot-comment-field")) }) {
            t.check17(79,false,self.filesBack(t, line))
        }
        try t.finish()
    }










































    @MainActor private func filesTyping(_ t: EV14, _ id: String) -> Bool {
        t.app.keyboards.count == 1 && t.ready(id)
    }











































































































































































































}
#endif

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import XCTest

extension EV14Tests {






































































































































































    @MainActor func testHelpOpacity803() throws {
        continueAfterFailure = false
        let t = EV14(803)
        defer { t.close() }
        try t.launch(["-ClassicDemo", "-R8Views"]) { t.ready("start") && t.absent("reader-menu") }
        try t.tap(1, "start", before: { t.check17(80,false,t.absent("reader-menu")) }) {
            t.check17(81,false,t.absent("start")) && t.check17(82,true,t.ready("reader-menu")) && t.check17(83,false,t.label("next-line").count > 3)
        }
        let line = t.label("next-line")
        try t.tap(2, "reader-menu", before: { t.check17(84,false,t.absent("menu-actions")) && t.check17(85,false,t.label("next-line") == line) }) {
            t.check17(86,false,t.selected("menu-tab-0")) && t.check17(87,false,t.present("menu-actions"))
        }
        try t.tap(3, "menu-tab-3", before: { t.check17(88,false,t.selected("menu-tab-0")) && t.check17(89,false,!t.selected("menu-tab-3")) }) {
             t.check17(90,false,!t.selected("menu-tab-0")) && t.check17(91,false,t.selected("menu-tab-3")) && t.check17(92,false,t.present("menu-help"))
        }
        try t.seek(4, "menu-help", in: "menu-actions", .up) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(5, "menu-help", before: { t.check17(93,false,t.selected("menu-tab-3")) && t.check17(94,false,t.present("menu-help")) && t.check17(95,false,t.absent("help-done")) }) {
            t.check17(96,true,t.ready("help-original")) && t.check17(97,true,t.ready("help-done")) && t.check17(98,false,t.present("reading-help"))
        }
        try t.tap(6, "help-opacity", before: { t.check17(99,true,t.ready("help-original")) && t.check17(100,true,t.ready("help-done")) && t.check17(101,false,t.present("reading-help")) && t.check17(102,false,t.absent("live-opacity-move")) }) {
            t.check17(103,true,t.ready("live-opacity-move")) && t.check17(104,true,t.ready("live-opacity-back")) && t.check17(105,false,t.present("live-opacity-buttons-value")) && t.check17(106,false,t.present("live-opacity-plate")) && t.check17(107,false,t.present("live-opacity-border"))
        }
        let tracks = ["live-opacity-plate", "live-opacity-border", "live-opacity-buttons"]
        @MainActor func values(_ expected: [Int]) -> Bool {
            guard expected.count == tracks.count else { return false }
            for (i, id) in tracks.enumerated() { t.track17(i+1)
                let stamp = "\(expected[i])/255"
                guard t.value(id).replacingOccurrences(of: " ", with: "") == stamp,
                    t.label(id + "-value").replacingOccurrences(of: " ", with: "") == stamp else { return false }
            }
            return true
        }
        let boxes = tracks.map { t.rect($0) }
        @MainActor func stable() -> Bool {
            for (i, id) in tracks.enumerated() { t.track17(i+1)
                let box = t.rect(id), origin = boxes[i]
                guard min(box.width,box.height) >= 43.99, abs(box.midX - origin.midX) < 2,
                    abs(box.midY - origin.midY) < 2, abs(box.width - origin.width) < 2 else { return false }
            }
            return true
        }
        try t.drag(7, "live-opacity-plate", from: CGVector(dx: 0.30, dy: 0.5), to: CGVector(dx: 0.012, dy: 0.5), before: { t.check17(108,false,stable()) && t.check17(109,false,values([128, 200, 200])) }) {
            t.check17(110,false,stable()) && t.check17(111,false,values([0, 200, 200])) && t.check17(112,true,t.ready("live-opacity-back"))
        }
        try t.drag(8, "live-opacity-border", from: CGVector(dx: 0.30, dy: 0.5), to: CGVector(dx: 0.012, dy: 0.5), before: { t.check17(113,false,stable()) && t.check17(114,false,values([0, 200, 200])) }) {
            t.check17(115,false,stable()) && t.check17(116,false,values([0, 0, 200])) && t.check17(117,true,t.ready("live-opacity-back"))
        }
        try t.drag(9, "live-opacity-buttons", from: CGVector(dx: 0.30, dy: 0.5), to: CGVector(dx: 0.012, dy: 0.5), before: { t.check17(118,false,stable()) && t.check17(119,false,values([0, 0, 200])) }) {
            t.check17(120,false,stable()) && t.check17(121,false,values([0, 0, 0])) && t.check17(122,true,t.ready("live-opacity-back"))
        }
        try t.tap(10, "live-opacity-back", before: { t.check17(123,true,t.ready("live-opacity-move")) && t.check17(124,true,t.ready("live-opacity-back")) && t.check17(125,false,t.present("live-opacity-buttons-value")) }) {
            t.check17(126,false,t.absent("live-opacity-move")) && t.check17(127,true,t.ready("help-original")) && t.check17(128,true,t.ready("help-done")) && t.check17(129,false,t.present("reading-help"))
        }
        try t.tap(11, "help-opacity", before: { t.check17(130,true,t.ready("help-original")) && t.check17(131,true,t.ready("help-done")) && t.check17(132,false,t.present("reading-help")) && t.check17(133,false,t.absent("live-opacity-move")) }) {
            t.check17(134,true,t.ready("live-opacity-move")) && t.check17(135,true,t.ready("live-opacity-back")) && t.check17(136,false,t.present("live-opacity-buttons-value")) && t.check17(137,false,t.present("live-opacity-plate")) && t.check17(138,false,t.present("live-opacity-border"))
        }
        try t.tap(12, "live-opacity-reset", before: { t.check17(139,false,stable()) && t.check17(140,false,values([0, 0, 0])) }) {
            t.check17(141,false,stable()) && t.check17(142,false,values([128, 200, 200])) && t.check17(143,true,t.ready("live-opacity-back"))
        }
        try t.tap(13, "live-opacity-back", before: { t.check17(144,true,t.ready("live-opacity-move")) && t.check17(145,true,t.ready("live-opacity-back")) && t.check17(146,false,t.present("live-opacity-buttons-value")) }) {
            t.check17(147,false,t.absent("live-opacity-move")) && t.check17(148,true,t.ready("help-original")) && t.check17(149,true,t.ready("help-done")) && t.check17(150,false,t.present("reading-help"))
        }
        try t.tap(14, "help-done", before: { t.check17(151,true,t.ready("help-original")) && t.check17(152,true,t.ready("help-done")) && t.check17(153,false,t.present("reading-help")) && t.check17(154,false,t.absent("about-back")) && t.check17(155,false,t.absent("original-help-back")) && t.check17(156,false,t.absent("live-opacity-move")) }) {
            t.check17(157,false,t.absent("help-done")) && t.check17(158,false,t.selected("menu-tab-3")) && t.check17(159,false,t.present("menu-help"))
        }
        try t.seek(15, "panel-done", in: "menu-actions", .down) { t.selected("menu-tab-3") && t.present("menu-help") }
        try t.tap(16, "panel-done", before: { t.check17(160,false,t.selected("menu-tab-3")) && t.check17(161,false,t.present("menu-help")) && t.check17(162,false,t.absent("help-done")) && t.check17(163,false,t.absent("history-feedback")) }) {
            t.check17(164,false,t.absent("menu-actions")) && t.check17(165,true,t.ready("reader-menu")) && t.check17(166,false,t.label("next-line") == line)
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
            site17=index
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
