#if os(iOS) && targetEnvironment(simulator)
import Foundation
import UIKit
import XCTest

final class IndependentControls9: XCTestCase {
    @MainActor private func fixture(_ flags:[String], _ run:@MainActor (XCUIApplication)->Void) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let prior = XCUIDevice.shared.orientation
        defer {
            app.terminate()
            if prior.isPortrait || prior.isLandscape { XCUIDevice.shared.orientation = prior }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launchArguments = flags + ["-SpeechLocalMandarin","NO","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:25))
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout:12))
        var accepted:CGRect?
        let until=Date().addingTimeInterval(30)
        var stable=false
        repeat {
            let window=app.windows.firstMatch
            let start=node(app,"start")
            if app.state == .runningForeground && window.exists && window.frame.width>window.frame.height &&
                start.exists && start.isHittable && start.isEnabled && !start.frame.isEmpty {
                if start.frame == accepted { stable=true; break }
                accepted=start.frame
            } else { accepted=nil }
            RunLoop.current.run(until:Date().addingTimeInterval(0.14))
        } while Date()<until
        XCTAssertTrue(stable,"title stalled")
        XCTAssertTrue(node(app,"start").waitForExistence(timeout:30))
        XCTAssertGreaterThan(app.frame.width,app.frame.height)
        run(app)
    }
    @MainActor private func poll(_ reason:String,_ predicate:@MainActor ()->Bool) {
        let end = ProcessInfo.processInfo.systemUptime + 10
        repeat {
            if predicate() { return }
            RunLoop.current.run(until:Date().addingTimeInterval(0.08))
        } while ProcessInfo.processInfo.systemUptime < end
        XCTFail(reason)
    }
    @MainActor private func node(_ a:XCUIApplication,_ id:String)->XCUIElement {
        a.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    @MainActor private func control(_ a:XCUIApplication,_ id:String,_ box:String="")->XCUIElement {
        let e = node(a,id)
        if !box.isEmpty {
            let zone:XCUIElement
            switch box {
            case "@form": zone = a.collectionViews.firstMatch
            case "@scroll": zone = a.scrollViews.firstMatch
            default: zone = node(a,box)
            }
            XCTAssertTrue(zone.waitForExistence(timeout:8))
            for i in 0..<20 {
                if e.exists && e.isHittable && zone.frame.insetBy(dx:-2,dy:-2).contains(e.frame) { break }
                if e.exists { if e.frame.midY < zone.frame.midY { zone.swipeDown() } else { zone.swipeUp() } }
                else if i < 10 { zone.swipeUp() } else { zone.swipeDown() }
            }
            XCTAssertTrue(e.exists && zone.frame.insetBy(dx:-2,dy:-2).contains(e.frame),id)
        }
        poll(id) { e.exists && e.isHittable && e.isEnabled && !e.frame.isEmpty }
        XCTAssertEqual(a.descendants(matching:.any).matching(identifier:id).count,1,id)
        return e
    }
    @MainActor private func tap(_ a:XCUIApplication,_ id:String,_ box:String="") {
        control(a,id,box).tap()
    }
    @MainActor private func show(_ a:XCUIApplication,_ id:String) {
        XCTAssertTrue(node(a,id).waitForExistence(timeout:9),id)
    }
    @MainActor private func gone(_ a:XCUIApplication,_ id:String) {
        poll(id) { !self.node(a,id).exists }
    }
    @MainActor private func selected(_ a:XCUIApplication,_ id:String,_ state:Bool,_ box:String="") {
        let e = control(a,id,box)
        poll(id) { e.exists && e.isSelected == state }
    }
    @MainActor private func choose(_ a:XCUIApplication,_ id:String,_ area:String) {
        tap(a,id,area)
        selected(a,id,true)
    }
    @MainActor private func invert(_ a:XCUIApplication,_ id:String,_ box:String) {
        let e = control(a,id,box)
        let before = e.isSelected
        let label = e.value as? String
        XCTAssertFalse((label ?? "").isEmpty)
        e.tap()
        poll(id) { e.exists && e.isSelected != before && !(e.value as? String ?? "").isEmpty && (e.value as? String) != label }
    }
    @MainActor private func value(_ a:XCUIApplication,_ id:String,_ text:String) {
        poll(id) {
            let e = self.node(a,id)
            guard e.exists else { return false }
            let raw = (e.value as? String) ?? e.label
            return raw.filter { !$0.isWhitespace }.replacingOccurrences(of:"％",with:"%") == text.filter { !$0.isWhitespace }
        }
    }
    @MainActor private func sweep(_ a:XCUIApplication,_ id:String,_ area:String) {
        let slider = control(a,id,area)
        XCTAssertEqual(slider.elementType,.slider)
        slider.adjust(toNormalizedSliderPosition:0.23)
        poll(id) { !(slider.value as? String ?? "").isEmpty }
        let low = slider.value as? String
        slider.adjust(toNormalizedSliderPosition:0.62)
        poll(id) { slider.exists && !(slider.value as? String ?? "").isEmpty && slider.value as? String != low }
        guard let lo = low, let hi = slider.value as? String else { XCTFail(id); return }
        let numbers = [lo,hi].compactMap { Int($0.filter { $0.isNumber }) }
        XCTAssertEqual(numbers.count,2,id)
        if numbers.count == 2 {
            if lo.contains("毫秒") { XCTAssertGreaterThan(numbers[0],numbers[1],id) }
            else { XCTAssertLessThan(numbers[0],numbers[1],id) }
        }
    }
    @MainActor private func segment(_ a:XCUIApplication,_ name:String) {
        let picker = node(a,"language-selector")
        XCTAssertTrue(picker.waitForExistence(timeout:8))
        let choice = picker.buttons[name]
        XCTAssertTrue(choice.waitForExistence(timeout:6))
        XCTAssertTrue(choice.isHittable && choice.isEnabled)
        choice.tap()
        poll("language") { choice.isSelected }
    }
    @MainActor private func enter(_ a:XCUIApplication,_ id:String,_ input:String) {
        let field = control(a,id)
        field.tap()
        XCTAssertTrue(a.keyboards.firstMatch.waitForExistence(timeout:7))
        field.typeText(input)
        poll("draft") { (field.value as? String) == input }
        field.typeText("\n")
        poll("native submit") { !a.keyboards.firstMatch.exists && (field.value as? String) == input }
    }
    @MainActor private func launchAgain(_ app:XCUIApplication) {
        XCUIDevice.shared.press(.home)
        poll("background") { app.state == .runningBackground || app.state == .runningBackgroundSuspended }
        app.terminate()
        XCTAssertEqual(app.state,.notRunning)
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:25))
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout:12))
        var accepted:CGRect?
        let until=Date().addingTimeInterval(30)
        var stable=false
        repeat {
            let window=app.windows.firstMatch
            let start=node(app,"start")
            if app.state == .runningForeground && window.exists && window.frame.width>window.frame.height &&
                start.exists && start.isHittable && start.isEnabled && !start.frame.isEmpty {
                if start.frame == accepted { stable=true; break }
                accepted=start.frame
            } else { accepted=nil }
            RunLoop.current.run(until:Date().addingTimeInterval(0.14))
        } while Date()<until
        XCTAssertTrue(stable,"title stalled")
        XCTAssertTrue(node(app,"start").waitForExistence(timeout:30))
    }
    @MainActor private func demoSpeaker(_ a:XCUIApplication)->XCUIElement {
        let found = a.buttons.matching(NSPredicate(format:"label CONTAINS %@", "守钟人"))
        poll("single demo role") { found.count == 1 && found.firstMatch.isHittable }
        return found.firstMatch
    }
    @MainActor private func speaker(_ a:XCUIApplication) {
        demoSpeaker(a).tap()
        show(a,"inspector-gain")
    }
    @MainActor private func replaceDraft(_ a:XCUIApplication) {
        let f = control(a,"chapter-search")
        f.tap()
        XCTAssertTrue(a.keyboards.firstMatch.waitForExistence(timeout:7))
        f.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:11))
        f.typeText("signal76\n")
        poll("replaced draft") { (f.value as? String)=="signal76" && !a.keyboards.firstMatch.exists }
        gone(a,"chapter-search-empty")
        show(a,"chapter-scenes-demo-c")
    }


    @MainActor func testConfirmationMatrixAcrossReopenAndPromptCancellation() {
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-6","")
            tap(a,"confirm-none","confirmation-controls"); value(a,"confirm-none","已选")
            selected(a,"confirm-option-general",false,"confirmation-controls")
            invert(a,"confirm-option-general","confirmation-controls")
            selected(a,"confirm-option-general",true,"confirmation-controls")
            selected(a,"confirm-option-rewind",false,"confirmation-controls")
            invert(a,"confirm-option-rewind","confirmation-controls")
            selected(a,"confirm-option-rewind",true,"confirmation-controls")
            selected(a,"confirm-option-cut",false,"confirmation-controls")
            invert(a,"confirm-option-cut","confirmation-controls")
            selected(a,"confirm-option-cut",true,"confirmation-controls")
            selected(a,"confirm-option-jump",false,"confirmation-controls")
            invert(a,"confirm-option-jump","confirmation-controls")
            selected(a,"confirm-option-jump",true,"confirmation-controls")
            selected(a,"confirm-option-warp",false,"confirmation-controls")
            invert(a,"confirm-option-warp","confirmation-controls")
            selected(a,"confirm-option-warp",true,"confirmation-controls")
            selected(a,"confirm-option-title",false,"confirmation-controls")
            invert(a,"confirm-option-title","confirmation-controls")
            selected(a,"confirm-option-title",true,"confirmation-controls")
            selected(a,"confirm-option-exit",false,"confirmation-controls")
            invert(a,"confirm-option-exit","confirmation-controls")
            selected(a,"confirm-option-exit",true,"confirmation-controls")
            selected(a,"confirm-option-memory",false,"confirmation-controls")
            invert(a,"confirm-option-memory","confirmation-controls")
            selected(a,"confirm-option-memory",true,"confirmation-controls")
            selected(a,"confirm-option-save",false,"confirmation-controls")
            invert(a,"confirm-option-save","confirmation-controls")
            selected(a,"confirm-option-save",true,"confirmation-controls")
            selected(a,"confirm-option-load",false,"confirmation-controls")
            invert(a,"confirm-option-load","confirmation-controls")
            selected(a,"confirm-option-load",true,"confirmation-controls")
            selected(a,"confirm-option-overwrite",false,"confirmation-controls")
            invert(a,"confirm-option-overwrite","confirmation-controls")
            selected(a,"confirm-option-overwrite",true,"confirmation-controls")
            selected(a,"confirm-option-delete",false,"confirmation-controls")
            invert(a,"confirm-option-delete","confirmation-controls")
            selected(a,"confirm-option-delete",true,"confirmation-controls")
            selected(a,"confirm-option-general",true,"confirmation-controls")
            tap(a,"confirm-none","confirmation-controls"); value(a,"confirm-none","已选")
            tap(a,"confirm-all","confirmation-controls"); value(a,"confirm-all","已选")
            tap(a,"panel-done","")
            show(a,"start")
            launchAgain(a)
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-6","")
            selected(a,"confirm-option-general",true,"confirmation-controls")
            selected(a,"confirm-option-rewind",true,"confirmation-controls")
            selected(a,"confirm-option-cut",true,"confirmation-controls")
            selected(a,"confirm-option-jump",true,"confirmation-controls")
            selected(a,"confirm-option-warp",true,"confirmation-controls")
            selected(a,"confirm-option-title",true,"confirmation-controls")
            selected(a,"confirm-option-exit",true,"confirmation-controls")
            selected(a,"confirm-option-memory",true,"confirmation-controls")
            selected(a,"confirm-option-save",true,"confirmation-controls")
            selected(a,"confirm-option-load",true,"confirmation-controls")
            selected(a,"confirm-option-overwrite",true,"confirmation-controls")
            selected(a,"confirm-option-delete",true,"confirmation-controls")
            invert(a,"confirm-option-general","confirmation-controls")
            tap(a,"settings-reset","")
            show(a,"cancel")
            tap(a,"cancel"); gone(a,"cancel")
            selected(a,"confirm-option-general",false,"confirmation-controls")
            tap(a,"settings-revert","")
            show(a,"cancel")
            tap(a,"cancel"); gone(a,"cancel")
            selected(a,"confirm-option-general",false,"confirmation-controls")
            invert(a,"confirm-option-general","confirmation-controls")
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testTouchOptionsRoundTripAcrossTabsAndReopen() {
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-2","")
            var initial = [String:Bool]()
            initial["setting-option-doubleTapAuto"] = control(a,"setting-option-doubleTapAuto","touch-controls").isSelected
            invert(a,"setting-option-doubleTapAuto","touch-controls")
            initial["setting-option-holdSkip"] = control(a,"setting-option-holdSkip","touch-controls").isSelected
            invert(a,"setting-option-holdSkip","touch-controls")
            initial["setting-option-onlyRead"] = control(a,"setting-option-onlyRead","touch-controls").isSelected
            invert(a,"setting-option-onlyRead","touch-controls")
            initial["setting-option-haptics"] = control(a,"setting-option-haptics","touch-controls").isSelected
            invert(a,"setting-option-haptics","touch-controls")
            initial["setting-option-singleClick"] = control(a,"setting-option-singleClick","touch-controls").isSelected
            invert(a,"setting-option-singleClick","touch-controls")
            initial["setting-option-pinCommandBar"] = control(a,"setting-option-pinCommandBar","touch-controls").isSelected
            invert(a,"setting-option-pinCommandBar","touch-controls")
            initial["setting-option-highlightChoices"] = control(a,"setting-option-highlightChoices","touch-controls").isSelected
            invert(a,"setting-option-highlightChoices","touch-controls")
            choose(a,"settings-tab-3","")
            choose(a,"settings-tab-5","")
            choose(a,"settings-tab-0","")
            choose(a,"settings-tab-2","")
            tap(a,"panel-done","")
            show(a,"start")
            launchAgain(a)
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-2","")
            selected(a,"setting-option-doubleTapAuto",initial["setting-option-doubleTapAuto"] == false,"touch-controls")
            invert(a,"setting-option-doubleTapAuto","touch-controls")
            XCTAssertEqual(node(a,"setting-option-doubleTapAuto").isSelected,initial["setting-option-doubleTapAuto"])
            selected(a,"setting-option-holdSkip",initial["setting-option-holdSkip"] == false,"touch-controls")
            invert(a,"setting-option-holdSkip","touch-controls")
            XCTAssertEqual(node(a,"setting-option-holdSkip").isSelected,initial["setting-option-holdSkip"])
            selected(a,"setting-option-onlyRead",initial["setting-option-onlyRead"] == false,"touch-controls")
            invert(a,"setting-option-onlyRead","touch-controls")
            XCTAssertEqual(node(a,"setting-option-onlyRead").isSelected,initial["setting-option-onlyRead"])
            selected(a,"setting-option-haptics",initial["setting-option-haptics"] == false,"touch-controls")
            invert(a,"setting-option-haptics","touch-controls")
            XCTAssertEqual(node(a,"setting-option-haptics").isSelected,initial["setting-option-haptics"])
            selected(a,"setting-option-singleClick",initial["setting-option-singleClick"] == false,"touch-controls")
            invert(a,"setting-option-singleClick","touch-controls")
            XCTAssertEqual(node(a,"setting-option-singleClick").isSelected,initial["setting-option-singleClick"])
            selected(a,"setting-option-pinCommandBar",initial["setting-option-pinCommandBar"] == false,"touch-controls")
            invert(a,"setting-option-pinCommandBar","touch-controls")
            XCTAssertEqual(node(a,"setting-option-pinCommandBar").isSelected,initial["setting-option-pinCommandBar"])
            selected(a,"setting-option-highlightChoices",initial["setting-option-highlightChoices"] == false,"touch-controls")
            invert(a,"setting-option-highlightChoices","touch-controls")
            XCTAssertEqual(node(a,"setting-option-highlightChoices").isSelected,initial["setting-option-highlightChoices"])
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testOverlayGaugesSeparateFromMarginTextAndPersist() {
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-1","")
            let sample = node(a,"settings-preview-primary"); show(a,"settings-preview-primary"); let zh = sample.label; XCTAssertFalse(zh.isEmpty)
            choose(a,"settings-language-ja","subtitle-controls")
            poll("preview") { sample.exists && !sample.label.isEmpty && sample.label != zh }
            choose(a,"settings-language-zh","subtitle-controls")
            poll("preview") { sample.exists && !sample.label.isEmpty && sample.label == zh }
            choose(a,"layout-margin","subtitle-controls")
            var prior = [String:String](), adjusted = [String:String]()
            _ = control(a,"plate-opacity","subtitle-controls"); prior["plate-opacity"] = node(a,"plate-opacity-value").label; XCTAssertFalse(prior["plate-opacity"]!.isEmpty)
            _ = control(a,"border-opacity","subtitle-controls"); prior["border-opacity"] = node(a,"border-opacity-value").label; XCTAssertFalse(prior["border-opacity"]!.isEmpty)
            _ = control(a,"button-opacity","subtitle-controls"); prior["button-opacity"] = node(a,"button-opacity-value").label; XCTAssertFalse(prior["button-opacity"]!.isEmpty)
            choose(a,"layout-overlay","subtitle-controls")
            sweep(a,"settings-文字大小","subtitle-controls")
            adjusted["settings-文字大小"] = node(a,"settings-文字大小-value").label; XCTAssertFalse(adjusted["settings-文字大小"]!.isEmpty)
            sweep(a,"plate-opacity","subtitle-controls")
            adjusted["plate-opacity"] = node(a,"plate-opacity-value").label; XCTAssertFalse(adjusted["plate-opacity"]!.isEmpty)
            sweep(a,"border-opacity","subtitle-controls")
            adjusted["border-opacity"] = node(a,"border-opacity-value").label; XCTAssertFalse(adjusted["border-opacity"]!.isEmpty)
            sweep(a,"button-opacity","subtitle-controls")
            adjusted["button-opacity"] = node(a,"button-opacity-value").label; XCTAssertFalse(adjusted["button-opacity"]!.isEmpty)
            choose(a,"font-hei","subtitle-controls")
            choose(a,"font-rounded","subtitle-controls")
            choose(a,"font-song","subtitle-controls")
            invert(a,"setting-option-bold","subtitle-controls")
            choose(a,"layout-margin","subtitle-controls")
            _ = control(a,"plate-opacity","subtitle-controls"); XCTAssertEqual(node(a,"plate-opacity-value").label,prior["plate-opacity"])
            _ = control(a,"border-opacity","subtitle-controls"); XCTAssertEqual(node(a,"border-opacity-value").label,prior["border-opacity"])
            _ = control(a,"button-opacity","subtitle-controls"); XCTAssertEqual(node(a,"button-opacity-value").label,prior["button-opacity"])
            tap(a,"panel-done","")
            show(a,"start")
            launchAgain(a)
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-1","")
            choose(a,"layout-overlay","subtitle-controls")
            _ = control(a,"plate-opacity","subtitle-controls"); XCTAssertEqual(node(a,"plate-opacity-value").label,adjusted["plate-opacity"])
            _ = control(a,"border-opacity","subtitle-controls"); XCTAssertEqual(node(a,"border-opacity-value").label,adjusted["border-opacity"])
            _ = control(a,"button-opacity","subtitle-controls"); XCTAssertEqual(node(a,"button-opacity-value").label,adjusted["button-opacity"])
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testIntervalDirectionHelpAndPreviewVisibility() {
        fixture(["-ClassicDemo", "-R8Views"]) { a in
            tap(a,"settings","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-1","")
            sweep(a,"text-interval","subtitle-controls")
            sweep(a,"auto-interval","subtitle-controls")
            tap(a,"auto-interval-min","subtitle-controls"); value(a,"auto-interval-value","500 ms")
            tap(a,"auto-interval-max","subtitle-controls"); value(a,"auto-interval-value","8500 ms")
            choose(a,"settings-tab-0","")
            tap(a,"settings-help","")
            show(a,"settings-help-original")
            value(a,"settings-help-original","已收起")
            tap(a,"settings-help-original"); value(a,"settings-help-original","已展开")
            tap(a,"settings-help-close","")
            show(a,"settings-tab-0")
            tap(a,"settings-help","")
            show(a,"settings-help-original")
            value(a,"settings-help-original","已收起")
            tap(a,"settings-help-original"); value(a,"settings-help-original","已展开")
            tap(a,"settings-help-close","")
            show(a,"settings-tab-0")
            choose(a,"settings-tab-4","")
            invert(a,"setting-option-fullscreen","visual-controls")
            invert(a,"setting-option-fullscreen","visual-controls")
            sweep(a,"insert-interval","visual-controls")
            tap(a,"insert-interval-min","visual-controls"); value(a,"insert-interval-value","500 ms")
            tap(a,"insert-interval-max","visual-controls"); value(a,"insert-interval-value","2000 ms")
            show(a,"settings-speed-frame")
            invert(a,"setting-option-previewInserts","visual-controls")
            gone(a,"settings-speed-frame")
            invert(a,"setting-option-previewInserts","visual-controls")
            show(a,"settings-speed-frame")
            tap(a,"panel-done","")
            show(a,"start")
        }
    }

    @MainActor func testGenericFormEndpointsAndIndependentGainValues() {
        fixture(["-UITestDemoHome"]) { a in
            tap(a,"title-settings","")
            show(a,"language-selector")
            segment(a,"日文")
            segment(a,"双语")
            segment(a,"简体中文")
            tap(a,"form-横屏对话框不透明度-min","@form"); value(a,"form-横屏对话框不透明度","0%")
            tap(a,"form-横屏对话框不透明度-max","@form"); value(a,"form-横屏对话框不透明度","100%")
            sweep(a,"form-横屏对话框不透明度","@form")
            tap(a,"form-配音-min","@form"); value(a,"form-配音","0%")
            tap(a,"form-配音-max","@form"); value(a,"form-配音","100%")
            sweep(a,"form-配音","@form")
            tap(a,"form-背景音乐-min","@form"); value(a,"form-背景音乐","0%")
            tap(a,"form-背景音乐-max","@form"); value(a,"form-背景音乐","100%")
            sweep(a,"form-背景音乐","@form")
            tap(a,"form-音效-min","@form"); value(a,"form-音效","0%")
            tap(a,"form-音效-max","@form"); value(a,"form-音效","100%")
            sweep(a,"form-音效","@form")
            tap(a,"panel-done","")
            show(a,"title-settings")
        }
    }

    @MainActor func testGenericDirectVoicePitchRoundTripAndTitle() {
        fixture(["-UITestDemoHome"]) { a in
            tap(a,"start","")
            show(a,"reader-menu")
            tap(a,"reader-menu","")
            show(a,"generic-menu-list")
            tap(a,"menu-voices","generic-menu-list")
            show(a,"sheet-back")
            speaker(a)
            var remembered = [String:String]()
            sweep(a,"inspector-gain","@scroll")
            remembered["inspector-gain"] = node(a,"inspector-gain").value as? String
            sweep(a,"inspector-pitch-zh","@scroll")
            remembered["inspector-pitch-zh"] = node(a,"inspector-pitch-zh").value as? String
            sweep(a,"inspector-pitch-ja","@scroll")
            remembered["inspector-pitch-ja"] = node(a,"inspector-pitch-ja").value as? String
            tap(a,"sheet-back","")
            show(a,"sheet-back")
            gone(a,"inspector-gain"); _ = demoSpeaker(a)
            tap(a,"sheet-back","")
            show(a,"generic-menu-list")
            tap(a,"menu-voices","generic-menu-list")
            show(a,"sheet-back")
            speaker(a)
            XCTAssertEqual(control(a,"inspector-gain","@scroll").value as? String,remembered["inspector-gain"])
            XCTAssertEqual(control(a,"inspector-pitch-zh","@scroll").value as? String,remembered["inspector-pitch-zh"])
            XCTAssertEqual(control(a,"inspector-pitch-ja","@scroll").value as? String,remembered["inspector-pitch-ja"])
            tap(a,"sheet-back","")
            show(a,"sheet-back")
            gone(a,"inspector-gain"); _ = demoSpeaker(a)
            tap(a,"sheet-back","")
            show(a,"generic-menu-list")
            tap(a,"return-title","generic-menu-list")
            show(a,"title-settings")
            gone(a,"reader-menu")
        }
    }

    @MainActor func testClassicDirectoryScopeRecallAndLocalSearchReset() {
        fixture(["-ClassicDemo", "-RouteProof"]) { a in
            tap(a,"start","")
            show(a,"reader-menu")
            tap(a,"reader-menu","")
            show(a,"menu-actions")
            tap(a,"menu-library","menu-actions")
            show(a,"chapter-search")
            choose(a,"chapter-branches","")
            gone(a,"chapter-start-demo-b")
            choose(a,"chapter-originals","")
            selected(a,"chapter-branches",false,"")
            tap(a,"recall-toggle"); show(a,"recall-groups"); gone(a,"chapter-originals")
            tap(a,"recall-toggle"); gone(a,"recall-groups"); selected(a,"chapter-originals",false); selected(a,"chapter-branches",false)
            enter(a,"chapter-search","signal76")
            tap(a,"chapter-scenes-demo-c"); _ = control(a,"chapter-route-catalog-harbor-76")
            tap(a,"chapter-jump-route-start"); _ = control(a,"chapter-route-catalog-harbor-1")
            enter(a,"route-search","nohits889")
            show(a,"route-search-empty"); gone(a,"chapter-route-catalog-harbor-1")
            tap(a,"route-clear"); gone(a,"route-clear"); gone(a,"route-search-empty"); _ = control(a,"chapter-route-catalog-harbor-1")
            enter(a,"route-search","signal52")
            show(a,"chapter-route-catalog-harbor-52"); gone(a,"chapter-route-catalog-harbor-1")
            tap(a,"route-clear"); gone(a,"route-clear"); gone(a,"route-search-empty"); _ = control(a,"chapter-route-catalog-harbor-1")
            tap(a,"chapter-scenes-back","")
            show(a,"chapter-search")
            value(a,"chapter-search","signal76")
            tap(a,"chapter-search-clear","")
            show(a,"chapter-start-demo-b")
            tap(a,"panel-done","")
            show(a,"menu-library")
            tap(a,"panel-done","menu-actions")
            show(a,"reader-menu")
        }
    }

    @MainActor func testGenericChapterEmptyAndMatchingSubmitBack() {
        fixture(["-UITestDemoHome", "-RouteProof"]) { a in
            tap(a,"start","")
            show(a,"reader-menu")
            tap(a,"reader-menu","")
            show(a,"generic-menu-list")
            tap(a,"menu-chapters","generic-menu-list")
            show(a,"chapter-search")
            enter(a,"chapter-search","missing8127")
            show(a,"chapter-search-empty")
            replaceDraft(a)
            tap(a,"chapter-scenes-demo-c"); show(a,"route-search")
            tap(a,"chapter-scenes-back","")
            show(a,"chapter-search")
            value(a,"chapter-search","signal76")
            tap(a,"sheet-back","")
            show(a,"generic-menu-list")
            tap(a,"panel-done","generic-menu-list")
            show(a,"reader-menu")
        }
    }
}
#endif
