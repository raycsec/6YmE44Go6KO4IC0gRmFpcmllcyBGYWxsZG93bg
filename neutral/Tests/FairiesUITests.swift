#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

// VX1 markers describe UI operations, never audio output. Each test owns a fresh profile.
final class Voice136: XCTestCase {
    @MainActor private func runApp(_ flags:[String], _ run:(XCUIApplication)->Void) {
        continueAfterFailure = false
        let device=XCUIDevice.shared, old=device.orientation
        device.orientation = .landscapeLeft
        let app=XCUIApplication()
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launchArguments=flags+["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","-SpeechLocalMandarin","NO"]
        defer {
            app.terminate()
            XCTAssertTrue(app.wait(for:.notRunning,timeout:14))
            if old.isLandscape || old.isPortrait { device.orientation=old }
        }
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:30))
        run(app)
    }

    @MainActor private func find(_ app:XCUIApplication,_ key:String)->XCUIElementQuery {
        if key=="@actor" {
            return app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "守钟人"))
        }
        if key=="@voices" {
            return app.buttons.matching(NSPredicate(format:"label == %@", "角色配音"))
        }
        return app.descendants(matching:.any).matching(identifier:key)
    }

    // Numeric failure payload only. site / row / visit / phase / reason /
    // matches / observations / consecutive / scrolls / last sample milliseconds.
    @MainActor private var vxRow=0
    @MainActor private var vxVisit=0
    @MainActor private var vxPhase=0

    @MainActor private func sample(_ app:XCUIApplication,_ key:String)->(XCUIElement?,Int,Int) {
        let query=find(app,key)
        let count=query.count
        let element:XCUIElement
        if count==1 {
            element=query.firstMatch
        } else if count==2 && (key=="sheet-back" || key=="panel-done") {
            let buttons=app.buttons.matching(identifier:key)
            let wrappers=app.otherElements.matching(identifier:key)
            let bar=app.navigationBars.buttons.matching(identifier:key)
            guard buttons.count==1,wrappers.count==1,bar.count==1,
                  let b=try? buttons.firstMatch.snapshot(),!b.frame.isEmpty,
                  b.frame==wrappers.firstMatch.frame,b.frame==bar.firstMatch.frame else { return (nil,2,count) }
            element=buttons.firstMatch
        } else { return (nil,count==0 ? 1:2,count) }
        guard let snapshot=try? element.snapshot() else { return (nil,3,count) }
        guard snapshot.isEnabled else { return (nil,4,count) }
        let rect=snapshot.frame
        guard !rect.isEmpty,!rect.isNull,app.frame.contains(CGPoint(x:rect.midX,y:rect.midY)) else { return (nil,5,count) }
        guard element.isHittable else { return (nil,6,count) }
        return (element,0,count)
    }

    @MainActor private func visible(_ app:XCUIApplication,_ key:String)->Bool {
        sample(app,key).0 != nil
    }

    // Give a slow but valid first sample the same chance to be confirmed as a fast one.
    private static func again(_ probes:Int,_ stable:Int,_ secondsLeft:Double)->Bool {
        probes<2 || secondsLeft>0 || stable==1
    }

    private static func scrollDown(target:CGRect?,clip:CGRect,later:Bool)->Bool {
        if let frame=target,!frame.isEmpty,!frame.isNull {return frame.midY < clip.midY}
        return later
    }

    @MainActor @discardableResult private func ready(_ app:XCUIApplication,_ key:String,
                                                      list:String?=nil,site:Int=#line)->XCUIElement {
        var attempts=0
        if let list,!visible(app,key) {
            let box=list=="@form" ? app.collectionViews.firstMatch : find(app,list).firstMatch
            guard box.waitForExistence(timeout:8) else {
                XCTFail("VX2 box \(site) \(vxRow) \(vxVisit) \(vxPhase)")
                return find(app,key).firstMatch
            }
            for _ in 0..<12 {
                if visible(app,key) {break}
                let clip=box.frame.intersection(app.frame)
                guard !clip.isEmpty,clip.height>=80 else {break}
                let node=find(app,key).firstMatch
                let rect=node.exists ? node.frame:nil
                var later=false
                if key=="settings-voices" && (rect == nil || rect?.isEmpty == true) {
                    let ids=["form-配音","form-背景音乐","form-音效","cloud-sync-now"]
                    let rows=box.descendants(matching:.any).matching(NSPredicate(format:"identifier IN %@",ids as NSArray))
                    later=rows.allElementsBoundByIndex.contains {
                        guard let r=try? $0.snapshot().frame else {return false}
                        return !r.isEmpty && clip.intersects(r)
                    }
                }
                let down=Self.scrollDown(target:rect,clip:clip,later:later)
                let origin=box.coordinate(withNormalizedOffset:.zero)
                let bounds=box.frame
                let x=clip.midX-bounds.minX
                let distance=min(CGFloat(140),clip.height*0.24)
                let y=clip.midY-bounds.minY
                let dy=down ? distance : -distance
                let a=origin.withOffset(CGVector(dx:x,dy:y-dy))
                let b=origin.withOffset(CGVector(dx:x,dy:y+dy))
                a.press(forDuration:0.08,thenDragTo:b,withVelocity:.slow,thenHoldForDuration:0.14)
                attempts+=1
            }
        }
        let end=ProcessInfo.processInfo.systemUptime+(key=="start" ? 30.0:10.0)
        var stable=0,probes=0,why=0,matches=0,elapsed=0
        repeat {
            let start=ProcessInfo.processInfo.systemUptime
            let observation=sample(app,key)
            elapsed=Int((ProcessInfo.processInfo.systemUptime-start)*1000)
            probes+=1
            why=observation.1
            matches=observation.2
            stable=observation.0 == nil ? 0:stable+1
            if let element=observation.0,stable>=2 {return element}
            RunLoop.current.run(until:Date(timeIntervalSinceNow:0.1))
        } while Self.again(probes,stable,end-ProcessInfo.processInfo.systemUptime)
        XCTFail("VX2 \(site) \(vxRow) \(vxVisit) \(vxPhase) \(why) \(matches) \(probes) \(stable) \(attempts) \(elapsed)")
        return find(app,key).firstMatch
    }

    @MainActor private func mark(_ row:Int,_ visit:Int,_ phase:Int) {
        vxRow=row;vxVisit=visit;vxPhase=phase
        let stamp="VX1:\(row):\(visit):\(phase)"
        XCTContext.runActivity(named:stamp){_ in print(stamp)}
    }

    @MainActor private func act(_ row:Int,_ visit:Int,_ operation:()->Void,_ post:()->Void) {
        mark(row,visit,1)
        operation()
        mark(row,visit,2)
        post()
        mark(row,visit,3)
    }

    @MainActor private func voiceList(_ app:XCUIApplication,_ row:Int,_ visit:Int) {
        let key=row==378 ? "menu-voices":"settings-voices"
        let origin=ready(app,key,list:row==378 ? "generic-menu-list":"@form")
        act(row,visit,{ origin.tap() }) {
            self.ready(app,"@actor",list:"@form")
            self.ready(app,"sheet-back")
            XCTAssertFalse(self.visible(app,key))
        }
    }

    @MainActor private func inspectAndReturn(_ app:XCUIApplication,_ visit:Int) {
        ready(app,"@actor",list:"@form").tap()
        ready(app,"inspector-gain")
        // A named index with an absent take is not a sound fixture.
        let stop=find(app,"inspector-stop").firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout:6))
        XCTAssertFalse(stop.isEnabled)
        let back=ready(app,"sheet-back")
        act(386,visit,{ back.tap() }) {
            self.ready(app,"@actor",list:"@form")
            self.ready(app,"sheet-back")
            XCTAssertFalse(self.find(app,"inspector-gain").firstMatch.exists)
        }
    }

    @MainActor private func leaveList(_ app:XCUIApplication,_ visit:Int, fromMenu:Bool) {
        ready(app,"@actor",list:"@form")
        let back=ready(app,"sheet-back")
        act(385,visit,{ back.tap() }) {
            self.ready(app,fromMenu ? "menu-voices":"settings-voices",list:fromMenu ? "generic-menu-list":"@form")
            XCTAssertFalse(self.visible(app,"@actor"))
        }
    }

    @MainActor func testMenuRolePath() {
        runApp(["-UITestDemo"]) {app in
            for n in 1...2 {
                self.ready(app,"reader-menu").tap()
                self.voiceList(app,378,n)
                self.inspectAndReturn(app,n)
                self.leaveList(app,n,fromMenu:true)
                self.ready(app,"panel-done").tap()
                self.ready(app,"reader-menu")
                XCTAssertFalse(self.visible(app,"menu-voices"))
            }
        }
    }

    @MainActor func testSettingsRolePath() {
        runApp(["-UITestDemoHome"]) {app in
            self.ready(app,"start")
            self.ready(app,"title-settings").tap()
            for n in 1...2 {
                self.voiceList(app,379,n)
                self.inspectAndReturn(app,n)
                self.leaveList(app,n,fromMenu:false)
                self.ready(app,"panel-done")
                XCTAssertFalse(self.visible(app,"sheet-back"))
            }
            self.ready(app,"panel-done").tap()
            self.ready(app,"start").tap()
            self.ready(app,"reader-menu").tap()
            self.ready(app,"menu-settings",list:"generic-menu-list").tap()
            for n in 3...4 {
                self.voiceList(app,379,n)
                self.leaveList(app,n,fromMenu:false)
                self.ready(app,"sheet-back")
            }
            self.ready(app,"sheet-back").tap()
            self.ready(app,"menu-settings",list:"generic-menu-list")
            self.ready(app,"panel-done").tap()
            self.ready(app,"reader-menu")
        }
    }

    @MainActor func testPadSquareVoiceRoot() {
        runApp(["-UITestDemo","-VXSquare"]) {app in
            XCTAssertTrue(app.frame.width>=540 && app.frame.height>=520)
            for n in 1...2 {
                self.ready(app,"reader-menu")
                self.ready(app,"@voices").tap()
                self.ready(app,"@actor",list:"@form")
                XCTAssertFalse(self.visible(app,"sheet-back"))
                let done=self.ready(app,"panel-done")
                self.act(391,n,{done.tap()}) {
                    self.ready(app,"@voices")
                    self.ready(app,"reader-menu")
                    XCTAssertFalse(self.visible(app,"@actor"))
                }
            }
        }
    }

    @MainActor func testStorageScrollOnly() {
        for n in 1...2 {
            runApp(["-ClassicDemo","-R8Views","-R8NeutralStorage"]) {app in
                XCTAssertTrue(self.find(app,"storage-neutral8").firstMatch.waitForExistence(timeout:15))
                let list=self.find(app,"storage-options").firstMatch
                XCTAssertTrue(list.waitForExistence(timeout:8))
                let apply=self.find(app,"storage-confirm").firstMatch
                XCTAssertTrue(apply.exists && !apply.isEnabled)
                self.ready(app,"storage-caches")
                XCTAssertFalse(self.find(app,"storage-saves").firstMatch.exists)
                XCTAssertFalse(self.find(app,"storage-models").firstMatch.exists)
                let last="storage-work-vx23"
                XCTAssertFalse(self.visible(app,last))
                self.act(860,n,{
                    for _ in 0..<16 {
                        list.swipeUp()
                        XCTAssertTrue(apply.exists && !apply.isEnabled)
                        if self.visible(app,last) {break}
                    }
                }) {
                    self.ready(app,last)
                    XCTAssertFalse(self.visible(app,"storage-caches"))
                    XCTAssertTrue(apply.exists && !apply.isEnabled)
                }
                self.ready(app,"storage-cancel").tap()
                self.ready(app,"chapters")
                XCTAssertFalse(list.exists)
            }
        }
    }
}
#endif
