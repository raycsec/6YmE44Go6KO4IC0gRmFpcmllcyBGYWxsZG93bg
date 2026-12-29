#if os(iOS) && targetEnvironment(simulator)
import Foundation
import XCTest
import UIKit

// Generic reader only. Exact XCUI taps and coordinates, no element fallback.
@MainActor private final class OutsideCheck137 {
    let app=XCUIApplication()
    let serial=UInt64.random(in:100000000000000...999999999999999)
    let row:Int
    private enum Stop:Error {case invalid}
    private let a="OR7|a.1|0|0|1|1|0"
    private let b="OR7|a.2|1|0|1|1|0"
    private let hidden="OR7|a.1|0|0|1|1|1"
    init(_ id:Int) {row=id}
    private func log(_ action:Int,_ phase:Int,_ line:UInt) {
        FileHandle.standardOutput.write(Data("OR7 \(serial) \(row) \(action) \(phase) \(line)\n".utf8))
    }
    private func q(_ id:String)->XCUIElementQuery {app.descendants(matching:.any).matching(identifier:id)}
    private func e(_ id:String)->XCUIElement {q(id).firstMatch}
    private func absent(_ id:String)->Bool {q(id).count==0}
    private func available(_ id:String)->Bool {
        let z=q(id)
        guard z.count==1 else {return false}
        let x=z.firstMatch
        return x.exists && x.identifier==id && x.isEnabled && x.isHittable &&
            x.frame.width>=42 && x.frame.height>=42 && app.frame.contains(CGPoint(x:x.frame.midX,y:x.frame.midY))
    }
    private func value(_ id:String)->String {e(id).value as? String ?? "missing"}
    private func check(_ test:Bool,_ line:UInt) throws {
        if !test {XCTFail("OR7 \(row) \(line)");throw Stop.invalid}
    }
    private func wait(_ line:UInt,seconds:Double=12,_ test:()->Bool) throws {
        let end=ProcessInfo.processInfo.systemUptime+seconds
        var streak=0
        repeat {
            streak=test() ? streak+1:0
            if streak==2 {return}
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        } while ProcessInfo.processInfo.systemUptime<end
        try check(false,line)
    }
    private func menu(_ cursor:String)->Bool {
        available("reader-menu") && value("reader-menu")==cursor && absent("panel-done")
    }
    private func live(_ cursor:String,attempt:Int=0)->Bool {
        menu(cursor) && available("next-line") && available("scene-surface") &&
            value("scene-surface")==cursor+"|\(attempt)|1" && absent("scene-retry")
    }
    private func blocked(_ n:Int)->Bool {
        menu(a) && available("scene-retry") && value("scene-retry")==a+"|\(n)|0|1" && absent("scene-surface")
    }
    private func pending()->Bool {
        menu(a) && absent("scene-retry") && absent("scene-surface") && available("next-line")
    }
    private func enterPanel()->Bool {
        q("generic-menu-list").count==1 && available("panel-done") &&
            absent("reader-menu") && absent("scene-retry") && absent("scene-surface")
    }
    private func closePanel(_ before:()->Bool,_ after:()->Bool) throws {
        try check(before(),#line)
        e("reader-menu").tap()
        try wait(#line,enterPanel)
        e("panel-done").tap()
        try wait(#line,after)
    }
    private func almost(_ lhs:CGRect,_ rhs:CGRect)->Bool {
        abs(lhs.minX-rhs.minX)<=1 && abs(lhs.minY-rhs.minY)<=1 &&
            abs(lhs.width-rhs.width)<=1 && abs(lhs.height-rhs.height)<=1
    }
    func start() throws {
        app.launchArguments=["-Outside137","-SessionCheck","-R8Views","-SpeechLocalMandarin","NO",
                             "-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        if row==970 {app.launchArguments.append("-OutsideMissing")}
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        log(0,0,#line)
        try wait(#line,seconds:28){ self.available("start") }
        e("start").tap()
    }
    // Tapping in the full-screen frame's former outer margin must only
    // restore it. The *next* stage tap advances exactly one row.
    func border() throws {
        try wait(#line) {self.live(self.a) && self.available("or7-hide")}
        let base=e("scene-surface").frame,caption=e("next-line").frame,toolbar=e("reader-menu").frame
        try check(base.width>=190 && base.width<222 && base.height>=118 &&
                  caption.minX>=base.maxX-1 && !toolbar.intersects(base),#line)
        for action in [1,2] {
            try check(live(a) && available("or7-hide"),#line)
            e("or7-hide").tap()
            try wait(#line) { self.available("scene-surface") &&
                self.value("scene-surface")==self.hidden+"|0|1" && self.absent("next-line") &&
                self.absent("or7-hide") && self.absent("reader-menu") }
            let scene=e("scene-surface"),f=scene.frame
            try check(abs(f.width-480)<1 && abs(f.height-164)<1,#line)
            let point=scene.coordinate(withNormalizedOffset:CGVector(dx:action==1 ? 0.035:0.965,dy:0.50))
            log(action,1,#line)
            point.tap()
            log(action,2,#line)
            try wait(#line) { self.live(self.a) && self.available("or7-hide") &&
                self.almost(base,self.e("scene-surface").frame) &&
                self.almost(caption,self.e("next-line").frame) &&
                self.almost(toolbar,self.e("reader-menu").frame) }
            log(action,3,#line)
        }
        try check(live(a),#line)
        let scene=e("scene-surface")
        log(3,1,#line)
        scene.tap()
        log(3,2,#line)
        try wait(#line){self.live(self.b)}
        log(3,3,#line)
        let next=e("scene-surface")
        let left=next.coordinate(withNormalizedOffset:CGVector(dx:0.22,dy:0.50))
        let right=next.coordinate(withNormalizedOffset:CGVector(dx:0.82,dy:0.50))
        left.press(forDuration:0.08,thenDragTo:right)
        try wait(#line){self.live(self.a)}
        try closePanel({self.live(self.a)},{self.live(self.a)})
        log(0,9,#line)
    }
    func retry() throws {
        try wait(#line) {self.menu(self.a) && self.available("or7-auto") && self.available("scene-surface")
            && self.value("scene-surface")==self.a+"|0|0" && self.absent("scene-retry")}
        e("or7-auto").tap()
        try wait(#line) {self.blocked(0)}
        try closePanel({self.blocked(0)},{self.blocked(0)})
        for action in [1,2] {
            try check(blocked(action-1),#line)
            let retry=e("scene-retry")
            let r=retry.frame
            let window=app.frame
            let stale=app.coordinate(withNormalizedOffset:CGVector(dx:(r.midX-window.minX)/window.width,
                                                                  dy:(r.midY-window.minY)/window.height))
            log(action,1,#line)
            retry.tap()
            log(action,2,#line)
            try wait(#line,seconds:8){ self.pending() }
            log(action,4,#line)
            stale.doubleTap()
            try wait(#line,seconds:5){self.pending()}
            log(action,5,#line)
            if action==1 {
                try wait(#line,seconds:30){self.blocked(1) && self.almost(r,self.e("scene-retry").frame)}
            } else {
                try wait(#line,seconds:30){self.live(self.a,attempt:2)}
            }
            log(action,3,#line)
        }
        try closePanel({self.live(self.a,attempt:2)},{self.live(self.a,attempt:2)})
        log(0,9,#line)
    }
}

final class Outside137Tests:XCTestCase {
    @MainActor func testGenericMarginRestoreAndSingleTurn() throws {try runOutside(969)}
    @MainActor func testGenericMissingDrawAndGuardedRetry() throws {try runOutside(970)}
    @MainActor private func runOutside(_ row:Int) throws {
        continueAfterFailure=false
        let prior=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let probe=OutsideCheck137(row)
        defer {
            probe.app.terminate()
            if prior.isLandscape || prior.isPortrait {XCUIDevice.shared.orientation=prior}
        }
        try probe.start()
        if row==969 { try probe.border() } else { try probe.retry() }
    }
}


#endif
