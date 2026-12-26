#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

final class IndependentReach9: XCTestCase {
    @MainActor private func item(_ id:String, _ app:XCUIApplication) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func check(_ name:String, _ seconds:TimeInterval = 8, _ predicate:@MainActor ()->Bool) {
        let deadline=Date().addingTimeInterval(seconds)
        while Date()<deadline {
            if predicate() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        }
        XCTFail("Readiness/transition failed \(name)")
    }
    @MainActor @discardableResult
    private func ready(_ id:String, _ app:XCUIApplication)->XCUIElement {
        let e=item(id,app)
        check(id) { e.exists && e.isHittable && e.isEnabled }
        return e
    }
    @MainActor private func gone(_ id:String,_ app:XCUIApplication) {
        check(id) { !self.item(id,app).exists }
    }
    @MainActor private func openControl(_ id:String,_ app:XCUIApplication,_ scroll:String) {
        let e=item(id,app)
        if !scroll.isEmpty {
            let parent=app.scrollViews.containing(.any,identifier:id).firstMatch
            let list=scroll=="@first" ? (parent.exists ? parent:app.scrollViews.firstMatch) : item(scroll,app)
            for _ in 0..<5 {
                if e.exists && e.isHittable { break }
                if !list.waitForExistence(timeout:1) { break }
                if e.exists && e.frame.midY < list.frame.midY { list.swipeDown() }
                else { list.swipeUp() }
            }
        }
        ready(id,app).tap()
    }
    @MainActor private func start(_ flags:[String])->XCUIApplication {
        let app=XCUIApplication()
        app.launchArguments=flags+["-SpeechLocalMandarin","NO","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:25))
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout:12))
        var accepted:CGRect?
        let until=Date().addingTimeInterval(30)
        var stable=false
        repeat {
            let window=app.windows.firstMatch
            let start=item("start",app)
            if app.state == .runningForeground && window.exists && window.frame.width>window.frame.height &&
                start.exists && start.isHittable && start.isEnabled && !start.frame.isEmpty {
                if start.frame == accepted { stable=true; break }
                accepted=start.frame
            } else { accepted=nil }
            RunLoop.current.run(until:Date().addingTimeInterval(0.14))
        } while Date()<until
        XCTAssertTrue(stable,"title stalled")
        return app
    }

    @MainActor func testR9PortraitSlotsAndVariantDoNotBleed() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.01.01 chapters
        openControl("chapters",app,"")
        ready("album",app)
        // reach9.01.02 show-cast
        openControl("show-cast",app,"")
        ready("portrait-export",app)
        let actor=ready("actor-list",app).label
        let original=ready("pose-list",app).label
        let f0=ready("face-list",app).label
        let variant=try XCTUnwrap(ready("portrait-variant-accessory",app).value as? String)
        // reach9.01.03 portrait-variant-accessory
        openControl("portrait-variant-accessory",app,"@first")
        ready("portrait-close",app)
        check("variant on") { self.item("pose-list",app).label != original }
        XCTAssertNotEqual(item("portrait-variant-accessory",app).value as? String,variant)
        XCTAssertEqual(item("face-list",app).label,f0)
        // reach9.01.04 portrait-variant-accessory
        openControl("portrait-variant-accessory",app,"@first")
        ready("portrait-close",app)
        check("variant off") { self.item("pose-list",app).label == original }
        XCTAssertEqual(item("portrait-variant-accessory",app).value as? String,variant)
        // reach9.01.05 pose-next
        openControl("pose-next",app,"@first")
        ready("portrait-close",app)
        gone("portrait-variant-accessory",app)
        let nextPose=item("pose-list",app).label
        XCTAssertNotEqual(original,nextPose)
        // reach9.01.06 pose-previous
        openControl("pose-previous",app,"@first")
        ready("portrait-variant-accessory",app)
        XCTAssertEqual(item("pose-list",app).label,original)
        // reach9.01.07 pose-list
        openControl("pose-list",app,"@first")
        ready("pose-item-1",app)
        // reach9.01.08 pose-item-1
        openControl("pose-item-1",app,"")
        ready("pose-list",app)
        gone("pose-item-1",app)
        XCTAssertEqual(item("pose-list",app).label,nextPose)
        // reach9.01.09 portrait-position-0
        openControl("portrait-position-0",app,"@first")
        ready("actor-next",app)
        gone("pose-list",app)
        // reach9.01.10 actor-next
        openControl("actor-next",app,"@first")
        ready("pose-list",app)
        XCTAssertEqual(item("actor-list",app).label,actor)
        // reach9.01.11 actor-list
        openControl("actor-list",app,"@first")
        ready("actor-item-1",app)
        // reach9.01.12 actor-item-1
        openControl("actor-item-1",app,"")
        ready("actor-list",app)
        gone("actor-item-1",app)
        let left=ready("actor-list",app).label
        XCTAssertNotEqual(actor,left)
        // reach9.01.13 portrait-position-1
        openControl("portrait-position-1",app,"@first")
        ready("pose-list",app)
        XCTAssertEqual(item("actor-list",app).label,actor)
        XCTAssertEqual(item("pose-list",app).label,nextPose)
        // reach9.01.14 face-next
        openControl("face-next",app,"@first")
        ready("face-list",app)
        check("next face") { self.item("face-list",app).label != f0 }
        let f1=item("face-list",app).label
        // reach9.01.15 face-previous
        openControl("face-previous",app,"@first")
        ready("face-list",app)
        XCTAssertEqual(item("face-list",app).label,f0)
        // reach9.01.16 face-list
        openControl("face-list",app,"@first")
        ready("face-item-1",app)
        // reach9.01.17 face-item-1
        openControl("face-item-1",app,"")
        ready("face-list",app)
        gone("face-item-1",app)
        XCTAssertEqual(item("face-list",app).label,f1)
        XCTAssertEqual(item("pose-list",app).label,nextPose)
        // reach9.01.18 portrait-position-2
        openControl("portrait-position-2",app,"@first")
        ready("actor-next",app)
        gone("pose-list",app)
        // reach9.01.19 portrait-position-0
        openControl("portrait-position-0",app,"@first")
        ready("portrait-export",app)
        XCTAssertEqual(item("actor-list",app).label,left)
        // reach9.01.20 portrait-hide
        openControl("portrait-hide",app,"@first")
        ready("portrait-stage",app)
        gone("portrait-close",app)
        gone("portrait-order",app)
        // reach9.01.21 portrait-stage
        openControl("portrait-stage",app,"")
        ready("portrait-close",app)
        XCTAssertEqual(item("actor-list",app).label,left)
        // reach9.01.22 portrait-close
        openControl("portrait-close",app,"@first")
        ready("show-cast",app)
        gone("portrait-stage",app)
        // reach9.01.23 panel-done
        openControl("panel-done",app,"")
        ready("chapters",app)
    }
    @MainActor func testR9AlbumInputThenDetailSetAndRestore() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.02.01 chapters
        openControl("chapters",app,"")
        ready("album",app)
        // reach9.02.02 album
        openControl("album",app,"")
        ready("catalogue-tab",app)
        // reach9.02.03 catalogue-tab
        openControl("catalogue-tab",app,"")
        ready("gallery-item-0",app)
        // reach9.02.04 gallery-count
        openControl("gallery-count",app,"")
        ready("gallery-jump-field",app)
        gone("gallery-viewer",app)
        // reach9.02.05 gallery-jump-cancel
        openControl("gallery-jump-cancel",app,"")
        ready("gallery-item-0",app)
        gone("gallery-jump-field",app)
        // reach9.02.06 gallery-item-0
        openControl("gallery-item-0",app,"")
        ready("gallery-export",app)
        let first=ready("gallery-index",app).label
        // reach9.02.07 gallery-next
        openControl("gallery-next",app,"")
        ready("gallery-export",app)
        check("detail") { self.item("gallery-index",app).label != first }
        let detail=item("gallery-index",app).label
        // reach9.02.08 gallery-viewer
        openControl("gallery-viewer",app,"")
        ready("gallery-viewer",app)
        gone("gallery-index",app)
        gone("gallery-export",app)
        gone("gallery-close",app)
        // reach9.02.09 gallery-viewer
        openControl("gallery-viewer",app,"")
        ready("gallery-index",app)
        XCTAssertEqual(item("gallery-index",app).label,detail)
        // reach9.02.10 gallery-next-set
        openControl("gallery-next-set",app,"")
        ready("gallery-export",app)
        check("second set") { self.item("gallery-index",app).label == "2 / 2" }
        // reach9.02.11 gallery-prev-set
        openControl("gallery-prev-set",app,"")
        ready("gallery-export",app)
        check("first again") { self.item("gallery-index",app).label == first }
        // reach9.02.12 gallery-close
        openControl("gallery-close",app,"")
        ready("gallery-item-0",app)
        gone("gallery-viewer",app)
        // reach9.02.13 panel-done
        openControl("panel-done",app,"")
        ready("album",app)
        // reach9.02.14 panel-done
        openControl("panel-done",app,"")
        ready("chapters",app)
    }
    @MainActor func testR9CreditStopsAtEdgesAcrossReentry() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.03.01 chapters
        openControl("chapters",app,"")
        ready("album",app)
        // reach9.03.02 staff
        openControl("staff",app,"")
        ready("credit-page",app)
        check("last",15) { self.item("credit-page",app).label == "2 / 2" && !self.item("credit-next",app).isEnabled }
        // reach9.03.03 credit-play
        openControl("credit-play",app,"")
        ready("credit-page",app)
        check("start again",3) { self.item("credit-page",app).label == "1 / 2" && !self.item("credit-prev",app).isEnabled }
        // reach9.03.04 credit-play
        openControl("credit-play",app,"")
        ready("credit-next",app)
        XCTAssertEqual(item("credit-page",app).label,"1 / 2")
        // reach9.03.05 credit-next
        openControl("credit-next",app,"")
        ready("credit-prev",app)
        check("last stop") { !self.item("credit-next",app).isEnabled && self.item("credit-page",app).label == "2 / 2" }
        // reach9.03.06 credit-prev
        openControl("credit-prev",app,"")
        ready("credit-next",app)
        XCTAssertFalse(item("credit-prev",app).isEnabled)
        ready("credit-original-export",app)
        // reach9.03.07 panel-done
        openControl("panel-done",app,"")
        ready("staff",app)
        gone("credit-page",app)
        // reach9.03.08 panel-done
        openControl("panel-done",app,"")
        ready("chapters",app)
    }
    @MainActor func testR9ClassicReadOnlySlotsAndMutuallyExclusiveModes() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.04.01 load
        openControl("load",app,"")
        ready("pick-page",app)
        gone("switch-slots",app)
        let first=ready("pick-page",app).label
        // reach9.04.02 next-page
        openControl("next-page",app,"")
        ready("previous-page",app)
        check("second") { self.item("pick-page",app).label != first }
        let second=item("pick-page",app).label
        // reach9.04.03 rename-mode
        openControl("rename-mode",app,"")
        ready("delete-mode",app)
        let rename=ready("rename-mode",app).label
        let eraseInitial=ready("delete-mode",app).label
        // reach9.04.04 delete-mode
        openControl("delete-mode",app,"")
        ready("rename-mode",app)
        check("mode interlock") { self.item("rename-mode",app).label != rename && self.item("delete-mode",app).label != eraseInitial }
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.04.05 delete-mode
        openControl("delete-mode",app,"")
        ready("next-page",app)
        check("safe") { self.item("delete-mode",app).label == eraseInitial }
        // reach9.04.06 page-note
        openControl("page-note",app,"")
        ready("page-note-field",app)
        ready("file-edit-cancel",app)
        // reach9.04.07 file-edit-cancel
        openControl("file-edit-cancel",app,"")
        ready("pick-page",app)
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.04.08 pick-page
        openControl("pick-page",app,"")
        ready("type-page",app)
        // reach9.04.09 type-page
        openControl("type-page",app,"")
        ready("page-jump-field",app)
        // reach9.04.10 file-edit-cancel
        openControl("file-edit-cancel",app,"")
        ready("previous-page",app)
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.04.11 previous-page
        openControl("previous-page",app,"")
        ready("pick-page",app)
        check("first") { self.item("pick-page",app).label == first && !self.item("previous-page",app).isEnabled }
        // reach9.04.12 panel-done
        openControl("panel-done",app,"")
        ready("start",app)
        gone("confirm",app)
        // reach9.04.13 manage
        openControl("manage",app,"")
        ready("panel-done",app)
        XCTAssertTrue(item("read-settings",app).waitForExistence(timeout:5))
        XCTAssertFalse(item("read-settings",app).isEnabled)
        // reach9.04.14 panel-done
        openControl("panel-done",app,"")
        ready("manage",app)
        gone("read-settings",app)
        gone("album",app)
    }
    @MainActor func testR9MenuChildReturnsAndIndependentPageMode() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.05.01 start
        openControl("start",app,"")
        ready("next-line",app)
        let line=ready("next-line",app).label
        // reach9.05.02 reader-menu
        openControl("reader-menu",app,"")
        ready("menu-tab-1",app)
        // reach9.05.03 menu-tab-1
        openControl("menu-tab-1",app,"")
        ready("menu-tab-1",app)
        check("selected") { self.item("menu-tab-1",app).isSelected }
        // reach9.05.04 menu-saves
        openControl("menu-saves",app,"menu-actions")
        ready("switch-slots",app)
        let initial=ready("switch-slots",app).label
        let page=ready("pick-page",app).label
        // reach9.05.05 switch-slots
        openControl("switch-slots",app,"")
        ready("pick-page",app)
        check("switch") { self.item("switch-slots",app).label != initial }
        XCTAssertEqual(item("pick-page",app).label,page)
        gone("confirm",app)
        // reach9.05.06 switch-slots
        openControl("switch-slots",app,"")
        ready("pick-page",app)
        check("switch back") { self.item("switch-slots",app).label == initial }
        gone("slot-comment-field",app)
        // reach9.05.07 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-1",app)
        XCTAssertTrue(item("menu-tab-1",app).isSelected)
        // reach9.05.08 menu-load
        openControl("menu-load",app,"menu-actions")
        ready("switch-slots",app)
        XCTAssertNotEqual(item("switch-slots",app).label,initial)
        // reach9.05.09 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-1",app)
        // reach9.05.10 menu-gallery
        openControl("menu-gallery",app,"menu-actions")
        ready("gallery-count",app)
        gone("gallery-viewer",app)
        // reach9.05.11 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-1",app)
        XCTAssertTrue(item("menu-tab-1",app).isSelected)
        // reach9.05.12 menu-music
        openControl("menu-music",app,"menu-actions")
        ready("music-volume",app)
        ready("panel-done",app)
        // reach9.05.13 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-1",app)
        XCTAssertTrue(item("menu-tab-1",app).isSelected)
        // reach9.05.14 menu-tab-3
        openControl("menu-tab-3",app,"")
        ready("menu-tab-3",app)
        check("selected") { self.item("menu-tab-3",app).isSelected }
        // reach9.05.15 menu-chronicle
        openControl("menu-chronicle",app,"menu-actions")
        ready("album",app)
        // reach9.05.16 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-3",app)
        XCTAssertTrue(item("menu-tab-3",app).isSelected)
        // reach9.05.17 menu-speakers
        openControl("menu-speakers",app,"menu-actions")
        ready("settings-tab-3",app)
        XCTAssertTrue(item("settings-tab-3",app).isSelected)
        // reach9.05.18 panel-done
        openControl("panel-done",app,"")
        ready("menu-tab-3",app)
        // reach9.05.19 menu-tab-0
        openControl("menu-tab-0",app,"")
        ready("menu-tab-0",app)
        check("selected") { self.item("menu-tab-0",app).isSelected }
        // reach9.05.20 panel-done
        openControl("panel-done",app,"menu-actions")
        ready("next-line",app)
        XCTAssertEqual(item("next-line",app).label,line)
    }
    @MainActor func testR9GenericTitleSlotPagerWithoutSave() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-UITestDemoHome"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.06.01 title-saves
        openControl("title-saves",app,"")
        ready("next-page",app)
        let first=ready("pick-page",app).label
        XCTAssertFalse(item("previous-page",app).isEnabled)
        // reach9.06.02 next-page
        openControl("next-page",app,"")
        ready("previous-page",app)
        check("page") { self.item("pick-page",app).label != first }
        let second=ready("pick-page",app).label
        // reach9.06.03 pick-page
        openControl("pick-page",app,"")
        ready("type-page",app)
        // reach9.06.04 type-page
        openControl("type-page",app,"")
        ready("page-jump-field",app)
        ready("file-edit-cancel",app)
        // reach9.06.05 file-edit-cancel
        openControl("file-edit-cancel",app,"")
        ready("pick-page",app)
        XCTAssertEqual(item("pick-page",app).label,second)
        // reach9.06.06 previous-page
        openControl("previous-page",app,"")
        ready("next-page",app)
        check("first") { self.item("pick-page",app).label == first && !self.item("previous-page",app).isEnabled }
        // reach9.06.07 panel-done
        openControl("panel-done",app,"")
        ready("title-saves",app)
        gone("pick-page",app)
    }
    @MainActor func testR9DialogueAcrossMenuAndDock() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-ClassicDemo", "-R8Views"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.07.01 start
        openControl("start",app,"")
        ready("next-line",app)
        let line=ready("next-line",app).label
        let original=ready("toggle-dialogue",app).label
        // reach9.07.02 toggle-dialogue
        openControl("toggle-dialogue",app,"")
        ready("reader-menu",app)
        check("dialogue hidden") { self.item("toggle-dialogue",app).label != original }
        XCTAssertEqual(item("next-line",app).label,line)
        // reach9.07.03 reader-menu
        openControl("reader-menu",app,"")
        ready("menu-tab-1",app)
        // reach9.07.04 menu-tab-3
        openControl("menu-tab-3",app,"")
        ready("menu-tab-3",app)
        check("selected") { self.item("menu-tab-3",app).isSelected }
        // reach9.07.05 menu-dialogue
        openControl("menu-dialogue",app,"menu-actions")
        ready("toggle-dialogue",app)
        check("dialogue shown") { self.item("toggle-dialogue",app).label == original }
        XCTAssertEqual(item("next-line",app).label,line)
        // reach9.07.06 reader-menu
        openControl("reader-menu",app,"")
        ready("menu-tab-1",app)
        // reach9.07.07 menu-tab-2
        openControl("menu-tab-2",app,"")
        ready("menu-tab-2",app)
        check("selected") { self.item("menu-tab-2",app).isSelected }
        let oldRate=ready("menu-rate",app).label
        // reach9.07.08 menu-rate
        openControl("menu-rate",app,"menu-actions")
        ready("menu-tab-2",app)
        check("rate") { self.item("menu-rate",app).label != oldRate }
        // reach9.07.09 panel-done
        openControl("panel-done",app,"menu-actions")
        ready("next-line",app)
        XCTAssertEqual(item("next-line",app).label,line)
    }
    @MainActor func testR9VoiceHistoryTextAndReplayShareSelection() throws {
        continueAfterFailure=false
        let old=XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        let app=start(["-SessionCheck", "-VoiceProof", "-BadVoice", "-LaunchVoiceProof", "-NeutralHistory9"])
        defer { app.terminate(); if old.isPortrait || old.isLandscape { XCUIDevice.shared.orientation=old } }
        // reach9.08.01 start
        openControl("start",app,"")
        ready("next-line",app)
        let line=ready("next-line",app).label
        // reach9.08.02 replay
        openControl("replay",app,"")
        ready("playback-rate",app)
        XCTAssertEqual(item("next-line",app).label,line)
        // reach9.08.03 next-line
        openControl("next-line",app,"")
        ready("history",app)
        check("changed") { self.item("next-line",app).label != line }
        let second=item("next-line",app).label
        // reach9.08.04 history
        openControl("history",app,"")
        ready("history-replay-current",app)
        ready("history-line-0",app)
        // reach9.08.05 history-line-current
        openControl("history-line-current",app,"")
        ready("history-replay-current",app)
        check("bad text") { self.item("history-feedback",app).exists && self.item("history-feedback",app).label.contains("没有") }
        let bad=item("history-feedback",app).value as? String
        // reach9.08.06 history-replay-0
        openControl("history-replay-0",app,"")
        ready("history-line-0",app)
        check("good button") { let f=self.item("history-feedback",app); return (f.value as? String) != bad && (f.value as? String)?.contains("ja-t0@") == true }
        // reach9.08.07 history-replay-current
        openControl("history-replay-current",app,"")
        ready("history-line-current",app)
        check("bad button") { self.item("history-feedback",app).label.contains("没有") }
        let absent=item("history-feedback",app).value as? String
        // reach9.08.08 history-line-0
        openControl("history-line-0",app,"")
        ready("history-replay-0",app)
        check("good text") { let f=self.item("history-feedback",app); return (f.value as? String) != absent && (f.value as? String)?.contains("ja-t0@") == true }
        // reach9.08.09 panel-done
        openControl("panel-done",app,"")
        ready("next-line",app)
        XCTAssertEqual(item("next-line",app).label,second)
    }
}
#endif
