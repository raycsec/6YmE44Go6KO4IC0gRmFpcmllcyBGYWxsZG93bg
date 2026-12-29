import UIKit
import XCTest

final class FairiesUITests:XCTestCase {
    private enum Failed:Error { case identity,host,timeout,duplicate,geometry,terminated }
    @MainActor private static var mounting=false
    @MainActor func testLate139NextPageGranted()throws {try runLate(1)}
    @MainActor func testLate139NextPageDenied()throws {try runLate(2)}
    @MainActor func testLate139ChangeBookGranted()throws {try runLate(3)}
    @MainActor func testLate139ChangeBookDenied()throws {try runLate(4)}
    @MainActor func testLate139CloseToIndexGranted()throws {try runLate(5)}
    @MainActor func testLate139CloseToIndexDenied()throws {try runLate(6)}
    @MainActor func testLate139BackToAGranted()throws {try runLate(7)}
    @MainActor func testLate139BackToADenied()throws {try runLate(8)}
    @MainActor private func runLate(_ method:Int)throws {
        if Self.mounting {throw XCTSkip("LP3 previous mount incomplete")}
        Self.mounting=true
        continueAfterFailure=false
        let e=ProcessInfo.processInfo.environment
        guard let d=e["SIMULATOR_UDID"],UUID(uuidString:d) != nil,
              let label=e["SIMULATOR_DEVICE_NAME"],label.hasPrefix("PhotoProbe-"),
              let uuid=UUID(uuidString:String(label.dropFirst(11))),
              label=="PhotoProbe-"+uuid.uuidString.lowercased() else{throw Failed.identity}
        let app=XCUIApplication()
        let mode=(method+1)/2, positive=method%2
        let nonce=Int.random(in:100000000000000...999999999999999)
        let target=mode==1 ? 12 : (mode==2 ? 21:11)
        var last=0
        func report(_ n:Int) {
            last=n
            _=fflush(nil)
            let s="LP139 \(nonce) \(method) \(n) \(positive) \(mode) \(target) \(n)\n"
            FileHandle.standardOutput.write(Data(s.utf8))
        }
        func signal(_ step:Int) {
            let s="LP3 \(method) \(step) \(app.state.rawValue)\n"
            FileHandle.standardOutput.write(Data(s.utf8))
        }
        func active()throws->Bool {
            if app.state == .notRunning { signal(9); throw Failed.terminated }
            return app.state == .runningForeground
        }
        func check(_ condition:()->Bool)throws {
            let end=Date().addingTimeInterval(30)
            repeat {
                guard try active() else {
                    RunLoop.current.run(until:Date().addingTimeInterval(0.12))
                    continue
                }
                if app.staticTexts["late-blocked"].exists {throw Failed.host}
                if condition(){return}
                RunLoop.current.run(until:Date().addingTimeInterval(0.12))
            } while Date()<end
            throw Failed.timeout
        }
        func lookup(_ name:String)->XCUIElement {
            app.buttons.matching(identifier:name).firstMatch
        }
        func tap(_ name:String)throws {
            let matches=app.buttons.matching(identifier:name)
            let b=matches.firstMatch
            let deadline=Date().addingTimeInterval(26)
            var moves=0
            repeat {
                guard try active() else {
                    RunLoop.current.run(until:Date().addingTimeInterval(0.12))
                    continue
                }
                if app.staticTexts["late-blocked"].exists {throw Failed.host}
                if !b.exists {
                    RunLoop.current.run(until:Date().addingTimeInterval(0.13))
                    continue
                }
                guard try active() else {continue}
                guard matches.count==1 else{throw Failed.duplicate}
                if b.exists && b.isEnabled && b.isHittable && app.state == .runningForeground {
                    let f=b.frame
                    if !f.isEmpty && app.frame.insetBy(dx:-0.5,dy:-0.5).contains(f) {
                        b.tap()
                        return
                    }
                }
                if b.exists && b.isEnabled && moves<12 {
                    let pane=app.scrollViews.containing(.button,identifier:name).firstMatch
                    if pane.exists && pane.frame.width>38 && pane.frame.height>38 {
                        let vertical=pane.frame.height>pane.frame.width
                        let down=vertical ? b.frame.midY>pane.frame.midY : b.frame.midX>pane.frame.midX
                        func coordinate(_ p:CGFloat)->XCUICoordinate {
                            pane.coordinate(withNormalizedOffset:CGVector(dx:vertical ? 0.5:p,dy:vertical ? p:0.5))
                        }
                        coordinate(down ? 0.76:0.24).press(forDuration:0.1,thenDragTo:coordinate(down ? 0.29:0.71))
                        moves+=1
                    }
                }
                RunLoop.current.run(until:Date().addingTimeInterval(0.13))
            } while Date()<deadline
            throw Failed.geometry
        }
        func observed(_ page:Int,_ held:Int,_ done:Int)->Bool {
            let state=app.staticTexts["late-state"]
            guard state.exists,let value=state.value as? String else{return false}
            let shown=done==2 ? 1:0
            let fields:[Int]=[mode,positive,page/10,page,held,held,done,min(done,1),
                              positive*done,positive*shown,(1-positive)*shown,positive*shown]
            return value==fields.map(String.init).joined(separator:"|")
        }
        let save="art-edition-export",key="art-entry-mark1"
        func page(_ expected:Int,_ held:Int,_ done:Int)throws {
            try check {
                guard observed(expected,held,done),lookup(save).exists,
                      lookup(save).isEnabled==(held==0) else{return false}
                let left=lookup("art-previous"),right=lookup("art-next")
                return left.exists && right.exists && left.isEnabled==(expected%10==2) && right.isEnabled==(expected%10==1)
            }
        }
        func index(_ done:Int)throws {
            try check {observed(11,done==0 ? 1:0,done) && lookup(key).exists &&
                         lookup(key).isHittable && !lookup(save).exists}
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments=["-Late139",String(method)]
        app.launch()
        signal(1)
        defer{if app.state != .notRunning {app.terminate()}}
        do {
            try check {app.state == .runningForeground && app.frame.width>app.frame.height}
            signal(2)
            try tap("late-start")
            signal(3)
            try check { app.staticTexts["late-state"].exists && lookup(key).exists }
            signal(4)
            try tap(key)
            signal(5)
            try page(11,0,0)
            report(1)
            Self.mounting=false
            try tap(save)
            try page(11,1,0)
            report(2)
            switch mode {
            case 1,4:
                try tap("art-next")
                try page(12,1,0)
                report(3)
                if mode==4 {try tap("art-previous")}
            case 2:
                try tap("late-books")
                try tap("late-work-late-b")
                try check {lookup("late-pages").exists && !lookup("late-work-late-b").exists}
                try tap("late-pages")
                try tap(key)
                try page(21,1,0)
                report(3)
            case 3:
                try tap("art-index")
                try index(0)
                report(3)
            default:throw Failed.identity
            }
            if mode==3 {try index(0)} else {try page(target,1,0)}
            report(4)
            try tap("late-release")
            if mode==3 {try index(1)} else {try page(target,0,1)}
            report(5)
            if mode==3 {try tap(key)}
            try page(target,0,1)
            report(6)
            try tap(save)
            try page(target,1,1)
            report(7)
            try tap("late-release")
            try page(target,0,2)
            report(8)
            try check {lookup("late-release").exists && !lookup("late-release").isEnabled && observed(target,0,2)}
            try page(target,0,2)
            report(9)
        } catch {
            signal(8)
            XCTFail("LATE139 stage \(last+1)")
            throw error
        }
    }
}
